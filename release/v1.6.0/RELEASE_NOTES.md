# Loadvian 1.6.0

**Native macOS resource and simulator management for developers.** Simulator management and optimization, storage intelligence, safe developer cleanup, resource monitoring and AI workspace awareness.

## What's new

- **Storage map.** What fills the disk, by group. What could not be measured is a row of its own and is never called junk.
- **Get more free space.** Name an amount. Loadvian says what it can clean, what you can do yourself and where, what needs a look first and what is protected. When the amount cannot be reached safely, it says so.
- **Runtimes explain themselves.** Which simulators use a runtime, whether Loadvian needs it, and the way in Xcode.
- **Large open apps that are not offered** are shown with the reason, for example a browser that is connected to Claude or ChatGPT.
- **Simulator optimization on iOS 27.2** (24B8117), iPhone and iPad, besides iOS 26.5 (23F73) on iPhone.
- **Build output inside projects**, **resetting one simulator** and **removing one unused runtime**, each after your own approval of exactly that object.
- **Shutting down one idle simulator** to give its memory back, after your approval of exactly this start of it. Its apps and data stay.
- **Parts of a Swift build.** When release symbols or a protected file keep the build folder of a Swift package, its intermediate files can still go.
- **The last look stays.** The storage map and the plan show the last look with its date, also under memory pressure. Nothing can be approved from an old look.
- **Git worktrees** in your folders, with git's own command to copy. Loadvian runs none of them.
- **Temporary work of Claude Code**: its size, and the build output in it. Conversations and sessions are never offered.
- **Lasting load and growth.** Advice names an app that keeps the processor busy and what grew since an older look.
- **One cleanup history** of everything Loadvian deleted, reset or removed, in the app and in `loadvian cleanup history`. The record is written before anything irreversible starts; without it nothing starts. Unknown stays unknown: no size, time or gain is guessed.

## What Loadvian can do with each kind of data

| Data | 1.6.0 |
|---|---|
| Build output of one Xcode project in DerivedData (Xcode 27.3, 27C47) | Deletes it after your approval, as in 1.5.0 |
| Caches of Composer and SwiftPM | Empties them after your approval, as in 1.5.0 |
| Build output inside a project: SwiftPM `.build/out` or its intermediate parts, Xcode `DerivedData/Build` | Deletes one folder after your approval |
| Build output of Next.js (`.next`) | Shows only |
| One idle simulator that runs | Shuts it down after your approval; what an open app has not saved is lost |
| One simulator that is shut down | Erases it after your approval; the simulator itself stays |
| One runtime that no simulator uses | Removes it after your approval; never one that Loadvian needs (iOS 26.5, iOS 27.2) |
| Caches of npm, pip, uv, Yarn, pnpm, Homebrew | Measures only |
| Data of AI tools, browsers, archives, dependency folders, your documents | Never deleted |

Nothing is cleaned automatically, and no AI agent can start any of this.

## When Loadvian refuses

- something changed after you approved it, or the approval is older than two minutes
- a build, a test, a server or another program uses the object, or Loadvian could not find out
- the project changed within the last hour, Git tracks files in the folder, or it holds something the build tool did not write
- memory is under pressure: **scans of the whole disk, the storage map and the removal of build output do not start** until macOS reports normal memory pressure. The page then shows the last look with its date, or nothing; it does not queue the scan
- an agent holds the simulator, or any simulator runs (runtime)

## Known limits

- **There is no way back.** Before the deletion starts, any doubt puts the folder back. Once it has started, an interruption leaves a part, which Loadvian shows and finishes only after a new approval.
- **What cannot be undone:** deleting build output, emptying a package cache, erasing a simulator and removing a runtime. Build output and packages are made or downloaded again when a project needs them; the apps, data and accounts inside an erased simulator are lost; a runtime has to be downloaded again.
- **The size Xcode reports is not the gain.** Two resets freed 0.2 and 0.3 GB where Xcode had reported 4.8 and 5.7 GB; one runtime freed 12.2 GB where it had reported 8.0 GB.
- Whether an interrupted reset took place cannot be seen from outside. You look and release it.
- **How reset and runtime removal were tried:** on disposable simulators and one disposable runtime, with a development build and an isolated service. The shipped build beside the production service has not erased a simulator or removed a runtime yet, a real lease as the reason for a refusal was tested automatically only, and an interruption during a runtime removal was not tried on a real one.
- **Where the sizes were measured:** the resets on disposable iOS 27.2 simulators and the runtime removal on one disposable runtime, with development builds on 2026-12-25, not with this signed build.
- Resets, runtime removals and project build output cleaned with a test build before rc.2 appear in the history without a result, or not at all.
- Loadvian does not close programs or shut a simulator down without you.
- **An idle simulator can still be one you need:** an app that only waits, also at a breakpoint, uses no processor time. The question says so. A simulator whose programs change while it is measured counts as busy; try again a moment later.
- **How the shutdown was tried:** once, on a disposable iOS 27.2 iPhone with a development build. The Mac had about 1.6 GB more memory available afterwards; yours will differ.
- A terminal or an editor that is open in a project counts as use; its build output is then refused.
- A new simulator sets itself up after its first start; optimizing it in the first minutes can end as "partly applied". Restoring works.
- Places that only root or Full Disk Access can read stay "not measured".
- Checked on one Mac (Apple M4, 16 GB, macOS 27.3) with one real project per kind.

## Requirements

Apple silicon, macOS 26 or later.

## Since 1.4.0

1.5.0 was not published. If you come from 1.4.0, its changes are new for you as well: emptying the caches of Composer and SwiftPM after your approval, projects in folders you add, storage growth, and the ordinary quit of open apps ([notes of 1.5.0](https://github.com/onemsoft/loadvian/blob/main/release/v1.5.0/RELEASE_NOTES.md)).

## Upgrade

Quit Loadvian, replace the app, open it again. Store format and protocol are those of 1.4.0 and 1.5.0; nothing is migrated. Before going back to an older version, settle every open cleanup first ([upgrade and rollback](https://github.com/onemsoft/loadvian/blob/main/docs/upgrade-and-rollback.md)).
