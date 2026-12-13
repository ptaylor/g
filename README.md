<p align="center">
  <img src="logo.svg" alt="g" width="112">
</p>

# g — git utilities

`g` is a single command that wraps everyday git operations so they are quicker
to type and easier to read. It is a companion to `d` (Docker) and `k`
(Kubernetes).

## Install

```bash
./install.sh           # symlinks g into ~/bin (default)
./install.sh ~/bin     # or choose another directory on PATH
```

The installer creates the target directory, verifies the installed command
runs, and warns if the directory is not on `PATH`.

## Usage

```bash
g help
g version
```

| Command | Description |
| --- | --- |
| `g help` | Show usage |
| `g version` | Show the version |
| `g branches` | List local branches with their state |
| `g branch-delete` | Delete merged local branches, one confirmation at a time |
| `g branch-summary` | Summarise the current branch against its base |
| `g grep` | `git grep` here, or across every indexed repository |
| `g log` | The whole history, commit by commit |
| `g branch-log` | The commits this branch adds, with their changes |
| `g clone` | Clone into `<repo>/<default-branch>`, ready for worktrees |
| `g contributors`, `g who` | Who has written this repository, by number of commits |
| `g repos` | List the repositories g has been run in |
| `g status` | Branch, upstream and every changed file, as one report |
| `g sync` | Commit, update and push one cached repository |
| `g untracked` | List untracked files with size and age |
| `g large-files` | List the biggest tracked files, biggest first |
| `g gc` | Reclaim space in the repository |
| `g worktree`, `g wt` | List worktrees and open or create one for a branch |

Utilities from `~/bitbucket/pftylr/utils/git` are ported one at a time; each
one appears in `g help` and in the table above as it lands.

## `g contributors` (alias `g who`)

Who has written this repository — ported from `git-commit-summary` in
`~/bitbucket/pftylr/utils/git`. The original listed the distinct author strings
on remote branches for the last few months, using macOS-only `date -v`, a whole
log walk per branch, and a new row for every spelling of a name. This walks the
whole history by default and groups by email, so one person is one row.

```bash
g contributors                # the whole history
g contributors -s 18m         # the last eighteen months
g contributors -s 2026-01-01  # ...or since a date
g contributors -n 5           # just the five most prolific
g contributors --all          # every reference, not only HEAD
g who                         # the same command, if that comes to mind first
```

```
Contributors
────────────
AUTHOR       COMMITS  FIRST       LAST        EMAIL
───────────  ───────  ──────────  ──────────  ─────────────────
Paul             187  2026-06-24  2026-08-10  paul@bogano.local
Paul Taylor        7  2026-06-27  2026-09-25  pftylr@gmail.com

History          HEAD
Contributors     2
Commits          194 (last 2026-09-25)
```

Rows are ordered by commit count with the most prolific in bold, and each shows
the name that address used most often, the dates of its first and last commit,
and the address itself. The two rows above are one person committing from two
machines.

**Identities.** Grouping is by email, because that is what identifies a person
across machines — name spellings do not. When one address has been used under
several names you get the commonest. A `.mailmap` settles the rest: git applies
it to the author name and email, so `g contributors` follows it without knowing
anything about it.

`--since` takes `30d`, `6w`, `18m`, `2y` or a `YYYY-MM-DD` date. Anything else
is refused rather than handed to git, which reads an unparseable date as "now"
and would report a repository with no history.

## `g log`

The whole history, in the blocks `g branch-log` prints — hash, subject,
author, age, message and the files each commit changed. Nothing stops the walk
at a base, so it runs back through the entire history.

```bash
g log            # the last 20 commits
g log -n 0       # all of them
g log -n 5 -s    # five commits, with per-file line counts
```

```
Commits
────────
Branch           feature/x
Commits          3 (last 2 minutes ago)
Author           Paul Taylor

  77e0b52  Add a file
           2026-10-27  Paul Taylor <pt@example.com>, 2 minutes ago

           A  added.txt
```

