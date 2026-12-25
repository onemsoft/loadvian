# Loadvian 1.5.0 — release manifest (v1.5.0-rc.1, 2026-12-25)

**Source accepted (D-421). Signed, notarized, stapled and verified. Installed on the reference Mac on 2026-12-25. Not published.** The DMG below is final: it is installed and published as it is, never rebuilt or changed.

| Item | Value |
|---|---|
| Version | app, CLI and service 1.5.0; IPC 8; store schema 6 (no migration) |
| Accepted source | `3d01d10af71b1b8627f9c52e9bdf512c8d355e06` |
| Packaging `HEAD` | `b9d11950c74876c20769418b17c85cec6a7e0be2` (documents only after the accepted source) |
| Source equivalence | `git diff 3d01d10 b9d1195 -- Sources Tests Package.swift scripts assets THIRD_PARTY_NOTICES.md` is empty; the tree objects are identical |
| Artifact | `build/release/v1.5.0/rc.1-b9d1195/Loadvian-1.5.0.dmg` |
| Size | 22,004,489 bytes |
| SHA-256, after stapling | `ab886bfc89107ce47b4bc3572aad51fb78198d0b3fc010a816a947b6cda7a81e` ([file](Loadvian-1.5.0.dmg.sha256)) |
| Signature | Developer ID Application: Onur KIRICI (V8UM4MK8DB); Hardened Runtime on app, CLI and service; secure timestamps 2026-12-25; no entitlements |
| Notarization | `fc44e6f8-51ae-4fa0-9cad-b8a0cfbf50a5`, **Accepted**, no issues; ticket stapled to the DMG |
| Identity, platform | `com.onemsoft.labs.loadvian`, arm64, macOS 26.0 or later |
| Build environment | macOS 27.3.1 (26C91), Xcode 27.3 (27C47), Swift 6.4.4, Apple silicon, normal memory pressure |

SHA-256 of the signed programs: `SRMApp` `3c60c2591ea78ac21bbe680c7c55a71945c9fb7d448db70a39414588baf0f897`, `loadviand` `cc7aaae48bb3984ff5b7c0831891c964bcbe5da217842f906d8f1658bdb7139e`, `loadvian` `88f8578376ecd3ed31fb4a33384718f14121317eee8f7b42fc2a9d397aacd442`.

## Verification of the artifact

One run of `scripts/release/package-release.sh` (exit 0) built, signed, notarized and stapled. Then, on the DMG and on the app inside it (mounted read-only):

| Command | Exit | Result |
|---|---|---|
| `hdiutil verify <dmg>` | 0 | checksum valid |
| `codesign --verify --strict <dmg>` | 0 | valid, satisfies its requirement |
| `xcrun stapler validate <dmg>` | 0 | ticket valid |
| `spctl --assess --type open --context context:primary-signature <dmg>` | 0 | accepted, Notarized Developer ID |
| `codesign --verify --strict --deep <app>` | 0 | valid; app, `loadviand` and `loadvian` also checked one by one |
| `spctl --assess --type execute <app>` | 0 | accepted, Notarized Developer ID |
| `codesign -dvvv`, `--entitlements -` on the three programs | 0 | team V8UM4MK8DB, `flags=runtime`, timestamp, no entitlements |
| `lipo -archs`, `vtool -show-build` | 0 | arm64, minimum 26.0 |
| `loadvian --version`, `loadviand --version` | 0 | 1.5.0; 1.5.0 protocol 8 |
| `xcrun stapler validate <app>` | 65 | **expected:** the ticket is on the DMG, not on the app (S-1904). After copying, the first start asks Apple online |

Full output: `build/validation/signed-rc.1-b9d1195/` (local).

## Signed programs on synthetic folders

31 of 31 checks with the programs copied from the DMG, own home, state directory and socket: Composer, SwiftPM and build output are cleaned only after the typed code, every other file identical by SHA-256; npm, pip, uv and Yarn 1 refused without a question; no terminal, wrong code, open file and the CLI of another installation refused; trial options unavailable; MCP names no tool that cleans. uv and Yarn 1 are not installed on this Mac and were refused for that reason; that they are closed is covered by the unit tests. The real caches, `DerivedData`, the store folder and the installed 1.4.0 were identical before and after (names, sizes and dates; the app by SHA-256).

