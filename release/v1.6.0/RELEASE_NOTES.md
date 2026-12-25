# Loadvian 1.6.0

*Candidate. Not released.*

## What's new

- **Storage map.** What fills the disk, by group. What could not be measured is a row of its own and is never called junk.
- **Get more free space.** Name an amount. Loadvian says what it can clean, what you can do yourself and where, what needs a look first and what is protected. When the amount cannot be reached safely, it says so.
- **Runtimes explain themselves.** Which simulators use a runtime, whether Loadvian needs it, and the way in Xcode.
- **Large open apps that are not offered** are shown with the reason, for example a browser that is connected to Claude or ChatGPT.
- **Simulator optimization on iOS 27.2** (24B8117), iPhone and iPad, besides iOS 26.5 (23F73) on iPhone.
- **Build output inside projects**, **resetting one simulator** and **removing one unused runtime**, each after your own approval of exactly that object.

## What Loadvian can do with each kind of data

| Data | 1.6.0 |
|---|---|
| Build output of one Xcode project in DerivedData (Xcode 27.3, 27C47) | Deletes it after your approval, as in 1.5.0 |
| Caches of Composer and SwiftPM | Empties them after your approval, as in 1.5.0 |
| Build output inside a project: SwiftPM `.build/out`, Xcode `DerivedData/Build` | Deletes one folder after your approval |
| Build output of Next.js (`.next`) | Shows only |
| One simulator that is shut down | Erases it after your approval; the simulator itself stays |
| One runtime that no simulator uses | Removes it after your approval; never one that Loadvian needs (iOS 26.5, iOS 27.2) |
| Caches of npm, pip, uv, Yarn, pnpm, Homebrew | Measures only |
| Data of AI tools, browsers, archives, dependency folders, your documents | Never deleted |

Nothing is cleaned automatically, and no AI agent can start any of this.

## When Loadvian refuses

- something changed after you approved it, or the approval is older than two minutes
- a build, a test, a server or another program uses the object, or Loadvian could not find out
- the project changed within the last hour, Git tracks files in the folder, or it holds something the build tool did not write
- memory is under pressure (build output)
- an agent holds the simulator, or any simulator runs (runtime)

## Known limits

- **There is no way back.** Before the deletion starts, any doubt puts the folder back. Once it has started, an interruption leaves a part, which Loadvian shows and finishes only after a new approval.
- **The size Xcode reports is not the gain.** Two resets freed 0.2 and 0.3 GB where Xcode had reported 4.8 and 5.7 GB; one runtime freed 12.2 GB where it had reported 8.0 GB.
- Whether an interrupted reset took place cannot be seen from outside. You look and release it.
- **How reset and runtime removal were tried:** on disposable simulators and one disposable runtime, with a development build and an isolated service. The shipped build beside the production service has not erased a simulator or removed a runtime yet, a real lease as the reason for a refusal was tested automatically only, and an interruption during a runtime removal was not tried on a real one.
- A terminal or an editor that is open in a project counts as use; its build output is then refused.
- A new simulator sets itself up after its first start; optimizing it in the first minutes can end as "partly applied". Restoring works.
- Places that only root or Full Disk Access can read stay "not measured".
- Checked on one Mac (Apple M4, 16 GB, macOS 27.3) with one real project per kind.

## Requirements

Apple silicon, macOS 26 or later.

## Upgrade

Quit Loadvian, replace the app, open it again. Store format and protocol are those of 1.5.0; nothing is migrated. Before going back to 1.5.0, settle every open cleanup first ([upgrade and rollback](https://github.com/onemsoft/loadvian/blob/main/docs/upgrade-and-rollback.md)).
