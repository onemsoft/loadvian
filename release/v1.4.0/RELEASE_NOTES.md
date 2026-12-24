# Loadvian 1.4.0

## What's new

- **Free up space from Xcode builds.** Loadvian can delete the build output of one project at a time, after you approve a preview in the app or type a code in the terminal. The files are deleted permanently, not moved to the Trash; Xcode builds them again. Source code, index, logs and package checkouts stay.
- **Smart Optimize.** Say how much space you need. Loadvian shows which build output would bring it, and why everything else stays. It is a suggestion; it deletes nothing by itself.
- **Simulator optimization without another tool.** The reviewed list of background services is part of Loadvian; SimSlim is no longer needed. Still for iOS 26.5 (23F73) iPhone simulators only.
- **Caches of other tools.** The official cleanup commands of Homebrew, npm, pnpm, Composer and Swift packages, ready to copy. Loadvian does not run them.
- **Grok Build** is recognized as the renamed Cursor. AI tool data is never cleaned.

## When Loadvian refuses to delete

- a build is running, or the project is or may be in use
- the folder changed after you approved it
- the Xcode version is not the verified one: 27.3 (27C47)
- the folder holds debug symbols of a build that can be distributed
- the request comes from an AI agent: no MCP tool can start a cleanup

If a cleanup is interrupted, Loadvian shows what is left and asks again before it deletes more.

## Fixed

- Recommendations and process readings no longer stay frozen when the window was covered at the start and uncovered later.

## Known limits

- Deleted build output cannot be restored; the next build of that project takes longer.
- Freed space is measured on the whole disk and includes everything else that happens meanwhile.
- Not covered: the first moments of a build before it opens its database, and processes of other users of the Mac.
- No optimization on iOS 27.x or iPad simulators.
- Recommendations can name a running simulator that seems idle. This is cautious: short bursts of background work are enough to withhold it.
- Cursor and Codex were not checked as live MCP clients with this version.
- Tested on one Mac (Apple M4, 16 GB, macOS 27.3.1).

## Requirements

Apple silicon, macOS 26 or later.

## Upgrade

Quit Loadvian, replace the app, open it again. The store format is the same as in 1.3.0; upgrades from 1.0.0 migrate it with a backup. Before going back to 1.3.0, finish an interrupted cleanup first ([upgrade and rollback](https://github.com/onemsoft/loadvian/blob/main/docs/upgrade-and-rollback.md)).

## Verify the download

Compare with `Loadvian-1.4.0.dmg.sha256`:

```sh
shasum -a 256 Loadvian-1.4.0.dmg
```