There is no `Base` or `Diff` row, because there is nothing to measure against.
Everything else — the options, the colours, the merge annotation, `--no-body` —
is shared with `g branch-log`, which is the same code behind a range that stops.

Going to a terminal, the report is paged through `$G_PAGER`, `$PAGER` or `less`,
with git's own `LESS=FRX` default so colour survives and the last screen stays
put. Piped, or with `--no-pager`, it is written straight out.

## `g branch-log`

What your branch adds, commit by commit — ported from `git-log` in
`~/bitbucket/pftylr/utils/git`. The original printed
`git log MERGE_BASE..HEAD --name-status` against a hardcoded `origin/main`;
this finds the base the way the other commands do and gives every commit a
block of its own.

```bash
g branch-log                 # everything on this branch that the base lacks
g branch-log -s              # ...with added and removed line counts per file
g branch-log -n 5            # the last five only
g branch-log develop         # ...against something else
g branch-log --no-body       # subjects and files, without message bodies
```

```
Commits
────────
Branch           feature/nicer-log
Base             main (forked at 7a9fd48)
Commits          3 (last 12 minutes ago)
Author           Paul Taylor
Diff             4 files changed, 3 insertions(+)

  5e3eb93  Add a new file, a soon-deleted file and a binary
           2026-10-27  Paul Taylor <pt@example.com>, 12 minutes ago

           This body is indented under the commit, and blank lines between
           paragraphs are kept.

           A  added.txt
           A  willgo.txt

  8b8c4fa  Rename keep.txt, drop willgo.txt, extend base again
           2026-10-27  Paul Taylor <pt@example.com>, 12 minutes ago

           M  base.txt
           R  keep.txt → renamed.txt
           D  willgo.txt
```

A is green, M yellow, D red and R cyan, and a rename shows both paths with an
arrow between them. With `-s` each file is followed by its line counts, `-`
standing in for a binary. A merge commit has no file list — git does not
diff one — so the block says `merge of 2 parents` instead of looking empty.

**The base** is `main`, `master` or `develop` when the current branch already
contains one of them, local before origin; failing that, the nearest ancestor
branch. This is deliberately not `g branch-summary`'s rule, which always takes
the nearest ancestor: a sibling branch merged back in is nearer by commit
count but makes a useless range. Name a `BASE` to overrule it. Standing on the
base itself, the range becomes the commits you have not pushed yet, and a
repository with no base at all says so and points at `g log`.

`g log` is the same report without the stopping point, and `g branch-summary`
is the aggregated view of the same range.

## `g grep`

Search one repository, or all of them — ported from the `git-grep-all` script
in `~/bitbucket/pftylr/utils/git`.

**Inside a repository** it is `git grep`, with every option passed straight
through, so `-i`, `-n`, `-l`, `-w`, `-E`, `--` and pathspecs behave exactly as
git's, colours included:

```bash
g grep -n TODO src/          # git grep, unchanged
```

**Outside a repository** it searches every repository in an index, naming each
repository and its branch, and prefixing each hit with the repository path so
the result is still something you can open from where you are:

```bash
g grep quick
```

```
alpha (main)
alpha/content.txt:the quick brown fox

gamma/deep (main)
gamma/deep/content.txt:quick silver fox

3 matches in 3 of 4 repositories.
```

| Option | Meaning |
| --- | --- |
| `--refresh` | Rebuild the index before searching |
| `--max-age WHEN` | Rebuild if the index is older than `30m`, `12h`, `7d` or a number of seconds; default `1d` |
| `--root DIR` | Index `DIR` instead of the current directory |
| `--all` | Search every indexed repository even when inside one |
| `--list` | Show the indexed repositories and exit |

### The index and its root

The index is `.g-repos` in the directory it describes, found the way `.git` is
found — nearest ancestor first:

```
~/github/.g-repos        lists the repositories under ~/github
~/github/g/              a repository; uses the index above
```

It is a plain list of absolute paths, one per line, behind two `#` header lines
recording the root it was built from and when. Its mtime *is* its age, so there
is no second file to fall out of step, and it can be edited by hand.

