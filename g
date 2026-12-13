#!/usr/bin/env bash
#
# g — make everyday git work easier.
#
# A single-file wrapper around git. Utilities are ported one at a time from the
# standalone scripts in ~/bitbucket/pftylr/utils/git.
#
# Output rules:
#   * Results — data that is meant to be read, piped or diffed — go to stdout.
#   * Status, progress and errors go to stderr.
#   * Colour and effects appear only on a terminal. Piped or redirected output
#     carries no escape codes but keeps the same alignment.
#
# Bash 3.2 compatible on purpose: /bin/bash on macOS is still 3.2.

set -euo pipefail

G_PROG="g"
G_VERSION="0.1.0"

# ── Presentation layer ──────────────────────────────────────────────────────
# Every user-facing string goes through these helpers, so a command never has
# to know whether it is talking to a terminal.

G_COLOR=0
G_COLOR_ERR=0
G_UNICODE=0
# Indent applied by the status and detail helpers. Empty at top level; a
# command that explains a failure under its own message raises it while it
# prints the explanation, so the block reads as subordinate.
G_INDENT=''
C_RESET='' C_BOLD='' C_DIM='' C_ITALIC='' C_UNDERLINE='' C_REVERSE=''
C_BLACK='' C_RED='' C_GREEN='' C_YELLOW=''
C_BLUE='' C_MAGENTA='' C_CYAN='' C_WHITE=''
E_RESET='' E_BOLD='' E_DIM='' E_REVERSE='' E_RED='' E_GREEN='' E_YELLOW='' E_CYAN=''

# _init_style [auto|always|never]
#
# Colour is decided per stream: C_* decorate stdout, E_* decorate stderr. A
# command whose result goes to stdout can therefore keep coloured progress
# messages — `cd "$(g wt foo)"` still looks right — while a redirected report
# stays free of escape codes even though the terminal is right there.
_init_style() {
  local mode="${1:-auto}" out_tty=0 err_tty=0

  if [[ -t 1 ]]; then
    out_tty=1
  fi
  if [[ -t 2 ]]; then
    err_tty=1
  fi

  case "$mode" in
    always)
      out_tty=1
      err_tty=1
      ;;
    never)
      out_tty=0
      err_tty=0
      ;;
  esac

  # An explicit NO_COLOR (https://no-color.org) or a dumb terminal wins over
  # autodetection, but not over --color=always.
  if [[ "$mode" != "always" ]]; then
    if [[ -n "${NO_COLOR-}" ]]; then
      out_tty=0
      err_tty=0
    fi
    if [[ "${TERM-}" == "dumb" ]]; then
      out_tty=0
      err_tty=0
    fi
  fi
  G_COLOR=$out_tty
  G_COLOR_ERR=$err_tty

  if (( G_COLOR )); then
    C_RESET=$'\033[0m'   C_BOLD=$'\033[1m'      C_DIM=$'\033[2m'
    C_ITALIC=$'\033[3m'  C_UNDERLINE=$'\033[4m' C_REVERSE=$'\033[7m'
    C_BLACK=$'\033[30m'  C_RED=$'\033[31m'      C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m' C_BLUE=$'\033[34m'     C_MAGENTA=$'\033[35m'
    C_CYAN=$'\033[36m'   C_WHITE=$'\033[37m'
  fi

  if (( G_COLOR_ERR )); then
    E_RESET=$'\033[0m'   E_BOLD=$'\033[1m'      E_DIM=$'\033[2m'
    E_REVERSE=$'\033[7m'
    E_RED=$'\033[31m'    E_GREEN=$'\033[32m'    E_YELLOW=$'\033[33m'
    E_CYAN=$'\033[36m'
  fi

  # Box drawing only when the locale can render it.
  case "${LC_ALL:-${LC_CTYPE:-${LANG-}}}" in
    *[Uu][Tt][Ff]*) G_UNICODE=1 ;;
  esac

  return 0
}

# Repeat a single character N times.
_repeat() {
  local ch="$1" n="$2" out=''
  if (( n <= 0 )); then
    return 0
  fi
  printf -v out '%*s' "$n" ''
  printf '%s' "${out// /$ch}"
}

# _plural N ONE MANY — the word that agrees with N.
_plural() {
  if (( $1 == 1 )); then
    printf '%s' "$2"
  else
    printf '%s' "$3"
  fi
}

# relpath_into VARIABLE TARGET — store TARGET relative to $PWD in VARIABLE.
# Uses the physical working directory because git reports physical paths — on
# macOS /tmp is a symlink to /private/tmp. Assigns rather than prints, and
# splits paths with string operations rather than `read -a` on a herestring,
# so a loop over thousands of files does not fork or touch the disk per file.
_REL_CACHE_PWD=''
_REL_CACHE_FROM=''
# Set when a command resolves a repository from the directory it was run in
# rather than by being inside one, as `g wt` does from a tree-layout
# repository directory. Paths printed must stay relative to where the user is,
# not to wherever the command moved itself.
G_REL_BASE=''