## Gates in this source

- `CleanupReleaseGate.defaultNamespaceExecution` is `true` (D-304): build output of one Xcode project.
- `CleanupReleaseGate.packageCaches` is `composer`, `swiftpm` (D-417). npm, pip, uv and Yarn 1 are closed.
- `OptimizationReleaseGate.defaultNamespaceExecution` is `true` (D-285), iOS 26.5 (23F73) iPhone simulators only. Unchanged.

Every run needs the user's own approval.

## Evidence

| Step | State |
|---|---|
| V-4007 | Composer and SwiftPM passed, npm **blocked** (`docs/phases/v4007-report.md`) |
| Full run at `3d01d10` | 968 tests: 956 passed (one of them, the 1.2.0-rc2 compatibility test, run separately), 0 failed, 12 skipped. An earlier run with other work beside it had one failure (TD-4018) |
| Release binaries on synthetic folders | 31 of 31 checks, unsigned build |
| Bundle without signing | layout, `Info.plist`, no entitlements: checked |
| Independent difference audit | CONDITIONAL GO, 2026-12-25; no Critical, High or Medium finding ([record](../../docs/reviews/v1.5.0-rc1-independent-review.md)). second round: A CONDITIONAL GO, B GO, C and D CONDITIONAL GO, E NO-GO. L-2 accepted (D-419) |
| Checks by hand | open ([list, Turkish](../../docs/phases/v1.5.0-rc1-report.md)) |
| Mixed versions with real 1.4.0 binaries | 4 of 4 scenarios passed (auditor, `docs/upgrade-and-rollback.md` §13) |
| Signing and notarization | done 2026-12-25 (D-421) |
| Signed binaries from the DMG on synthetic folders | 31 of 31 checks |
| Installation on the reference Mac | done 2026-12-25 on the Product Owner's instruction (see "Installation record") |
| Publication | open, on the Product Owner's instruction |
| Source acceptance | **GO** for `3d01d10` (PO, D-421). `loadvian.acceptedCommit` is set by the PO only, before a push |

## Known limitations

- TD-4018: needless refusals while many short processes start and end; judged in daily use before a public release.
- Real caches were tried under 10 MB on one Mac, Composer 2.11.3 only. No amount of free space is promised.
- App, CLI and service must be of one version (`docs/upgrade-and-rollback.md` §13).
- TD-4020: with the window closed the app uses about 1 % of one core after some use, 0.3 % after a new start.
- Accessibility of the signed build was not checked by hand (V-2901). Performance was measured (V-2902, `docs/benchmarks/v1.5.0-signed-performance.md`).
- Simulator optimization: iOS 26.5 (23F73) iPhone simulators only.

## Installation record (2026-12-25)

| Step | Result |
|---|---|
| Before | 1.4.0 was installed and not running. Store: schema 6, `integrity_check` ok, 0 leases, sessions, queued requests and cleanup operations, activation off. No build, no booted simulator |
| Backup | `~/Library/Application Support/Loadvian/authority-v1.4.0-pre-v1.5.0-20261225`, byte-identical. Older backups untouched |
| 1.4.0 kept | Moved to `~/Applications/Loadvian-1.4.0.app`, signature valid |
| Install | DMG checksum matched; the installed app is identical to the one in the DMG; `codesign` and `spctl` (Notarized Developer ID) passed on `/Applications/Loadvian.app` |
| Service | `loadviand 1.5.0 protocol 8`, default namespace, mode normal, schema v6, no migration |
| Data | All rows identical except the start itself (`daemon_instances` 22 → 23, `audit_events` 174 → 175); app settings identical except the window position |
| Checked without changing anything | Overview, Recommendations, Simulators, Storage with a full scan, Smart Optimize, AI Workspace; preview of the Composer and SwiftPM caches in the app and closing it with Cancel; npm and pip not offered; MCP names no tool that cleans. Afterwards the real caches and `DerivedData` were unchanged (names, sizes and dates to a depth of six folders), the cleanup history empty |
| Quit and start again | App and service end; the new start connects, nothing open |
| Not checked | Escape in the approval window, the menu bar panel; uv and Yarn 1 (not installed). Report: `docs/phases/v1.5.0-install-report.md` |
