# Loadvian 1.6.0 — release manifest (v1.6.0-rc.2, 2026-12-29)

**Source accepted (D-463). Signed, notarized, stapled and verified. Installed on the reference Mac on 2026-12-29. Not published.** The DMG below is final: it is installed and published as it is, never rebuilt or changed. It replaces [rc.1](RC_MANIFEST.md), which is not published (D-441).

| Item | Value |
|---|---|
| Version | app, CLI and service 1.6.0; IPC 8; store schema 6 (no migration) |
| Accepted source | `09ad7d49cd62d35bd3ed3c391d510528b4f92a62` |
| Packaging `HEAD` | `f199e28e85d5ac874dd6f8cf288c9034d2e9cd45` (documents only after the accepted source) |
| Source equivalence | `git diff 09ad7d4 f199e28 -- Sources Tests Package.swift scripts assets THIRD_PARTY_NOTICES.md` is empty |
| Artifact | `build/release/v1.6.0/rc.2-f199e28/Loadvian-1.6.0.dmg` |
| Size | 24,093,867 bytes |
| SHA-256, after stapling | `e2b37ce9521b1af8b5182cdc0c755d6ec8a6741c477f02810f2c29c0af86d6f8` ([file](Loadvian-1.6.0-rc.2.dmg.sha256)) |
| Signature | Developer ID Application: Onur KIRICI (V8UM4MK8DB); Hardened Runtime on app, CLI and service; secure timestamps 2026-12-29; no entitlements |
| Notarization | `de218119-b747-41fe-a849-68a1d068e828`, **Accepted**, no issues; ticket stapled to the DMG |
| Identity, platform | `com.onemsoft.labs.loadvian`, arm64, macOS 26.0 or later |

SHA-256 of the signed programs: `SRMApp` `8244e98742d04884f3badd973ede2b3fbe3748d817bf2aba057d01bdfe00fc9e`, `loadviand` `e926b194e29d7af17f8bf5ae74e71ee6012964e0d9ea01c171c35dbaedac6086`, `loadvian` `f1ea0c118f1e9f164e48e4f74130d45cf7b08fd4638414c2736d9245bc7762ad`.

rc.1 and rc.2 both call themselves 1.6.0. The SHA-256 tells them apart.

## Verification of the artifact

One run of `scripts/release/package-release.sh` (exit 0). Then, on the DMG and the app inside it (mounted read-only), all with exit 0: `hdiutil verify`, `codesign --verify --strict` (DMG, app with `--deep`, each program), `xcrun stapler validate`, `spctl` for the DMG and the app, `--version` of CLI and service (1.6.0, protocol 8). The ticket is on the DMG, not on the app (S-1904).

**Signed programs on synthetic folders: 42 of 42 checks**, own home, state and socket, mixed with the signed 1.5.0. Besides the checks of rc.1: `node_modules` and `.next` are shown only, the shutdown refuses an unknown simulator, one that does not run and an isolated service.

The first run with the script of rc.1 gave 34 of 36. Both differences were followed up:

- The script expected five folders; `node_modules` is now listed as a sixth. The expectation was corrected.
- The 1.5.0 command beside the 1.6.0 service refused with `open_files_unknown`. It refuses the same way beside its own 1.5.0 service, while 1.6.0 deleted an equal folder at the same time. This fits the defect of older versions that D-459 fixes. The combination "1.5.0 command deletes beside the 1.6.0 service" was therefore not shown for rc.2; it passed with rc.1.

Full output: `build/validation-m21/signed-rc.2/` (local).

## Gates in this source

- `CleanupReleaseGate.developerArtifacts`: `swiftpm_build`, `xcode_build`. `next_build` and `node_modules` are closed. Deep cleanup and the SwiftPM lock rule are closed (D-455).
- `simulatorReset`, `runtimeRemoval`, `simulatorShutdown`: open, only beside a service in the default namespace.
- `packageCaches`: `composer`, `swiftpm`.
- `OptimizationReleaseGate.defaultNamespaceExecution`: open; iOS 26.5 (23F73) iPhone, iOS 27.2 (24B8117) iPhone and iPad.
- Coordination limits: those of 1.5.0 (D-462).

## Evidence

| Step | State |
|---|---|
| Full regression | 1,101 tests, exit 0, on `09ad7d4` |
| Independent review | Claude Fable 5.2, separate session, two looks ([record](../../docs/reviews/v1.6.0-sprint-independent-review.md)): technical acceptance GO, `simulatorShutdown` GO, signing CONDITIONAL GO; both conditions met (full run; idle measurement on a real simulator, D-463) |
| Physical trials | V-4015 and V-4016 partly passed, development builds ([report](../../docs/phases/v1.6.0-sprint-validation-report.md)) |
| Installation on the reference Mac | done 2026-12-29 on the Product Owner's instruction (below) |
| V-4011, publication | open, each on the Product Owner's instruction. `loadvian.acceptedCommit` is set by the PO only |

## Known limitations

- Shutting down a simulator from the window of the app was not tried with a real one, only with sample data; the command was.
- An idle simulator counts as busy while it settles after its start (3 min 45 s in one measurement) and in about one of six readings later.
- Those of [rc.1](RC_MANIFEST.md) that this manifest does not name as closed.

## Installation record (2026-12-29)

| Step | Result |
|---|---|
| Before | rc.1 running; store schema 6, `integrity_check` ok; 0 leases, sessions and open cleanup operations; activation off; no build, no booted simulator |
| Backup | `authority-v1.6.0-rc.1-pre-rc.2-20261229` and `artifact-operations-pre-rc.2-20261229`, identical (`diff -r`), taken after the app and the service had ended |
| rc.1 kept | Moved to `~/Applications/Loadvian-1.6.0-rc.1.app`, signature valid |
| Install | DMG checksum matched; the installed app is identical to the one in the DMG; `codesign` and `spctl` (Notarized Developer ID) passed |
| Service | `loadviand 1.6.0 protocol 8`, default namespace, mode normal, schema v6, no migration |
| Data | Row counts identical except the restart itself (`daemon_instances` 26 to 27, `audit_events` 351 to 353); activation still off; settings unchanged; two earlier cleanups appear in the history without a result, as the release notes say |
| Not checked | The window of this build was not looked at by the agent; long use |