| Situation | Index | Scanned |
| --- | --- | --- |
| No `.g-repos` here or above | created here | the current directory |
| Found here or above | that file | only when stale: the directory holding it |
| `--refresh` | as above | as above |
| `--root DIR` | `DIR/.g-repos` | `DIR` |
| `G_REPOS_FILE=FILE` | `FILE` | the current directory |

Repositories are found with `find` from the scanned directory to a maximum
depth of 10, never descending into a `.git`.

Because the index lives with the tree it describes, a rebuild cannot narrow it
by accident: `--refresh` from inside `~/github/g` rebuilds `~/github/.g-repos`
by scanning `~/github`, and `--all` from inside that repository searches all of
them. `g grep --list` prints the `Index`, `Root` and `Built` in force, so there
is never a question of which file answered.

Two consequences worth knowing: `--root DIR` writes `DIR/.g-repos`; and if you
first run `g grep` from inside a repository that has no index above it, the file
it creates is untracked — add `.g-repos` to `.gitignore`, or run from the parent
directory.

## `g repos`

Every g command run from inside a repository records it, so the list builds
itself as you work.

```bash
g repos            # everything g has been run in
g repos fin        # only paths containing "fin", ignoring case
g repos --clear    # forget them all
```

```
Repositories
────────────
REPO         PATH                                   NOTE
───────────  ─────────────────────────────────────  -------
ClientApi    /Users/paul/work/ClientApi
finsean      /Users/paul/github/pftylr/finsean
g            /Users/paul/github/pftylr/g             current
other        /Users/paul/oss/other                  missing

Repositories     4
Missing          1
```

The match is a case-insensitive substring of the whole path, so `g repos fin`
and `g repos pftylr/fin` both work, and the table is sorted by repository name
rather than by path.

The cache is `~/.cache/g/repos` — `XDG_CACHE_HOME` is honoured and
`G_CACHE_DIR` overrides both. It is one absolute path per line, deduplicated as
it is written and sorted when read, so it can be edited by hand. Recording is
best effort: an unwritable cache directory never stops a command, and
`g help` and `g version` do not record.

`g repos --clear` deletes the cache and reports how many entries it held. It
does not ask first: the list is only a record of use, and it fills itself in
again the next time you run something.

Entries whose directory has gone are shown as `missing` rather than dropped, in
case the path is on an unmounted volume.

## `g sync`

Brings repositories into line — ported from `git-push-changes` in
`~/bitbucket/pftylr/utils/git`, which committed an entire directory under a
timestamp, pulled `origin/main` and pushed, without looking first.

```bash
g sync d              # every cached repository named d, after one confirmation
g sync -n d           # the health check only
g sync -y d           # no questions
g sync -m "Sync" d    # commit message for what it commits
```

`NAME` matches repository names exactly as `g repos` lists them, and **every**
repository answering to it is synced: the same project is often checked out
twice, once under `~/github` and once under `~/bitbucket`, and both usually want
the same treatment. When the name is too common, a path suffix narrows the set —
`g sync bitbucket/pftylr/d`.

```
Sync d
──────
Path             /Users/paul/bitbucket/pftylr/d
Branch           main
Remote           origin
Upstream         origin/main (1 behind)
Working tree     2 changed
State            clean
Plan             commit 2 files, update from origin/main and push to origin/main

Uncommitted
  M g
  D old.txt

Untracked (left alone)
  ? notes.txt

Sync d
──────
Path             /Users/paul/github/pftylr/d
Branch           main
Remote           origin
Upstream         origin/main (in sync)
Working tree     1 changed
State            clean
Plan             commit 1 file and push to origin/main

Uncommitted
  M g

? Sync both repositories? [y/N]
```

**The health check** fetches first — the remote refs on disk are as old as the
last fetch, so distance measured without one is a lie — then reports, per
repository, the branch, the distance from its upstream, anything uncommitted
(listed, so you can see what is about to go in), and whether a merge,
rebase, cherry-pick, revert or bisect is in progress.

