# Changelog

All notable changes to Loadvian are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [1.6.0] — 2026-12-29

Contains 1.5.0, which was not published on its own. Full notes: [release/v1.6.0/RELEASE_NOTES.md](release/v1.6.0/RELEASE_NOTES.md).

### Added

- Storage map: what the volume is used for, with everything that was not measured shown as such (Storage page, `loadvian map`).
- Recovery plan for a wanted amount of free space: what Loadvian can clean, what you can do by hand and where, what needs a look and what is protected. It says when the goal cannot be reached safely.
- Every simulator runtime says why it stays: which simulators need it, whether Loadvian needs it, or that nothing uses it, with the way in Xcode.
- Large open apps that Loadvian does not ask to quit are shown with their reason. Known helpers of Claude and ChatGPT in browsers are named.
- Build output inside projects, git worktrees and marked build copies are listed with what speaks against removing them (`loadvian artifacts`, Storage page). One folder of a SwiftPM or Xcode project can be deleted after your approval.
- One simulator that is shut down can be erased, and one runtime that nothing uses can be removed, each after your approval (app, `loadvian maintenance`).
- One idle simulator can be shut down after your approval, to give its memory back.
- When release symbols keep a Swift build folder, its intermediate parts can still be deleted after your approval.
- The storage map and the plan show the last look with its date. Advice names lasting load and growth.
- One history of everything Loadvian deleted, reset or removed (app, `loadvian cleanup history`).
- Git worktrees with git's own command to copy, and the build output in the temporary folder of Claude Code.
- An interrupted removal is shown and finished only after a new approval.
- Optimizing a running simulator also works on iOS 27.2 (24B8117), iPhone and iPad.

### Changed

- A file handle whose volume is gone no longer makes every deletion on the Mac refuse.
- The check for open files repeats an incomplete answer up to three times before it refuses.
- A closed window gives its views back.
- Optimizing waits for services that end slowly before it reports the result.

## [1.5.0] — not published on its own, part of 1.6.0

Full notes: [release/v1.5.0/RELEASE_NOTES.md](release/v1.5.0/RELEASE_NOTES.md).

### Added

- Emptying the download cache of **Composer** or **SwiftPM** after your approval, in the app or with `loadvian cleanup run composer|swiftpm`. The tool's own command does it, on that one folder. Accepts Composer 2.11 and later 2.x (tried on a real cache with 2.11.3 only) and works with the SwiftPM of Xcode 27.3 (27C47); other versions are refused.
- Package caches of npm, pnpm, Yarn, pip, uv and Homebrew are measured only. Loadvian does not empty them.
- Folders and projects: dependency folders, large files, old packages, files with the same content and build data without a project, in folders you add (`loadvian discover`). Nothing is deleted.
- What grew since an earlier storage scan.
- Open apps with their memory; an app can be asked to quit, the ordinary way.

### Changed

- Before a deletion Loadvian reads the open and mapped files of every process of the user to the end, with documented system calls only, and refuses when an answer is incomplete.
- The result of a cleanup names what the tool left, and "Deleted" is shown only when nothing of what you approved is left.
- `loadvian cleanup plan`: the sum "Recoverable" now covers build output and the package caches Loadvian can empty. JSON fields are unchanged.

### Not included

- Emptying the caches of npm, pip, uv and Yarn 1: measured, not enabled.
- Deleting dependency folders, AI tool data, simulators, runtimes or whole DerivedData folders. Automatic cleanup.
- Simulator optimization on iOS 27.x and on iPad simulators.

## [1.4.0] — 2026-12-24

Full notes: [release/v1.4.0/RELEASE_NOTES.md](release/v1.4.0/RELEASE_NOTES.md).

### Added

- Smart Optimize: what to clean for a wanted amount of space, and why the rest stays (Storage page, `loadvian cleanup goal`).
- Deleting the build output of one Xcode project after your approval, in the app or with `loadvian cleanup run`. The files are deleted permanently. Verified with Xcode 27.3 (27C47) only; other versions are refused.
- A running simulator that hardly uses the processor is named as "seems idle".
- Official cleanup commands of Homebrew, npm, pnpm, Composer, SwiftPM and simulator runtimes, to copy (`loadvian cleanup guide`). Loadvian does not run them.
- Cleanup records can be removed on request.

