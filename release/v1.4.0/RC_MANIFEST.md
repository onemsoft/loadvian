# Loadvian 1.4.0 — release candidate manifest (M18, 2026-12-24)

**Accepted at `df54aed` and published on 2026-12-24 (D-305).** Installed on the reference Mac on 2026-12-24 on the Product Owner's instruction (see "Installation record").

| Item | rc-e975e70 |
|---|---|
| Source | `e975e7004f677ece1eb5e6dd4047f0ba69318cf0` (branch `claude/project-thread-405u3h`, local, not pushed). `Sources`, `Tests`, `Package.swift` and `scripts` equal the checked `1c089d826b0ac699ce7333d620dadd33dbf5eb3f` |
| Artifact | `build/release/v1.4.0/rc-e975e70/Loadvian-1.4.0.dmg` |
| Size | 20,826,431 bytes |
| SHA-256 | `c8ec1614b163bd3257c85c68523e29e7a349644cff4715c8eaa641f14817907a` |
| Signature | Developer ID Application (V8UM4MK8DB), Hardened Runtime, secure timestamp, no entitlements; `codesign --verify --strict --deep` passed |
| Notarization | `28708c4b-dc51-4d39-b03d-f323af374355`, Accepted, stapled; `stapler validate` and `spctl` (Notarized Developer ID) passed |

Common: app, CLI and service 1.4.0, IPC 8, store schema 6 (no migration from 1.3.0), arm64, macOS 26.0+.

## Gates in this source

- `CleanupReleaseGate.defaultNamespaceExecution` is `true` (D-304): the build output of one Xcode project, after approval, nothing else.
- `OptimizationReleaseGate.defaultNamespaceExecution` is `true` (D-285), iOS 26.5 (23F73) iPhone simulators only.

## Evidence

| Step | State |
|---|---|
| V-2601, first cleanup of one real folder | passed 2026-12-24 (`docs/storage-cleanup.md` §10.16) |
| Independent audit (D-302) | CONDITIONAL GO on `bc412e6`, `c24a7eb` and, for the open gate, `1c089d8`; no blocking finding (`docs/reviews/v1.4.0-m18-independent-review.md`) |
| V-3104, optimize and restore with the built-in list on a disposable iOS 26.5 iPhone | passed (`docs/simslim-integration.md` §11.6) |
| Full run | 908 tests at `1c089d8`, 0 failures, normal memory pressure; tests on a real simulator skip themselves |
| Release binaries on synthetic folders (redirected home, own state and socket, default namespace) | 24 of 24 checks passed, repeated with the signed binaries from the DMG, see below |
| V-3101 upgrade from 1.0.0 | passed on an isolated store (`docs/upgrade-and-rollback.md` §12) |
| V-2603 Xcode at release | the verified build 27.3 (27C47) is the installed one |
| V-3103 Smart Optimize by hand | passed (`docs/storage-cleanup.md` §10.15) |
| Decision on the cleanup gate | open for build output (PO, D-304) |
| PO acceptance of a SHA (`loadvian.acceptedCommit`) | open (PO) |

## Release binaries on synthetic folders (2026-12-24)

First `swift build -c release`, then the signed binaries from the DMG: same result. Four synthetic projects in a redirected home; the service ran in the default namespace with its own state directory and socket. The user's files, the installed service and its store were not used.

- **Authorized:** after the typed code, 308 entries (151.2 MB) of one project deleted, all other files identical by SHA-256, the record agrees with the disk.
- **Interrupted:** CLI, then service killed during the deletion; `recover` settled the operation and deleted nothing, `finish` needed a new approval and removed the rest.
- **Refused, nothing changed:** no terminal; wrong code; no service; service of a test namespace; CLI of another installation; foreign process that claims to be the app or the CLI; unknown folder; another category; symbols of a device build; build database in use; a file of the build open in another process; test home and trial folder in a release build. MCP offers no tool that cleans.
- Not repeated with the release binaries: an unknown Xcode version and a leased or running workload (covered by unit tests).

## Scope of the simulator features

| Condition | State in 1.4.0 |
|---|---|
| Optimize and restore on iOS 26.5 (23F73) iPhone | Verified on disposable devices (V-2501, V-2504, V-2506 to V-2508, V-3104) |
| iOS 27.x and iPad (V-2505, Q-058) | **Not verified, not included:** refused; the three installed iOS 27.2 devices answer `runtime_unsupported` |
| Erasing, deleting or creating simulators | Not included |
| "Seems idle" | Advice only; was never shown for a really idle simulator (TD-3110) |

## Installation record (2026-12-24)

| Step | Result |
|---|---|
| Before | App and service of 1.3.0 were not running. Store: schema 6, `integrity_check` ok, 0 leases, 0 sessions, 0 queued requests, 0 cleanup operations, activation off |
| Backup | `~/Library/Application Support/Loadvian/authority-v1.3.0-pre-v1.4.0-20261224`, all files identical by SHA-256. Older backups untouched |
| 1.3.0 kept | Moved to `~/Applications/Loadvian-1.3.0.app`, signature valid |
| Install | DMG checksum matched; app copied from the DMG; `codesign` and `spctl` (Notarized Developer ID) passed on `/Applications/Loadvian.app` |
| Service | `loadviand 1.4.0 protocol 8`, default namespace, mode normal, schema v6, no migration; the same after quitting and starting again |
| Data | AI projects (2), activation, authority and schema rows identical; audit events 170 → 172 (the start); app settings identical |
| Screens (TR) | Overview, Recommendations, Simulators, Storage, Smart Optimize, cleanup review, AI Workspace, Active Management, Settings open with the service connected. Recommendations agree with `loadvian recommendations`. While the window is covered they wait and catch up when it is visible |
| Cleanup, read-only | `cleanup plan` reports execution as available, only for build output. One preview opened with its exact contents; a second folder was refused because it contains something that is not build output. A run for an unknown folder and two foreign reservation requests were refused. `DerivedData` unchanged |
| Simulators | None started or changed; `optimize downgrade-check`: an older version can be used |
| Idle, one observation | app 0.0 %, service 0.1 % CPU; not a measurement series |

The app was quit afterwards; it was not running before either.

## Not checked

- **Deleting a real folder with the installed, signed build** (audit note D-8). The parts were checked separately: the signed binaries on synthetic folders and one real folder with a development build (V-2601).
- `brew upgrade` and an upgrade of a real 1.0.0 installation (isolated store only, V-3101).
- VoiceOver and keyboard-only use (V-2901), a performance series (V-2902), the rest of the menu bar panel (V-2801), Cursor and Codex as live MCP clients (V-2802, V-2803).
- Another Mac, another Xcode version (refused by design).

## Rollback to 1.3.0

`docs/upgrade-and-rollback.md`: finish an open cleanup, `loadvian optimize downgrade-check` must allow it, quit, put `~/Applications/Loadvian-1.3.0.app` back. The schema is the same.

## Publication (each step only on the PO's instruction)

Order as for 1.3.0 (`docs/distribution.md`): acceptance record, push of the branch, `main`, tag `v1.4.0`, GitHub release with the DMG and [the checksum](Loadvian-1.4.0.dmg.sha256) and [the notes](RELEASE_NOTES.md), cask in the tap ([prepared](../../packaging/homebrew/Casks/loadvian.rb)), website ([prepared texts](WEBSITE.md)). The date in `CHANGELOG.md` is 2026-12-24; change it if the release happens on another day. The DMG is never rebuilt.