Each repository is judged on its own. One in the middle of a merge, with a
detached HEAD, with no remote, or with an unreachable remote is reported and
skipped while the rest carry on; the command exits non-zero if anything was
skipped or failed, and names the count. When only one repository has anything to
do, the question says what that is rather than asking about the set.

**The sync** commits only what git already tracks: modifications and deletions
are staged with `git add -u`, anything you had already staged is committed, and
untracked files are listed and left where they are — the original swept all of
them in with `git add .`. The default message says where the commit came from,
`Assisted sync with g at 19:04:46 on 27/10/2026`, and `-m` replaces it.

It then rebases onto the upstream rather than merging, so history stays linear,
and pushes only what is still ahead. A branch with no upstream is published with
`--set-upstream` even when its commits are already on the remote under another
name. With more than one repository, each block of steps is headed by its path
and prefixed with its name.

`-n` stops after the report; `-y` skips the question. Without a terminal to ask
on it refuses rather than assuming yes.

## `g status`

Where you are and what has changed, on one screen. New rather than ported:
there is no status script among the originals.

```bash
g status              # the whole repository
g status services/api # only these paths, which is also faster
g status -U           # skip the search for untracked files
g status -f           # fetch first, so the distances are current
g status -s           # one line, for a prompt
g status -q           # no output: exit 0 clean, 1 dirty, 2 error
```

```
Status
──────
Branch           feature/order-totals
Upstream         origin/feature/order-totals (2 ahead)
Base             main (2 ahead)
Fetched          2 hours ago
Worktree         /Users/paul/work/api
Stash            1 entry
Changes          2 staged, 1 unstaged, 1 untracked
Staged diff      2 files changed, 2 insertions(+)
Unstaged diff    1 file changed, 1 insertion(+)

STATE      CHANGE         SIZE  AGE         PATH
─────────  ────────  ─────────  ──────────  ─────────────────────────────────────
staged     renamed         4 B  12 min ago  ../docs/setup.md → ../docs/install.md
staged     modified       45 B  3 min ago   main.go
unstaged   modified       45 B  3 min ago   main.go
untracked  new file    1.7 KiB  1 day ago   handlers/orders_test.go

Push with: git push
```

What it adds to `git status`:

- **A branch with no upstream is called out.** `git status` says nothing about
  it; `g status` says `none (not pushed; 2 commits exist only here)`, or that
  the remote has a branch of the same name you are not tracking.
- **Distance from the base branch** as well as from the upstream. The base is
  the first of `main`, `master`, `develop`, as in `g branches`.
- **How old the distances are.** `Fetched` is the age of `FETCH_HEAD` — the
  newer of the worktree's own and the main checkout's, since git keeps one per
  worktree. Nothing is fetched unless you pass `-f`.
- **What is under way.** A merge, cherry-pick, revert or bisect is named; a
  rebase shows the branch and the step, `rebase of topic in progress, step 3 of 7`.
- **Size and age on disk** for each file, so a stray probe file from yesterday
  stands out from today's work. Deleted files show `-` for both; directories
  have an age but no size.
- **One or two next steps** instead of git's set of hints: finish the rebase,
  publish the branch, pull, push.

A file with both staged and unstaged changes is a row in each group. Paths are
relative to the current directory. Untracked directories are collapsed the way
`git status` collapses them, and `status.showUntrackedFiles=no` is honoured and
reported as `untracked files not checked`.

### When `git status` is slow

`g status` runs `git status --porcelain=v2` once and times it, because the
porcelain format never prints git's "It took 9.27 seconds to enumerate
untracked files" advice. From 2 seconds (`G_STATUS_SLOW` changes the
threshold) it adds a warning on stderr that names the settings that are off:

```
! git status took about 9 seconds here
  core.fsmonitor is off, so git checks every tracked file for changes.
  core.untrackedCache is off, so git searches every directory for new files.
  Turn on for this repository with:
    git config core.fsmonitor true
    git config core.untrackedCache true
  The first run after that is still slow while git fills its caches.
  Faster now: -U skips untracked files, and a PATH limits the walk to it.
```

