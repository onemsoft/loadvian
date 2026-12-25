# Closing a milestone: what is cleaned, what stays

Status: process since M21-G (2026-12-25, D-431). It authorizes nothing by itself: a removal of real files needs the Product Owner's approval for the listed items.

Why: at the end of v1.5.0 about 11 GB of old Loadvian source copies and six finished worktrees were still on the reference Mac. No tool knew that they belonged to finished work.

## 1. When

After the Product Owner accepted a milestone at an exact commit, and again after a release. Never during an audit, a trial or a build.

## 2. What stays, always

| Kept | Where |
|---|---|
| Audit evidence and logs | `docs/reviews/`, `.audit/` folders, `*.log` of an audit run |
| Evidence of physical trials | `build/pilot-m20`, `build/validation` and their successors |
| Accepted, signed or notarized artifacts | `build/release/`, `~/Applications/Loadvian-*.app` |
| Store backups | `~/Library/Application Support/Loadvian/` |
| Commits that no other branch or remote has | every branch; a worktree goes, its branch stays |
| Worktrees with changes, or in use by a session | listed, not touched |
| Test results (`.xcresult`), archives, debug symbols of a distribution | wherever they are |

## 3. What can go

| Item | Proof that it is ours and finished | How |
|---|---|---|
| Copies of the source made to build or measure elsewhere | the marker `.loadvian-build-copy` (§5), or for older copies: path named in the milestone's record **and** `Package.swift` of this package | `rm -r` of the exact folder, after approval |
| Linked worktrees of an accepted branch | `git worktree list`; `git -C <path> status --porcelain` empty, including ignored files that matter; branch exists | `git worktree remove <path>`, **without** `--force` |
| Entries of worktrees whose folder is gone | `git worktree prune --dry-run -v` names exactly them | `git worktree prune` |
| Synthetic test homes | the marker `.loadvian-cleanup-test-home`, no service running on them | `rm -r` of the exact folder, after approval |
| `.build` of this repository | rebuildable, **but** look inside first: logs, patches and notes were found there | `swift package clean`, never `rm -r .build` |

`git worktree remove` refuses a folder with changes. That refusal is the answer; `--force` is not used.

## 4. Steps

1. Read-only list: `loadvian artifacts <project folder>`, `git worktree list`, `git worktree prune --dry-run -v`, `git branch --no-merged main`.
2. For each item: path, size, proof, what would be lost. Anything without proof is "unknown" and stays.
3. One approval card per group, naming every path. No approval, no removal.
4. Check each item again directly before its removal; a change since the list stops it.
5. Remove, then read back: paths gone, branches still there, free space before and after.
6. Record in the phase report: what went, what stayed and why, and the measured change of free space.

## 5. The marker

A script that copies the source writes `.loadvian-build-copy` into the copy:

```json
{"version":1,"source":"/path/of/the/repository","commit":"…","createdBy":"closed_window.sh","path":"/path/of/this/copy"}
```

`loadvian artifacts` shows only copies whose marker names the folder it lies in and that belong to the user; a moved or copied marker proves nothing. Loadvian shows them and removes none. There is no cleaning of `/private/tmp` in general, and none is planned.