### Changed

- Simulator optimization no longer needs SimSlim. JSON: the refusal codes `provider_not_installed` and `provider_incompatible` and the recommendation rule `compatibility.optimizer` no longer occur.
- Grok Build is recognized as the renamed Cursor.

### Fixed

- Recommendations and process readings stayed frozen when the window was covered at the start.

### Not included

- Cleanup of anything else: whole DerivedData folders, simulators, runtimes, caches and AI data are never deleted.
- Automatic cleanup. Nothing is deleted without an approval for that folder.
- Simulator optimization on iOS 27.x and on iPad simulators.

## [1.3.0] — 2026-12-23

Versions 1.1.0 and 1.2.0 were never published; 1.3.0 contains their features. Full notes: [release/v1.3.0/RELEASE_NOTES.md](release/v1.3.0/RELEASE_NOTES.md).

### Added

- Simulator intelligence: every simulator with runtime, state and disk usage measured on request; installed apps read without booting.
- Storage intelligence by category and a cleanup plan with a preview (analysis only).
- AI Workspace: read-only view of the disk space used by Claude, Cursor and Codex, with growth between saved scans and probable project attribution.
- Recommendations: one advisor for the app, `loadvian recommendations` and the MCP tool `get_recommendations`.
- MCP: 17 read-only tools (new: `plan_storage_recovery`, `get_recommendations`, `get_ai_workspace`, `get_optimization_eligibility`) and 7 coordination tools.
- Session optimization of a running simulator (stops background services until its next start, writes no setting), for iOS 26.5 (23F73) iPhone simulators only. Each stop command is bound to the approved start of the simulator: it is created suspended and resumed only as a child of that start, so a simulator that was restarted in between is not touched. A simulator with an unfinished operation is offered a check, not another optimization.
- A redesigned app: one design language, a command palette, clearer approval and recovery sheets.

### Changed

- The service speaks IPC protocol 8 (2–7 keep working) and store schema 6. Upgrade the app as a whole.
- The service states `not running`, `older version`, `refused` and `unavailable` are named the same way in the app, the CLI and MCP.

### Not included

- Cleanup execution: no release build contains code that deletes build output or any other file.
- AI data cleanup of any kind.
- Simulator optimization on iOS 27.x and on iPad simulators.

## [1.0.0] — 2026-12-10

First public release.

### Added

- Native macOS app (SwiftUI) with Overview, Resources, Simulators, Storage, Active Management, Workloads, Queue, Policies, Sessions, Integrations and Settings; English and Turkish.
- Menu bar extra with normal, warning, critical and unavailable states.
- Optional local notifications, optional open at login and optional background-service startup (all off by default).
- Background service `loadviand`: per-user coordinator over a local Unix socket with SQLite (WAL) state, sessions, exclusive fenced simulator leases, workload admission and a FIFO queue.
- Resource policy engine: admission decisions `allow`, `reuse`, `wait`, `defer`, `deny`, `request_user_approval` based on memory pressure, swap activity, CPU, disk and build slots.
- Active management, off by default: user-enrolled simulators, user-authorized projects, single-use approvals for boot and shutdown, and a real `xcodebuild` adapter with fixed arguments and managed DerivedData.
- `loadvian` CLI with `--json` output for status, resources, devices, runtimes, storage, policy, workloads, queue, leases, approvals and production.
- `loadvian mcp`: local stdio MCP server with 13 read-only tools and 7 coordination tools; no network listener, no telemetry.
- Read-only storage summary for developer data (DerivedData, simulators, runtimes, caches) with dry-run plans.
- Optional SimSlim provider detection (read-only).
- Signed (Developer ID) and notarized DMG distribution.

### Known limitations

- Apple silicon and macOS 26+ only; tested on macOS 27.2.1 with Xcode 27.2.
- Claude Code verified as a real MCP client; Cursor partially verified; Codex not yet verified.
- No cleanup execution. Coordination applies only to participating agents configured to use Loadvian.
- Overhead measured on one Mac in single runs; energy impact not measured.

[1.0.0]: https://github.com/onemsoft/loadvian/releases/tag/v1.0.0