It never changes the configuration itself. `feature.manyFiles=true` counts as
turning on the untracked cache. On Linux the built-in fsmonitor daemon is not
available, so the warning says a hook such as Watchman is needed instead of
printing a command that would fail.

The unstaged line count names the changed files to `git diff` rather than
letting it check every tracked file a second time (up to 1,000 files; past that
it diffs the whole tree).

### `-s`, the short form

```
feature/order-totals ↑2 +2 !1 ?1 $1
```

| Mark | Meaning |
| --- | --- |
| `↑N` `↓N` | Commits ahead of and behind the upstream (`^N` `vN` outside UTF-8) |
| `=N` | Conflicts |
| `+N` | Staged changes |
| `!N` | Unstaged changes |
| `?N` | Untracked files |
| `$N` | Stash entries |
| `(no upstream)`, `(gone)` | The branch tracks nothing, or its upstream was deleted |
| `(rebase 3/7)`, `(merge)` | An operation in progress |

The short form runs git with `--no-optional-locks`, so a prompt never takes
`index.lock` from an editor's git process.

## `g untracked`

Untracked files by age and size — ported from the `git-untracked` script in
`~/bitbucket/pftylr/utils/git`.

```bash
g untracked        # untracked files, newest first
g untracked -a     # include ignored files, each marked (ignored)
```

```
Untracked and ignored files
───────────────────────────
MODIFIED               SIZE  FILE
────────────────  ---------  ─────────────────────────────
2026-10-24 15:02    1.9 MiB  build/huge.bin  (ignored)
2026-10-24 15:01        2 B  src/a.txt
2026-10-24 14:59    4.8 KiB  logs/run.log  (ignored)

Files            3 files, 2 ignored
Total            1.9 MiB
```

The list covers the whole repository, newest first, with ties holding
alphabetical order so repeat runs agree. Paths are shown relative to the
directory you run it from — the original stripped the repository root, which
printed full paths whenever you were in a subdirectory. Ignored files are dim
with a yellow `(ignored)` marker, and sizes use the same KiB/MiB/GiB units as
`g gc`.

Timestamps and sizes come from one batched `stat` rather than two processes per
file: 2,000 untracked files list in about three seconds, against twenty for the
per-file version.

## `g large-files`

The biggest files git tracks, biggest first — new rather than ported, taking
the `largest-files.sh` idea and making the pattern optional and the limit an
option.

```bash
g large-files               # the 20 biggest files at HEAD
g large-files --max 50      # the 50 biggest
g large-files .md           # the biggest Markdown files
g large-files src/          # ...whose path contains src/
g large-files --max 0 .go   # every Go file, biggest first
g large-files --rev v1.0    # measure an older tree
```

```
Largest tracked files
─────────────────────
     SIZE  FILE
─────────  ─────────────────────────────
  1.9 MiB  testdata/huge.json
  ...
  4.7 KiB  IDEAS.md

Files            20 of 57 files
Total            12.4 MiB
```

Sizes are committed blob sizes read with `git ls-tree -r -l`, so the working
tree is not scanned and uncommitted changes do not affect the result. A
submodule has no size of its own and is left out.

The pattern is literal, not a regular expression. One starting with a dot is a
suffix match, so `.md` finds Markdown; anything else is a substring match on
the path from the repository root, so `services/` finds everything below that
directory wherever the repository is checked out. Paths are displayed relative
to where you run the command.

`--max 0` lifts the limit. `--rev` reads another revision — a branch, tag or
commit. Sizes are uncompressed blob sizes, not the space they take in a pack.

## `g branches`

An overview of local branches — ported from the `git-branch-list` script in
`~/bitbucket/pftylr/utils/git`.

```bash
g branches        # your own branches, newest first
g branches -a     # include branches by other authors
g branches -m     # only what is safe to delete
```

```
Branches
────────
BRANCH          AUTHOR        CMTS  FIRST       LAST                         STATUS
──────────────  ────────────  ────  ──────────  ───────────────────────────  ─────────────────
main            Paul Taylor      4  2026-10-10  2026-10-24 (2 minutes ago)  current
feature/ahead   Paul Taylor      2  2026-10-20  2026-10-23 (1 day ago)      +2/-1
feature/merged  Paul Taylor      0  -           2026-10-22 (2 days ago)     merged (deletable)

Base             main
User             Paul Taylor
Showing          3 branches, 1 merged (safe to delete)

Delete one with: git branch -d NAME
```