relpath_into() {
  local __rp_name="$1" __rp_target="$2"
  local __rp_from __rp_out='' __rp_t __rp_f __rp_tc __rp_fc
  local __rp_ups __rp_rest __rp_i

  if [[ -n "$G_REL_BASE" ]]; then
    __rp_from="$G_REL_BASE"
  else
    if [[ -z "$_REL_CACHE_FROM" || "$_REL_CACHE_PWD" != "$PWD" ]]; then
      _REL_CACHE_FROM=$(pwd -P)
      _REL_CACHE_PWD="$PWD"
    fi
    __rp_from="$_REL_CACHE_FROM"
  fi

  if [[ "$__rp_target" == "$__rp_from" ]]; then
    printf -v "$__rp_name" '%s' '.'
    return 0
  fi

  __rp_t="${__rp_target#/}"
  __rp_f="${__rp_from#/}"
  while [[ -n "$__rp_t" && -n "$__rp_f" ]]; do
    __rp_tc="${__rp_t%%/*}"
    __rp_fc="${__rp_f%%/*}"
    if [[ "$__rp_tc" != "$__rp_fc" ]]; then
      break
    fi
    if [[ "$__rp_t" == */* ]]; then
      __rp_t="${__rp_t#*/}"
    else
      __rp_t=''
    fi
    if [[ "$__rp_f" == */* ]]; then
      __rp_f="${__rp_f#*/}"
    else
      __rp_f=''
    fi
  done

  __rp_ups=0
  if [[ -n "$__rp_f" ]]; then
    __rp_ups=1
    __rp_rest="$__rp_f"
    while [[ "$__rp_rest" == */* ]]; do
      __rp_rest="${__rp_rest#*/}"
      __rp_ups=$(( __rp_ups + 1 ))
    done
  fi

  for (( __rp_i = 0; __rp_i < __rp_ups; __rp_i++ )); do
    __rp_out+='../'
  done
  __rp_out+="$__rp_t"

  if [[ -z "$__rp_out" ]]; then
    __rp_out='.'
  fi
  printf -v "$__rp_name" '%s' "$__rp_out"
}

# relpath TARGET — print TARGET relative to $PWD.
relpath() {
  local __rp_path
  relpath_into __rp_path "$1"
  printf '%s\n' "$__rp_path"
}

_rule() {
  local ch='-'
  if (( G_UNICODE )); then
    ch='─'
  fi
  _repeat "$ch" "${1:-72}"
}

# section TITLE — a heading with a rule of matching width.
section() {
  local title="$*"
  printf '\n%s%s%s\n' "$C_BOLD" "$title" "$C_RESET"
  printf '%s%s%s\n' "$C_DIM" "$(_rule "${#title}")" "$C_RESET"
}

# hr — a full-width dim rule.
hr() {
  local width="${COLUMNS:-72}"
  if (( width > 100 )); then
    width=100
  fi
  printf '%s%s%s\n' "$C_DIM" "$(_rule "$width")" "$C_RESET"
}

# kv LABEL VALUE — an aligned label/value pair.
kv() {
  printf '%s%-*s%s %s\n' "$C_DIM" "${G_LABEL_WIDTH:-16}" "$1" "$C_RESET" "${2-}"
}

# paint_into VARIABLE COLOUR TEXT — as paint, but assigns instead of printing,
# for loops where a fork per row would be felt.
paint_into() {
  local __p_name="$1" __p_colour="$2"
  shift 2
  printf -v "$__p_name" '%s%s%s' "$__p_colour" "$*" "$C_RESET"
}

# paint COLOUR TEXT — TEXT wrapped in COLOUR for stdout. Plain mode emits the
# text alone, so callers never have to branch on whether colour is on.
# Escape bytes count towards a cell's width, so only use this on the last
# column of a table.
paint() {
  local __p_out
  paint_into __p_out "$@"
  printf '%s' "$__p_out"
}

# muted TEXT — dim secondary text on stdout.
muted() {
  printf '%s%s%s\n' "$C_DIM" "$*" "$C_RESET"
}

# item COLOUR MARKER TEXT — one bullet in a report, with a coloured marker.
item() {
  local colour="$1" marker="$2"
  shift 2
  printf '  %s%s%s %s\n' "$colour" "$marker" "$C_RESET" "$*"
}

# step TEXT — one completed step of a report, on stdout.
step() {
  local glyph='+'
  if (( G_UNICODE )); then
    glyph='✓'
  fi
  printf '  %s%s%s %s\n' "$C_GREEN" "$glyph" "$C_RESET" "$*"
}

# detail TEXT... — an indented continuation line on stderr, for the second and
# later lines of a message that needs more than one. Nests under G_INDENT.
detail() {
  printf '%s  %s%s%s\n' "$G_INDENT" "$E_DIM" "$*" "$E_RESET" >&2
}

# relay — copy stdin to stderr, indented, for output that comes from git.
# git's own chatter then reads as a detail of the message above it instead of
# as another message from g.
relay() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '%s  %s\n' "$G_INDENT" "$line" >&2
  done
}

# Status lines. In colour mode the glyph carries the meaning as well as the
# colour, so the output still reads correctly for colour-blind users.
_status() {
  local colour="$1" glyph_utf="$2" glyph_ascii="$3" label="$4"
  shift 4

  if (( G_COLOR_ERR )); then
    local glyph="$glyph_ascii"
    if (( G_UNICODE )); then
      glyph="$glyph_utf"
    fi
    printf '%s%s%s%s %s\n' "$G_INDENT" "$colour" "$glyph" "$E_RESET" "$*" >&2
  else
    printf '%s%s%s\n' "$G_INDENT" "$label" "$*" >&2
  fi
}

ok()   { _status "$E_GREEN"  "✓" "+" "ok: "      "$@"; }
warn() { _status "$E_YELLOW" "!" "!" "warning: " "$@"; }
err()  { _status "$E_RED"    "✗" "x" "error: "   "$@"; }
info() { _status "$E_CYAN"   "•" "-" "note: "    "$@"; }

# die TEXT — report a fatal error and leave the terminal on a blank line.
die() {
  err "$@"
  printf '\n' >&2
  exit 1
}

# ask_yes_no PROMPT — a y/N question on the terminal; true means yes.
ask_yes_no() {
  local reply=''
  if ! have_tty; then
    return 1
  fi
  printf '%s?%s %s [y/N] ' "$E_YELLOW" "$E_RESET" "$*" >&2
  if ! IFS= read -r reply < /dev/tty; then
    printf '\n' >&2
    return 1
  fi
  [[ "$reply" == [Yy]* ]]
}

# Tables. Rows are added first, then flushed once the column widths are known.
#   table_begin
#   table_add "BRANCH" "AUTHOR" "STATUS"
#   table_add_styled "$C_RED" "broken" "Paul" "remote deleted"
#   table_flush
# Row 0 is the header and is printed bold. Widths are measured on the plain
# cells, so a whole row can be styled without breaking the alignment. An escape
# code inside a cell would count towards its width — colour the row instead.
G_TABLE_ROWS=()
G_TABLE_STYLES=()

table_begin() {
  G_TABLE_ROWS=()
  G_TABLE_STYLES=()
}

table_add() {
  local IFS=$'\x1f'
  G_TABLE_ROWS[${#G_TABLE_ROWS[@]}]="$*"
  G_TABLE_STYLES[${#G_TABLE_STYLES[@]}]=''
}

table_add_styled() {
  local style="$1" idx
  shift
  table_add "$@"
  idx=$(( ${#G_TABLE_ROWS[@]} - 1 ))
  G_TABLE_STYLES[$idx]="$style"
}

# _split_cells ROW — split ROW on the unit separator into _CELLS. Pure string
# operations, because a herestring per row costs a temporary file and a table of
# a few thousand rows turns that into seconds.
_CELLS=()

_split_cells() {
  local rest="$1" cell
  _CELLS=()
  while true; do
    if [[ "$rest" == *$'\x1f'* ]]; then
      cell="${rest%%$'\x1f'*}"
      _CELLS[${#_CELLS[@]}]="$cell"
      rest="${rest#*$'\x1f'}"
    else
      _CELLS[${#_CELLS[@]}]="$rest"
      break
    fi
  done
}

table_flush() {
  local n=${#G_TABLE_ROWS[@]}
  if (( n == 0 )); then
    return 0
  fi

  local i c len row cell style line pad
  local -a widths
  local maxcols=0

  for (( i = 0; i < n; i++ )); do
    _split_cells "${G_TABLE_ROWS[$i]}"
    if (( ${#_CELLS[@]} > maxcols )); then
      maxcols=${#_CELLS[@]}
    fi
    for (( c = 0; c < ${#_CELLS[@]}; c++ )); do
      len=${#_CELLS[$c]}
      if (( len > ${widths[c]:-0} )); then
        widths[c]=$len
      fi
    done
  done

  for (( i = 0; i < n; i++ )); do
    _split_cells "${G_TABLE_ROWS[$i]}"
    style="${G_TABLE_STYLES[$i]:-}"
    if (( i == 0 )); then
      style="${C_BOLD}${style}"
    fi

    line=''
    for (( c = 0; c < maxcols; c++ )); do
      cell="${_CELLS[$c]:-}"
      if (( c == maxcols - 1 )); then
        line+="$cell"
      else
        printf -v pad '%-*s  ' "${widths[c]:-0}" "$cell"
        line+="$pad"
      fi
    done
    # Drop the padding of a trailing empty column.
    while [[ "$line" == *' ' ]]; do
      line="${line% }"
    done

    if [[ -n "$style" ]]; then
      printf '%s%s%s\n' "$style" "$line" "$C_RESET"
    else
      printf '%s\n' "$line"
    fi

    if (( i == 0 )); then
      printf '%s' "$C_DIM"
      for (( c = 0; c < maxcols; c++ )); do
        _rule "${widths[c]:-0}"
        if (( c < maxcols - 1 )); then
          printf '  '
        fi
      done
      printf '%s\n' "$C_RESET"
    fi
  done
}

# ── Guards ──────────────────────────────────────────────────────────────────

require_git() {
  if ! command -v git >/dev/null 2>&1; then
    die "git is not installed or not on PATH"
  fi
}

require_repo() {
  require_git
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    die "not inside a git repository"
  fi
}

# True when a controlling terminal can be opened for a prompt. Opening the
# device is the only reliable test: /dev/tty exists and looks readable even
# when there is no terminal behind it, and the failed open would print bash's
# own "Device not configured" error.
have_tty() {
  { : </dev/tty; } 2>/dev/null
}

# ── g worktree ──────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/worktree.
#
# Stream contract: the worktree path, or the report for the listing and status
# modes, goes to stdout. Progress and warnings go to stderr, so
# `cd "$(g wt feature/thing)"` works and a redirected report stays clean.

WT_MODE=''
WT_FORCE=false
# flat: worktrees are siblings named <repo>--<branch>.
# tree: the repository directory holds one directory per branch, named exactly
# for it, so feature/a sits at <repo>/feature/a.
WT_LAYOUT='flat'
WT_REPO_ROOT=''
WT_REPO_NAME=''
WT_PARENT_DIR=''
WT_WORKTREE_BASE=''
WT_BASE_REFS=()
WT_PATHS=()
WT_BRANCHES=()
WT_PRUNABLE=()
WT_LOCKED=()
WT_LOCK_REASON=()
WT_LOCAL_MATCHES=()
WT_REMOTE_MATCHES=()
WT_REMOTE_TRUNCATED=0
WT_HAS_ORIGIN=false
WT_FROM_CONTAINER=false
WT_CONTAINER_MATCHES=()

_wt_require_repo() {
  require_git

  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    local main rc candidate
    main=$(_wt_container_main) || rc=$?
    rc=${rc:-0}

    if [[ "$rc" == "2" ]]; then
      err 'more than one tree-layout repository is in this directory'
      for candidate in "${WT_CONTAINER_MATCHES[@]}"; do
        detail "  $(relpath "$candidate")"
      done
      printf '\n' >&2
      detail 'Run g wt inside the one you want.'
      printf '\n' >&2
      return 1
    fi
    if [[ "$rc" != "0" ]]; then
      die 'not inside a git repository'
    fi

    # Paths are printed relative to where the command was run, then the rest
    # of the command works from the main checkout, where git expects to be.
    G_REL_BASE=$(pwd -P)
    cd "$main" || die "cannot change into ${main}"
    WT_FROM_CONTAINER=true
  fi

  _wt_setup_repo
}

# _wt_container_main — when the current directory holds the checkouts of a
# tree-layout repository but is not itself a worktree, print that repository's
# main checkout. Only a main worktree that is a direct child qualifies, so a
# directory that merely contains repositories is not guessed at, and a flat
# repository run from its parent keeps failing as it always has.
_wt_container_main() {
  local root d parsed main_path branch cfg

  WT_CONTAINER_MATCHES=()
  root=$(pwd -P)

  for d in */; do
    d="${d%/}"
    if [[ ! -d "$d" || ! -e "$d/.git" ]]; then
      continue
    fi

    # The main worktree path and its branch come from the first porcelain
    # block; for a linked worktree that block names the main checkout
    # elsewhere, which fails the test below.
    parsed=$(git -C "$d" worktree list --porcelain 2>/dev/null | awk '
      /^worktree / && !seen { path = substr($0, 10); seen = 1 }
      /^branch refs\/heads\// && !got { branch = substr($0, 19); got = 1 }
      END { if (seen) print path "\t" branch }
    ') || continue
    if [[ -z "$parsed" ]]; then
      continue
    fi
    main_path="${parsed%%$'\t'*}"
    branch="${parsed#*$'\t'}"
    if [[ "$main_path" != "${root}/${d}" ]]; then
      continue
    fi

    cfg=$(git -C "$d" config --get g.worktreeLayout 2>/dev/null) || cfg=''
    case "$cfg" in
      flat)
        continue
        ;;
      tree)
        ;;
      *)
        if [[ -z "$branch" || "$(basename "$d")" != "$branch" ]]; then
          continue
        fi
        ;;
    esac

    WT_CONTAINER_MATCHES[${#WT_CONTAINER_MATCHES[@]}]="$main_path"
  done

  if (( ${#WT_CONTAINER_MATCHES[@]} == 1 )); then
    printf '%s\n' "${WT_CONTAINER_MATCHES[0]}"
    return 0
  fi
  if (( ${#WT_CONTAINER_MATCHES[@]} > 1 )); then
    return 2
  fi
  return 1
}

_wt_setup_repo() {
  # git lists the main worktree first, wherever we are running from. New
  # worktrees are created beside it, not beside whichever one contains the
  # current directory, so its path and branch are also what decide the layout.
  _wt_scan
  WT_REPO_ROOT="${WT_PATHS[0]:-}"
  WT_REPO_NAME=$(basename "$WT_REPO_ROOT")
  WT_PARENT_DIR=$(dirname "$WT_REPO_ROOT")
  _wt_resolve_layout

  if [[ "$WT_LAYOUT" == "tree" ]]; then
    WT_WORKTREE_BASE=$(dirname "$WT_REPO_ROOT")
  else
    WT_WORKTREE_BASE="${WT_PARENT_DIR}/${WT_REPO_NAME}"
  fi

  WT_HAS_ORIGIN=false
  if git remote | grep -qx origin; then
    WT_HAS_ORIGIN=true
  fi
}

# Decide how this repository lays out its worktrees. An explicit
# g.worktreeLayout wins; otherwise a main worktree whose directory is named
# for the branch it has checked out is the only signal that branches nest
# beneath it. A flat repository is unchanged by this rule unless its main
# checkout happens to be named after its branch, which the setting can fix.
_wt_resolve_layout() {
  local cfg main_branch

  cfg=$(git config --get g.worktreeLayout 2>/dev/null) || cfg=''
  case "$cfg" in
    flat|tree)
      WT_LAYOUT="$cfg"
      return 0
      ;;
    '')
      ;;
    *)
      warn "ignoring g.worktreeLayout='${cfg}' (expected flat or tree)"
      ;;
  esac

  main_branch="${WT_BRANCHES[0]:-(detached)}"
  if [[ "$main_branch" != '(detached)' &&
    "$(basename "$WT_REPO_ROOT")" == "$main_branch" ]]; then
    WT_LAYOUT='tree'
  else
    WT_LAYOUT='flat'
  fi
}

_wt_validate_branch_name() {
  local name="$1"
  if [[ "$name" != */* || "$name" == */*/* ]]; then
    die "branch name must be in the format SECTION/NAME (e.g. feature/my-thing)"
  fi
}

_wt_branch_exists() {
  git show-ref --verify --quiet "refs/heads/$1" ||
    git show-ref --verify --quiet "refs/remotes/origin/$1"
}

_wt_path_for_branch() {
  if [[ "$WT_LAYOUT" == "tree" ]]; then
    printf '%s/%s\n' "$WT_WORKTREE_BASE" "$1"
  else
    printf '%s--%s\n' "$WT_WORKTREE_BASE" "${1//\//-}"
  fi
}

# _wt_busy_ancestor PATH — print the first directory between the repository
# directory and PATH that already exists and holds anything. git will happily
# create a nested worktree inside a directory full of someone else's files;
# in a tree layout any such directory is a mistake. Empty leftovers from a
# removal are fine and are reused.
_wt_busy_ancestor() {
  local dir="$WT_WORKTREE_BASE" rest="${1#"$WT_WORKTREE_BASE"/}" part

  while [[ "$rest" == */* ]]; do
    part="${rest%%/*}"
    rest="${rest#*/}"
    dir="$dir/$part"
    if [[ -d "$dir" && -n "$(ls -A "$dir" 2>/dev/null)" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
  done
  return 1
}

# Drop the empty branch directories a nested worktree leaves behind. git
# removes the leaf only, and an empty <branch> directory would otherwise sit
# where a later one-segment branch needs to go.
_wt_prune_empty_parents() {
  local dir

  dir=$(dirname "$1")
  while [[ "$dir" == "$WT_WORKTREE_BASE"/* && -d "$dir" ]]; do
    if ! rmdir "$dir" 2>/dev/null; then
      break
    fi
    dir=$(dirname "$dir")
  done
}

_wt_existing_for_branch() {
  git worktree list --porcelain | awk -v branch="$1" '
    /^worktree / { path = substr($0, 10) }
    /^branch refs\/heads\// {
      b = substr($0, 19)
      if (b == branch) print path
    }
  '
}

# _wt_relocate_out_of_layout BRANCH PATH TARGET — bring a worktree made by the
# flat layout into the tree layout. The repository changed layouts, so every
# command reports paths from the layout now in use; moving the checkout keeps
# its uncommitted work, which recreating it would not. The main checkout is
# never moved.
_wt_relocate_out_of_layout() {
  local branch="$1" path="$2" target="$3" out parent

  if [[ "$path" == "$WT_REPO_ROOT" ]]; then
    return 0
  fi

  # Moving the main checkout leaves a linked worktree's .git link pointing at
  # the old place; git worktree move refuses until git worktree repair has
  # put it back.
  if ! git -C "$path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    info "repairing the worktree for '${branch}' at $(relpath "$path")"
    out=$(git worktree repair "$path" 2>&1) || true
    if ! git -C "$path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      printf '\n' >&2
      err "the worktree for '${branch}' at $(relpath "$path") cannot be repaired"
      if [[ -n "$out" ]]; then
        printf '%s\n' "$out" | relay
      fi
      printf '\n' >&2
      printf 'Repair it by hand, then try again:\n\n  git worktree repair %s\n' \
        "$(relpath "$path")" >&2
      printf '\n' >&2
      return 1
    fi
  fi

  # git worktree move does not create missing parent directories, and a
  # branch such as feature/a needs them.
  parent=$(dirname "$target")
  if [[ ! -d "$parent" ]] && ! mkdir -p "$parent" 2>/dev/null; then
    err "cannot create $(relpath "$parent") for the worktree"
    return 1
  fi

  info "moving the worktree for '${branch}' into the tree layout"
  if ! out=$(git worktree move "$path" "$target" 2>&1); then
    _wt_prune_empty_parents "$target"
    printf '\n' >&2
    err "cannot move the worktree for '${branch}' to $(relpath "$target")"
    printf '%s\n' "$out" | relay
    printf '\n' >&2
    printf 'Move it by hand, then try again:\n\n  git worktree move %s %s\n' \
      "$(relpath "$path")" "$(relpath "$target")" >&2
    printf '\n' >&2
    return 1
  fi
  if [[ -n "$out" ]]; then
    printf '%s\n' "$out" | relay
  fi
  return 0
}

# Like _wt_existing_for_branch, but forgets registrations whose directory has
# been deleted — printing a path that no longer exists helps nobody — and, in
# a tree layout, brings a checkout left elsewhere by the flat layout into the
# tree before reporting it.
_wt_usable_for_branch() {
  local branch="$1" path canonical

  path=$(_wt_existing_for_branch "$branch")
  if [[ -n "$path" && ! -d "$path" ]]; then
    info "pruning stale worktree entry for '${branch}'"
    git worktree prune
    path=''
  fi

  if [[ -n "$path" && "$WT_LAYOUT" == "tree" ]]; then
    canonical=$(_wt_path_for_branch "$branch")
    if [[ "$path" != "$canonical" ]]; then
      _wt_relocate_out_of_layout "$branch" "$path" "$canonical" || return 1
      path="$canonical"
    fi
  fi

  printf '%s\n' "$path"
}

# Parse `git worktree list --porcelain` into WT_PATHS / WT_BRANCHES /
# WT_PRUNABLE / WT_LOCKED (+ WT_LOCK_REASON), one entry per worktree in the
# order git reports them.
_wt_scan() {
  local line wt_path='' wt_branch='' wt_prunable='' wt_locked='' wt_reason=''

  WT_PATHS=()
  WT_BRANCHES=()
  WT_PRUNABLE=()
  WT_LOCKED=()
  WT_LOCK_REASON=()

  while IFS= read -r line; do
    if [[ "$line" =~ ^worktree\ (.+)$ ]]; then
      wt_path="${BASH_REMATCH[1]}"
      wt_branch=''
      wt_prunable=''
      wt_locked=''
      wt_reason=''
    elif [[ "$line" =~ ^branch\ refs/heads/(.+)$ ]]; then
      wt_branch="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ ^prunable ]]; then
      wt_prunable=1
    elif [[ "$line" =~ ^locked( (.*))?$ ]]; then
      # `locked` alone, or `locked <reason>` written by git worktree lock.
      wt_locked=1
      wt_reason="${BASH_REMATCH[2]:-}"
    elif [[ -z "$line" && -n "$wt_path" ]]; then
      # git never reports a locked entry as prunable, so a locked worktree
      # whose directory has been deleted looks healthy in the porcelain
      # output. Check the directory too: either way the entry is stale.
      local stale="$wt_prunable"
      if [[ -z "$stale" && ! -d "$wt_path" ]]; then
        stale=1
      fi

      WT_PATHS[${#WT_PATHS[@]}]="$wt_path"
      WT_BRANCHES[${#WT_BRANCHES[@]}]="${wt_branch:-(detached)}"
      WT_PRUNABLE[${#WT_PRUNABLE[@]}]="$stale"
      WT_LOCKED[${#WT_LOCKED[@]}]="$wt_locked"
      WT_LOCK_REASON[${#WT_LOCK_REASON[@]}]="$wt_reason"
      wt_path=''
      wt_branch=''
      wt_prunable=''
      wt_locked=''
      wt_reason=''
    fi
  done < <(git worktree list --porcelain; printf '\n')
}

_wt_list() {
  local current branch path note style i k n
  local -a notes=()

  _wt_scan
  current=$(git rev-parse --show-toplevel 2>/dev/null) || current=''
  if [[ "$WT_FROM_CONTAINER" == "true" ]]; then
    # The shell is in the repository directory, not inside any checkout.
    current=''
  fi

  section "Worktrees"

  table_begin
  table_add "BRANCH" "PATH" "NOTE"
  n=${#WT_PATHS[@]}
  for (( i = 0; i < n; i++ )); do
    branch="${WT_BRANCHES[$i]}"
    path=$(relpath "${WT_PATHS[$i]}")
    notes=()
    style=''

    if [[ -n "${WT_PRUNABLE[$i]}" ]]; then
      notes[${#notes[@]}]='missing directory'
      style="$C_RED"
    fi

    if [[ -n "${WT_LOCKED[$i]}" ]]; then
      if [[ -n "${WT_LOCK_REASON[$i]}" ]]; then
        notes[${#notes[@]}]="locked: ${WT_LOCK_REASON[$i]}"
      else
        notes[${#notes[@]}]='locked'
      fi
      if [[ -z "$style" ]]; then
        style="$C_YELLOW"
      fi
    fi

    if [[ "$branch" == '(detached)' ]]; then
      notes[${#notes[@]}]='detached'
      if [[ -z "$style" ]]; then
        style="$C_YELLOW"
      fi
    fi

    if [[ -n "$current" && "${WT_PATHS[$i]}" == "$current" ]]; then
      notes[${#notes[@]}]='current'
      style="$C_GREEN"
    fi

    note=''
    for (( k = 0; k < ${#notes[@]}; k++ )); do
      if [[ -n "$note" ]]; then
        note+=', '
      fi
      note+="${notes[$k]}"
    done

    table_add_styled "$style" "$branch" "$path" "$note"
  done
  table_flush

  printf '\n'
  muted "g worktree PATTERN opens or creates one; g worktree -r BRANCH removes it."
  printf '\n'
}

_wt_base_refs() {
  local b
  WT_BASE_REFS=()
  for b in develop dev main master; do
    if git show-ref --verify --quiet "refs/remotes/origin/$b"; then
      WT_BASE_REFS[${#WT_BASE_REFS[@]}]="origin/$b"
    elif git show-ref --verify --quiet "refs/heads/$b"; then
      WT_BASE_REFS[${#WT_BASE_REFS[@]}]="$b"
    fi
  done
}

# True if BRANCH's changes already appear in BASE as a single commit (squash
# merge). Builds a throwaway commit of BRANCH's tree on top of the merge-base
# and asks git cherry whether BASE has an equivalent patch.
_wt_squash_merged() {
  local branch="$1" base="$2" mb tree tmp out
  mb=$(git merge-base "$base" "$branch" 2>/dev/null) || return 1
  tree=$(git rev-parse "$branch^{tree}") || return 1
  tmp=$(git commit-tree "$tree" -p "$mb" -m _) || return 1
  out=$(git cherry "$base" "$tmp")
  [[ "$out" == -* ]]
}

_wt_merge_status() {
  local branch="$1" ref i n

  n=${#WT_BASE_REFS[@]}
  for (( i = 0; i < n; i++ )); do
    ref="${WT_BASE_REFS[$i]}"
    if [[ "$(git rev-parse "$branch")" == "$(git rev-parse "$ref")" ]]; then
      printf 'no new commits vs %s\n' "${ref#origin/}"
      return 0
    fi
    if git merge-base --is-ancestor "$branch" "$ref"; then
      printf 'merged into %s\n' "${ref#origin/}"
      return 0
    fi
  done
  for (( i = 0; i < n; i++ )); do
    ref="${WT_BASE_REFS[$i]}"
    if _wt_squash_merged "$branch" "$ref"; then
      printf 'squash-merged into %s\n' "${ref#origin/}"
      return 0
    fi
  done
  return 0
}

_wt_branch_status() {
  local branch="$1" prunable="$2"
  local -a status=()
  local b upstream track merged out i n

  if [[ -n "$prunable" ]]; then
    status[${#status[@]}]='directory missing'
  fi

  local is_base=false
  n=${#WT_BASE_REFS[@]}
  for (( i = 0; i < n; i++ )); do
    b="${WT_BASE_REFS[$i]}"
    if [[ "${b#origin/}" == "$branch" ]]; then
      is_base=true
      break
    fi
  done

  if [[ "$is_base" == "true" ]]; then
    status[${#status[@]}]='base branch'
  else
    upstream=''
    track=''
    IFS='|' read -r upstream track < <(git for-each-ref \
      --format='%(upstream:short)|%(upstream:track)' "refs/heads/$branch") || true
    if [[ "$track" == '[gone]' ]]; then
      status[${#status[@]}]='remote deleted'
    elif [[ "$WT_HAS_ORIGIN" == "true" ]] &&
      ! git show-ref --verify --quiet "refs/remotes/origin/$branch"; then
      status[${#status[@]}]='not on origin'
    fi

    merged=$(_wt_merge_status "$branch")
    if [[ -n "$merged" ]]; then
      status[${#status[@]}]="$merged"
    fi
  fi

  if (( ${#status[@]} == 0 )); then
    printf '%s\n' '-'
    return 0
  fi

  out="${status[0]}"
  for (( i = 1; i < ${#status[@]}; i++ )); do
    out+=", ${status[$i]}"
  done
  printf '%s\n' "$out"
}

_wt_status_style() {
  case "$1" in
    *'directory missing'*)            printf '%s' "$C_RED" ;;
    *'remote deleted'*|*'detached'*)  printf '%s' "$C_YELLOW" ;;
    *merged*|*'no new commits'*)      printf '%s' "$C_GREEN" ;;
    'base branch'|'-')                printf '%s' "$C_DIM" ;;
    *)                                printf '' ;;
  esac
}

_wt_status() {
  local branch st style i n

  _wt_base_refs
  if (( ${#WT_BASE_REFS[@]} == 0 )); then
    die "no base branch found (develop/dev/main/master)"
  fi

  _wt_scan
  section "Worktree status"

  table_begin
  table_add "BRANCH" "STATUS"
  n=${#WT_PATHS[@]}
  for (( i = 0; i < n; i++ )); do
    branch="${WT_BRANCHES[$i]}"
    if [[ "$branch" == '(detached)' ]]; then
      st='detached'
    else
      st=$(_wt_branch_status "$branch" "${WT_PRUNABLE[$i]}")
    fi
    style=$(_wt_status_style "$st")
    table_add_styled "$style" "$branch" "$st"
  done
  table_flush

  printf '\n'
  muted "Checked against: ${WT_BASE_REFS[*]}"
  if [[ "$WT_HAS_ORIGIN" == "true" ]]; then
    muted "Run 'git fetch --prune' first for an up-to-date remote state."
  fi
  printf '\n'
}

_wt_resolve_base_branch() {
  local current c x dup i n
  local -a proposed=()
  local -a candidates=()

  current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || current=''

  if [[ -n "$current" && "$current" != 'HEAD' ]]; then
    proposed[${#proposed[@]}]="$current"
  fi
  for c in develop dev main master; do
    if _wt_branch_exists "$c"; then
      proposed[${#proposed[@]}]="$c"
    fi
  done

  n=${#proposed[@]}
  for (( i = 0; i < n; i++ )); do
    dup=false
    for (( x = 0; x < ${#candidates[@]}; x++ )); do
      if [[ "${candidates[$x]}" == "${proposed[$i]}" ]]; then
        dup=true
        break
      fi
    done
    if [[ "$dup" == "false" ]]; then
      candidates[${#candidates[@]}]="${proposed[$i]}"
    fi
  done

  if (( ${#candidates[@]} == 0 )); then
    die "no base branch found"
  fi
  if (( ${#candidates[@]} == 1 )); then
    printf '%s\n' "${candidates[0]}"
    return 0
  fi

  info "select the source branch"
  local idx
  idx=$(_wt_select 1 0 "${candidates[@]}")
  printf '%s\n' "${candidates[$idx]}"
}

_wt_find_matches() {
  local pattern="$1" branch lb is_local count i n

  WT_LOCAL_MATCHES=()
  WT_REMOTE_MATCHES=()
  WT_REMOTE_TRUNCATED=0

  while IFS= read -r branch; do
    if [[ -n "$branch" ]]; then
      WT_LOCAL_MATCHES[${#WT_LOCAL_MATCHES[@]}]="$branch"
    fi
  done < <(git branch --list "*${pattern}*" --format='%(refname:short)' |
    grep -v '^HEAD$' || true)

  count=0
  while IFS= read -r branch; do
    if [[ -z "$branch" ]]; then
      continue
    fi
    branch="${branch#origin/}"
    is_local=false
    n=${#WT_LOCAL_MATCHES[@]}
    for (( i = 0; i < n; i++ )); do
      lb="${WT_LOCAL_MATCHES[$i]}"
      if [[ "$lb" == "$branch" ]]; then
        is_local=true
        break
      fi
    done
    if [[ "$is_local" == "true" ]]; then
      continue
    fi
    if (( count >= 10 )); then
      WT_REMOTE_TRUNCATED=$(( WT_REMOTE_TRUNCATED + 1 ))
      continue
    fi
    WT_REMOTE_MATCHES[${#WT_REMOTE_MATCHES[@]}]="$branch"
    count=$(( count + 1 ))
  done < <(git branch -r --list "*${pattern}*" --format='%(refname:short)' |
    grep -v -e '^HEAD$' -e '^origin/HEAD$' || true)
}

# _wt_select START_NUM INITIAL ITEM... — arrow keys or a number to choose;
# echoes the chosen index to stdout. The menu itself is drawn on stderr.
_wt_select() {
  local start_num="$1" initial="$2"
  shift 2
  local -a items=("$@")
  local count=${#items[@]}
  local selected=$initial
  local key='' seq='' idx num i interrupted=false

  _wt_select_cleanup() {
    printf '\033[?25h' >&2
    stty echo 2>/dev/null || true
  }
  trap '_wt_select_cleanup' EXIT
  trap 'interrupted=true' INT TERM

  printf '\033[?25l' >&2

  for (( i = 0; i < count; i++ )); do
    num=$(( start_num + i ))
    if (( i == selected )); then
      printf '%s%s > [%d] %s %s\n' "$E_REVERSE" "$E_BOLD" "$num" "${items[$i]}" "$E_RESET" >&2
    else
      printf '   [%d] %s\n' "$num" "${items[$i]}" >&2
    fi
  done

  while true; do
    IFS= read -rsn1 key 2>/dev/null || true
    if [[ "$interrupted" == "true" ]]; then
      printf '\n' >&2
      exit 1
    fi
    case "$key" in
      $'\x1b')
        IFS= read -rsn2 -t 1 seq 2>/dev/null || true
        if [[ -z "$seq" ]]; then
          printf '\n' >&2
          exit 1
        fi
        case "$seq" in
          '[A')
            if (( selected > 0 )); then
              selected=$(( selected - 1 ))
            fi
            ;;
          '[B')
            if (( selected < count - 1 )); then
              selected=$(( selected + 1 ))
            fi
            ;;
        esac
        ;;
      '')
        break
        ;;
      [0-9])
        idx=$(( key - start_num ))
        if (( idx >= 0 && idx < count )); then
          selected=$idx
          break
        fi
        ;;
      q|Q)
        printf '\n' >&2
        exit 1
        ;;
    esac

    printf '\033[%dA' "$count" >&2
    for (( i = 0; i < count; i++ )); do
      num=$(( start_num + i ))
      if (( i == selected )); then
        printf '\033[2K%s%s > [%d] %s %s\n' "$E_REVERSE" "$E_BOLD" "$num" \
          "${items[$i]}" "$E_RESET" >&2
      else
        printf '\033[2K   [%d] %s\n' "$num" "${items[$i]}" >&2
      fi
    done
  done

  printf '\033[?25h' >&2
  printf '\n' >&2
  trap - EXIT INT TERM
  printf '%s\n' "$selected"
}

_wt_create() {
  local branch="$1" is_new="${2:-false}" wpath base busy

  wpath=$(_wt_path_for_branch "$branch")

  if [[ -d "$wpath" ]]; then
    die "directory already exists: $(relpath "$wpath")"
  fi

  if [[ "$WT_LAYOUT" == "tree" ]]; then
    busy=$(_wt_busy_ancestor "$wpath") || busy=''
    if [[ -n "$busy" ]]; then
      die "cannot create the worktree for '${branch}': $(relpath "$busy") is not empty"
    fi
  fi

  if [[ "$is_new" == "true" ]]; then
    base=$(_wt_resolve_base_branch)
    info "creating worktree with new branch '${branch}' from ${base}"
    git worktree add -b "$branch" "$wpath" "$base" 2>&1 | relay
  elif git show-ref --verify --quiet "refs/heads/$branch"; then
    info "creating worktree for '${branch}'"
    git worktree add "$wpath" "$branch" 2>&1 | relay
  else
    info "creating worktree tracking 'origin/${branch}'"
    git worktree add --track -b "$branch" "$wpath" "origin/$branch" 2>&1 | relay
  fi

  printf '\n' >&2
  relpath "$wpath"
}

_wt_handle_branch() {
  local pattern="$1"
  local branch existing i n nlocal nremote
  local -a all=()

  # An exact local branch needs no search.
  if git show-ref --verify --quiet "refs/heads/${pattern}"; then
    existing=$(_wt_usable_for_branch "$pattern")
    if [[ -n "$existing" ]]; then
      relpath "$existing"
      return 0
    fi
    _wt_create "$pattern"
    return 0
  fi

  _wt_find_matches "$pattern"
  nlocal=${#WT_LOCAL_MATCHES[@]}
  nremote=${#WT_REMOTE_MATCHES[@]}
  all=()
  for (( i = 0; i < nlocal; i++ )); do
    all[${#all[@]}]="${WT_LOCAL_MATCHES[$i]}"
  done
  for (( i = 0; i < nremote; i++ )); do
    all[${#all[@]}]="${WT_REMOTE_MATCHES[$i]}"
  done
  n=${#all[@]}

  if (( n == 0 )); then
    _wt_validate_branch_name "$pattern"
    info "no branches match '${pattern}'"
    printf '\n' >&2
    if ! have_tty; then
      die "no terminal is available to ask whether to create '${pattern}'"
    fi
    if ! ask_yes_no "Create new branch '${pattern}'?"; then
      printf '\n' >&2
      die 'aborted'
    fi
    _wt_create "$pattern" true
    return 0
  fi

  if (( n == 1 )); then
    branch="${all[0]}"
    existing=$(_wt_usable_for_branch "$branch")
    if [[ -n "$existing" ]]; then
      relpath "$existing"
      return 0
    fi
    _wt_create "$branch"
    return 0
  fi

  # Several matches: only a terminal can ask which one.
  if [[ ! -t 2 ]]; then
    err "${n} branches match '${pattern}' and no terminal is available to choose from"
    for (( i = 0; i < n; i++ )); do
      detail "  ${all[$i]}"
    done
    printf '\n' >&2
    detail 'Run this in a terminal to pick one, or pass a more specific pattern.'
    printf '\n' >&2
    return 1
  fi

  local -a display=()
  local has_create=false start_num=1 initial=0 selected_idx

  if [[ "$pattern" == */* ]]; then
    has_create=true
    start_num=0
    initial=1
    display[${#display[@]}]="+ Create new branch '${pattern}'"
  fi

  for (( i = 0; i < n; i++ )); do
    branch="${all[$i]}"
    if (( i < nlocal )); then
      existing=$(_wt_existing_for_branch "$branch")
      if [[ -n "$existing" && ! -d "$existing" ]]; then
        display[${#display[@]}]="${branch} (stale)"
      elif [[ -n "$existing" ]]; then
        display[${#display[@]}]="${branch} (active)"
      else
        display[${#display[@]}]="$branch"
      fi
    else
      display[${#display[@]}]="${branch} (remote)"
    fi
  done

  if (( WT_REMOTE_TRUNCATED > 0 )); then
    info "${WT_REMOTE_TRUNCATED} more remote branches not shown"
  fi

  info "branches matching '*${pattern}*'"
  selected_idx=$(_wt_select "$start_num" "$initial" "${display[@]}")

  if [[ "$has_create" == "true" ]]; then
    if (( selected_idx == 0 )); then
      _wt_validate_branch_name "$pattern"
      _wt_create "$pattern" true
      return 0
    fi
    selected_idx=$(( selected_idx - 1 ))
  fi

  branch="${all[$selected_idx]}"
  existing=$(_wt_usable_for_branch "$branch")
  if [[ -n "$existing" ]]; then
    relpath "$existing"
    return 0
  fi
  _wt_create "$branch"
}

_wt_remove() {
  local branch="$1" wt_path out line

  wt_path=$(_wt_existing_for_branch "$branch")
  if [[ -z "$wt_path" ]]; then
    die "no worktree found for branch '${branch}'"
  fi

  info "removing worktree for '${branch}' at $(relpath "$wt_path")"

  if [[ "$WT_FORCE" == "true" ]]; then
    set -- remove --force "$wt_path"
  else
    set -- remove "$wt_path"
  fi

  if out=$(git worktree "$@" 2>&1); then
    if [[ -n "$out" ]]; then
      printf '%s\n' "$out" | relay
    fi
    if [[ "$WT_LAYOUT" == "tree" ]]; then
      _wt_prune_empty_parents "$wt_path"
    fi
    printf '\n' >&2
    return 0
  fi

  printf '\n' >&2

  # Everything below explains the failure above it, so it is set in one level.
  local saved_indent="$G_INDENT"
  G_INDENT='  '

  if [[ "$out" == *'contains modified or untracked files'* ]] ||
    [[ "$out" == *'use --force'* ]]; then
    err "cannot remove the worktree for '${branch}'"
    detail "$(relpath "$wt_path") holds changes that are not committed anywhere."
    printf '\n' >&2

    if git -C "$wt_path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      detail 'Uncommitted files:'
      while IFS= read -r line; do
        if [[ -n "$line" ]]; then
          detail "  ${line}"
        fi
      done < <(git -C "$wt_path" status --short --untracked-files=all 2>/dev/null)
      printf '\n' >&2
    fi

    detail 'Removing the worktree would discard them, so git refuses. Commit or'
    detail 'stash the changes first, or discard them and remove it anyway with:'
    printf '\n%s    %s%s%s\n' "$G_INDENT" "$E_BOLD" "g wt -rf ${branch}" "$E_RESET" >&2
  elif [[ "$out" == *'locked working tree'* ]]; then
    err "cannot remove the worktree for '${branch}'"
    detail "$(relpath "$wt_path") is locked, so git will not remove it."
    printf '\n' >&2
    detail 'Unlock it first, then remove it again:'
    printf '\n%s    %s%s%s\n' "$G_INDENT" "$E_BOLD" \
      "git worktree unlock $(relpath "$wt_path")" "$E_RESET" >&2
  else
    printf '%s\n' "$out" | relay
  fi

  G_INDENT="$saved_indent"
  printf '\n' >&2
  return 1
}

_wt_fetch() {
  local branch="$1" existing out

  info "fetching '${branch}' from origin"
  if ! out=$(git fetch origin "$branch" 2>&1); then
    printf '\n' >&2
    err "failed to fetch '${branch}' from origin"
    if [[ -n "$out" ]]; then
      printf '%s\n' "$out" | relay
    fi
    printf '\n' >&2
    return 1
  fi
  if [[ -n "$out" ]]; then
    printf '%s\n' "$out" | relay
    printf '\n' >&2
  fi

  if ! git show-ref --verify --quiet "refs/remotes/origin/${branch}"; then
    die "branch '${branch}' does not exist on origin"
  fi

  existing=$(_wt_usable_for_branch "$branch")
  if [[ -n "$existing" ]]; then
    relpath "$existing"
    return 0
  fi

  _wt_create "$branch"
}

wt_usage() {
  section "g worktree — worktrees by branch name"

  cat <<'EOF'
Usage:
  g worktree [options] [BRANCH-PATTERN]
  g wt       [options] [BRANCH-PATTERN]

With no arguments, lists the active worktrees. With a pattern, opens the
worktree for the matching branch, creating it if needed. Several matches open
an interactive picker, and a SECTION/NAME pattern that matches nothing offers
to create the branch.

Options:
  -b, --branch BRANCH...   Fetch BRANCH from origin and create its worktree
  -r, --remove BRANCH...   Remove the worktree for BRANCH
  -f, --force              With -r, remove even when the worktree has modified
                           or untracked files (-rf is shorthand for -r --force)
  -s, --status             Report worktrees whose remote branch is gone, or
                           whose branch is merged — including squash merges —
                           into develop/dev/main/master
  -h, --help               Show this help

Layout:
  A repository uses one of two layouts, and every worktree command follows
  the one already in use:

    flat   Worktrees are siblings named <repo>--<branch>, with / in the branch
           replaced by -. This is what a normal clone gets.
    tree   The repository directory holds one directory per branch, named
           exactly for it, so feature/a sits at <repo>/feature/a.

  The layout is read from a main worktree whose directory is named for its
  branch. Set g.worktreeLayout to flat or tree to say so explicitly:

    git config g.worktreeLayout tree

  In a tree layout the command also works from the directory that holds the
  checkouts, which is not itself a worktree: it finds the repository there and
  prints paths relative to wherever it was run.

  A worktree left outside the tree layout, such as one made before the
  repository changed layout, is moved into place the first time the command
  opens it. Its uncommitted work is kept, and a stale .git link is repaired.

The worktree path is printed on stdout and everything else on stderr, so
`cd "$(g wt feature/thing)"` works.
EOF

  printf '\n'
}

# ── g clone ─────────────────────────────────────────────────────────────────
# New rather than ported: clone into the tree layout, so the first checkout is
# already at <repo>/<branch> and g worktree builds the rest of the repository
# around it.

# _clone_repo_name URL — the repository directory name implied by URL, with a
# trailing slash and .git suffix removed. Handles scp-like URLs, which carry
# no slash after the host: git@github.com:user/foo-bar.git.
_clone_repo_name() {
  local url="$1" name

  url="${url%/}"
  name="${url##*/}"
  if [[ "$name" == *:* && "$name" != */* ]]; then
    name="${url##*:}"
  fi
  printf '%s\n' "${name%.git}"
}

# _clone_default_branch URL — the branch the remote reports as its HEAD. This
# has to be known before cloning so the checkout lands in a directory named
# for it; ls-remote --symref is the only way to ask without a checkout.
_clone_default_branch() {
  local url="$1" out branch

  if ! out=$(git ls-remote --symref "$url" HEAD 2>&1); then
    err "cannot read the default branch of '${url}'"
    printf '\n' >&2
    printf '%s\n' "$out" | relay
    printf '\n' >&2
    return 1
  fi

  branch=$(printf '%s\n' "$out" | awk '
    /^ref: refs\/heads\// && !found {
      sub(/^ref: refs\/heads\//, "")
      sub(/\t.*/, "")
      print
      found = 1
    }
  ')
  if [[ -z "$branch" ]]; then
    branch='main'
    warn "the remote does not report a default branch; using 'main'"
  fi
  printf '%s\n' "$branch"
}

clone_usage() {
  section "g clone — clone into a branch directory"

  cat <<'EOF'
Usage:
  g clone URL [NAME]

Clones URL into NAME/DEFAULT-BRANCH/, where DEFAULT-BRANCH is the branch the
remote reports as its default. NAME defaults to the repository name taken from
URL. The result is the tree layout g worktree uses: the repository directory
holds one directory per branch, named exactly for it, so every later worktree
lands beside the default checkout.

Options:
  -h, --help   Show this help

The checkout path is printed on stdout and everything else on stderr, so
`cd "$(g clone URL)"` works.
EOF

  printf '\n'
}

cmd_clone() {
  local url='' name='' branch target

  while (( $# )); do
    case "$1" in
      -h|--help)
        clone_usage
        return 0
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ -z "$url" ]]; then
          url="$1"
        elif [[ -z "$name" ]]; then
          name="$1"
        else
          die 'usage: g clone URL [NAME]'
        fi
        shift
        ;;
    esac
  done

  if [[ -z "$url" ]]; then
    die 'usage: g clone URL [NAME]'
  fi

  if [[ -z "$name" ]]; then
    name=$(_clone_repo_name "$url")
  fi
  if [[ -z "$name" || "$name" == '.' || "$name" == '..' || "$name" == -* ]]; then
    die "cannot derive a repository directory name from '${url}'; pass NAME"
  fi

  branch=$(_clone_default_branch "$url") || return 1
  target="${name}/${branch}"

  if [[ -e "$target" ]]; then
    die "destination already exists: ${target}"
  fi

  info "cloning into ${target}"
  git clone "$url" "$target" 2>&1 | relay

  # Record the layout: a checkout whose directory is already named for its
  # branch needs no guesswork later, even if the container is renamed or the
  # main worktree is left detached.
  if ! git -C "$target" config g.worktreeLayout tree 2>/dev/null; then
    warn 'cloned, but could not record g.worktreeLayout=tree'
  fi

  printf '\n' >&2
  printf '%s\n' "$target"
}

# ── g branches ──────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-branch-list. The integration
# branch is looked up in the same order the worktree command uses, so both
# commands name the same base in a given repository.

BR_SHOW_ALL=false
BR_MERGED_ONLY=false

# base_ref — the integration branch for `g branches`: the first of main,
# master, develop that exists, local before origin. A branch merged here is
# deletable here whether or not the merge has been pushed. (`g wt -s` asks a
# different question — is it merged upstream yet — so it prefers origin's copy.)
base_ref() {
  local b
  for b in main master develop; do
    if git rev-parse --verify --quiet "$b" >/dev/null 2>&1; then
      printf '%s\n' "$b"
      return 0
    fi
    if git rev-parse --verify --quiet "origin/$b" >/dev/null 2>&1; then
      printf 'origin/%s\n' "$b"
      return 0
    fi
  done
  return 0
}

br_usage() {
  section "g branches — local branches at a glance"

  cat <<'EOF'
Usage:
  g branches [options]

Lists local branches with their author, commit count, first and last commit,
and whether the branch is safe to delete.

Options:
  -a, --all      Include branches by other authors (the default shows yours)
  -m, --merged   Only show branches already merged into the base branch,
                 leaving out the base and the branch you are on
  -h, --help     Show this help

The base branch is the first of main, master, develop that exists, local
before origin. Commits are counted from the merge-base with the base, so a
branch's own work is what gets measured, and STATUS reads `current`,
`merged (deletable)` or `+ahead/-behind`.

`g wt -s` looks at origin's copy of the base instead, because it answers a
different question: whether the branch has been merged upstream.
EOF

  printf '\n'
}

cmd_branches() {
  BR_SHOW_ALL=false
  BR_MERGED_ONLY=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        br_usage
        return 0
        ;;
      -a|--all)    BR_SHOW_ALL=true;    shift ;;
      -m|--merged) BR_MERGED_ONLY=true; shift ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*) die "unknown option: $1" ;;
      *)  die 'usage: g branches [-a] [-m]' ;;
    esac
  done

  require_repo

  local me base current
  me=$(git config user.name || true)
  if [[ -z "$me" ]]; then
    die 'git user.name is not configured'
  fi

  base=$(base_ref)
  current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || current=''

  local -a merged_branches=()
  local b
  if [[ -n "$base" ]]; then
    while IFS= read -r b; do
      if [[ -n "$b" ]]; then
        merged_branches[${#merged_branches[@]}]="$b"
      fi
    done < <(git branch --merged "$base" --format='%(refname:short)' 2>/dev/null || true)
  fi

  local branch author created marker range mb count first last_date last_rel
  local ahead behind status style display_last is_merged
  local total=0 merged_shown=0 k n_merged

  n_merged=${#merged_branches[@]}
  local -a branches=()
  local -a authors=()
  local -a counts=()
  local -a firsts=()
  local -a lasts=()
  local -a statuses=()
  local -a styles=()

  while IFS='|' read -r branch author created; do
    if [[ -z "$branch" ]]; then
      continue
    fi

    if [[ "$BR_SHOW_ALL" != "true" && "$author" != "$me" ]]; then
      continue
    fi

    is_merged=false
    for (( k = 0; k < n_merged; k++ )); do
      if [[ "${merged_branches[$k]}" == "$branch" ]]; then
        is_merged=true
        break
      fi
    done

    if [[ "$BR_MERGED_ONLY" == "true" ]]; then
      if [[ "$is_merged" != "true" ]]; then
        continue
      fi
      # The base branch and the one you are on are not deletion candidates.
      if [[ "$branch" == "$current" || "$branch" == "$base" ||
        "$branch" == "${base#origin/}" ]]; then
        continue
      fi
    fi

    # Count only this branch's own work, not the base's history.
    range="$branch"
    if [[ -n "$base" && "$branch" != "$base" && "$branch" != "${base#origin/}" ]]; then
      mb=$(git merge-base "$base" "$branch" 2>/dev/null) || mb=''
      if [[ -n "$mb" ]]; then
        range="${mb}..${branch}"
      fi
    fi

    count=$(git rev-list --count "$range" 2>/dev/null) || count='?'
    first=$(git log "$range" --format='%cs' --reverse 2>/dev/null | head -1) || true
    if [[ -z "$first" ]]; then
      first='-'
    fi

    # The tip's date, taken from the branch itself: for a merged branch the
    # merge-base range is empty, and two dashes said less than the real date.
    last_date=''
    last_rel=''
    IFS='|' read -r last_date last_rel < <(
      git log -1 --format='%cs|%cr' "$branch" 2>/dev/null || true
    ) || true
    if [[ -z "$last_date" ]]; then
      last_date='-'
      display_last='-'
    elif [[ -n "$last_rel" ]]; then
      display_last="${last_date} (${last_rel})"
    else
      display_last="$last_date"
    fi

    status=''
    style=''
    if [[ "$branch" == "$current" ]]; then
      status='current'
      style="$C_CYAN"
    elif [[ "$is_merged" == "true" ]]; then
      status='merged (deletable)'
      style="$C_GREEN"
      merged_shown=$(( merged_shown + 1 ))
    elif [[ -n "$base" ]]; then
      ahead=$(git rev-list --count "${base}..${branch}" 2>/dev/null) || ahead=0
      behind=$(git rev-list --count "${branch}..${base}" 2>/dev/null) || behind=0
      status="+${ahead}/-${behind}"
    fi

    marker=''
    if [[ "$BR_SHOW_ALL" == "true" && "$author" == "$me" ]]; then
      marker=' (me)'
    fi

    branches[${#branches[@]}]="$branch"
    authors[${#authors[@]}]="${author}${marker}"
    counts[${#counts[@]}]="$count"
    firsts[${#firsts[@]}]="$first"
    lasts[${#lasts[@]}]="$display_last"
    statuses[${#statuses[@]}]="$status"
    styles[${#styles[@]}]="$style"
    total=$(( total + 1 ))
  done < <(git for-each-ref --format='%(refname:short)|%(authorname)|%(creatordate:short)' \
    refs/heads/ --sort=-committerdate)

  section 'Branches'

  if (( total == 0 )); then
    printf '\n'
    muted 'No branches to show.'
  else
    table_begin
    table_add 'BRANCH' 'AUTHOR' "$(printf '%5s' 'CMTS')" 'FIRST' 'LAST' 'STATUS'
    for (( k = 0; k < total; k++ )); do
      table_add_styled "${styles[$k]}" \
        "${branches[$k]}" "${authors[$k]}" "$(printf '%5s' "${counts[$k]}")" \
        "${firsts[$k]}" "${lasts[$k]}" "${statuses[$k]}"
    done
    table_flush
  fi

  printf '\n'
  if [[ -n "$base" ]]; then
    kv 'Base' "$base"
  else
    kv 'Base' 'none found (develop, dev, main, master)'
  fi
  kv 'User' "$me"
  if (( merged_shown > 0 )); then
    kv 'Showing' "$(_plural "$total" '1 branch' "${total} branches"), ${merged_shown} merged (safe to delete)"
  else
    kv 'Showing' "$(_plural "$total" '1 branch' "${total} branches")"
  fi
  printf '\n'
  if (( merged_shown > 0 )); then
    muted 'Delete one with: git branch -d NAME'
    printf '\n'
  fi
}

# ── g branch-delete ─────────────────────────────────────────────────────────
# New rather than ported: the branch-deletion script, reshaped into a command
# that asks before each deletion and never touches a branch that is checked
# out. A branch is a candidate when every commit it adds is in the base branch
# (locally or on origin), when git cherry finds every patch there (rebased or
# cherry-picked work), or when the head of a merged pull request contains it
# (squash-merged work, read through gh when it is installed).
#
# Being checked out is the one hard rule: the current branch and every branch
# used by a worktree are listed as kept and never deleted, with or without
# --force. git refuses those deletions anyway.
#
# git branch -D is deliberate. The tests above are stricter than git's own
# merged test, and a squash-merged branch is not an ancestor of the base, so
# -d would refuse exactly the branches this command exists to clear.

BD_DRY_RUN=false
BD_YES=false
BD_FORCE=false
BD_REMOTE=false
BD_FETCH=true
BD_USE_PR=true
BD_BASE=''

# _bd_patch_equivalent BRANCH REF — true when git cherry finds no commit on
# BRANCH whose patch is missing from REF. This catches work that was rebased
# or cherry-picked rather than merged, which an ancestry test misses.
_bd_patch_equivalent() {
  local out
  out=$(git cherry "$2" "$1" 2>/dev/null) || return 1
  if printf '%s\n' "$out" | grep -q '^+'; then
    return 1
  fi
  return 0
}

bd_usage() {
  section "g branch-delete — remove merged local branches"

  cat <<'EOF'
Usage:
  g branch-delete [options]

Finds the local branches whose work is already in the base branch, then asks
before deleting each one. A branch is a candidate when every commit it adds is
already in the base branch locally or on origin, when git cherry finds every
patch there (rebased or cherry-picked work), or when the head of a merged pull
request contains it (squash-merged work; read with gh when installed).

The current branch and any branch checked out in a worktree are never
deleted, with or without --force: they are listed as kept, and git would
refuse anyway.

Options:
  -n, --dry-run    List the candidates and change nothing
  -y, --yes        Delete every candidate without asking
  -f, --force      Also offer branches whose work is not in the base yet.
                   Each still has to be confirmed unless --yes is given
  -r, --remote     Also delete the matching origin branch, but only after
                   checking that its tip is merged too
  -b, --base REF   Compare against REF instead of the detected base branch
      --no-pr      Do not read merged pull requests with gh
      --no-fetch   Do not fetch origin before comparing
  -h, --help       Show this help

Only local branches are deleted by default. With --remote the same-name branch
on origin is deleted as well, using --force-with-lease so a branch pushed since
the fetch is refused rather than lost. A remote branch whose tip has moved
beyond what is proven merged is kept and called out. The tip of every deleted
branch is logged under the git directory so it can be restored with
`git branch NAME SHA` (local) or `git push origin SHA:refs/heads/NAME`.
EOF

  printf '\n'
}

cmd_branch_delete() {
  BD_DRY_RUN=false
  BD_YES=false
  BD_FORCE=false
  BD_REMOTE=false
  BD_FETCH=true
  BD_USE_PR=true
  BD_BASE=''

  while (( $# )); do
    case "$1" in
      -h|--help)
        bd_usage
        return 0
        ;;
      -n|--dry-run)
        BD_DRY_RUN=true
        shift
        ;;
      -y|--yes)
        BD_YES=true
        shift
        ;;
      -f|--force)
        BD_FORCE=true
        shift
        ;;
      -r|--remote)
        BD_REMOTE=true
        shift
        ;;
      --no-pr)
        BD_USE_PR=false
        shift
        ;;
      --no-fetch)
        BD_FETCH=false
        shift
        ;;
      -b|--base)
        if (( $# < 2 )); then
          die 'usage: g branch-delete [-n] [-y] [-f] [-b BASE]'
        fi
        BD_BASE="$2"
        shift 2
        ;;
      --base=*)
        BD_BASE="${1#*=}"
        shift
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        die 'usage: g branch-delete [options]'
        ;;
    esac
  done

  require_repo

  if [[ -z "$(git show-ref --heads 2>/dev/null || true)" ]]; then
    section 'Branch cleanup'
    printf '\n'
    muted 'No local branches.'
    printf '\n'
    return 0
  fi

  if [[ "$BD_FETCH" == true ]] && git remote | grep -qx origin; then
    if ! git fetch --quiet origin 2>/dev/null; then
      warn 'could not fetch origin; comparing against the refs already here'
    fi
  fi

  local base short_base current
  if [[ -n "$BD_BASE" ]]; then
    if ! git rev-parse --verify --quiet "${BD_BASE}^{commit}" >/dev/null 2>&1; then
      die "not a branch or commit: ${BD_BASE}"
    fi
    base="$BD_BASE"
  else
    base=$(base_ref)
    if [[ -z "$base" ]]; then
      die 'could not find a base branch (main, master or develop); pass -b BASE'
    fi
  fi
  short_base="${base#origin/}"

  # Containment is checked against both copies of the base: the local one may
  # hold an unpushed merge, and origin's may hold a squash-merged PR.
  local -a roots=()
  roots[0]="$base"
  if [[ "$base" == origin/* ]]; then
    if git rev-parse --verify --quiet "${short_base}^{commit}" >/dev/null 2>&1; then
      roots[${#roots[@]}]="$short_base"
    fi
  else
    if git rev-parse --verify --quiet "origin/${short_base}^{commit}" >/dev/null 2>&1; then
      roots[${#roots[@]}]="origin/${short_base}"
    fi
  fi

  current=$(git symbolic-ref --quiet --short HEAD 2>/dev/null) || current=''

  # Every branch checked out in any worktree, with the path it is in use at.
  local -a wt_names=() wt_paths=()
  local wt_path='' line
  while IFS= read -r line; do
    case "$line" in
      'worktree '*) wt_path="${line#worktree }" ;;
      'branch refs/heads/'*)
        wt_names[${#wt_names[@]}]="${line#branch refs/heads/}"
        wt_paths[${#wt_paths[@]}]="$wt_path"
        ;;
    esac
  done < <(git worktree list --porcelain 2>/dev/null)

  local gh_on=false gh_warned=false
  if [[ "$BD_USE_PR" == true ]]; then
    if command -v gh >/dev/null 2>&1; then
      gh_on=true
    else
      info 'gh is not installed; branches merged only as squashed pull requests will look unmerged'
    fi
  fi

  local -a c_name=() c_tip=() c_short=() c_reason=()
  local -a c_remote=() c_rtip=()
  local -a k_name=() k_tip=() k_reason=()
  local tip ref name short reason eligible unverifiable in_wt wt_at i root
  local pr_out pr_num pr_oid ahead rt remote_state
  local not_merged=0

  while IFS=' ' read -r tip ref; do
    name="${ref#refs/heads/}"
    short="${tip:0:7}"

    in_wt=false
    wt_at=''
    for (( i = 0; i < ${#wt_names[@]}; i++ )); do
      if [[ "${wt_names[$i]}" == "$name" ]]; then
        in_wt=true
        wt_at="${wt_paths[$i]}"
        break
      fi
    done

    if [[ "$name" == "$current" ]]; then
      k_name[${#k_name[@]}]="$name"
      k_tip[${#k_tip[@]}]="$short"
      k_reason[${#k_reason[@]}]='current branch'
      continue
    fi

    if [[ "$in_wt" == true ]]; then
      k_name[${#k_name[@]}]="$name"
      k_tip[${#k_tip[@]}]="$short"
      k_reason[${#k_reason[@]}]="checked out at $(relpath "$wt_at")"
      continue
    fi

    if [[ "$name" == "$short_base" ]]; then
      k_name[${#k_name[@]}]="$name"
      k_tip[${#k_tip[@]}]="$short"
      k_reason[${#k_reason[@]}]='base branch'
      continue
    fi

    if [[ "$name" == 'main' || "$name" == 'master' || "$name" == 'develop' ]]; then
      k_name[${#k_name[@]}]="$name"
      k_tip[${#k_tip[@]}]="$short"
      k_reason[${#k_reason[@]}]='integration branch'
      continue
    fi

    eligible=false
    reason=''
    unverifiable=''

    for root in "${roots[@]}"; do
      if git merge-base --is-ancestor "$tip" "$root" 2>/dev/null; then
        eligible=true
        reason="merged into ${root}"
        break
      fi
    done

    if [[ "$eligible" != true ]]; then
      for root in "${roots[@]}"; do
        if _bd_patch_equivalent "$name" "$root"; then
          eligible=true
          reason="patches already in ${root}"
          break
        fi
      done
    fi

    if [[ "$eligible" != true && "$gh_on" == true ]]; then
      pr_out=''
      if pr_out=$(gh pr list --state merged --head "$name" \
          --json number,headRefOid \
          --jq '.[] | "\(.number)\t\(.headRefOid)"' 2>/dev/null); then
        :
      else
        gh_on=false
        if [[ "$gh_warned" != true ]]; then
          warn 'could not read merged pull requests with gh; continuing without them'
          gh_warned=true
        fi
        pr_out=''
      fi

      while IFS=$'\t' read -r pr_num pr_oid; do
        if [[ -z "$pr_oid" ]]; then
          continue
        fi
        if ! git cat-file -e "${pr_oid}^{commit}" 2>/dev/null; then
          git fetch --quiet origin "$pr_oid" >/dev/null 2>&1 || true
        fi
        if ! git cat-file -e "${pr_oid}^{commit}" 2>/dev/null; then
          unverifiable="merged pull request #${pr_num} is not available locally"
          continue
        fi
        if git merge-base --is-ancestor "$tip" "$pr_oid" 2>/dev/null; then
          eligible=true
          reason="merged (PR #${pr_num})"
          break
        fi
      done <<<"$pr_out"
    fi

    if [[ "$eligible" != true ]]; then
      if [[ -n "$unverifiable" ]]; then
        k_name[${#k_name[@]}]="$name"
        k_tip[${#k_tip[@]}]="$short"
        k_reason[${#k_reason[@]}]="$unverifiable"
        continue
      fi
      if [[ "$BD_FORCE" == true ]]; then
        if ahead=$(git rev-list --count "${roots[0]}..${tip}" 2>/dev/null); then
          reason="forced: $(_plural "$ahead" '1 commit' "${ahead} commits") not in ${roots[0]}"
        else
          reason="forced: base comparison unavailable"
        fi
        eligible=true
      else
        not_merged=$(( not_merged + 1 ))
        continue
      fi
    fi

    # With --remote, the origin branch must be provably safe too. A remote tip
    # equal to the local tip, or an ancestor of it, is covered by the local
    # verdict. A remote tip that has moved is accepted only if it is merged
    # into a base root or patch-identical to one; anything else is kept, and
    # --force does not override that: there may be commits there we never saw.
    remote_state='none'
    rt=''
    if [[ "$BD_REMOTE" == true ]]; then
      if rt=$(git rev-parse --verify --quiet "refs/remotes/origin/${name}" 2>/dev/null); then
        remote_state='ok'
        if [[ "$rt" != "$tip" ]] &&
          ! git merge-base --is-ancestor "$rt" "$tip" 2>/dev/null; then
          remote_state='blocked'
          for root in "${roots[@]}"; do
            if git merge-base --is-ancestor "$rt" "$root" 2>/dev/null ||
              _bd_patch_equivalent "$rt" "$root"; then
              remote_state='ok'
              break
            fi
          done
        fi
      else
        rt=''
      fi
    fi

    c_name[${#c_name[@]}]="$name"
    c_tip[${#c_tip[@]}]="$tip"
    c_short[${#c_short[@]}]="$short"
    c_reason[${#c_reason[@]}]="$reason"
    c_remote[${#c_remote[@]}]="$remote_state"
    c_rtip[${#c_rtip[@]}]="$rt"
  done < <(git show-ref --heads 2>/dev/null || true)

  section 'Deletion candidates'

  if (( ${#c_name[@]} == 0 )); then
    printf '\n'
    muted 'None. Every other local branch is in use or not merged.'
  else
    table_begin
    table_add 'BRANCH' 'TIP' 'WHY'
    for (( i = 0; i < ${#c_name[@]}; i++ )); do
      if [[ "${c_reason[$i]}" == forced:* ]]; then
        table_add_styled "$C_YELLOW" \
          "${c_name[$i]}" "${c_short[$i]}" "${c_reason[$i]}"
      else
        table_add "${c_name[$i]}" "${c_short[$i]}" "${c_reason[$i]}"
      fi
    done
    table_flush
  fi

  if (( ${#k_name[@]} > 0 )); then
    section 'Branches kept'
    table_begin
    table_add 'BRANCH' 'TIP' 'WHY'
    for (( i = 0; i < ${#k_name[@]}; i++ )); do
      table_add "${k_name[$i]}" "${k_tip[$i]}" "${k_reason[$i]}"
    done
    table_flush
  fi

  local would_remote=0 blocked_remote=0
  for (( i = 0; i < ${#c_remote[@]}; i++ )); do
    if [[ "${c_remote[$i]}" == 'ok' ]]; then
      would_remote=$(( would_remote + 1 ))
    elif [[ "${c_remote[$i]}" == 'blocked' ]]; then
      blocked_remote=$(( blocked_remote + 1 ))
    fi
  done

  if [[ "$BD_DRY_RUN" == true ]]; then
    printf '\n'
    kv 'Base' "$base"
    if (( not_merged > 0 )); then
      kv 'Not merged' "$(_plural "$not_merged" '1 branch' "${not_merged} branches")"
    fi
    kv 'Would delete' "$(_plural "${#c_name[@]}" '1 branch' "${#c_name[@]} branches")"
    if [[ "$BD_REMOTE" == true ]]; then
      kv 'On origin' "$(_plural "$would_remote" '1 branch' "${would_remote} branches")"
      if (( blocked_remote > 0 )); then
        kv 'Origin kept' "$(_plural "$blocked_remote" '1 branch' "${blocked_remote} branches")"
      fi
    fi
    printf '\n'
    muted 'Nothing was deleted.'
    printf '\n'
    return 0
  fi

  local deleted=0 declined=0 failed=0 log='' git_common out
  local remote_deleted=0 remote_failed=0
  local question rtip rshort push_out

  if (( ${#c_name[@]} > 0 )); then
    if [[ "$BD_YES" != true ]] && ! have_tty; then
      printf '\n' >&2
      die 'no terminal is available to confirm; pass -n to preview or -y to delete'
    fi

    printf '\n'
    if [[ "$BD_REMOTE" == true ]]; then
      for (( i = 0; i < ${#c_name[@]}; i++ )); do
        if [[ "${c_remote[$i]}" == 'blocked' ]]; then
          warn "origin/${c_name[$i]} has moved and is not proven merged; it will be kept"
        fi
      done
    fi

    for (( i = 0; i < ${#c_name[@]}; i++ )); do
      name="${c_name[$i]}"
      tip="${c_tip[$i]}"
      short="${c_short[$i]}"

      question="Delete branch '${name}' (${short})?"
      if [[ "$BD_REMOTE" == true && "${c_remote[$i]}" == 'ok' ]]; then
        question="Delete branch '${name}' (${short}) locally and on origin?"
      fi

      if [[ "$BD_YES" != true ]]; then
        if ! ask_yes_no "$question"; then
          info "kept ${name}"
          declined=$(( declined + 1 ))
          continue
        fi
      fi

      # Record the tip before deleting, so a crash between the two leaves the
      # recovery information behind rather than only the reflog.
      if [[ -z "$log" ]]; then
        git_common=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
        log="${git_common}/g-branch-delete-$(date +%Y%m%d-%H%M%S).log"
      fi
      printf '%s %s\n' "$tip" "$name" >> "$log"

      if out=$(git branch -D -- "$name" 2>&1); then
        ok "deleted ${name} (${short})"
        deleted=$(( deleted + 1 ))

        if [[ "$BD_REMOTE" == true && "${c_remote[$i]}" == 'ok' ]]; then
          rtip="${c_rtip[$i]}"
          rshort="${rtip:0:7}"
          printf '%s %s\n' "$rtip" "origin/${name}" >> "$log"

          # The lease pins the tip that was checked. If someone pushed since
          # the fetch, this refuses instead of deleting their commit.
          if push_out=$(git push --quiet origin --delete \
              --force-with-lease="refs/heads/${name}:${rtip}" "$name" 2>&1); then
            ok "deleted origin/${name} (${rshort})"
            remote_deleted=$(( remote_deleted + 1 ))
          else
            case "$push_out" in
              *'remote ref does not exist'*)
                info "origin/${name} was already gone"
                remote_deleted=$(( remote_deleted + 1 ))
                ;;
              *)
                err "could not delete origin/${name}"
                if [[ -n "$push_out" ]]; then
                  printf '%s\n' "$push_out" | relay
                fi
                remote_failed=$(( remote_failed + 1 ))
                ;;
            esac
          fi
        fi
      else
        err "could not delete ${name}"
        if [[ -n "$out" ]]; then
          printf '%s\n' "$out" | relay
        fi
        failed=$(( failed + 1 ))
      fi
    done
  fi

  printf '\n'
  kv 'Base' "$base"
  if (( not_merged > 0 )); then
    kv 'Not merged' "$(_plural "$not_merged" '1 branch' "${not_merged} branches")"
  fi
  if (( ${#c_name[@]} > 0 )); then
    if (( deleted == ${#c_name[@]} )); then
      kv 'Deleted' "$(_plural "$deleted" '1 branch' "${deleted} branches")"
    else
      kv 'Deleted' "${deleted} of ${#c_name[@]}"
    fi
  else
    kv 'Deleted' 'none'
  fi
  if (( declined > 0 )); then
    kv 'Declined' "$declined"
  fi
  if (( failed > 0 )); then
    kv 'Failed' "$failed"
  fi
  if [[ "$BD_REMOTE" == true ]]; then
    kv 'On origin' "$(_plural "$remote_deleted" '1 branch' "${remote_deleted} branches")"
    if (( blocked_remote > 0 )); then
      kv 'Origin kept' "$(_plural "$blocked_remote" '1 branch' "${blocked_remote} branches")"
    fi
    if (( remote_failed > 0 )); then
      kv 'Origin failed' "$remote_failed"
    fi
  fi
  if [[ -n "$log" ]]; then
    kv 'Log' "$(relpath "$log")"
    printf '\n'
    muted 'Restore locally with: git branch NAME SHA'
    if (( remote_deleted > 0 )); then
      muted 'Restore on origin with: git push origin SHA:refs/heads/NAME'
    fi
  fi
  printf '\n'
}

# ── g untracked ─────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-untracked.
#
# The original ran stat and date once per file: 200 files cost over three
# seconds here. This asks stat for every file in one batch and formats the
# sizes in bash, so a large tree still lists instantly.

UT_INCLUDE_IGNORED=false

case "$(uname)" in
  Darwin)
    UT_STAT=(-f '%Sm|%m|%z|%N' -t '%Y-%m-%d %H:%M')
    ;;
  *)
    UT_STAT=(-c '%y|%Y|%s|%n')
    ;;
esac

# _ut_human_bytes_into VARIABLE BYTES — format a byte count, without forking.
_ut_human_bytes_into() {
  local __hb_name="$1" b="${2:-0}"
  if (( b >= 1073741824 )); then
    printf -v "$__hb_name" '%d.%d GiB' $(( b / 1073741824 )) $(( (b % 1073741824) * 10 / 1073741824 ))
  elif (( b >= 1048576 )); then
    printf -v "$__hb_name" '%d.%d MiB' $(( b / 1048576 )) $(( (b % 1048576) * 10 / 1048576 ))
  elif (( b >= 1024 )); then
    printf -v "$__hb_name" '%d.%d KiB' $(( b / 1024 )) $(( (b % 1024) * 10 / 1024 ))
  else
    printf -v "$__hb_name" '%d B' "$b"
  fi
}

_ut_human_bytes() {
  local __hb_out
  _ut_human_bytes_into __hb_out "${1:-0}"
  printf '%s' "$__hb_out"
}

ut_usage() {
  section "g untracked — files git is not tracking yet"

  cat <<'EOF'
Usage:
  g untracked [options]

Lists every untracked file in the repository with the date it was last
modified and its size, newest first. Paths are shown relative to the current
directory, and the list covers the whole repository, not just this directory.

Options:
  -a, --all, --ignored   Include ignored files, each marked (ignored)
  -h, --help             Show this help
EOF

  printf '\n'
}

cmd_untracked() {
  UT_INCLUDE_IGNORED=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        ut_usage
        return 0
        ;;
      -a|--all|--ignored)
        UT_INCLUDE_IGNORED=true
        shift
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*) die "unknown option: $1" ;;
      *)  die 'usage: g untracked [-a]' ;;
    esac
  done

  require_repo

  local root listing
  root=$(git rev-parse --show-toplevel)

  # Each entry is flag|date|epoch|bytes|path: the flag records whether git
  # ignores the file, and stat supplies the rest in one call per batch.
  # A file that vanishes mid-listing makes stat fail, hence the || true.
  # The -- matters: without it a file named -x is read as an option, stat
  # rejects the whole call, and every file in that batch goes missing.
  listing=$(
    {
      ( cd "$root" && git ls-files -z --others --exclude-standard |
        xargs -0 stat "${UT_STAT[@]}" -- 2>/dev/null ) | sed 's/^/u|/'
      if [[ "$UT_INCLUDE_IGNORED" == "true" ]]; then
        ( cd "$root" && git ls-files -z --others --ignored --exclude-standard |
          xargs -0 stat "${UT_STAT[@]}" -- 2>/dev/null ) | sed 's/^/i|/'
      fi
    } | sort -s -t'|' -k3,3 -nr
  ) || true

  local flag date epoch bytes path i ut_size ut_path ut_pad ut_marker cell style
  local total=0 count=0 ignored=0

  # Rows go straight into the table: collecting them in arrays first means
  # walking every file twice, which is measurable at a few thousand files.
  table_begin
  table_add 'MODIFIED' "$(printf '%9s' 'SIZE')" 'FILE'

  while IFS='|' read -r flag date epoch bytes path; do
    if [[ -z "${path-}" ]]; then
      continue
    fi

    _ut_human_bytes_into ut_size "$bytes"
    printf -v ut_pad '%9s' "$ut_size"
    relpath_into ut_path "${root}/${path}"

    cell="$ut_path"
    style=''
    if [[ "$flag" == 'i' ]]; then
      paint_into ut_marker "$C_YELLOW" '  (ignored)'
      cell="${cell}${ut_marker}"
      style="$C_DIM"
    fi

    table_add_styled "$style" "${date:0:16}" "$ut_pad" "$cell"
    total=$(( total + bytes ))
    count=$(( count + 1 ))
    if [[ "$flag" == 'i' ]]; then
      ignored=$(( ignored + 1 ))
    fi
  done <<<"$listing"

  if [[ "$UT_INCLUDE_IGNORED" == "true" ]]; then
    section 'Untracked and ignored files'
  else
    section 'Untracked files'
  fi

  if (( count == 0 )); then
    printf '\n'
    if [[ "$UT_INCLUDE_IGNORED" == "true" ]]; then
      muted 'Nothing untracked and nothing ignored.'
    else
      muted 'No untracked files.'
    fi
    printf '\n'
    return 0
  fi

  table_flush

  printf '\n'
  if (( ignored > 0 )); then
    kv 'Files' "$(_plural "$count" '1 file' "${count} files"), ${ignored} ignored"
  else
    kv 'Files' "$(_plural "$count" '1 file' "${count} files")"
  fi
  kv 'Total' "$(paint "$C_BOLD" "$(_ut_human_bytes "$total")")"
  printf '\n'
}

# ── g large-files ───────────────────────────────────────────────────────────
# New rather than ported: the largest-files.sh idea, with the pattern optional
# and the limit an option. Sizes come from `git ls-tree -r -l`, which reports
# committed blob sizes without walking the working tree, so a listing at HEAD
# ignores whatever is uncommitted.
#
# Rows are emitted NUL-separated and sorted once with `sort -z`, so a path with
# a space, tab or newline still counts as one row. The loop that reads the
# sorted rows runs in the current shell (process substitution), so table_add
# accumulates rows without a fork per file.

LF_MAX=20
LF_PATTERN=''
LF_REV='HEAD'
LF_REV_GIVEN=false

lf_usage() {
  section "g large-files — the biggest files git tracks"

  cat <<'EOF'
Usage:
  g large-files [PATTERN] [options]

Lists the largest tracked files in the repository, biggest first, using their
committed blob sizes at REV. Nothing in the working tree is scanned.

PATTERN is literal, not a regular expression. One that starts with a dot
matches a file-name suffix (".md" finds every Markdown file); anything else
matches anywhere in the path from the repository root (e.g. "src/components").
Quote it if it contains shell characters.

Options:
  -n, --max N        Show at most N files (default 20; 0 shows every match)
      --rev REV      Measure the tree at REV instead of HEAD
  -h, --help         Show this help
EOF

  printf '\n'
}

cmd_large_files() {
  LF_MAX=20
  LF_PATTERN=''
  LF_REV='HEAD'
  LF_REV_GIVEN=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        lf_usage
        return 0
        ;;
      -n|--max)
        if (( $# < 2 )); then
          die 'usage: g large-files [PATTERN] [-n N] [--rev REV]'
        fi
        LF_MAX="$2"
        shift 2
        ;;
      -n[0-9]*)
        LF_MAX="${1#-n}"
        shift
        ;;
      --max=*)
        LF_MAX="${1#*=}"
        shift
        ;;
      --rev)
        if (( $# < 2 )); then
          die 'usage: g large-files [PATTERN] [-n N] [--rev REV]'
        fi
        LF_REV="$2"
        LF_REV_GIVEN=true
        shift 2
        ;;
      --rev=*)
        LF_REV="${1#*=}"
        LF_REV_GIVEN=true
        shift
        ;;
      --)
        shift
        while (( $# )); do
          if [[ -n "$LF_PATTERN" ]]; then
            die 'only one pattern can be given'
          fi
          LF_PATTERN="$1"
          shift
        done
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ -n "$LF_PATTERN" ]]; then
          die 'only one pattern can be given'
        fi
        LF_PATTERN="$1"
        shift
        ;;
    esac
  done

  case "$LF_MAX" in
    ''|*[!0-9]*) die "not a number of files: ${LF_MAX}" ;;
  esac
  # 10# keeps a leading zero from being read as octal by (( )).
  LF_MAX=$(( 10#$LF_MAX ))

  require_repo

  if ! git rev-parse --verify --quiet "${LF_REV}^{tree}" >/dev/null 2>&1; then
    if [[ "$LF_REV_GIVEN" == false ]]; then
      die 'no commits yet — there are no tracked files'
    fi
    die "not a revision with a tree: ${LF_REV}"
  fi

  local root pat suffix=false
  root=$(git rev-parse --show-toplevel)
  pat="$LF_PATTERN"
  if [[ "$pat" == .* ]]; then
    suffix=true
  fi

  local row lf_meta lf_path lf_bytes lf_size lf_pad lf_disp
  local matched=0 shown=0 total=0

  table_begin
  table_add "$(printf '%9s' 'SIZE')" 'FILE'

  while IFS= read -r -d '' row; do
    lf_bytes="${row%%$'\t'*}"
    lf_path="${row#*$'\t'}"

    matched=$(( matched + 1 ))
    if (( LF_MAX > 0 && shown >= LF_MAX )); then
      continue
    fi

    _ut_human_bytes_into lf_size "$lf_bytes"
    printf -v lf_pad '%9s' "$lf_size"
    relpath_into lf_disp "${root}/${lf_path}"
    table_add "$lf_pad" "$lf_disp"

    total=$(( total + lf_bytes ))
    shown=$(( shown + 1 ))
  done < <(
    while IFS= read -r -d '' lf_meta; do
      [[ "$lf_meta" == *$'\t'* ]] || continue
      lf_bytes="${lf_meta%%$'\t'*}"
      lf_bytes="${lf_bytes##* }"
      # A submodule has "-" for its size; only blobs have a byte count. This
      # is an `if` rather than a `case`: bash 3.2 cannot parse a case
      # statement inside a process substitution.
      if [[ -z "$lf_bytes" || "$lf_bytes" == *[!0-9]* ]]; then
        continue
      fi
      lf_path="${lf_meta#*$'\t'}"
      if [[ -n "$pat" ]]; then
        if [[ "$suffix" == true ]]; then
          [[ "$lf_path" == *"$pat" ]] || continue
        else
          [[ "$lf_path" == *"$pat"* ]] || continue
        fi
      fi
      printf '%s\t%s\0' "$lf_bytes" "$lf_path"
    done < <(git ls-tree -r -l -z "$LF_REV") |
      sort -z -t $'\t' -k1,1nr -k2,2
  )

  section 'Largest tracked files'

  if (( matched == 0 )); then
    printf '\n'
    if [[ -n "$LF_PATTERN" ]]; then
      muted "No tracked files match '${LF_PATTERN}'."
    else
      muted 'No tracked files.'
    fi
    printf '\n'
    return 0
  fi

  table_flush

  printf '\n'
  if [[ -n "$LF_PATTERN" ]]; then
    kv 'Pattern' "$LF_PATTERN"
  fi
  if [[ "$LF_REV_GIVEN" == true ]]; then
    kv 'Revision' "$LF_REV"
  fi
  if (( shown < matched )); then
    kv 'Files' "${shown} of ${matched} files"
  else
    kv 'Files' "$(_plural "$matched" '1 file' "${matched} files")"
  fi
  kv 'Total' "$(paint "$C_BOLD" "$(_ut_human_bytes "$total")")"
  printf '\n'
}

# ── g status ────────────────────────────────────────────────────────────────
# New rather than ported: ~/bitbucket/pftylr/utils/git has no status script.
#
# One `git status --porcelain=v2 --branch -z` supplies the branch, the distance
# from the upstream, the stash count and every changed path, so the report
# costs one walk of the tree however many files have changed. Porcelain output
# never carries git's "it took N seconds to enumerate untracked files" advice,
# so the call is timed here instead, and a slow one is explained in terms of
# the settings that would fix it.

ST_MODE=report
ST_UNTRACKED=true
ST_UNTRACKED_WHY=''
ST_FETCH=false
ST_PATHS=()

ST_ROOT='' ST_GITDIR='' ST_COMMONDIR='' ST_LINKED=false
ST_OID='' ST_HEAD='' ST_UPSTREAM='' ST_HAS_AB=false ST_AHEAD=0 ST_BEHIND=0
ST_STASH=0 ST_SECONDS=0 ST_OP='' ST_OP_STEP='' ST_OP_BRANCH=''
ST_BASE='' ST_BASE_AHEAD=0 ST_BASE_BEHIND=0
ST_REMOTE='' ST_REMOTE_HAS_BRANCH=false ST_NO_UPSTREAM=''
ST_FETCHED=0 ST_NOW=0 ST_STAGED_STAT='' ST_UNSTAGED_STAT=''
ST_N_CONFLICT=0 ST_N_STAGED=0 ST_N_UNSTAGED=0 ST_N_UNTRACKED=0
# One entry per porcelain record: its kind (1, 2, u or ?), XY code, submodule
# field, path, the path it was renamed from, and the file's mtime and size.
ST_KIND=() ST_XY=() ST_SUB=() ST_PATH=() ST_ORIG=() ST_EPOCH=() ST_BYTES=()

# _st_fail TEXT — die, but with exit status 2 under -q, where 1 means "dirty".
_st_fail() {
  err "$@"
  printf '\n' >&2
  if [[ "$ST_MODE" == quiet ]]; then
    exit 2
  fi
  exit 1
}

# _st_ago_into VARIABLE SECONDS — "just now", "5 min ago", "3 days ago".
_st_ago_into() {
  local __ag_name="$1" __ag_s="$2" __ag_n __ag_unit

  if (( __ag_s < 60 )); then
    printf -v "$__ag_name" '%s' 'just now'
    return 0
  fi
  if (( __ag_s < 3600 )); then
    __ag_n=$(( __ag_s / 60 ))      __ag_unit=min
  elif (( __ag_s < 86400 )); then
    __ag_n=$(( __ag_s / 3600 ))    __ag_unit=hour
  elif (( __ag_s < 1209600 )); then
    __ag_n=$(( __ag_s / 86400 ))   __ag_unit=day
  elif (( __ag_s < 5259600 )); then
    __ag_n=$(( __ag_s / 604800 ))  __ag_unit=week
  elif (( __ag_s < 31557600 )); then
    __ag_n=$(( __ag_s / 2629800 )) __ag_unit=month
  else
    __ag_n=$(( __ag_s / 31557600 )) __ag_unit=year
  fi
  if (( __ag_n != 1 )) && [[ "$__ag_unit" != min ]]; then
    __ag_unit+=s
  fi
  printf -v "$__ag_name" '%d %s ago' "$__ag_n" "$__ag_unit"
}

# _st_distance_into VARIABLE AHEAD BEHIND SAME — "2 behind, 1 ahead", worded as
# g sync words it; SAME when both are zero.
_st_distance_into() {
  local __di_name="$1" __di_out=''
  if (( $3 > 0 )); then
    __di_out="$3 behind"
  fi
  if (( $2 > 0 )); then
    __di_out+="${__di_out:+, }$2 ahead"
  fi
  printf -v "$__di_name" '%s' "${__di_out:-$4}"
}

# _st_pick_remote — origin when it exists, otherwise the first remote, in
# ST_REMOTE; empty when the repository has none.
_st_pick_remote() {
  local r
  ST_REMOTE=''
  while IFS= read -r r; do
    if [[ -z "$r" ]]; then
      continue
    fi
    if [[ -z "$ST_REMOTE" || "$r" == origin ]]; then
      ST_REMOTE="$r"
    fi
  done < <(git remote 2>/dev/null || true)
}

# _st_locate — the working tree and git directory, with one rev-parse. A linked
# worktree's git directory names the shared one in its commondir file.
_st_locate() {
  local info rel=''

  info=$(git rev-parse --show-toplevel --absolute-git-dir 2>/dev/null) ||
    _st_fail 'not inside a git working tree'
  ST_ROOT="${info%%$'\n'*}"
  ST_GITDIR="${info#*$'\n'}"
  ST_COMMONDIR="$ST_GITDIR"
  ST_LINKED=false

  if [[ -f "$ST_GITDIR/commondir" ]]; then
    IFS= read -r rel <"$ST_GITDIR/commondir" || true
    case "$rel" in
      /*) ST_COMMONDIR="$rel" ;;
      ?*) ST_COMMONDIR="$ST_GITDIR/$rel" ;;
    esac
    ST_LINKED=true
  fi
}

# _st_fetch — fetch the remote the branch tracks, else origin, else the first.
# A failure is reported and the report carries on with the refs it has.
_st_fetch() {
  local branch remote='' out

  branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=''
  if [[ -n "$branch" ]]; then
    remote=$(git config --get "branch.${branch}.remote" 2>/dev/null) || remote=''
  fi
  if [[ -z "$remote" || "$remote" == '.' ]]; then
    _st_pick_remote
    remote="$ST_REMOTE"
  fi

  if [[ -z "$remote" ]]; then
    if [[ "$ST_MODE" != quiet ]]; then
      warn 'nothing to fetch: this repository has no remote'
    fi
    return 0
  fi

  if ! out=$(git fetch --quiet "$remote" 2>&1); then
    if [[ "$ST_MODE" != quiet ]]; then
      warn "cannot fetch ${remote}; distances are as of the last fetch"
      if [[ -n "$out" ]]; then
        printf '%s\n' "$out" | relay
      fi
    fi
  fi
}

# _st_rest_into VARIABLE N RECORD — RECORD without its first N space-separated
# fields, which leaves the path even when the path holds spaces.
_st_rest_into() {
  local __sr_name="$1" __sr_n="$2" __sr_rest="$3"
  while (( __sr_n > 0 )); do
    __sr_rest="${__sr_rest#* }"
    __sr_n=$(( __sr_n - 1 ))
  done
  printf -v "$__sr_name" '%s' "$__sr_rest"
}

# _st_add KIND XY SUB PATH — append one record and count it.
_st_add() {
  local i=${#ST_PATH[@]}

  ST_KIND[i]="$1"
  ST_XY[i]="$2"
  ST_SUB[i]="$3"
  ST_PATH[i]="$4"
  ST_ORIG[i]=''
  ST_EPOCH[i]=''
  ST_BYTES[i]=''

  case "$1" in
    u)   ST_N_CONFLICT=$(( ST_N_CONFLICT + 1 )) ;;
    '?') ST_N_UNTRACKED=$(( ST_N_UNTRACKED + 1 )) ;;
    *)
      if [[ "${2:0:1}" != '.' ]]; then
        ST_N_STAGED=$(( ST_N_STAGED + 1 ))
      fi
      if [[ "${2:1:1}" != '.' ]]; then
        ST_N_UNSTAGED=$(( ST_N_UNSTAGED + 1 ))
      fi
      ;;
  esac
}

# _st_read — run git status once and parse it into the ST_* globals.
#
# Records are NUL-terminated, so paths arrive verbatim. A rename record is
# followed by a second item holding the path it came from. --branch always
# prints branch.oid, so its absence means git status itself failed.
_st_read() {
  local -a args=()
  local rec path ab start want_orig=false

  if [[ "$ST_MODE" == short ]]; then
    # A prompt runs this constantly; it must not take index.lock from under an
    # editor's own git process.
    args+=(--no-optional-locks)
  fi
  args+=(status --porcelain=v2 --branch -z)
  if [[ "$ST_MODE" != quiet ]]; then
    args+=(--show-stash)
  fi
  if [[ "$ST_UNTRACKED" != true ]]; then
    args+=(--untracked-files=no)
  fi

  ST_OID='' ST_HEAD='' ST_UPSTREAM='' ST_HAS_AB=false ST_AHEAD=0 ST_BEHIND=0
  ST_STASH=0
  ST_N_CONFLICT=0 ST_N_STAGED=0 ST_N_UNSTAGED=0 ST_N_UNTRACKED=0
  ST_KIND=() ST_XY=() ST_SUB=() ST_PATH=() ST_ORIG=() ST_EPOCH=() ST_BYTES=()

  start=$SECONDS
  while IFS= read -r -d '' rec; do
    if [[ "$want_orig" == true ]]; then
      ST_ORIG[${#ST_PATH[@]} - 1]="$rec"
      want_orig=false
      continue
    fi
    case "$rec" in
      '# branch.oid '*)      ST_OID="${rec##* }" ;;
      '# branch.head '*)     ST_HEAD="${rec##* }" ;;
      '# branch.upstream '*) ST_UPSTREAM="${rec##* }" ;;
      '# branch.ab '*)
        ST_HAS_AB=true
        ab="${rec##*ab }"
        ST_AHEAD="${ab%% *}"
        ST_AHEAD="${ST_AHEAD#+}"
        ST_BEHIND="${ab##* }"
        ST_BEHIND="${ST_BEHIND#-}"
        ;;
      '# stash '*)           ST_STASH="${rec##* }" ;;
      '1 '*)
        # 1 XY sub mH mI mW hH hI path
        _st_rest_into path 8 "$rec"
        _st_add 1 "${rec:2:2}" "${rec:5:4}" "$path"
        ;;
      '2 '*)
        # 2 XY sub mH mI mW hH hI Xscore path, then the original path
        _st_rest_into path 9 "$rec"
        _st_add 2 "${rec:2:2}" "${rec:5:4}" "$path"
        want_orig=true
        ;;
      'u '*)
        # u XY sub m1 m2 m3 mW h1 h2 h3 path
        _st_rest_into path 10 "$rec"
        _st_add u "${rec:2:2}" "${rec:5:4}" "$path"
        ;;
      '? '*)
        _st_add '?' '??' 'N...' "${rec:2}"
        ;;
    esac
  done < <(git "${args[@]}" -- ${ST_PATHS[@]+"${ST_PATHS[@]}"})
  ST_SECONDS=$(( SECONDS - start ))

  if [[ -z "$ST_OID" ]]; then
    _st_fail 'git status failed'
  fi
}

# _st_operation — the merge, rebase, cherry-pick, revert or bisect under way,
# with a rebase's progress through its todo list and the branch it is
# rebasing, since HEAD is detached until it finishes.
_st_operation() {
  local d="$ST_GITDIR" dir step='' end='' head=''

  ST_OP=$(_sync_operation "$ST_GITDIR")
  ST_OP_STEP=''
  ST_OP_BRANCH=''
  if [[ "$ST_OP" != 'rebase in progress' ]]; then
    return 0
  fi

  if [[ -d "$d/rebase-merge" ]]; then
    dir="$d/rebase-merge"
    { IFS= read -r step <"$dir/msgnum"; } 2>/dev/null || true
    { IFS= read -r end <"$dir/end"; } 2>/dev/null || true
  else
    dir="$d/rebase-apply"
    { IFS= read -r step <"$dir/next"; } 2>/dev/null || true
    { IFS= read -r end <"$dir/last"; } 2>/dev/null || true
  fi
  { IFS= read -r head <"$dir/head-name"; } 2>/dev/null || true

  if [[ -n "$step" && -n "$end" ]]; then
    ST_OP_STEP="${step} of ${end}"
  fi
  if [[ "$head" == refs/heads/* ]]; then
    ST_OP_BRANCH="${head#refs/heads/}"
  fi
}

# _st_base — the base branch and HEAD's distance from it, unless HEAD is the
# base or has no commits to measure.
_st_base() {
  local counts

  ST_BASE='' ST_BASE_AHEAD=0 ST_BASE_BEHIND=0
  if [[ "$ST_OID" == '(initial)' ]]; then
    return 0
  fi

  ST_BASE=$(base_ref)
  if [[ -z "$ST_BASE" || "$ST_BASE" == "$ST_HEAD" ]]; then
    ST_BASE=''
    return 0
  fi

  counts=$(git rev-list --left-right --count "${ST_BASE}...HEAD" 2>/dev/null) ||
    counts=''
  if [[ -n "$counts" ]]; then
    ST_BASE_BEHIND="${counts%%[[:space:]]*}"
    ST_BASE_AHEAD="${counts##*[[:space:]]}"
  fi
}

# _st_no_upstream — what to say about a branch with no upstream: whether its
# name already exists on the remote, or how much of it exists nowhere else.
_st_no_upstream() {
  local only

  ST_REMOTE_HAS_BRANCH=false
  _st_pick_remote

  if [[ -z "$ST_REMOTE" ]]; then
    ST_NO_UPSTREAM='none (no remote)'
  elif git rev-parse --verify --quiet "refs/remotes/${ST_REMOTE}/${ST_HEAD}" >/dev/null 2>&1; then
    ST_REMOTE_HAS_BRANCH=true
    ST_NO_UPSTREAM="none (${ST_REMOTE}/${ST_HEAD} exists but is not tracked)"
  else
    only=$(git rev-list --count HEAD --not --remotes 2>/dev/null) || only=''
    case "$only" in
      ''|0) ST_NO_UPSTREAM='none (not pushed)' ;;
      1)    ST_NO_UPSTREAM='none (not pushed; 1 commit exists only here)' ;;
      *)    ST_NO_UPSTREAM="none (not pushed; ${only} commits exist only here)" ;;
    esac
  fi
}

# _st_fetch_age — when the remote refs were last fetched, in ST_FETCHED, or 0.
# FETCH_HEAD is per worktree, so a fetch from the main checkout leaves a linked
# worktree's copy stale: the newer of the two is the honest answer.
_st_fetch_age() {
  local -a heads=()
  local f date epoch bytes path

  ST_FETCHED=0
  for f in "$ST_GITDIR/FETCH_HEAD" "$ST_COMMONDIR/FETCH_HEAD"; do
    if [[ -f "$f" ]]; then
      heads+=("$f")
    fi
  done
  if (( ${#heads[@]} == 0 )); then
    return 0
  fi

  while IFS='|' read -r date epoch bytes path; do
    if [[ "$epoch" =~ ^[0-9]+$ ]] && (( epoch > ST_FETCHED )); then
      ST_FETCHED=$epoch
    fi
  done < <(stat "${UT_STAT[@]}" -- "${heads[@]}" 2>/dev/null || true)
}

# _st_stat — size and mtime of every changed path, from one batched stat like
# g untracked's. stat prints nothing for a path that has gone, so its output is
# walked alongside the records rather than matched by position.
_st_stat() {
  local n=${#ST_PATH[@]} j=0 date epoch bytes path

  if (( n == 0 )); then
    return 0
  fi

  while IFS='|' read -r date epoch bytes path; do
    while (( j < n )) && [[ "${ST_PATH[$j]}" != "$path" ]]; do
      j=$(( j + 1 ))
    done
    if (( j < n )); then
      ST_EPOCH[j]="$epoch"
      ST_BYTES[j]="$bytes"
      j=$(( j + 1 ))
    fi
  done < <(
    cd "$ST_ROOT" &&
      printf '%s\0' "${ST_PATH[@]}" | xargs -0 stat "${UT_STAT[@]}" -- 2>/dev/null
  ) || true
}

# _st_diffstats — a --shortstat line for the staged and the unstaged changes.
# The unstaged diff names its files, when there are not too many to pass, so
# git compares those rather than checking every tracked file a second time.
_st_diffstats() {
  local -a named=()
  local i

  ST_STAGED_STAT='' ST_UNSTAGED_STAT=''

  if (( ST_N_STAGED > 0 )); then
    ST_STAGED_STAT=$(git diff --cached --shortstat -- \
      ${ST_PATHS[@]+"${ST_PATHS[@]}"} 2>/dev/null) || ST_STAGED_STAT=''
  fi

  if (( ST_N_UNSTAGED > 0 && ST_N_UNSTAGED <= 1000 )); then
    for (( i = 0; i < ${#ST_PATH[@]}; i++ )); do
      case "${ST_KIND[$i]}" in
        1|2)
          if [[ "${ST_XY[$i]:1:1}" != '.' ]]; then
            named+=("${ST_PATH[$i]}")
          fi
          ;;
      esac
    done
    ST_UNSTAGED_STAT=$(git -C "$ST_ROOT" --literal-pathspecs diff --shortstat -- \
      "${named[@]}" 2>/dev/null) || ST_UNSTAGED_STAT=''
  elif (( ST_N_UNSTAGED > 0 )); then
    ST_UNSTAGED_STAT=$(git diff --shortstat -- \
      ${ST_PATHS[@]+"${ST_PATHS[@]}"} 2>/dev/null) || ST_UNSTAGED_STAT=''
  fi

  ST_STAGED_STAT="${ST_STAGED_STAT# }"
  ST_UNSTAGED_STAT="${ST_UNSTAGED_STAT# }"
}

# _st_change_into VARIABLE CODE — the word for one side of an XY code.
_st_change_into() {
  local __ch_word
  case "$2" in
    M) __ch_word='modified' ;;
    T) __ch_word='type changed' ;;
    A) __ch_word='added' ;;
    D) __ch_word='deleted' ;;
    R) __ch_word='renamed' ;;
    C) __ch_word='copied' ;;
    *) __ch_word="$2" ;;
  esac
  printf -v "$1" '%s' "$__ch_word"
}

# _st_conflict_into VARIABLE XY — the word for an unmerged path.
_st_conflict_into() {
  local __cf_word
  case "$2" in
    DD) __cf_word='both deleted' ;;
    AU) __cf_word='added by us' ;;
    UD) __cf_word='deleted by them' ;;
    UA) __cf_word='added by them' ;;
    DU) __cf_word='deleted by us' ;;
    AA) __cf_word='both added' ;;
    UU) __cf_word='both modified' ;;
    *)  __cf_word="$2" ;;
  esac
  printf -v "$1" '%s' "$__cf_word"
}

# _st_submodule_into VARIABLE WORD SUB — WORD, or what changed inside a
# submodule when the record is one: SUB is S<commit><modified><untracked>.
_st_submodule_into() {
  local __sm_name="$1" __sm_word="$2" __sm_sub="$3" __sm_out=''

  if [[ "${__sm_sub:0:1}" != S ]]; then
    printf -v "$__sm_name" '%s' "$__sm_word"
    return 0
  fi
  if [[ "${__sm_sub:1:1}" == C ]]; then
    __sm_out='new commits'
  fi
  if [[ "${__sm_sub:2:1}" == M ]]; then
    __sm_out+="${__sm_out:+, }modified content"
  fi
  if [[ "${__sm_sub:3:1}" == U ]]; then
    __sm_out+="${__sm_out:+, }untracked content"
  fi
  printf -v "$__sm_name" 'submodule: %s' "${__sm_out:-$__sm_word}"
}

# _st_row STYLE STATE CHANGE INDEX WITH_ORIGIN — one table row for a record.
# SIZE and AGE describe the file on disk now, so a deleted row has neither, and
# a directory — an untracked one, or a submodule — has no size.
_st_row() {
  local style="$1" state="$2" change="$3" i="$4" with_origin="$5"
  local size='-' age='-' path orig arrow='->'

  if [[ "$change" != deleted && -n "${ST_EPOCH[$i]}" ]]; then
    if [[ "${ST_PATH[$i]}" != */ && "${ST_SUB[$i]:0:1}" != S ]]; then
      _ut_human_bytes_into size "${ST_BYTES[$i]}"
    fi
    _st_ago_into age $(( ST_NOW - ST_EPOCH[i] ))
  fi
  printf -v size '%9s' "$size"

  relpath_into path "${ST_ROOT}/${ST_PATH[$i]}"
  if [[ "$with_origin" == true && -n "${ST_ORIG[$i]}" ]]; then
    relpath_into orig "${ST_ROOT}/${ST_ORIG[$i]}"
    if (( G_UNICODE )); then
      arrow='→'
    fi
    path="${orig} ${arrow} ${path}"
  fi

  table_add_styled "$style" "$state" "$change" "$size" "$age" "$path"
}

# _st_table — every record as rows: conflicts, then staged, unstaged and
# untracked. A file with both staged and unstaged changes is a row in each.
_st_table() {
  local i n=${#ST_PATH[@]} xy word

  table_begin
  table_add 'STATE' 'CHANGE' "$(printf '%9s' 'SIZE')" 'AGE' 'PATH'

  for (( i = 0; i < n; i++ )); do
    if [[ "${ST_KIND[$i]}" == u ]]; then
      _st_conflict_into word "${ST_XY[$i]}"
      _st_row "$C_RED" conflict "$word" "$i" false
    fi
  done

  for (( i = 0; i < n; i++ )); do
    case "${ST_KIND[$i]}" in
      1|2) ;;
      *) continue ;;
    esac
    xy="${ST_XY[$i]}"
    if [[ "${xy:0:1}" != '.' ]]; then
      _st_change_into word "${xy:0:1}"
      _st_submodule_into word "$word" "${ST_SUB[$i]}"
      _st_row "$C_GREEN" staged "$word" "$i" true
    fi
  done

  for (( i = 0; i < n; i++ )); do
    case "${ST_KIND[$i]}" in
      1|2) ;;
      *) continue ;;
    esac
    xy="${ST_XY[$i]}"
    if [[ "${xy:1:1}" != '.' ]]; then
      _st_change_into word "${xy:1:1}"
      # A worktree-side "added" only comes from `git add -N`.
      if [[ "$word" == added ]]; then
        word='intent to add'
      fi
      _st_submodule_into word "$word" "${ST_SUB[$i]}"
      _st_row "$C_YELLOW" unstaged "$word" "$i" false
    fi
  done

  for (( i = 0; i < n; i++ )); do
    if [[ "${ST_KIND[$i]}" == '?' ]]; then
      if [[ "${ST_PATH[$i]}" == */ ]]; then
        word='new directory'
      else
        word='new file'
      fi
      _st_row '' untracked "$word" "$i" false
    fi
  done

  table_flush
}

# _st_hints — at most two next steps: first whatever is under way, then the
# branch against its upstream.
_st_hints() {
  local -a hints=()
  local go='' stop='' remote i

  case "$ST_OP" in
    'rebase in progress')      go='git rebase --continue'      stop='git rebase --abort' ;;
    'merge in progress')       go='git commit'                 stop='git merge --abort' ;;
    'cherry-pick in progress') go='git cherry-pick --continue' stop='git cherry-pick --abort' ;;
    'revert in progress')      go='git revert --continue'      stop='git revert --abort' ;;
  esac

  if [[ "$ST_OP" == 'bisect in progress' ]]; then
    hints+=('Mark this commit with git bisect good or bad; finish with git bisect reset')
  elif (( ST_N_CONFLICT > 0 )); then
    if [[ -n "$go" ]]; then
      hints+=("Resolve the conflicts, git add each file, then ${go}")
    else
      hints+=('Resolve the conflicts, then git add each file')
    fi
  elif [[ -n "$go" ]] && (( ${#ST_PATHS[@]} )) &&
    [[ -n "$(git -C "$ST_ROOT" ls-files --unmerged 2>/dev/null)" ]]; then
    # PATHs hid the conflicts from the status, but not from the index.
    hints+=("Conflicts remain outside these paths; resolve them, then ${go}")
  elif [[ -n "$go" ]]; then
    hints+=("Finish with: ${go}  (or ${stop})")
  fi

  if [[ -z "$ST_OP" && "$ST_HEAD" != '(detached)' && "$ST_OID" != '(initial)' ]]; then
    if [[ -z "$ST_UPSTREAM" ]]; then
      if [[ "$ST_REMOTE_HAS_BRANCH" == true ]]; then
        hints+=("Track it with: git branch -u ${ST_REMOTE}/${ST_HEAD}")
      elif [[ -n "$ST_REMOTE" ]]; then
        hints+=("Publish with: git push -u ${ST_REMOTE} ${ST_HEAD}")
      fi
    elif [[ "$ST_HAS_AB" != true ]]; then
      remote="${ST_UPSTREAM%%/*}"
      hints+=("Push again with git push -u ${remote} ${ST_HEAD}, or forget it with git branch --unset-upstream")
    elif (( ST_AHEAD > 0 && ST_BEHIND > 0 )); then
      hints+=("Reconcile with: git pull --rebase  (or git merge ${ST_UPSTREAM})")
    elif (( ST_BEHIND > 0 )); then
      hints+=('Update with: git pull --ff-only')
    elif (( ST_AHEAD > 0 )); then
      hints+=('Push with: git push')
    fi
  fi

  if (( ${#hints[@]} == 0 )); then
    return 0
  fi
  printf '\n'
  for (( i = 0; i < ${#hints[@]} && i < 2; i++ )); do
    muted "${hints[$i]}"
  done
}

# _st_advice — when git status was slow, say which settings would fix it. Only
# advice: the configuration is the user's to change.
_st_advice() {
  local limit="${G_STATUS_SLOW:-2}" key val fsm='' utc='' many=''
  local fsm_on=false utc_on=false native=false

  if ! [[ "$limit" =~ ^[0-9]+$ ]]; then
    limit=2
  fi
  if (( ST_SECONDS < limit )); then
    return 0
  fi

  while IFS=' ' read -r key val; do
    case "$key" in
      core.fsmonitor)      fsm="${val:-true}" ;;
      core.untrackedcache) utc="${val:-true}" ;;
      feature.manyfiles)   many="${val:-true}" ;;
    esac
  done < <(git config --get-regexp \
    '^(core\.(fsmonitor|untrackedcache)|feature\.manyfiles)$' 2>/dev/null || true)

  # git booleans ignore case; a non-boolean core.fsmonitor names a hook.
  shopt -s nocasematch
  case "$fsm" in
    ''|false|no|off|0) ;;
    *) fsm_on=true ;;
  esac
  case "$utc" in
    true|yes|on|1) utc_on=true ;;
    false|no|off|0) ;;
    *)
      case "$many" in
        true|yes|on|1) utc_on=true ;;
      esac
      ;;
  esac
  shopt -u nocasematch

  # The built-in fsmonitor daemon exists on macOS and Windows only.
  case "$(uname)" in
    Darwin|MINGW*|MSYS*|CYGWIN*) native=true ;;
  esac
  if [[ "$ST_UNTRACKED" != true ]]; then
    utc_on=true
  fi

  local -a fixes=()
  if [[ "$fsm_on" != true && "$native" == true ]]; then
    fixes+=('git config core.fsmonitor true')
  fi
  if [[ "$utc_on" != true ]]; then
    fixes+=('git config core.untrackedCache true')
  fi

  warn "git status took about ${ST_SECONDS} seconds here"
  if [[ "$fsm_on" == true && "$utc_on" == true ]]; then
    detail 'core.fsmonitor and core.untrackedCache are already on.'
  fi
  if [[ "$fsm_on" != true ]]; then
    detail 'core.fsmonitor is off, so git checks every tracked file for changes.'
    if [[ "$native" != true ]]; then
      detail 'On this platform it needs a hook, such as Watchman, rather than true.'
    fi
  fi
  if [[ "$utc_on" != true ]]; then
    detail 'core.untrackedCache is off, so git searches every directory for new files.'
  fi
  if (( ${#fixes[@]} )); then
    detail 'Turn on for this repository with:'
    for key in "${fixes[@]}"; do
      detail "  ${key}"
    done
    detail 'The first run after that is still slow while git fills its caches.'
  fi
  if [[ "$ST_UNTRACKED" == true ]]; then
    detail 'Faster now: -U skips untracked files, and a PATH limits the walk to it.'
  fi
  printf '\n' >&2
}

# _st_short — the one-line form, for a prompt.
_st_short() {
  local line tok word up='↑' down='↓'

  if (( ! G_UNICODE )); then
    up='^'
    down='v'
  fi

  if [[ -n "$ST_OP_BRANCH" ]]; then
    paint_into line "$C_BOLD" "$ST_OP_BRANCH"
  elif [[ "$ST_HEAD" == '(detached)' ]]; then
    paint_into line "$C_YELLOW" "(detached ${ST_OID:0:7})"
  else
    paint_into line "$C_BOLD" "$ST_HEAD"
  fi

  if [[ -n "$ST_OP" ]]; then
    word="${ST_OP%% *}"
    if [[ -n "$ST_OP_STEP" ]]; then
      word+=" ${ST_OP_STEP// of //}"
    fi
    paint_into tok "$C_RED" "(${word})"
    line+=" ${tok}"
  fi

  if [[ "$ST_HEAD" != '(detached)' && "$ST_OID" != '(initial)' ]]; then
    if [[ -z "$ST_UPSTREAM" ]]; then
      paint_into tok "$C_YELLOW" '(no upstream)'
      line+=" ${tok}"
    elif [[ "$ST_HAS_AB" != true ]]; then
      paint_into tok "$C_YELLOW" '(gone)'
      line+=" ${tok}"
    else
      if (( ST_AHEAD > 0 )); then
        paint_into tok "$C_CYAN" "${up}${ST_AHEAD}"
        line+=" ${tok}"
      fi
      if (( ST_BEHIND > 0 )); then
        paint_into tok "$C_CYAN" "${down}${ST_BEHIND}"
        line+=" ${tok}"
      fi
    fi
  fi

  if (( ST_N_CONFLICT > 0 )); then
    paint_into tok "$C_RED" "=${ST_N_CONFLICT}"
    line+=" ${tok}"
  fi
  if (( ST_N_STAGED > 0 )); then
    paint_into tok "$C_GREEN" "+${ST_N_STAGED}"
    line+=" ${tok}"
  fi
  if (( ST_N_UNSTAGED > 0 )); then
    paint_into tok "$C_YELLOW" "!${ST_N_UNSTAGED}"
    line+=" ${tok}"
  fi
  if (( ST_N_UNTRACKED > 0 )); then
    line+=" ?${ST_N_UNTRACKED}"
  fi
  if (( ST_STASH > 0 )); then
    paint_into tok "$C_DIM" "\$${ST_STASH}"
    line+=" ${tok}"
  fi

  printf '%s\n' "$line"
}

# _st_report — the full report on stdout.
_st_report() {
  local v tok parts distance

  section 'Status'

  if [[ "$ST_HEAD" == '(detached)' ]]; then
    paint_into v "$C_YELLOW" "detached at ${ST_OID:0:7}"
  else
    paint_into v "$C_BOLD" "$ST_HEAD"
    if [[ "$ST_OID" == '(initial)' ]]; then
      v+=' (no commits yet)'
    fi
  fi
  kv 'Branch' "$v"

  if [[ "$ST_HEAD" != '(detached)' && "$ST_OID" != '(initial)' ]]; then
    if [[ -z "$ST_UPSTREAM" ]]; then
      paint_into v "$C_YELLOW" "$ST_NO_UPSTREAM"
    elif [[ "$ST_HAS_AB" != true ]]; then
      paint_into v "$C_YELLOW" "${ST_UPSTREAM} (gone from the remote)"
    else
      _st_distance_into distance "$ST_AHEAD" "$ST_BEHIND" 'in sync'
      v="${ST_UPSTREAM} (${distance})"
    fi
    kv 'Upstream' "$v"
  fi

  if [[ -n "$ST_BASE" ]]; then
    _st_distance_into distance "$ST_BASE_AHEAD" "$ST_BASE_BEHIND" 'same commit'
    kv 'Base' "${ST_BASE} (${distance})"
  fi

  if (( ST_FETCHED > 0 )); then
    _st_ago_into v $(( ST_NOW - ST_FETCHED ))
    kv 'Fetched' "$v"
  elif [[ -n "$ST_UPSTREAM" ]]; then
    kv 'Fetched' 'not since the clone'
  fi

  v="$ST_ROOT"
  if [[ "$ST_LINKED" == true ]]; then
    v+=' (linked worktree)'
  fi
  kv 'Worktree' "$v"

  if [[ -n "$ST_OP" ]]; then
    v="$ST_OP"
    if [[ -n "$ST_OP_BRANCH" ]]; then
      v="rebase of ${ST_OP_BRANCH} in progress"
    fi
    if [[ -n "$ST_OP_STEP" ]]; then
      v+=", step ${ST_OP_STEP}"
    fi
    paint_into v "$C_RED" "$v"
    kv 'State' "$v"
  fi

  if (( ST_STASH == 1 )); then
    kv 'Stash' '1 entry'
  elif (( ST_STASH > 1 )); then
    kv 'Stash' "${ST_STASH} entries"
  fi

  if (( ${#ST_PATHS[@]} )); then
    kv 'Paths' "${ST_PATHS[*]}"
  fi

  parts=''
  if (( ST_N_CONFLICT == 1 )); then
    paint_into tok "$C_RED" '1 conflict'
    parts+="$tok"
  elif (( ST_N_CONFLICT > 1 )); then
    paint_into tok "$C_RED" "${ST_N_CONFLICT} conflicts"
    parts+="$tok"
  fi
  if (( ST_N_STAGED > 0 )); then
    paint_into tok "$C_GREEN" "${ST_N_STAGED} staged"
    parts+="${parts:+, }${tok}"
  fi
  if (( ST_N_UNSTAGED > 0 )); then
    paint_into tok "$C_YELLOW" "${ST_N_UNSTAGED} unstaged"
    parts+="${parts:+, }${tok}"
  fi
  if (( ST_N_UNTRACKED > 0 )); then
    parts+="${parts:+, }${ST_N_UNTRACKED} untracked"
  fi
  if [[ -z "$parts" ]]; then
    paint_into parts "$C_GREEN" 'clean'
  fi
  if [[ "$ST_UNTRACKED" != true ]]; then
    parts+="; untracked files not checked${ST_UNTRACKED_WHY}"
  fi
  kv 'Changes' "$parts"

  if [[ -n "$ST_STAGED_STAT" ]]; then
    kv 'Staged diff' "$ST_STAGED_STAT"
  fi
  if [[ -n "$ST_UNSTAGED_STAT" ]]; then
    kv 'Unstaged diff' "$ST_UNSTAGED_STAT"
  fi

  if (( ${#ST_PATH[@]} > 0 )); then
    printf '\n'
    _st_table
  fi

  _st_hints
  printf '\n'
}

st_usage() {
  section "g status — where you are and what has changed"

  cat <<'EOF'
Usage:
  g status [options] [PATH...]

A report on the working tree: the branch, its distance from the upstream and
from the base branch, when the remote was last fetched, the worktree, any
merge or rebase in progress, the stash, and every changed file as a conflict,
staged, unstaged or untracked, with its size and age on disk.

The whole repository is covered. PATHs narrow the report to a pathspec, which
also narrows git's search for untracked files, the slow part in a large
repository.

When git status takes 2 seconds or more, a warning names the settings that
would make it faster and prints the git config lines that turn them on. It
never changes the configuration itself.

Options:
  -s, --short          One line, for a prompt: branch, distance and counts
  -q, --quiet          Print nothing; exit 0 when clean, 1 when there are
                       changes, 2 when the status cannot be read
  -U, --no-untracked   Do not look for untracked files
  -f, --fetch          Fetch from the remote first, so distances are current
  -h, --help           Show this help

Short form:
  ↑N ↓N          commits ahead of and behind the upstream (^N vN without UTF-8)
  =N  +N  !N  ?N conflicts, staged, unstaged and untracked files
  $N             stash entries
  (no upstream), (gone), (rebase 3/7) and the like when they apply

Environment:
  G_STATUS_SLOW  Seconds before the speed warning appears (default 2)
EOF

  printf '\n'
}

cmd_status() {
  ST_MODE=report
  ST_UNTRACKED=true
  ST_UNTRACKED_WHY=''
  ST_FETCH=false
  ST_PATHS=()

  while (( $# )); do
    case "$1" in
      -h|--help)
        st_usage
        return 0
        ;;
      -s|--short)
        if [[ "$ST_MODE" == quiet ]]; then
          _st_fail '-s and -q cannot be combined'
        fi
        ST_MODE=short
        shift
        ;;
      -q|--quiet)
        if [[ "$ST_MODE" == short ]]; then
          # Exit 2 whichever came first: under -q, 1 would read as "dirty".
          ST_MODE=quiet
          _st_fail '-s and -q cannot be combined'
        fi
        ST_MODE=quiet
        shift
        ;;
      -U|--no-untracked)
        ST_UNTRACKED=false
        ST_UNTRACKED_WHY=' (-U)'
        shift
        ;;
      -f|--fetch)
        ST_FETCH=true
        shift
        ;;
      --)
        shift
        if (( $# )); then
          ST_PATHS+=("$@")
        fi
        break
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        _st_fail "unknown option: $1"
        ;;
      *)
        ST_PATHS+=("$1")
        shift
        ;;
    esac
  done

  if ! command -v git >/dev/null 2>&1; then
    _st_fail 'git is not installed or not on PATH'
  fi
  _st_locate

  # git honours status.showUntrackedFiles on its own; the report only needs
  # to know, so it can say the untracked count was never taken.
  if [[ "$ST_MODE" == report && "$ST_UNTRACKED" == true ]]; then
    case "$(git config --get status.showUntrackedFiles 2>/dev/null || true)" in
      no|false|off|0)
        ST_UNTRACKED=false
        ST_UNTRACKED_WHY=' (status.showUntrackedFiles=no)'
        ;;
    esac
  fi

  if [[ "$ST_FETCH" == true ]]; then
    _st_fetch
  fi
  _st_read

  case "$ST_MODE" in
    quiet)
      if (( ST_N_CONFLICT + ST_N_STAGED + ST_N_UNSTAGED + ST_N_UNTRACKED > 0 )); then
        return 1
      fi
      return 0
      ;;
    short)
      _st_operation
      _st_short
      return 0
      ;;
  esac

  _st_operation
  _st_base
  if [[ -z "$ST_UPSTREAM" && "$ST_HEAD" != '(detached)' && "$ST_OID" != '(initial)' ]]; then
    _st_no_upstream
  fi
  _st_fetch_age
  ST_NOW=$(date +%s)
  _st_stat
  _st_diffstats

  _st_report
  _st_advice
}

# ── g branch-summary ────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-branch-summary.

BS_VERBOSE=false

# The nearest ancestor branch: the one that leaves the fewest commits behind.
# Only branches HEAD already contains count — a sibling that shares our fork
# point would produce the right diff under the wrong name — and on a tie a
# well-known base branch wins over a feature branch.
_bs_nearest_base() {
  local current branch count rank best='' best_count=0 best_rank=9

  current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || return 0

  while IFS= read -r branch; do
    if [[ -z "$branch" || "$branch" == "$current" ]]; then
      continue
    fi
    if ! git merge-base --is-ancestor "$branch" HEAD 2>/dev/null; then
      continue
    fi
    count=$(git rev-list --count "${branch}..HEAD" 2>/dev/null) || continue

    rank=1
    case "${branch#origin/}" in
      main|master|develop) rank=0 ;;
    esac

    if [[ -z "$best" ]] || (( count < best_count )) ||
      (( count == best_count && rank < best_rank )); then
      best="$branch"
      best_count=$count
      best_rank=$rank
    fi
  done < <(git branch --format='%(refname:short)' 2>/dev/null)

  printf '%s\n' "$best"
}

_bs_detect_base() {
  local best
  best=$(_bs_nearest_base)
  if [[ -n "$best" ]]; then
    printf '%s\n' "$best"
    return 0
  fi
  base_ref
}

bs_usage() {
  section "g branch-summary — one branch, against its base"

  cat <<'EOF'
Usage:
  g branch-summary [options] [BASE]

Summarises the current branch against BASE: how many commits it is ahead, who
wrote them, when it started, and every file it adds, modifies, deletes or
renames.

Options:
  -v, --verbose   List the commits as well
  -h, --help      Show this help

BASE defaults to the nearest ancestor branch — the one that leaves the fewest
commits behind — falling back to main, master or develop, local before origin.
EOF

  printf '\n'
}

cmd_branch_summary() {
  BS_VERBOSE=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        bs_usage
        return 0
        ;;
      -v|--verbose)
        BS_VERBOSE=true
        shift
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        break
        ;;
    esac
  done

  if (( $# > 1 )); then
    die 'usage: g branch-summary [-v] [BASE]'
  fi

  require_repo

  local current base mb
  current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) ||
    die 'cannot read the current branch'

  if (( $# == 1 )); then
    base="$1"
    if ! git rev-parse --verify --quiet "$base" >/dev/null; then
      die "no such branch: ${base}"
    fi
  else
    base=$(_bs_detect_base)
    if [[ -z "$base" ]]; then
      die 'cannot detect a base branch; name one: g branch-summary BASE'
    fi
  fi

  mb=$(git merge-base "$base" HEAD 2>/dev/null) ||
    die "'${base}' and HEAD have no common ancestor"

  local count first_line first_date first_rel last_rel stat
  count=$(git rev-list --count "$mb"..HEAD 2>/dev/null) || count=0

  first_line=''
  first_line=$(git log --reverse --format='%ai|%ar' "$mb"..HEAD 2>/dev/null | head -1) || true
  first_date=''
  first_rel=''
  if [[ -n "$first_line" ]]; then
    first_date="${first_line%%|*}"
    first_date="${first_date%% *}"
    first_rel="${first_line#*|}"
  fi

  last_rel=''
  last_rel=$(git log -1 --format='%ar' "$mb"..HEAD 2>/dev/null) || true

  local -a authors=()
  local a
  while IFS= read -r a; do
    if [[ -n "$a" ]]; then
      authors[${#authors[@]}]="$a"
    fi
  done < <(git log --format='%aN' "$mb"..HEAD 2>/dev/null | sort -u)

  stat=$(git diff --shortstat "$mb"..HEAD 2>/dev/null) || stat=''

  # One pass over --name-status supplies both the counts and the file lists.
  local -a added=()
  local -a modified=()
  local -a deleted=()
  local -a renamed=()
  local st p1 p2

  while IFS=$'\t' read -r st p1 p2; do
    if [[ -z "${st-}" ]]; then
      continue
    fi
    case "${st:0:1}" in
      A) added[${#added[@]}]="$p1" ;;
      D) deleted[${#deleted[@]}]="$p1" ;;
      R)
        if (( G_UNICODE )); then
          renamed[${#renamed[@]}]="${p1} → ${p2-}"
        else
          renamed[${#renamed[@]}]="${p1} -> ${p2-}"
        fi
        ;;
      *) modified[${#modified[@]}]="$p1" ;;
    esac
  done < <(git diff --name-status "$mb"..HEAD 2>/dev/null || true)

  local n_added=${#added[@]} n_modified=${#modified[@]}
  local n_deleted=${#deleted[@]} n_renamed=${#renamed[@]}
  local total=$(( n_added + n_modified + n_deleted + n_renamed ))
  local i joined='' changes pig

  section 'Branch summary'

  if [[ "$current" == 'HEAD' ]]; then
    kv 'Branch' '(detached HEAD)'
  else
    kv 'Branch' "$(paint "$C_BOLD" "$current")"
  fi
  kv 'Base' "$base"

  if [[ -n "$first_date" ]]; then
    kv 'Created' "${first_date} (${first_rel})"
  fi
  if (( count > 0 )); then
    kv 'Commits' "${count} (last ${last_rel})"
  else
    kv 'Commits' 'none'
  fi

  if (( ${#authors[@]} == 1 )); then
    kv 'Author' "${authors[0]}"
  elif (( ${#authors[@]} > 1 )); then
    joined=''
    for (( i = 0; i < ${#authors[@]}; i++ )); do
      if [[ -n "$joined" ]]; then
        joined+=', '
      fi
      joined+="${authors[$i]}"
    done
    kv 'Authors' "$joined"
  fi

  if (( total > 0 )); then
    changes=''
    if (( n_added )); then
      paint_into pig "$C_GREEN" "+${n_added} added"
      changes+="$pig"
    fi
    if (( n_modified )); then
      paint_into pig "$C_YELLOW" "~${n_modified} modified"
      changes+="${changes:+, }$pig"
    fi
    if (( n_deleted )); then
      paint_into pig "$C_RED" "-${n_deleted} deleted"
      changes+="${changes:+, }$pig"
    fi
    if (( n_renamed )); then
      paint_into pig "$C_CYAN" ">${n_renamed} renamed"
      changes+="${changes:+, }$pig"
    fi
    kv 'Changes' "$changes"
    if [[ -n "$stat" ]]; then
      kv 'Diff' "$stat"
    fi
  fi

  if (( total == 0 )); then
    printf '\n'
    muted "No changes against ${base}."
    printf '\n'
  else
    if (( n_added )); then
      printf '\n'
      muted 'Added'
      for (( i = 0; i < n_added; i++ )); do
        item "$C_GREEN" '+' "${added[$i]}"
      done
    fi
    if (( n_modified )); then
      printf '\n'
      muted 'Modified'
      for (( i = 0; i < n_modified; i++ )); do
        item "$C_YELLOW" '~' "${modified[$i]}"
      done
    fi
    if (( n_deleted )); then
      printf '\n'
      muted 'Deleted'
      for (( i = 0; i < n_deleted; i++ )); do
        item "$C_RED" '-' "${deleted[$i]}"
      done
    fi
    if (( n_renamed )); then
      printf '\n'
      muted 'Renamed'
      for (( i = 0; i < n_renamed; i++ )); do
        item "$C_CYAN" '>' "${renamed[$i]}"
      done
    fi
  fi

  if [[ "$BS_VERBOSE" == "true" ]] && (( count > 0 )); then
    printf '\n'
    muted 'Commit log'
    local h s an ar
    while IFS=$'\t' read -r h s an ar; do
      if [[ -z "${h-}" ]]; then
        continue
      fi
      printf '  %s%s%s  %s %s(%s, %s)%s\n' \
        "$C_YELLOW" "$h" "$C_RESET" "$s" "$C_DIM" "$an" "$ar" "$C_RESET"
    done < <(git log --format='%h%x09%s%x09%aN%x09%ar' "$mb"..HEAD 2>/dev/null || true)
  fi

  printf '\n'
}

# ── g log ───────────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-log, which printed
# `git log MERGE_BASE..HEAD --name-status` and assumed origin/main was there.
# The range is the same, but the base is discovered (see _log_detect_base), and
# one machine-separated pass (%x1f between fields, %x1e at the start of each
# commit) is enough to lay every commit out as its own block.

LOG_STAT=false
LOG_WANT_BODY=true
LOG_LIMIT=0
LOG_LIMIT_SET=false
LOG_PRINTED=false
LOG_H='' LOG_DATE='' LOG_WHEN='' LOG_NAME='' LOG_MAIL='' LOG_SUBJECT=''
LOG_PARENTS=''
LOG_FILES=()
LOG_NUM=()
LOG_TEXT=()

# _log_header LINE — split a %x1f-separated commit header into the LOG_*
# globals. `set --` does the splitting, which avoids the herestring — and so the
# temporary file — that would otherwise be paid once per commit.
_log_header() {
  local save_ifs="$IFS"

  IFS=$'\x1f'
  set -f
  # shellcheck disable=SC2086
  set -- $1
  set +f
  IFS="$save_ifs"

  LOG_H="${1-}"
  LOG_DATE="${2-}"
  LOG_WHEN="${3-}"
  LOG_NAME="${4-}"
  LOG_MAIL="${5-}"
  LOG_SUBJECT="${6-}"
  LOG_PARENTS="${7-}"
}

# _log_file LETTER PATHS — record one changed file. PATHS holds two tab-separated
# paths when the change is a rename or a copy.
_log_file() {
  local letter="$1" paths="$2" arrow=' -> '

  if (( G_UNICODE )); then
    arrow=' → '
  fi

  case "${letter:0:1}" in
    R|C) paths="${paths%%$'\t'*}${arrow}${paths#*$'\t'}" ;;
  esac

  LOG_FILES[${#LOG_FILES[@]}]="${letter:0:1}"$'\x1f'"${paths}"
}

_log_reset() {
  LOG_H='' LOG_DATE='' LOG_WHEN='' LOG_NAME='' LOG_MAIL='' LOG_SUBJECT=''
  LOG_PARENTS=''
  LOG_FILES=()
  LOG_NUM=()
  LOG_TEXT=()
}

# _log_emit — print the commit sitting in the LOG_* globals.
_log_emit() {
  local pad i n letter path entry add del colour arrow=' -> '

  if [[ -z "$LOG_H" ]]; then
    return 0
  fi

  if [[ "$LOG_PRINTED" == true ]]; then
    printf '\n'
  fi
  LOG_PRINTED=true

  printf '  %s%s%s  %s%s%s\n' \
    "$C_YELLOW" "$LOG_H" "$C_RESET" "$C_BOLD" "$LOG_SUBJECT" "$C_RESET"

  printf -v pad '%*s' $(( ${#LOG_H} + 4 )) ''

  # Git prints no file list for a merge, so say why the block is short.
  local parents=1 rest_p="$LOG_PARENTS"
  while [[ "$rest_p" == *' '* ]]; do
    rest_p="${rest_p#* }"
    parents=$(( parents + 1 ))
  done

  local extra=''
  if (( parents > 1 )); then
    extra=", merge of ${parents} parents"
  fi

  printf '%s%s%s  %s <%s>, %s%s%s\n' \
    "$pad" "$C_DIM" "$LOG_DATE" "$LOG_NAME" "$LOG_MAIL" "$LOG_WHEN" "$extra"     "$C_RESET"

  # Blank lines are only kept inside the body: leading and trailing ones are
  # git's own spacing between the message and the file list.
  local start=0 end=${#LOG_TEXT[@]}
  while (( start < end )) && [[ -z "${LOG_TEXT[$start]}" ]]; do
    start=$(( start + 1 ))
  done
  while (( end > start )) && [[ -z "${LOG_TEXT[$(( end - 1 ))]}" ]]; do
    end=$(( end - 1 ))
  done

  if (( start < end )); then
    printf '\n'
    for (( i = start; i < end; i++ )); do
      if [[ -n "${LOG_TEXT[$i]}" ]]; then
        printf '%s%s\n' "$pad" "${LOG_TEXT[$i]}"
      else
        printf '\n'
      fi
    done
  fi

  n=${#LOG_FILES[@]}
  if (( n > 0 )); then
    if (( G_UNICODE )); then
      arrow=' → '
    fi
    printf '\n'
    for (( i = 0; i < n; i++ )); do
      entry="${LOG_FILES[$i]}"
      letter="${entry%%$'\x1f'*}"
      path="${entry#*$'\x1f'}"

      colour="$C_YELLOW"
      case "$letter" in
        A) colour="$C_GREEN" ;;
        D) colour="$C_RED" ;;
        R) colour="$C_CYAN" ;;
      esac

      if [[ "$LOG_STAT" == "true" ]] && (( i < ${#LOG_NUM[@]} )); then
        entry="${LOG_NUM[$i]}"
        add="${entry%%$'\x1f'*}"
        del="${entry#*$'\x1f'}"
        if [[ "$add" != '-' ]]; then
          add="+${add}"
        fi
        if [[ "$del" != '-' ]]; then
          del="-${del}"
        fi
        if [[ "$path" == *' => '* ]]; then
          path="${path/ => /$arrow}"
        fi
        printf '%s%s%s%s  %4s %4s  %s\n' \
          "$pad" "$colour" "$letter" "$C_RESET" "$add" "$del" "$path"
      else
        printf '%s%s%s%s  %s\n' "$pad" "$colour" "$letter" "$C_RESET" "$path"
      fi
    done
  fi
}

# _log_detect_base — branch-summary's rule, with one difference: once a
# well-known integration branch is behind HEAD, it wins outright. A sibling
# branch merged back in is nearer by commit count and would make the range
# "everything since that merge", which answers a question nobody asked.
_log_detect_base() {
  local b
  for b in main origin/main master origin/master develop origin/develop; do
    if git rev-parse --verify --quiet "$b" >/dev/null 2>&1 &&
      git merge-base --is-ancestor "$b" HEAD 2>/dev/null; then
      printf '%s\n' "$b"
      return 0
    fi
  done
  _bs_nearest_base
}

log_usage() {
  section "g log — the whole history, one commit at a time"

  cat <<'EOF'
Usage:
  g log [options]

Lists the history of the current branch, newest first, in the same commit
blocks g branch-log uses: hash, subject, author, age, message and changed
files. Nothing stops the walk, so it runs back through the whole history,
showing 20 commits unless -n says otherwise.

Options:
  -n, --limit N   Show at most N commits (0 for all of them; default 20)
  -s, --stat      Add per-file added and removed line counts
      --no-body   Leave out commit message bodies
      --no-pager  Don't page the output
  -h, --help      Show this help

Long output is paged when it goes to a terminal, through G_PAGER, PAGER or less.

For just the commits this branch adds, use g branch-log.
EOF

  printf '\n'
}

branch_log_usage() {
  section "g branch-log — the commits this branch adds"

  cat <<'EOF'
Usage:
  g branch-log [options] [BASE]

Lists the commits on the current branch that BASE does not have, newest first,
each with its author, age, message and the files it changed.

Options:
  -n, --limit N   Show at most N commits (default: all of them)
  -s, --stat      Add per-file added and removed line counts
      --no-body   Leave out commit message bodies
      --no-pager  Don't page the output
  -h, --help      Show this help

Long output is paged when it goes to a terminal, through G_PAGER, PAGER or less.

BASE defaults to main, master or develop when HEAD already contains one of
them, local before origin, and otherwise to the nearest ancestor branch. On a
base branch itself that leaves the commits you have not pushed yet.

g branch-summary always takes the nearest ancestor; a sibling branch merged
back in is nearer by commit count but makes a useless range. g log shows the
whole history instead, in the same format.
EOF

  printf '\n'
}

cmd_log() {
  _log_page history "$@"
}

cmd_branch_log() {
  _log_page branch "$@"
}

# _log_pager — the pager to use, or nothing when there is none to use.
_log_pager() {
  local pager="${G_PAGER:-${PAGER:-less}}" prog

  if [[ -z "$pager" ]]; then
    return 0
  fi
  prog="${pager%% *}"
  if ! command -v "$prog" >/dev/null 2>&1; then
    return 0
  fi
  printf '%s\n' "$pager"
}

# _log_page MODE [args] — run the report through a pager when it is going to a
# terminal. Colour is decided at startup from that same terminal, so the pager
# still gets it; LESS follows git's own default so less passes the escapes
# through and leaves the last screen behind.
_log_page() {
  local mode="$1" a no_pager=false pager=''
  shift

  for a in "$@"; do
    if [[ "$a" == '--no-pager' ]]; then
      no_pager=true
    fi
  done

  if [[ "$no_pager" != "true" ]] && [[ -t 1 ]]; then
    pager=$(_log_pager)
  fi

  if [[ -z "$pager" ]]; then
    _log_main "$mode" "$@"
    return 0
  fi

  # Through sh, as git does it, so a pager given with arguments or a pipe in it
  # behaves the way it was written.
  _log_main "$mode" "$@" | LESS="${LESS:-FRX}" sh -c "$pager"
}

# _log_main MODE [options] [BASE] — the one implementation behind both commands.
# MODE is `branch` for the range up to the base, `history` for the whole of
# HEAD; the range is settled first and everything after it is shared, so the two
# commands cannot drift apart in either behaviour or formatting.
_log_main() {
  local mode="$1" usage_line='g log [-n N] [-s] [--no-body]'
  shift

  LOG_STAT=false
  LOG_WANT_BODY=true
  LOG_LIMIT=0
  LOG_LIMIT_SET=false
  local base_arg=''

  if [[ "$mode" == "branch" ]]; then
    usage_line='g branch-log [-n N] [-s] [--no-body] [BASE]'
  fi

  while (( $# )); do
    case "$1" in
      -h|--help)
        if [[ "$mode" == "branch" ]]; then
          branch_log_usage
        else
          log_usage
        fi
        return 0
        ;;
      -s|--stat)
        LOG_STAT=true
        shift
        ;;
      --no-body)
        LOG_WANT_BODY=false
        shift
        ;;
      --no-pager)
        shift
        ;;
      -n|--limit)
        if (( $# < 2 )); then
          die "usage: ${usage_line}"
        fi
        LOG_LIMIT="$2"
        LOG_LIMIT_SET=true
        shift 2
        ;;
      -n?*)
        LOG_LIMIT="${1#-n}"
        LOG_LIMIT_SET=true
        shift
        ;;
      --limit=*)
        LOG_LIMIT="${1#*=}"
        LOG_LIMIT_SET=true
        shift
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ "$mode" != "branch" ]]; then
          die "g log takes no arguments; 'g branch-log $1' is the comparison"
        fi
        if [[ -n "$base_arg" ]]; then
          die "usage: ${usage_line}"
        fi
        base_arg="$1"
        shift
        ;;
    esac
  done

  case "$LOG_LIMIT" in
    ''|*[!0-9]*) die "not a number of commits: ${LOG_LIMIT}" ;;
  esac

  require_repo

  local current base mb range fork='' whole=false
  if ! current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null); then
    die 'no commits yet — there is nothing to log'
  fi

  if [[ "$mode" == "branch" ]]; then
    if [[ -n "$base_arg" ]]; then
      base="$base_arg"
      if ! git rev-parse --verify --quiet "$base" >/dev/null; then
        die "no such branch: ${base}"
      fi
    else
      base=$(_log_detect_base)
      # Standing on the base itself, the interesting question is what has not
      # been pushed yet — and with no origin there is nothing to compare with.
      if [[ -n "$base" && "$base" == "$current" ]]; then
        if git rev-parse --verify --quiet "origin/${current}" >/dev/null 2>&1; then
          base="origin/${current}"
        else
          base=''
        fi
      fi
      if [[ -z "$base" ]]; then
        die 'no base branch to compare with; g log shows the whole history'
      fi
    fi

    mb=$(git merge-base "$base" HEAD 2>/dev/null) ||
      die "'${base}' and HEAD have no common ancestor"
    range="${mb}..HEAD"
    fork=$(git rev-parse --short "$mb" 2>/dev/null) || fork=''
    # Only worth naming the fork point when the base has moved past it.
    if [[ "$(git rev-parse "$base" 2>/dev/null)" == "$mb" ]]; then
      fork=''
    fi
  else
    whole=true
    range='HEAD'
  fi

  local total shown limit
  total=$(git rev-list --count "$range" 2>/dev/null) || total=0

  limit=$LOG_LIMIT
  if (( limit == 0 )) && [[ "$whole" == "true" && "$LOG_LIMIT_SET" == "false" ]]; then
    limit=20
  fi
  shown=$total
  if (( limit > 0 && limit < total )); then
    shown=$limit
  fi

  section 'Commits'

  if [[ "$current" == 'HEAD' ]]; then
    kv 'Branch' '(detached HEAD)'
  else
    kv 'Branch' "$(paint "$C_BOLD" "$current")"
  fi

  if [[ "$whole" == "false" ]]; then
    kv 'Base' "${base}${fork:+ (forked at ${fork})}"
  fi

  if (( total == 0 )); then
    printf '\n'
    if [[ "$whole" == "true" ]]; then
      muted 'No commits yet.'
    elif [[ "$current" == "$base" ]]; then
      muted "No commits: you are on ${base}."
    else
      muted "No commits: ${current} is level with ${base}."
    fi
    printf '\n'
    return 0
  fi

  local when count_text
  when=$(git log -1 --format='%ar' "$range" 2>/dev/null) || when=''
  count_text="$shown"
  if (( shown < total )); then
    count_text="${shown} of ${total}"
  fi
  if [[ -n "$when" ]]; then
    count_text="${count_text} (last ${when})"
  fi
  kv 'Commits' "$count_text"

  local -a authors=()
  local a joined=''
  # Always name a limit: bash 3.2 under `set -u` treats "${arr[@]}" on an
  # empty array as unbound, and -n "$total" is a no-op anyway.
  local -a author_args=()
  author_args=(-n "$shown")
  while IFS= read -r a; do
    if [[ -n "$a" ]]; then
      authors[${#authors[@]}]="$a"
    fi
  done < <(git log "${author_args[@]}" --format='%aN' "$range" 2>/dev/null | sort -u)

  if (( ${#authors[@]} == 1 )); then
    kv 'Author' "${authors[0]}"
  elif (( ${#authors[@]} > 1 )); then
    for (( i = 0; i < ${#authors[@]}; i++ )); do
      joined+="${joined:+, }${authors[$i]}"
    done
    kv 'Authors' "$joined"
  fi

  if [[ "$whole" == "false" ]]; then
    local stat
    stat=$(git diff --shortstat "$mb"..HEAD 2>/dev/null) || stat=''
    if [[ -n "$stat" ]]; then
      kv 'Diff' "$stat"
    fi
  fi

  printf '\n'

  local fmt='%x1e%h%x1f%ad%x1f%ar%x1f%an%x1f%ae%x1f%s%x1f%p'
  if [[ "$LOG_WANT_BODY" == "true" ]]; then
    fmt+='%n%b'
  fi

  local -a log_args=("--format=${fmt}" --date=short -M)
  if (( shown < total )); then
    log_args+=(-n "$shown")
  fi
  if [[ "$LOG_STAT" == "true" ]]; then
    log_args+=(--raw --numstat)
  else
    log_args+=(--name-status)
  fi

  local line entry head rest
  LOG_PRINTED=false
  _log_reset

  while IFS= read -r line; do
    case "$line" in
      $'\x1e'*)
        _log_emit
        _log_reset
        _log_header "${line#$'\x1e'}"
        ;;
      :[0-7]*$'\t'*)
        head="${line%%$'\t'*}"
        _log_file "${head##* }" "${line#*$'\t'}"
        ;;
      [0-9-]*$'\t'[0-9-]*$'\t'*)
        rest="${line#*$'\t'}"
        entry="${line%%$'\t'*}"$'\x1f'"${rest%%$'\t'*}"
        LOG_NUM[${#LOG_NUM[@]}]="$entry"
        ;;
      [A-Z]*$'\t'*)
        _log_file "${line%%$'\t'*}" "${line#*$'\t'}"
        ;;
      *)
        LOG_TEXT[${#LOG_TEXT[@]}]="$line"
        ;;
    esac
  done < <(git log "${log_args[@]}" "$range" 2>/dev/null || true)

  _log_emit

  if (( shown < total )); then
    printf '\n'
    muted "$(( total - shown )) more $(_plural "$(( total - shown ))" commit commits), not shown — raise -n to see them."
  fi

  printf '\n'
}

# ── g contributors ──────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-commit-summary, which listed the
# distinct author strings on remote branches for the last N months: macOS-only
# `date -v`, a whole log walk per ref, and the same person repeated once for
# every spelling of their identity. Here one `git log` pass feeds an awk tally
# keyed by email, so identities collapse and each person gets a row.

CON_SINCE=''
CON_TOP=0
CON_ALL=false

# _con_when ARG — Nd/Nw/Nm/Ny become git's own words; a plain ISO date is handed
# over as it stands. Anything else is refused, because git reads an unparseable
# --since as "now" and the result looks like a repository with no history.
_con_when() {
  local v="$1" n unit

  n="${v%?}"
  unit="${v: -1}"
  if [[ "$n" =~ ^[0-9]+$ ]]; then
    case "$unit" in
      d) printf '%s days ago\n' "$n";   return 0 ;;
      w) printf '%s weeks ago\n' "$n";  return 0 ;;
      m) printf '%s months ago\n' "$n"; return 0 ;;
      y) printf '%s years ago\n' "$n";  return 0 ;;
    esac
  fi
  if [[ "$v" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    printf '%s\n' "$v"
    return 0
  fi
  return 1
}

con_usage() {
  section "g contributors — who has written this repository"

  cat <<'EOF'
Usage:
  g contributors [options]
  g who [options]

`g who` is the same command, for when the word comes to mind first.

Tallies every commit by author across the whole history and lists the people by
number of commits, with the date of their first and last one.

People are grouped by email, so one person spelled three different ways is one
row showing the name they used most — and .mailmap is honoured, so you can fix
the rest by writing one.

Options:
  -s, --since WHEN   Only commits since WHEN: 30d, 6w, 18m, 2y or 2024-01-01
  -n, --top N        Show only the N most prolific contributors
  -a, --all          Walk every reference, not just HEAD
  -h, --help         Show this help
EOF

  printf '\n'
}

cmd_contributors() {
  CON_SINCE=''
  CON_TOP=0
  CON_ALL=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        con_usage
        return 0
        ;;
      -s|--since)
        if (( $# < 2 )); then
          die 'usage: g contributors [-n N] [-s WHEN] [--all]'
        fi
        CON_SINCE="$2"
        shift 2
        ;;
      --since=*)
        CON_SINCE="${1#*=}"
        shift
        ;;
      -n|--top)
        if (( $# < 2 )); then
          die 'usage: g contributors [-n N] [-s WHEN] [--all]'
        fi
        CON_TOP="$2"
        shift 2
        ;;
      --top=*)
        CON_TOP="${1#*=}"
        shift
        ;;
      -a|--all)
        CON_ALL=true
        shift
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        die 'usage: g contributors [-n N] [-s WHEN] [--all]'
        ;;
    esac
  done

  case "$CON_TOP" in
    ''|*[!0-9]*) die "not a number of contributors: ${CON_TOP}" ;;
  esac

  require_repo

  if ! git rev-parse --verify --quiet HEAD >/dev/null; then
    die 'no commits yet — there is no one to count'
  fi

  local when_git=''
  if [[ -n "$CON_SINCE" ]]; then
    when_git=$(_con_when "$CON_SINCE") ||
      die "not a duration or a date: ${CON_SINCE} (try 18m, 2y or 2024-01-01)"
  fi

  local -a log_args=(--format='%aE%x09%aN%x09%ad' --date=short)
  if [[ "$CON_ALL" == "true" ]]; then
    log_args+=(--all)
  fi
  if [[ -n "$when_git" ]]; then
    log_args+=(--since="$when_git")
  fi

  local rows
  rows=$(git log "${log_args[@]}" HEAD 2>/dev/null | awk -F'\t' '
    NF >= 3 {
      email = $1
      name = $2
      day = $3

      if (!(email in commits)) {
        commits[email] = 0
        first[email] = day
        last[email] = day
      }
      commits[email]++
      if (day < first[email]) first[email] = day
      if (day > last[email]) last[email] = day

      key = email SUBSEP name
      seen[key]++
      if (seen[key] > best[email] ||
          (seen[key] == best[email] && length(name) > length(bestname[email]))) {
        best[email] = seen[key]
        bestname[email] = name
      }
    }
    END {
      for (email in commits) {
        printf "%s\t%s\t%d\t%s\t%s\n",
          bestname[email], email, commits[email], first[email], last[email]
      }
    }
  ' | sort -t $'\t' -k3,3nr -k1,1f -k2,2)

  if [[ -z "$rows" ]]; then
    section 'Contributors'
    printf '\n'
    muted 'No commits in that range.'
    printf '\n'
    return 0
  fi

  local name email count first last
  local people=0 shown=0 total=0 newest=''

  section 'Contributors'

  table_begin
  table_add 'AUTHOR' "$(printf '%7s' 'COMMITS')" 'FIRST' 'LAST' 'EMAIL'
  while IFS=$'\t' read -r name email count first last; do
    if [[ -z "$email" ]]; then
      continue
    fi
    people=$(( people + 1 ))
    total=$(( total + count ))
    if [[ -z "$newest" || "$last" > "$newest" ]]; then
      newest="$last"
    fi
    if (( CON_TOP > 0 && shown >= CON_TOP )); then
      continue
    fi
    shown=$(( shown + 1 ))
    if (( shown == 1 )); then
      table_add_styled "$C_BOLD" \
        "$name" "$(printf '%7d' "$count")" "$first" "$last" "$email"
    else
      table_add "$name" "$(printf '%7d' "$count")" "$first" "$last" "$email"
    fi
  done <<<"$rows"
  table_flush

  printf '\n'
  if [[ "$CON_ALL" == "true" ]]; then
    kv 'History' 'every reference'
  else
    kv 'History' 'HEAD'
  fi
  if [[ -n "$CON_SINCE" ]]; then
    kv 'Since' "$CON_SINCE"
  fi
  if (( CON_TOP > 0 && shown < people )); then
    kv 'Contributors' "${shown} of ${people}"
  else
    kv 'Contributors' "$people"
  fi
  kv 'Commits' "${total} (last ${newest})"
  printf '\n'
}

# ── g grep ──────────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-grep-all, reshaped around the
# two ways it gets used: inside a repository it is plain `git grep`; outside it
# searches every repository in an index kept in a dotfile.
#
# The index is a list of absolute paths with a `# root:` header, and its age is
# its mtime — no second metadata file to fall out of step. Each hit is prefixed
# with the repository path, so a result line is still a path you can open from
# where you are standing.

GREP_CACHE_TTL=86400
GREP_MAX_DEPTH=10
GREP_CACHE_NAME='.g-repos'
GREP_REPOS=()
GREP_ROOT=''
GREP_BUILT=''

# The index belongs to the directory it sits in and lists the repositories
# under that directory, so it is found the way .git and .editorconfig are: the
# nearest ancestor wins, and if there is none it is created where you are.
_grep_cache_path() {
  local dir

  if [[ -n "${G_REPOS_FILE-}" ]]; then
    printf '%s\n' "$G_REPOS_FILE"
    return 0
  fi

  dir=$(pwd -P)
  while true; do
    if [[ -f "$dir/$GREP_CACHE_NAME" ]]; then
      printf '%s\n' "$dir/$GREP_CACHE_NAME"
      return 0
    fi
    if [[ "$dir" == '/' ]]; then
      break
    fi
    dir=$(dirname "$dir")
  done

  printf '%s/%s\n' "$(pwd -P)" "$GREP_CACHE_NAME"
}

_grep_mtime() {
  local m=''
  m=$(stat -f '%m' "$1" 2>/dev/null) || m=$(stat -c '%Y' "$1" 2>/dev/null) || m=''
  printf '%s\n' "$m"
}

# _grep_age_seconds DURATION — 30m, 12h, 7d, or plain seconds.
_grep_age_seconds() {
  local v="$1" n=''
  case "$v" in
    *d) n="${v%d}" ;;
    *h) n="${v%h}" ;;
    *m) n="${v%m}" ;;
    *s) n="${v%s}" ;;
    *)  n="$v" ;;
  esac
  if [[ ! "$n" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  case "$v" in
    *d) printf '%s\n' $(( n * 86400 )) ;;
    *h) printf '%s\n' $(( n * 3600 )) ;;
    *m) printf '%s\n' $(( n * 60 )) ;;
    *)  printf '%s\n' "$n" ;;
  esac
}

_grep_index_stale() {
  local cache="$1" ttl="$2" mtime now
  if [[ ! -f "$cache" ]]; then
    return 0
  fi
  mtime=$(_grep_mtime "$cache")
  if [[ -z "$mtime" ]]; then
    return 0
  fi
  if (( ttl == 0 )); then
    return 0
  fi
  now=$(date +%s)
  (( now - mtime > ttl ))
}

_grep_build_index() {
  local root="$1" cache="$2" tmp count cache_dir

  if [[ ! -d "$root" ]]; then
    die "not a directory: ${root}"
  fi

  # Physical paths: find reports what it was given, and relpath works from
  # `pwd -P`, so an unresolved /tmp against /private/tmp would match nothing.
  root=$(cd "$root" && pwd -P)

  cache_dir=$(dirname "$cache")
  if [[ ! -d "$cache_dir" ]]; then
    mkdir -p "$cache_dir" || die "cannot create ${cache_dir}"
  fi

  info "indexing repositories under ${root}, up to ${GREP_MAX_DEPTH} levels deep"

  tmp="${cache}.$$"
  if ! {
    printf '# root: %s\n' "$root"
    printf '# built: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    find "$root" -maxdepth "$GREP_MAX_DEPTH" -name .git -prune -print 2>/dev/null |
      while IFS= read -r g; do
        dirname "$g"
      done | sort
  } >"$tmp"; then
    rm -f "$tmp"
    die "could not write the index"
  fi

  mv "$tmp" "$cache" || {
    rm -f "$tmp"
    die "cannot write ${cache}"
  }

  count=$(grep -c -v '^#' "$cache" || true)
  info "found $(_plural "$count" '1 repository' "${count} repositories"), cached in ${cache}"
}

_grep_load_index() {
  local line
  GREP_REPOS=()
  GREP_ROOT=''
  GREP_BUILT=''
  while IFS= read -r line; do
    case "$line" in
      '# root: '*)  GREP_ROOT="${line#\# root: }" ;;
      '# built: '*) GREP_BUILT="${line#\# built: }" ;;
      ''|'#'*)      continue ;;
      *)
        if [[ -d "$line" ]]; then
          GREP_REPOS[${#GREP_REPOS[@]}]="$line"
        fi
        ;;
    esac
  done <"$1"
}

_grep_has_colour_flag() {
  local a
  for a in "$@"; do
    case "$a" in
      --color|--color=*|--no-color) return 0 ;;
    esac
  done
  return 1
}

grep_usage() {
  section "g grep — search one repository, or all of them"

  cat <<'EOF'
Usage:
  g grep [git-grep-options] PATTERN [--] [PATHSPEC...]
  g grep --refresh [options] PATTERN   rebuild the index, then search
  g grep --list                        show the indexed repositories

Inside a repository this is `git grep`, with every option passed straight
through, so -i, -n, -l, -w, -E and the rest behave exactly as you expect and
colours are git's own.

Outside a repository it searches every repository in the index, printing the
repository and its branch above each block of hits, and prefixing every hit
with the repository path so the result can be opened from here.

Options:
  --refresh           Rebuild the index before searching
  --max-age WHEN      Rebuild if the index is older than WHEN (30m, 12h, 7d,
                      or seconds). Default 1d
  --root DIR          Use DIR's index (DIR/.g-repos), building it if needed
  --all               Search every indexed repository even when inside one
  --list              Print the indexed repositories and exit
  --help              Show this help

Environment:
  G_REPOS_FILE        Use this index file instead of ./.g-repos

The index is `.g-repos` in the directory it describes, found by walking up from
where you are — so the one in ~/github covers every repository under ~/github,
from whatever subdirectory you run in. It is a plain list of paths, one per
line, so it can be edited by hand.
EOF

  printf '\n'
}

cmd_grep() {
  local refresh=false list_only=false all=false max_age="$GREP_CACHE_TTL" root=''
  local -a grep_args=()
  local -a search_args=()
  local in_repo=false cache scan_root

  while (( $# )); do
    case "$1" in
      --help)
        grep_usage
        return 0
        ;;
      --refresh)  refresh=true;   shift ;;
      --list)     list_only=true; shift ;;
      --all)      all=true;       shift ;;
      --root)
        if [[ -z "${2-}" ]]; then
          die '--root needs a directory'
        fi
        root="$2"
        shift 2
        ;;
      --root=*)
        root="${1#*=}"
        shift
        ;;
      --max-age)
        if [[ -z "${2-}" ]]; then
          die '--max-age needs a duration, for example 12h or 7d'
        fi
        max_age=$(_grep_age_seconds "$2") || die "not a duration: $2"
        shift 2
        ;;
      --max-age=*)
        max_age=$(_grep_age_seconds "${1#*=}") || die "not a duration: ${1#*=}"
        shift
        ;;
      --)
        shift
        while (( $# )); do
          grep_args[${#grep_args[@]}]="$1"
          shift
        done
        ;;
      *)
        grep_args[${#grep_args[@]}]="$1"
        shift
        ;;
    esac
  done

  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    in_repo=true
  fi

  # The common case: inside a repository, nothing of ours to do.
  if [[ "$in_repo" == "true" && "$refresh" == "false" && "$list_only" == "false" &&
    "$all" == "false" && -z "$root" ]]; then
    if (( ${#grep_args[@]} )); then
      exec git grep "${grep_args[@]}"
    fi
    exec git grep
  fi

  # The index describes the directory it lives in: an index at ~/github/.g-repos
  # covers ~/github, whichever subdirectory you are standing in when you use it.
  if [[ -n "$root" ]]; then
    if [[ ! -d "$root" ]]; then
      die "not a directory: ${root}"
    fi
    root=$(cd "$root" && pwd -P)
    cache="${root}/${GREP_CACHE_NAME}"
    scan_root="$root"
  else
    cache=$(_grep_cache_path)
    if [[ -n "${G_REPOS_FILE-}" ]]; then
      scan_root=$(pwd -P)
    else
      scan_root=$(dirname "$cache")
    fi
  fi

  # --root names the tree to index, so it always rebuilds.
  if [[ "$refresh" == "true" || -n "$root" ]] ||
    _grep_index_stale "$cache" "$max_age"; then
    _grep_build_index "$scan_root" "$cache"
  fi

  _grep_load_index "$cache"

  local n=${#GREP_REPOS[@]}
  if (( n == 0 )); then
    info "no repositories in ${cache}"
    printf '\n'
    return 1
  fi

  if [[ "$list_only" == "true" ]]; then
    local i rp
    section 'Indexed repositories'
    kv 'Index' "$cache"
    if [[ -n "$GREP_ROOT" ]]; then
      kv 'Root' "$GREP_ROOT"
    fi
    if [[ -n "$GREP_BUILT" ]]; then
      kv 'Built' "$GREP_BUILT"
    fi
    kv 'Repositories' "$n"
    printf '\n'
    for (( i = 0; i < n; i++ )); do
      relpath_into rp "${GREP_REPOS[$i]}"
      item "$C_DIM" '-' "$rp"
    done
    printf '\n'
    return 0
  fi

  if (( ${#grep_args[@]} == 0 )); then
    die 'usage: g grep [options] PATTERN'
  fi

  if (( G_COLOR )) && ! _grep_has_colour_flag "${grep_args[@]}"; then
    search_args[${#search_args[@]}]='--color=always'
  fi
  local k
  for (( k = 0; k < ${#grep_args[@]}; k++ )); do
    search_args[${#search_args[@]}]="${grep_args[$k]}"
  done

  info "searching ${n} $(_plural "$n" 'repository' 'repositories')"

  local i repo rel branch out rc line total=0 hit_repos=0
  for (( i = 0; i < n; i++ )); do
    repo="${GREP_REPOS[$i]}"
    rc=0
    out=$(git -C "$repo" grep "${search_args[@]}" 2>/dev/null) || rc=$?
    if (( rc != 0 )) || [[ -z "$out" ]]; then
      continue
    fi

    relpath_into rel "$repo"
    branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null) || branch='?'
    printf '\n%s%s%s %s(%s)%s\n' "$C_BOLD" "$rel" "$C_RESET" "$C_DIM" "$branch" "$C_RESET"
    while IFS= read -r line; do
      printf '%s/%s\n' "$rel" "$line"
    done <<<"$out"

    while IFS= read -r line; do
      total=$(( total + 1 ))
    done <<<"$out"
    hit_repos=$(( hit_repos + 1 ))
  done

  printf '\n'
  if (( total == 0 )); then
    muted "No matches in $(_plural "$n" '1 repository' "${n} repositories")."
    printf '\n'
    return 1
  fi
  muted "${total} $(_plural "$total" match matches) in ${hit_repos} of $(_plural "$n" '1 repository' "${n} repositories")."
  printf '\n'
}

# ── repo cache ──────────────────────────────────────────────────────────────
# Every run of g from inside a repository records it, so `g repos` can list the
# places this tool has been used. The cache is a plain sorted-on-read list of
# absolute paths; writing it is best effort and never speaks.

_cache_dir() {
  if [[ -n "${G_CACHE_DIR-}" ]]; then
    printf '%s\n' "$G_CACHE_DIR"
    return 0
  fi
  printf '%s/g\n' "${XDG_CACHE_HOME:-${HOME:?HOME is not set}/.cache}"
}

_repos_cache_file() {
  printf '%s/repos\n' "$(_cache_dir)"
}

# Record the repository this command is running in. Silent, and never fatal:
# a read-only HOME must not stop `g wt` from working.
_cache_current_repo() {
  local top cache

  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
  if [[ -z "$top" ]]; then
    return 0
  fi
  # One repository, one spelling: on macOS /tmp and /private/tmp are the same
  # directory, and the cache should not hold the same checkout twice.
  top=$(cd "$top" 2>/dev/null && pwd -P) || return 0

  cache=$(_repos_cache_file)
  if [[ -f "$cache" ]] && grep -qxF -e "$top" "$cache" 2>/dev/null; then
    return 0
  fi

  if [[ ! -d "$(_cache_dir)" ]]; then
    mkdir -p "$(_cache_dir)" 2>/dev/null || return 0
  fi
  printf '%s\n' "$top" >>"$cache" 2>/dev/null || return 0
  return 0
}

# Read paths on stdin and emit "name<TAB>path", so the table can be sorted by
# the name it shows rather than by the path behind it.
_repos_named() {
  local path name
  while IFS= read -r path; do
    if [[ -z "$path" ]]; then
      continue
    fi
    name="${path##*/}"
    printf '%s\t%s\n' "$name" "$path"
  done
}

# Forget every cached repository. Nothing here is worth a confirmation: the list
# exists to be rebuilt as you work, so clearing it loses nothing but the record.
_repos_clear() {
  local cache cleared=0
  cache=$(_repos_cache_file)

  if [[ -f "$cache" ]]; then
    cleared=$(grep -c '^.' "$cache" 2>/dev/null) || cleared=0
  fi

  if (( cleared == 0 )); then
    rm -f "$cache" 2>/dev/null || true
    section 'Repo cache'
    printf '\n'
    muted 'Nothing cached yet — run a g command inside a repository.'
    printf '\n'
    return 0
  fi

  if ! rm -f "$cache" 2>/dev/null; then
    die "could not remove ${cache}"
  fi

  section 'Repo cache'
  printf '\n'
  step "Cleared $(_plural "$cleared" '1 repository' "${cleared} repositories")"
  printf '\n'
  kv 'Cache' "$cache"
  printf '\n'
  muted 'The list fills itself in again as you use g.'
  printf '\n'
}

repos_usage() {
  section "g repos — where g has been used"

  cat <<'EOF'
Usage:
  g repos [PATTERN]
  g repos --clear

Lists the repositories g has been run in. Every g command run from inside a
repository records it, so the list builds itself as you work.

PATTERN is matched against the whole path, ignoring case, so both `g repos fin`
and `g repos pftylr/fin` work.

--clear forgets every cached entry. The list fills itself in again as you use
g, so nothing is lost and no confirmation is asked for.

Cached entries whose directory has gone are shown as `missing` rather than
dropped, in case the path is on an unmounted volume.

Environment:
  G_CACHE_DIR         Where the cache lives; default ~/.cache/g
                      (XDG_CACHE_HOME is honoured)
EOF

  printf '\n'
}

cmd_repos() {
  local pattern=''
  local clear=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        repos_usage
        return 0
        ;;
      --clear)
        if [[ -n "$pattern" ]]; then
          die 'usage: g repos [--clear] [PATTERN]'
        fi
        clear=true
        shift
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ -n "$pattern" || "$clear" == true ]]; then
          die 'usage: g repos [--clear] [PATTERN]'
        fi
        pattern="$1"
        shift
        ;;
    esac
  done

  if [[ "$clear" == true ]]; then
    _repos_clear
    return 0
  fi

  local cache
  cache=$(_repos_cache_file)

  if [[ ! -f "$cache" ]]; then
    info 'no repositories cached yet — run a g command inside one'
    printf '\n'
    return 0
  fi

  local total
  total=$(wc -l <"$cache" | tr -d ' ')

  local line name
  local -a repos=()
  while IFS=$'\t' read -r name line; do
    if [[ -n "$line" ]]; then
      repos[${#repos[@]}]="$line"
    fi
  done < <(
    if [[ -n "$pattern" ]]; then
      grep -iF -e "$pattern" "$cache" 2>/dev/null
    else
      cat "$cache" 2>/dev/null
    fi |
      _repos_named | sort -f
  )

  local current=''
  current=$(git rev-parse --show-toplevel 2>/dev/null) || current=''

  section 'Repositories'

  local n=${#repos[@]}
  if (( n == 0 )); then
    printf '\n'
    muted "No repository matches '${pattern}'."
    printf '\n'
    return 0
  fi

  local i note style missing=0
  table_begin
  table_add 'REPO' 'PATH' 'NOTE'
  for (( i = 0; i < n; i++ )); do
    line="${repos[$i]}"
    name="${line##*/}"
    note=''
    style=''

    if [[ ! -d "$line" ]]; then
      note='missing'
      style="$C_RED"
      missing=$(( missing + 1 ))
    fi
    if [[ -n "$current" && "$line" == "$current" ]]; then
      note="${note:+$note, }current"
      style="$C_CYAN"
    fi

    table_add_styled "$style" "$name" "$line" "$note"
  done
  table_flush

  printf '\n'
  if [[ -n "$pattern" ]]; then
    kv 'Matching' "$n of $(_plural "$total" '1 repository' "${total} repositories")"
  else
    kv 'Repositories' "$n"
  fi
  if (( missing > 0 )); then
    kv 'Missing' "$missing"
  fi
  printf '\n'
}

# ── g sync ──────────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-push-changes, which committed a
# whole directory under a timestamp, pulled origin/main and pushed, without
# looking at the repository first and without checking that any step worked.
# Here the repositories are named from the cache g repos keeps — every one that
# answers to the name, since the same project is often checked out twice — and
# each is reported on and confirmed before anything is touched. Unlike the
# original, only tracked files are committed: untracked ones are reported and
# left where they are.

SYNC_YES=false
SYNC_DRY_RUN=false
SYNC_MESSAGE=''

SYNC_PATH='' SYNC_NAME='' SYNC_BRANCH='' SYNC_UPSTREAM='' SYNC_REMOTE=''
SYNC_STATE='' SYNC_WHY='' SYNC_PLAN='' SYNC_DETAIL=''
SYNC_BEHIND=0 SYNC_AHEAD=0 SYNC_CHANGED=0 SYNC_UNTRACKED=0
SYNC_CHANGES=()

# _sync_targets WANT — every cached repository answering to that name, one path
# per line. A path suffix is accepted when a bare name will not do.
_sync_targets() {
  local want="$1" cache path name
  local -a by_name=()
  local -a by_path=()
  local -a found=()

  cache=$(_repos_cache_file)
  if [[ ! -f "$cache" ]]; then
    die 'no repositories cached yet — run a g command inside one first'
  fi

  while IFS= read -r path; do
    if [[ -z "$path" ]]; then
      continue
    fi
    name="${path##*/}"
    if [[ "$name" == "$want" ]]; then
      by_name[${#by_name[@]}]="$path"
    fi
    if [[ "$path" == */"$want" ]]; then
      by_path[${#by_path[@]}]="$path"
    fi
  done <"$cache"

  if (( ${#by_name[@]} > 0 )); then
    found=("${by_name[@]}")
  elif (( ${#by_path[@]} > 0 )); then
    found=("${by_path[@]}")
  fi

  if (( ${#found[@]} == 0 )); then
    die "no cached repository named '${want}'; 'g repos ${want}' lists what is close"
  fi

  printf '%s\n' "${found[@]}" | sort -u
}

# _sync_operation GITDIR — the git operation in progress, if any.
_sync_operation() {
  local gitdir="$1"

  if [[ -z "$gitdir" ]]; then
    return 0
  fi
  if [[ -f "$gitdir/MERGE_HEAD" ]]; then
    printf 'merge in progress'
  elif [[ -d "$gitdir/rebase-merge" || -d "$gitdir/rebase-apply" ]]; then
    printf 'rebase in progress'
  elif [[ -f "$gitdir/CHERRY_PICK_HEAD" ]]; then
    printf 'cherry-pick in progress'
  elif [[ -f "$gitdir/REVERT_HEAD" ]]; then
    printf 'revert in progress'
  elif [[ -f "$gitdir/BISECT_LOG" ]]; then
    printf 'bisect in progress'
  fi
}

# _sync_probe DIR — read one repository into the SYNC_* globals, leaving SYNC_WHY
# set when it cannot be synced. Changes directory into it, which the act step
# then relies on.
_sync_probe() {
  local dir="$1" counts out gitdir

  SYNC_PATH="$dir"
  SYNC_NAME="${dir##*/}"
  SYNC_BRANCH='' SYNC_UPSTREAM='' SYNC_REMOTE='' SYNC_STATE=''
  SYNC_WHY='' SYNC_PLAN='' SYNC_DETAIL=''
  SYNC_BEHIND=0 SYNC_AHEAD=0 SYNC_CHANGED=0 SYNC_UNTRACKED=0
  SYNC_CHANGES=()

  if [[ ! -d "$dir" ]]; then
    SYNC_WHY="it has gone from the disk"
    return 1
  fi
  if ! cd "$dir" 2>/dev/null; then
    SYNC_WHY="cannot enter it"
    return 1
  fi
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    SYNC_WHY="it is no longer a git repository"
    return 1
  fi

  SYNC_BRANCH=$(git symbolic-ref --quiet --short HEAD 2>/dev/null) ||
    SYNC_BRANCH=''
  if [[ -z "$SYNC_BRANCH" ]]; then
    SYNC_WHY="HEAD is detached; check out a branch first"
    return 1
  fi

  SYNC_UPSTREAM=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) ||
    SYNC_UPSTREAM=''
  if [[ -n "$SYNC_UPSTREAM" ]]; then
    SYNC_REMOTE="${SYNC_UPSTREAM%%/*}"
  elif git remote 2>/dev/null | grep -qx origin; then
    SYNC_REMOTE='origin'
  else
    SYNC_REMOTE=$(git remote 2>/dev/null | head -1) || SYNC_REMOTE=''
  fi
  if [[ -z "$SYNC_REMOTE" ]]; then
    SYNC_WHY="it has no remote to sync with"
    return 1
  fi

  gitdir=$(git rev-parse --absolute-git-dir 2>/dev/null) || gitdir=''
  SYNC_STATE=$(_sync_operation "$gitdir")

  # The remote refs on disk are as old as the last fetch, so distance measured
  # without one is a lie. Fetching is read-only, so it can happen before the
  # question.
  if ! out=$(git fetch --quiet "$SYNC_REMOTE" 2>&1); then
    SYNC_DETAIL="$out"
    SYNC_WHY="cannot reach ${SYNC_REMOTE}"
    return 1
  fi

  if [[ -n "$SYNC_UPSTREAM" ]]; then
    counts=$(git rev-list --left-right --count "${SYNC_UPSTREAM}...HEAD" 2>/dev/null) ||
      counts=''
    if [[ -n "$counts" ]]; then
      SYNC_BEHIND="${counts%%[[:space:]]*}"
      SYNC_AHEAD="${counts##*[[:space:]]}"
    fi
  else
    SYNC_AHEAD=$(git rev-list --count HEAD --not --remotes 2>/dev/null) || SYNC_AHEAD=0
  fi

  local line
  while IFS= read -r line; do
    if [[ -z "$line" ]]; then
      continue
    fi
    case "${line:0:2}" in
      '??') SYNC_UNTRACKED=$(( SYNC_UNTRACKED + 1 )) ;;
      *)    SYNC_CHANGED=$(( SYNC_CHANGED + 1 )) ;;
    esac
    SYNC_CHANGES[${#SYNC_CHANGES[@]}]="${line:0:2}"$'\x1f'"${line:3}"
  done < <(git status --porcelain 2>/dev/null || true)

  if [[ -n "$SYNC_STATE" ]]; then
    SYNC_WHY="a ${SYNC_STATE} — finish or abort it before syncing"
    return 1
  fi

  return 0
}

# _sync_plan — what a sync of the probed repository would do, in words.
_sync_plan() {
  local where="${SYNC_REMOTE}/${SYNC_BRANCH}" total i p
  local -a parts=()

  SYNC_PLAN=''
  total=$SYNC_CHANGED

  if (( total > 0 )); then
    parts[${#parts[@]}]="commit ${total} $(_plural "$total" file files)"
  fi
  if (( SYNC_BEHIND > 0 )); then
    parts[${#parts[@]}]="update from ${SYNC_UPSTREAM}"
  fi
  # Committing anything means there will be something to push, even though the
  # distance measured a moment ago said otherwise.
  if (( SYNC_AHEAD > 0 )) || (( total > 0 )) || [[ -z "$SYNC_UPSTREAM" ]]; then
    parts[${#parts[@]}]="push to ${where}"
  fi

  if (( ${#parts[@]} == 0 )); then
    return 0
  fi

  for (( i = 0; i < ${#parts[@]}; i++ )); do
    p="${parts[$i]}"
    if (( i == 0 )); then
      SYNC_PLAN="$p"
    elif (( i == ${#parts[@]} - 1 )); then
      SYNC_PLAN+=" and ${p}"
    else
      SYNC_PLAN+=", ${p}"
    fi
  done
}

# _sync_item ENTRY — print one porcelain entry as a coloured item.
_sync_item() {
  local entry="$1" code file colour marker

  code="${entry%%$'\x1f'*}"
  file="${entry#*$'\x1f'}"

  colour="$C_YELLOW"
  marker='M'
  case "$code" in
    '??') marker='?'; colour="$C_CYAN" ;;
    *A*)  marker='A'; colour="$C_GREEN" ;;
    *D*)  marker='D'; colour="$C_RED" ;;
    *R*)  marker='R'; colour="$C_CYAN" ;;
  esac

  item "$colour" "$marker" "$file"
}

# _sync_report — print the probed repository as a block.
_sync_report() {
  section "Sync ${SYNC_NAME}"

  kv 'Path' "$SYNC_PATH"
  if [[ -n "$SYNC_BRANCH" ]]; then
    kv 'Branch' "$SYNC_BRANCH"
  fi
  if [[ -n "$SYNC_REMOTE" ]]; then
    if [[ -n "$SYNC_WHY" && "$SYNC_WHY" == "cannot reach "* ]]; then
      kv 'Remote' "$(paint "$C_RED" "${SYNC_REMOTE} (unreachable)")"
    else
      kv 'Remote' "$SYNC_REMOTE"
    fi
  fi

  if [[ -n "$SYNC_UPSTREAM" ]]; then
    local distance='in sync'
    if (( SYNC_BEHIND > 0 && SYNC_AHEAD > 0 )); then
      distance="${SYNC_BEHIND} behind, ${SYNC_AHEAD} ahead"
    elif (( SYNC_BEHIND > 0 )); then
      distance="${SYNC_BEHIND} behind"
    elif (( SYNC_AHEAD > 0 )); then
      distance="${SYNC_AHEAD} ahead"
    fi
    kv 'Upstream' "${SYNC_UPSTREAM} (${distance})"
  elif [[ -n "$SYNC_BRANCH" && -n "$SYNC_REMOTE" ]]; then
    kv 'Upstream' "none — will push to ${SYNC_REMOTE}/${SYNC_BRANCH} and set it"
  fi

  if [[ -n "$SYNC_BRANCH" ]]; then
    local tree='clean'
    if (( SYNC_CHANGED + SYNC_UNTRACKED > 0 )); then
      tree=''
      if (( SYNC_CHANGED > 0 )); then
        tree="${SYNC_CHANGED} changed"
      fi
      if (( SYNC_UNTRACKED > 0 )); then
        tree="${tree:+${tree}, }${SYNC_UNTRACKED} untracked"
      fi
    fi
    kv 'Working tree' "$tree"
    kv 'State' "${SYNC_STATE:-clean}"
  fi

  if [[ -n "$SYNC_PLAN" ]]; then
    kv 'Plan' "$SYNC_PLAN"
  fi

  local i entry shown=0 limit=15

  if (( SYNC_CHANGED > 0 )); then
    printf '\n'
    muted 'Uncommitted'
    for (( i = 0; i < ${#SYNC_CHANGES[@]}; i++ )); do
      entry="${SYNC_CHANGES[$i]}"
      if [[ "${entry%%$'\x1f'*}" == '??' ]]; then
        continue
      fi
      if (( shown >= limit )); then
        break
      fi
      _sync_item "$entry"
      shown=$(( shown + 1 ))
    done
    if (( SYNC_CHANGED > limit )); then
      muted "  … $(( SYNC_CHANGED - limit )) more"
    fi
  fi

  if (( SYNC_UNTRACKED > 0 )); then
    printf '\n'
    muted 'Untracked (left alone)'
    shown=0
    for (( i = 0; i < ${#SYNC_CHANGES[@]}; i++ )); do
      entry="${SYNC_CHANGES[$i]}"
      if [[ "${entry%%$'\x1f'*}" != '??' ]]; then
        continue
      fi
      if (( shown >= limit )); then
        break
      fi
      _sync_item "$entry"
      shown=$(( shown + 1 ))
    done
    if (( SYNC_UNTRACKED > limit )); then
      muted "  … $(( SYNC_UNTRACKED - limit )) more"
    fi
  fi

  if [[ -n "$SYNC_WHY" ]]; then
    printf '\n'
    warn "${SYNC_WHY}"
    if [[ -n "$SYNC_DETAIL" ]]; then
      printf '%s\n' "$SYNC_DETAIL" | relay
    fi
  fi
}

# _sync_act LABEL — commit, update and push the probed repository. The caller has
# already confirmed; a failure here stops this repository, not the run.
_sync_act() {
  local label="$1" msg="$SYNC_MESSAGE" out='' to_push=0 publish=false failed=false
  local n=$SYNC_CHANGED
  local where="${SYNC_REMOTE}/${SYNC_BRANCH}"

  # Never commit into the middle of something, whatever the caller believed.
  if [[ -n "$SYNC_STATE" ]]; then
    err "${label}a ${SYNC_STATE}"
    return 1
  fi

  if [[ -z "$msg" ]]; then
    msg="Assisted sync with g at $(date '+%H:%M:%S on %d/%m/%Y')"
  fi

  if (( n > 0 )); then
    # -u, not -A: untracked files are the caller's to name, not ours to sweep up.
    if ! out=$(git add -u 2>&1); then
      err "${label}could not stage the changes"
      [[ -n "$out" ]] && printf '%s\n' "$out" | relay
      return 1
    fi
    if ! out=$(git commit -q -m "$msg" 2>&1); then
      err "${label}could not commit the changes"
      [[ -n "$out" ]] && printf '%s\n' "$out" | relay
      return 1
    fi
    step "${label}committed ${n} $(_plural "$n" file files)"
  fi

  if [[ -n "$SYNC_UPSTREAM" ]]; then
    if ! out=$(git pull --rebase --quiet 2>&1); then
      err "${label}could not update from ${SYNC_UPSTREAM}"
      [[ -n "$out" ]] && printf '%s\n' "$out" | relay
      return 1
    fi
    if (( SYNC_BEHIND > 0 )); then
      step "${label}updated from ${SYNC_UPSTREAM} (${SYNC_BEHIND} $(_plural "$SYNC_BEHIND" commit commits))"
    fi
  fi

  if [[ -n "$SYNC_UPSTREAM" ]]; then
    to_push=$(git rev-list --count "${SYNC_UPSTREAM}..HEAD" 2>/dev/null) || to_push=0
  else
    to_push=$(git rev-list --count HEAD --not --remotes 2>/dev/null) || to_push=0
    # A branch with no upstream gets published even when its commits are
    # already on the remote under another name — that is the point of naming it.
    publish=true
  fi

  if (( to_push > 0 )) || [[ "$publish" == "true" ]]; then
    if [[ -n "$SYNC_UPSTREAM" ]]; then
      if ! out=$(git push --quiet 2>&1); then
        failed=true
      fi
    else
      if ! out=$(git push --quiet --set-upstream "$SYNC_REMOTE" "$SYNC_BRANCH" 2>&1); then
        failed=true
      fi
    fi
    if [[ "$failed" == "true" ]]; then
      err "${label}could not push to ${where}"
      [[ -n "$out" ]] && printf '%s\n' "$out" | relay
      return 1
    fi
    if (( to_push > 0 )); then
      step "${label}pushed ${to_push} $(_plural "$to_push" commit commits) to ${where}"
    else
      step "${label}published ${SYNC_BRANCH} as ${where}"
    fi
  fi

  return 0
}

sync_usage() {
  section "g sync — commit, update and push cached repositories"

  cat <<'EOF'
Usage:
  g sync [options] NAME

Brings repositories into line: commits whatever is uncommitted, updates from the
upstream, and pushes. It works in them, not in yours.

NAME is a repository name exactly as g repos lists it, and every cached
repository answering to it is synced — the same project is often checked out
twice. A path suffix narrows it when the bare name is not enough (pftylr/g).

Before touching anything each repository is reported on: branch, distance from
its upstream, anything uncommitted, and any merge, rebase, cherry-pick, revert
or bisect in progress. Those are refused individually, and the rest carry on.

Options:
  -y, --yes          Don't ask before syncing
  -n, --dry-run      Report and stop
  -m, --message MSG  Commit message for what it commits
  -h, --help         Show this help

Only tracked files are committed: modifications and deletions are staged with
`git add -u`, and untracked files are listed but left where they are. (The
original swept everything in with `git add .`.) The default message names the
tool and the time — "Assisted sync with g at 19:04:46 on 27/10/2026" — and `-m`
replaces it. Updates are rebased onto the upstream rather than merged, so the
history stays linear.
EOF

  printf '\n'
}

cmd_sync() {
  SYNC_YES=false
  SYNC_DRY_RUN=false
  SYNC_MESSAGE=''
  local target=''

  while (( $# )); do
    case "$1" in
      -h|--help)
        sync_usage
        return 0
        ;;
      -y|--yes)
        SYNC_YES=true
        shift
        ;;
      -n|--dry-run)
        SYNC_DRY_RUN=true
        shift
        ;;
      -m|--message)
        if (( $# < 2 )); then
          die 'usage: g sync [-y] [-n] [-m MSG] NAME'
        fi
        SYNC_MESSAGE="$2"
        shift 2
        ;;
      --message=*)
        SYNC_MESSAGE="${1#*=}"
        shift
        ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ -n "$target" ]]; then
          die 'usage: g sync [-y] [-n] [-m MSG] NAME'
        fi
        target="$1"
        shift
        ;;
    esac
  done

  if [[ -z "$target" ]]; then
    die 'usage: g sync [-y] [-n] [-m MSG] NAME'
  fi

  local list
  list=$(_sync_targets "$target")

  local -a paths=()
  local p
  while IFS= read -r p; do
    if [[ -n "$p" ]]; then
      paths[${#paths[@]}]="$p"
    fi
  done <<<"$list"

  local -a todo_path=()
  local -a todo_name=()
  local -a todo_plan=()
  local i skipped=0

  for (( i = 0; i < ${#paths[@]}; i++ )); do
    if _sync_probe "${paths[$i]}"; then
      _sync_plan
      if [[ -n "$SYNC_PLAN" ]]; then
        todo_path[${#todo_path[@]}]="$SYNC_PATH"
        todo_name[${#todo_name[@]}]="$SYNC_NAME"
        todo_plan[${#todo_plan[@]}]="$SYNC_PLAN"
      fi
    else
      skipped=$(( skipped + 1 ))
    fi
    _sync_report
  done

  printf '\n'

  if [[ "$SYNC_DRY_RUN" == "true" ]]; then
    muted 'Dry run: nothing was changed.'
    printf '\n'
    return 0
  fi

  if (( ${#todo_path[@]} == 0 )); then
    muted 'Nothing to do.'
    printf '\n'
    if (( skipped > 0 )); then
      return 1
    fi
    return 0
  fi

  if [[ "$SYNC_YES" != "true" ]]; then
    local question=''
    if (( ${#todo_path[@]} == 1 )); then
      question="Sync ${todo_name[0]}: ${todo_plan[0]}?"
    elif (( ${#todo_path[@]} == 2 )); then
      question='Sync both repositories?'
    else
      question="Sync all ${#todo_path[@]} repositories?"
    fi

    if ! have_tty; then
      die 'no terminal is available to confirm; pass -y to proceed'
    fi
    if ! ask_yes_no "$question"; then
      printf '\n' >&2
      die 'aborted'
    fi
    printf '\n'
  fi

  local failed=0 label=''
  for (( i = 0; i < ${#todo_path[@]}; i++ )); do
    # Label the steps whenever more than one repository was named, even if only
    # one of them turned out to have anything to do.
    if (( ${#paths[@]} > 1 )); then
      printf '\n'
      muted "${todo_path[$i]}"
      label="${todo_name[$i]}: "
    fi
    if ! _sync_probe "${todo_path[$i]}"; then
      err "${label}${SYNC_WHY}"
      failed=$(( failed + 1 ))
      continue
    fi
    if ! _sync_act "$label"; then
      failed=$(( failed + 1 ))
    fi
  done

  printf '\n'

  if (( skipped > 0 || failed > 0 )); then
    local missed=$(( skipped + failed ))
    err "${missed} of ${#paths[@]} $(_plural "${#paths[@]}" repository repositories) $(_plural "$missed" was were) not synced"
    printf '\n' >&2
    return 1
  fi
}

# ── Commands ────────────────────────────────────────────────────────────────

cmd_version() {
  printf '%s %s\n' "$G_PROG" "$G_VERSION"
}

# ── g gc ────────────────────────────────────────────────────────────────────
# Ported from ~/bitbucket/pftylr/utils/git/git-gc-repo, with three deliberate
# changes: the space is measured in the git directory rather than the whole
# working tree, `--aggressive` is opt-in, and the reflog is only expired when
# the caller asks for it — that step is the only irreversible one.

GC_DRY_RUN=false
GC_AGGRESSIVE=false
GC_MAINTENANCE=false
GC_PRUNE_NOW=false
GC_YES=false

_gc_human_kb() {
  awk -v kb="${1:-0}" 'BEGIN {
    if (kb >= 1048576) printf "%.1f GiB", kb / 1048576
    else if (kb >= 1024) printf "%.1f MiB", kb / 1024
    else printf "%d KiB", kb
  }'
}

_gc_size_kb() {
  du -sk "$1" 2>/dev/null | awk '{ print $1 }'
}

_gc_counts() {
  git count-objects -v 2>/dev/null | awk '
    /^count:/ { c = $2 }
    /^packs:/ { p = $2 }
    END {
      printf "%d pack%s, %d loose object%s",
        p, (p == 1 ? "" : "s"), c, (c == 1 ? "" : "s")
    }'
}

# _gc_step OK_TEXT FAIL_TEXT COMMAND... — run one cleanup step, reporting the
# outcome. git's own output is relayed under the step when there is any.
_gc_step() {
  local ok_text="$1" fail_text="$2" out
  shift 2

  if out=$("$@" 2>&1); then
    step "$ok_text"
    if [[ -n "$out" ]]; then
      printf '%s\n' "$out" | relay
    fi
    return 0
  fi

  printf '\n' >&2
  err "$fail_text"
  if [[ -n "$out" ]]; then
    printf '%s\n' "$out" | relay
  fi
  printf '\n' >&2
  return 1
}

_gc_prune_remotes() {
  local out n

  if ! git remote | grep -qx origin; then
    step 'no origin remote, nothing to prune'
    return 0
  fi

  if ! out=$(git remote prune origin 2>&1); then
    printf '\n' >&2
    err 'pruning stale remote-tracking branches failed'
    printf '%s\n' "$out" | relay
    printf '\n' >&2
    return 1
  fi

  n=$(printf '%s\n' "$out" | grep -c '\[pruned\]' || true)
  if (( n > 0 )); then
    step "pruned ${n} stale remote-tracking $(_plural "$n" ref refs) from origin"
  else
    step 'no stale remote-tracking refs on origin'
  fi
}

gc_usage() {
  section "g gc — reclaim space in this repository"

  cat <<'EOF'
Usage:
  g gc [options]

Prunes stale remote-tracking refs and runs garbage collection, reporting the
size of the git directory before and after.

Options:
  -n, --dry-run      Report the size and the commands that would run, and
                     change nothing
  -a, --aggressive   Pass --aggressive to git gc: slower, and rarely worth it
  -m, --maintenance  Run `git maintenance run` instead of `git gc`, which
                     follows maintenance.strategy (geometric by default)
  -p, --prune-now    Expire the reflog and drop unreachable objects now.
                     Destructive: objects that only the reflog still reached
                     become unrecoverable
  -y, --yes          Skip the confirmation that -p otherwise asks for
  -h, --help         Show this help

What `git gc` already does, so g does not repeat it:
  repacks, prunes packed objects, rewrites the commit-graph, expires reflog
  entries (90 days, 30 for unreachable ones), drops unreachable objects older
  than two weeks, and prunes worktree registrations missing for three months.

Unreachable objects younger than that expiry are kept. Left alone, git unpacks
them back into loose objects when it repacks, where they compress far worse than
in a pack, so a collection can make the repository grow. g asks for cruft packs
(gc.cruftPacks=true) unless you have set gc.cruftPacks yourself, which keeps
them compressed until they expire; -p drops them now.

Other cleanup git offers, which g leaves alone:
  git clean -fdx        delete untracked and ignored files in the worktree
  git worktree remove   remove another checkout
  git maintenance start schedule upkeep in the background

The original git-gc-repo always expired the reflog and always repacked
aggressively; both are opt-in here.
EOF

  printf '\n'
}

cmd_gc() {
  GC_DRY_RUN=false
  GC_AGGRESSIVE=false
  GC_MAINTENANCE=false
  GC_PRUNE_NOW=false
  GC_YES=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        gc_usage
        return 0
        ;;
      -n|--dry-run)   GC_DRY_RUN=true;    shift ;;
      -a|--aggressive) GC_AGGRESSIVE=true; shift ;;
      -m|--maintenance) GC_MAINTENANCE=true; shift ;;
      -p|--prune-now) GC_PRUNE_NOW=true;  shift ;;
      -y|--yes)       GC_YES=true;        shift ;;
      -[!-]?*)
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*) die "unknown option: $1" ;;
      *)  die 'usage: g gc [options]' ;;
    esac
  done

  if [[ "$GC_MAINTENANCE" == "true" &&
    ( "$GC_AGGRESSIVE" == "true" || "$GC_PRUNE_NOW" == "true" ) ]]; then
    die '--maintenance cannot be combined with --aggressive or --prune-now'
  fi

  require_repo

  local git_dir before_kb after_kb delta_kb top desc
  git_dir=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
  top=$(git rev-parse --show-toplevel)
  before_kb=$(_gc_size_kb "$git_dir")

  section 'Git repository cleanup'
  kv 'Repository' "$top"
  kv 'Before' "$(paint "$C_BOLD" "$(_gc_human_kb "$before_kb")")  ($(_gc_counts))"

  # Unreachable objects younger than the prune expiry are kept. Without cruft
  # packs, repacking writes them back out as loose objects, where they lose the
  # delta compression they had in the pack — a collection can then grow the
  # repository. Git before 2.37 ignores the setting, which is harmless.
  local -a git_args=(git)
  if [[ -z "$(git config --get gc.cruftPacks 2>/dev/null || true)" ]]; then
    git_args[${#git_args[@]}]=-c
    git_args[${#git_args[@]}]=gc.cruftPacks=true
  fi

  local -a gc_args=("${git_args[@]}" gc)
  if [[ "$GC_AGGRESSIVE" == "true" ]]; then
    gc_args[${#gc_args[@]}]='--aggressive'
  fi
  if [[ "$GC_PRUNE_NOW" == "true" ]]; then
    gc_args[${#gc_args[@]}]='--prune=now'
  fi
  local -a maintenance_args=("${git_args[@]}" maintenance run)

  if [[ "$GC_DRY_RUN" == "true" ]]; then
    printf '\n'
    muted 'Would run'
    if git remote | grep -qx origin; then
      printf '  %s\n' 'git remote prune origin'
    fi
    if [[ "$GC_PRUNE_NOW" == "true" ]]; then
      printf '  %s\n' 'git reflog expire --expire=now --all'
    fi
    if [[ "$GC_MAINTENANCE" == "true" ]]; then
      printf '  %s\n' "${maintenance_args[*]}"
    else
      printf '  %s\n' "${gc_args[*]}"
    fi
    printf '\n'
    muted 'Nothing was changed.'
    printf '\n'
    return 0
  fi

  if [[ "$GC_PRUNE_NOW" == "true" && "$GC_YES" != "true" ]]; then
    printf '\n' >&2
    warn 'this expires the reflog and drops unreachable objects immediately'
    detail 'Commits that only the reflog still reached cannot be recovered afterwards.'
    printf '\n' >&2
    if ! have_tty; then
      die 'no terminal is available to confirm; pass -y to proceed'
    fi
    if ! ask_yes_no 'Continue with the destructive cleanup?'; then
      printf '\n' >&2
      die 'aborted'
    fi
  fi

  printf '\n'

  _gc_prune_remotes

  if [[ "$GC_PRUNE_NOW" == "true" ]]; then
    _gc_step 'reflog expired' 'expiring the reflog failed' \
      git reflog expire --expire=now --all
  fi

  desc='garbage collection complete'
  if [[ "$GC_AGGRESSIVE" == "true" ]]; then
    desc="aggressive ${desc}"
  fi
  if [[ "$GC_PRUNE_NOW" == "true" ]]; then
    desc="${desc}, unreachable objects dropped"
  fi
  if [[ "$GC_MAINTENANCE" == "true" ]]; then
    _gc_step 'maintenance run complete' 'maintenance run failed' \
      "${maintenance_args[@]}"
  else
    _gc_step "$desc" 'garbage collection failed' "${gc_args[@]}"
  fi

  printf '\n'

  after_kb=$(_gc_size_kb "$git_dir")
  delta_kb=$(( before_kb - after_kb ))

  kv 'After' "$(paint "$C_BOLD" "$(_gc_human_kb "$after_kb")")  ($(_gc_counts))"
  if (( delta_kb > 0 )); then
    kv 'Reclaimed' "$(paint "$C_GREEN" "$(_gc_human_kb "$delta_kb")")"
  elif (( delta_kb < 0 )); then
    kv 'Grew by' "$(paint "$C_RED" "$(_gc_human_kb "$(( -delta_kb ))")")"
  else
    kv 'Reclaimed' 'nothing'
  fi

  printf '\n'
}

cmd_worktree() {
  WT_MODE=''
  WT_FORCE=false

  while (( $# )); do
    case "$1" in
      -h|--help)
        wt_usage
        return 0
        ;;
      -b|--branch)
        WT_MODE=fetch
        shift
        ;;
      -f|--force)
        WT_FORCE=true
        shift
        ;;
      -r|--remove)
        WT_MODE=remove
        shift
        ;;
      -s|--status)
        WT_MODE=status
        shift
        ;;
      -[!-]?*)
        # Split combined short flags: -rf becomes -r -f.
        local flags="${1#-}"
        local -a split=()
        shift
        while [[ -n "$flags" ]]; do
          split[${#split[@]}]="-${flags:0:1}"
          flags="${flags:1}"
        done
        set -- "${split[@]}" "$@"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        break
        ;;
    esac
  done

  if [[ "$WT_FORCE" == "true" && "$WT_MODE" != "remove" ]]; then
    die '--force is only valid with -r'
  fi

  local branch
  case "$WT_MODE" in
    fetch)
      if (( $# < 1 )); then
        die 'usage: g wt -b BRANCH [BRANCH ...]'
      fi
      _wt_require_repo
      for branch in "$@"; do
        _wt_fetch "$branch"
      done
      ;;
    remove)
      if (( $# < 1 )); then
        die 'usage: g wt -r[f] BRANCH [BRANCH ...]'
      fi
      _wt_require_repo
      for branch in "$@"; do
        _wt_remove "$branch"
      done
      ;;
    status)
      if (( $# )); then
        die 'usage: g wt -s'
      fi
      _wt_require_repo
      _wt_status
      ;;
    *)
      _wt_require_repo
      if (( $# == 0 )); then
        _wt_list
      elif (( $# == 1 )); then
        _wt_handle_branch "$1"
      else
        die 'usage: g worktree [BRANCH-PATTERN]'
      fi
      ;;
  esac
}

usage() {
  section "${G_PROG} ${G_VERSION} — git, made easier"

  cat <<EOF
Usage:
  ${G_PROG} <command> [args...]

Commands:
  help                Show this help
  version             Show the version
  clone               Clone into a branch directory, ready for worktrees
  branches            List local branches with their state
  branch-delete       Delete merged local branches, one confirmation at a time
  branch-summary      Summarise the current branch against its base
  branch-log          The commits this branch adds, with their changes
  contributors, who   Who has written this repository, by number of commits
  grep                git grep here, or across every indexed repository
  log                 The whole history, commit by commit
  repos               List the repositories g has been run in
  status              Branch, upstream and every changed file, as one report
  sync                Commit, update and push one cached repository
  untracked           List untracked files with size and age
  large-files         List the biggest tracked files, biggest first
  gc                  Reclaim space in the repository
  worktree, wt        List worktrees and open or create one for a branch

Utilities are ported one at a time from ~/bitbucket/pftylr/utils/git and appear
here as they land. Run 'g COMMAND --help' for a command's own options.

Global options:
  --color[=WHEN]      WHEN is auto (default), always or never
  --no-color          Same as --color=never
  -h, --help          Show this help
  -V, --version       Show the version

Environment:
  NO_COLOR            Disable colour and effects (https://no-color.org)
EOF

  printf '\n'
}

# Dispatch. Add a case branch here, then extend usage() and the README table in
# the same commit.
run_cmd() {
  local cmd="${1:-help}"
  if (( $# )); then
    shift
  fi

  case "$cmd" in
    help|--help|-h)
      usage
      ;;
    version|--version|-V)
      cmd_version
      ;;
    clone)
      cmd_clone "$@"
      ;;
    worktree|wt)
      cmd_worktree "$@"
      ;;
    gc)
      cmd_gc "$@"
      ;;
    branches)
      cmd_branches "$@"
      ;;
    branch-delete)
      cmd_branch_delete "$@"
      ;;
    branch-summary)
      cmd_branch_summary "$@"
      ;;
    grep)
      cmd_grep "$@"
      ;;
    log)
      cmd_log "$@"
      ;;
    branch-log)
      cmd_branch_log "$@"
      ;;
    contributors|who)
      cmd_contributors "$@"
      ;;
    repos)
      cmd_repos "$@"
      ;;
    status)
      cmd_status "$@"
      ;;
    untracked)
      cmd_untracked "$@"
      ;;
    large-files)
      cmd_large_files "$@"
      ;;
    sync)
      cmd_sync "$@"
      ;;
    -*)
      err "unknown option: ${cmd}"
      printf "Run '%s help' for usage.\n" "$G_PROG" >&2
      return 2
      ;;
    *)
      err "unknown command: ${cmd}"
      printf "Run '%s help' for the list of commands.\n" "$G_PROG" >&2
      return 2
      ;;
  esac
}

# ── Entrypoint ──────────────────────────────────────────────────────────────

main() {
  local colour="auto"

  while (( $# )); do
    case "$1" in
      --no-color)  colour="never";  shift ;;
      --color)     colour="always"; shift ;;
      --color=*)   colour="${1#*=}"; shift ;;
      *)           break ;;
    esac
  done

  case "$colour" in
    auto|always|never) ;;
    *)
      printf "error: invalid --color value: %s (expected auto, always or never)\n" \
        "$colour" >&2
      return 2
      ;;
  esac

  _init_style "$colour"

  # Remember where we were run from, before any command decides to exec — but
  # not for `repos --clear`, which would put the current repository straight
  # back into the cache it is about to empty.
  local record=true arg
  case "${1-}" in
    help|--help|-h|version|--version|-V) record=false ;;
    repos)
      for arg in "$@"; do
        if [[ "$arg" == '--clear' ]]; then
          record=false
        fi
      done
      ;;
  esac
  if [[ "$record" == true ]]; then
    _cache_current_repo
  fi

  run_cmd "$@"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
