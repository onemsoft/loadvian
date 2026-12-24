# Loadvian 1.4.0 — release notes (draft)

> Draft. Nothing here is released or accepted. Lines marked **[gate]** are true only if the Product Owner opens the cleanup gate for this release; otherwise they are removed.

## What's new

- **Smart Optimize.** Say how much space you need. Loadvian shows which build output would bring it, and why everything else stays. It is a suggestion; it deletes nothing by itself.
- **Delete a project's build output [gate].** One project at a time, after you approve a preview and type a code or confirm in the app. The files are deleted permanently, not moved to the Trash; Xcode builds them again. A project used while you decide, a running build, an unknown Xcode version, or symbols of a build that can be distributed refuse the cleanup.
- **Simulator optimization without another tool.** The reviewed list of background services is part of Loadvian. SimSlim is no longer needed. Still for iOS 26.5 (23F73) iPhone simulators only.
- **Seems idle.** Recommendations name a running simulator that is not reserved and hardly used the processor for at least two minutes. You decide whether to shut it down.
- **Caches of other tools.** The official commands of Homebrew, npm, pnpm, Composer and Swift packages, ready to copy. Loadvian does not run them.
- **Grok Build** is recognized as the renamed Cursor. AI tool data stays protected.

## Fixed

- Recommendations and process readings no longer stay frozen when the Loadvian window was covered at the start and uncovered later.

## Known limits

- Verified with Xcode 27.3 (27C47) only. Another Xcode version refuses the cleanup.
- Freed space is measured on the whole disk and includes everything else that happens meanwhile.
- No optimization on iOS 27.x or iPad simulators.
- "Seems idle" is cautious: short bursts of background work in the simulator are enough to withhold it.
- Not checked: Cursor and Codex as live MCP clients.

## Upgrade

IPC protocol 8 and store schema 6 are the same as in 1.3.0, so the store is not migrated. Before going back to 1.3.0, finish or undo an open cleanup first (`docs/upgrade-and-rollback.md`).