`CMTS` counts only the branch's own work, from the merge-base with the base, so
a branch that is already merged shows `0`; `+ahead/-behind` is relative to the
base. Rows are cyan for the branch you are on and green for one that is merged
and safe to delete.

The base is the first of `main`, `master`, `develop` that exists, local before
origin — a branch merged here is deletable here whether or not the merge has
been pushed. `g wt -s` looks at origin's copy instead, because it answers a
different question: whether the branch has been merged upstream.

`-m` leaves out the base branch and the branch you are on, since neither can be
deleted.

## `g branch-delete`

Finds the local branches whose work is already in the base branch, lists them,
and asks before deleting each one — new rather than ported, from a standalone
branch-deletion script. The script deleted everything it considered eligible;
this one never acts without a yes, and never touches a branch that is checked
out.

```bash
g branch-delete             # list, then confirm each deletion
g branch-delete -n          # list only
g branch-delete -y          # delete every candidate without asking
g branch-delete -f          # also offer branches not merged yet
g branch-delete -r          # delete the origin branch as well
g branch-delete -b develop  # compare against another base
```

```
Deletion candidates
───────────────────
BRANCH   TIP      WHY
───────  ───────  ───────────────────────
merged   91c0dfd  merged into main
rebased  5f2b4ac  patches already in main

Branches kept
─────────────
BRANCH  TIP      WHY
──────  ───────  ─────────────────
in-use  91c0dfd  checked out at wt
main    d5a6de1  current branch

? Delete branch 'merged' (91c0dfd)? [y/N] y
✓ deleted merged (91c0dfd)
? Delete branch 'rebased' (5f2b4ac)? [y/N] n
• kept rebased

Base             main
Deleted          1 of 2
Declined         1
Log              .git/g-branch-delete-20261205-142346.log

Restore a branch with: git branch NAME SHA
```

A candidate has every commit it adds already in the base: as ancestry (an
ordinary merge), as patch identity (a rebase or cherry-pick), or inside the
head of a merged pull request (a squash merge). The pull-request test needs
`gh`; without it, a branch squash-merged on GitHub looks unmerged and is left
alone. `--no-pr` skips the lookup, and `--no-fetch` skips the `origin` fetch.

The current branch and any branch checked out in a worktree are never
deleted — not even with `--force`. They are listed under "Branches kept", with
the worktree they are open in, because deleting one would pull the branch out
from under a working tree.

`--force` widens the list to branches whose work is *not* in the base. Each is
marked `forced` and still needs confirming unless `-y` is given, so it is a
deliberate way to clear work you have decided to drop, not a shortcut past the
prompt. With `--remote` it applies on origin too, but only when the remote tip
is the same work; a remote branch that has moved ahead is still kept.

Only local branches are deleted by default. `--remote` also deletes the
same-name branch on origin, but only after checking that the remote tip is
merged too — the local verdict alone is not enough, because the remote may have
commits you have not fetched. The deletion uses `--force-with-lease` pinned to
the tip that was checked, so a commit pushed since the fetch makes the delete
fail instead of disappearing. A remote branch that has moved beyond proven
work is kept and named in a warning. Every tip is appended to a timestamped
log in the git directory before the branch goes — local and remote — so
`git branch NAME SHA` or `git push origin SHA:refs/heads/NAME` brings one back.
Without a terminal to confirm at, the command lists and stops unless `-y` is
given.

## `g branch-summary`

What the current branch is worth — ported from the `git-branch-summary` script
in `~/bitbucket/pftylr/utils/git`.

```bash
g branch-summary            # against the detected base
g branch-summary main       # against a named base
g branch-summary -v         # include the commit log
```

```
Branch summary
──────────────
Branch           feature/work
Base             main
Created          2026-10-26 (2 hours ago)
Commits          5 (last 20 minutes ago)
Authors          Other Person, Paul Taylor
Changes          +1 added, ~1 modified, -1 deleted, >1 renamed
Diff             4 files changed, 2 insertions(+), 1 deletion(-)

Added
  + fresh.txt

Modified
  ~ keep.txt

Deleted
  - old.txt

Renamed
  > orig.txt → renamed.txt
```

The base is the nearest ancestor branch: the one HEAD already contains that
leaves the fewest commits behind. A branch created from another feature
therefore reports that feature rather than `main`, and on a tie
`main`/`master`/`develop` wins. The original took the nearest branch by commit
distance without checking that HEAD contained it, so a sibling sharing the fork
point could be named as the base — the right diff under the wrong label.

A branch with no changes prints `No changes against <base>.`; names and counts
come from one `git diff --name-status` pass, so renames appear as
`old → new` rather than as an add plus a delete.

## `g gc`

Reclaims space in the current repository — ported from the `git-gc-repo` script
in `~/bitbucket/pftylr/utils/git`.

```bash
g gc              # prune stale remote-tracking refs, then collect
g gc -n           # what it would do, and the current size
g gc -a           # aggressive repack (slow, rarely worth it)
g gc -m           # follow maintenance.strategy instead of plain gc
g gc -p           # also expire the reflog and drop unreachable objects now
```

| Option | Meaning |
| --- | --- |
| `-n, --dry-run` | Report the size and the commands, change nothing |
| `-a, --aggressive` | Pass `--aggressive` to `git gc` |
| `-m, --maintenance` | Run `git maintenance run` instead of `git gc` |
| `-p, --prune-now` | Expire the reflog and drop unreachable objects now |
| `-y, --yes` | Skip the confirmation that `-p` asks for |

The size measured is the git directory, not the working tree, and it comes from
`du` plus `git count-objects`, so the report shows what actually shrank:

```
Git repository cleanup
──────────────────────
Repository       /Users/paul/project
Before           652 KiB  (0 packs, 129 loose objects)

  ✓ pruned 1 stale remote-tracking ref from origin
  ✓ garbage collection complete

After            148 KiB  (1 pack, 0 loose objects)
Reclaimed        504 KiB
```

`git gc` already repacks, prunes packed objects, rewrites the commit-graph,
expires reflog entries, drops unreachable objects older than two weeks and
prunes worktree registrations missing for three months; `g gc` does not repeat
any of that, and only the two steps it adds are opt-in.

Unreachable objects younger than that expiry are kept on disk. Without cruft
packs, repacking writes them back out as loose objects, where they lose the
delta compression they had inside the pack — which is why a collection can make
a repository grow instead of shrink. `g gc` therefore runs git with
`gc.cruftPacks=true` unless you have configured `gc.cruftPacks` yourself, so
those objects stay in a compact cruft pack until they expire; `g gc -p` is the
way to drop them immediately.

Unlike the original script, `g gc` never expires the reflog and never repacks
aggressively unless asked — the first is irreversible, the second rarely pays
for itself. Destructive cleanup (`git clean -fdx`, `git worktree remove`) and
scheduled upkeep (`git maintenance start`) are deliberately left to git.

## `g clone`

Clones a repository into the tree layout `g worktree` uses, so the first
checkout is already one branch directory among its siblings:

```bash
g clone https://github.com/user/foo-bar.git        # -> foo-bar/main/
g clone git@github.com:user/foo-bar.git my-name    # -> my-name/main/
cd "$(g clone URL)"                                # the path is on stdout
```

The directory name defaults to the repository name taken from the URL. The
default branch is read with `git ls-remote --symref` *before* the clone, so
the checkout lands in a directory named for the branch the remote reports
rather than a guess at `main`. The clone records `g.worktreeLayout=tree`, so
the layout stays known even if the container is renamed or the main checkout
is left detached. Later `g wt feature/x` then creates `foo-bar/feature/x`
beside `foo-bar/main`.

The destination is refused when it already exists, and the checkout path is
the only thing written to stdout.

## `g worktree` (alias `g wt`)

Manages git worktrees by branch name — ported from the `worktree` script in
`~/bitbucket/pftylr/utils/git`.

```bash
g wt                       # list the active worktrees
g wt feature/login         # open that branch's worktree, creating it if needed
g wt login                 # ...or choose from the branches that match
g wt feature/new-thing     # offer to create the branch and its worktree
g wt -s                    # what is merged, orphaned or missing
g wt -r feature/login      # remove the worktree
g wt -rf feature/login     # ...even with uncommitted changes
g wt -b feature/login      # fetch from origin, then create
```

| Option | Meaning |
| --- | --- |
| `-b, --branch BRANCH...` | Fetch `BRANCH` from `origin` and create its worktree |
| `-r, --remove BRANCH...` | Remove the worktree for `BRANCH` |
| `-f, --force` | With `-r`, remove even when files are modified or untracked |
| `-s, --status` | Report worktrees whose remote branch is gone, or whose branch is merged |
| `-h, --help` | Show the command's help |

A repository uses one of two layouts, and every `wt` operation follows the one
already in use:

| Layout | Where a worktree goes | In use when |
| --- | --- | --- |
| flat | `<repo>--<branch>`, with `/` in the branch replaced by `-` | the usual clone: the main worktree's directory is not named for its branch |
| tree | `<repo>/<branch>`, so `feature/a` sits in `<repo>/feature/a` | the main worktree's directory is named for the branch it has checked out, as `g clone` creates it |

The layout is decided from the main worktree, not from wherever the command is
run, so it is the same from a linked worktree as from the main checkout. To
settle it explicitly — and to keep a flat repository whose checkout happens to
be named after its branch flat — set `g.worktreeLayout`:

```bash
git config g.worktreeLayout flat
git config g.worktreeLayout tree
```

In the tree layout the branch name *is* the directory path, which works because
git never allows a branch to be a prefix of another: `feature` and `feature/a`
cannot both exist, so their directories cannot collide. Removing a nested
worktree also removes the empty branch directories it leaves behind.

A worktree left outside the current layout — one made before the repository
moved into the tree layout, say — is moved into place the first time `wt` opens
it, so its uncommitted work survives rather than being recreated elsewhere. If
its `.git` link still points at a main checkout that has since moved, it is
repaired first.

`g wt` also works from the repository directory itself, which holds the
checkouts but is not a worktree. It finds the main checkout there and reports
paths relative to that directory, so `cd "$(g wt feature/login)"` still lands
in the right place. A directory that merely contains repositories is not
searched, so a flat repository run from its parent behaves as before.

A pattern opens the worktree for the matching branch; several matches open a
picker, and a `SECTION/NAME` pattern that matches nothing offers to create the
branch.

The listing has three columns — `BRANCH`, `PATH` (relative to where you are)
and `NOTE`:

| NOTE | Meaning |
| --- | --- |
| `current` | the worktree your shell is in |
| `detached` | the worktree has no branch |
| `locked` / `locked: <reason>` | protected by `git worktree lock`; `-r` will refuse until it is unlocked |
| `missing directory` | the registration points at a directory that no longer exists |

Notes combine, so a locked worktree whose directory was deleted reads
`missing directory, locked: kept for review`. Rows are coloured green when
current, yellow when detached or locked, and red when the directory is missing.

`-s` checks `develop`/`dev`/`main`/`master`, locally and on `origin`, and
recognises both merge commits and squash merges. Run `git fetch --prune` first
for up-to-date remote state.

Only the worktree path is written to stdout, so this works:

```bash
cd "$(g wt feature/login)"
```

`-s/--status` is this repository's rename of the original `-c/--check`.

## Presentation

On a terminal `g` uses colour and text effects to separate sections and
highlight results. When output is piped or redirected the same text is emitted
without escape codes and with the same alignment, so it stays readable and
greppable.

Colour is turned off when `NO_COLOR` is set, when `TERM=dumb`, or with
`--no-color`.

## Licence

MIT — see [LICENSE](LICENSE).
