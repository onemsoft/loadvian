# Loadvian 1.6.0 — release manifest (v1.6.0-rc.1, 2026-12-26)

**Source accepted (D-440). Signed, notarized, stapled and verified. Installed on the reference Mac on 2026-12-26. Not published.** The DMG below is final: it is installed and published as it is, never rebuilt or changed.

> **Superseded for publication (D-441, 2026-12-26).** The Product Owner decided not to publish rc.1. The artifact stays as it is, unchanged and installed on the reference Mac; rc.2 gets a manifest of its own after its technical acceptance.

| Item | Value |
|---|---|
| Version | app, CLI and service 1.6.0; IPC 8; store schema 6 (no migration) |
| Accepted source | `456f6c50505f69a770d6eed023c0842f8f95d53e` |
| Packaging `HEAD` | `7353901b5be0a14d560b38438aec49bba737bc9d` (documents only after the accepted source) |
| Source equivalence | `git diff 456f6c5 7353901 -- Sources Tests Package.swift scripts assets THIRD_PARTY_NOTICES.md` is empty |
| Artifact | `build/release/v1.6.0/rc.1-7353901/Loadvian-1.6.0.dmg` |
| Size | 23,458,098 bytes |
| SHA-256, after stapling | `658295cdadc8d20fed6ca47744829292cce5ffd03be8c950d6a346bd731f2544` ([file](Loadvian-1.6.0.dmg.sha256)) |
| Signature | Developer ID Application: Onur KIRICI (V8UM4MK8DB); Hardened Runtime on app, CLI and service; secure timestamps 2026-12-26; no entitlements |
| Notarization | `c89b2ad0-7c36-47da-ba55-dd57908de0ff`, **Accepted**, no issues; ticket stapled to the DMG |
| Identity, platform | `com.onemsoft.labs.loadvian`, arm64, macOS 26.0 or later |
| Build environment | macOS 27.3.1 (26C91), Xcode 27.3 (27C47), Swift 6.4.4, Apple silicon, normal memory pressure before the run |

SHA-256 of the signed programs: `SRMApp` `508cde0ad9678514d5680b9f86380b64389d7952d80e9a7a258e1ed58bde37a2`, `loadviand` `cbca86a2d5c8c433c496ff1168be40f90ce9d79a1c95fd97aa5f724e1fe0c93f`, `loadvian` `cc0416a7a4bf09b1f9ac67282bc4d22e571958bf00d705468bce6414f403e99f`.

## Verification of the artifact

One run of `scripts/release/package-release.sh` (exit 0). Then, on the DMG and the app inside it (mounted read-only), all with exit 0: `hdiutil verify`, `codesign --verify --strict` (DMG, app with `--deep`, each program), `xcrun stapler validate`, `spctl` for the DMG and the app (accepted, Notarized Developer ID), `lipo`, `vtool` (arm64, 26.0), `--version` of CLI and service (1.6.0, protocol 8). The ticket is on the DMG, not on the app (S-1904).

**Signed programs on synthetic folders:** 36 of 36 checks with the programs copied from the DMG, own home, state and socket, mixed with the installed signed 1.5.0: SwiftPM and Xcode output deleted only after the typed code, everything else identical; Next.js refused without a question; refusals, trial options, needed runtimes, interruption and recovery; MCP names no tool that deletes. Afterwards the runtimes and simulators were the same and the installed 1.5.0 still ran.

Full output: `build/validation-m21/signed/` (local).

## Gates in this source

- `CleanupReleaseGate.developerArtifacts`: `swiftpm_build`, `xcode_build` (D-438). `next_build` is **closed** (D-439).
- `CleanupReleaseGate.simulatorReset`, `runtimeRemoval`: open, only beside a service in the default namespace (D-438, TD-4030).
- `CleanupReleaseGate.packageCaches`: `composer`, `swiftpm`. npm, pip, uv and Yarn 1 closed. Unchanged.
- `OptimizationReleaseGate.defaultNamespaceExecution`: open; iOS 26.5 (23F73) iPhone, iOS 27.2 (24B8117) iPhone and iPad.

Every run needs the user's own approval.

## Evidence

| Step | State |
|---|---|
| Full regression | 1,063 tests, 0 failures, at `30d2f11`. The later difference (one gate constant, texts, app views) was covered by targeted tests, not by a second full run |
| Independent review | Claude Fable 5.2, separate session, two looks ([record](../../docs/reviews/v1.6.0-final-independent-review.md)): GO for technical acceptance, reset, SwiftPM, Xcode, signing; runtime removal CONDITIONAL GO; Next.js NO-GO, closed. No audit by a model of another provider |
| Physical trials | V-4009, V-4010, V-4013 and the approval window, with development builds and an isolated service (`docs/phases/m21-validation-plans.md`, `docs/phases/m21-production-readiness.md` §5) |
| Installation on the reference Mac | done 2026-12-26 on the Product Owner's instruction (see "Installation record") |
| V-4014 (S-1), window of the installed signed build | **passed** 2026-12-26: `.build/out` of a SwiftPM and `dd/Build` of an Xcode project made for this (62 and 301 files) deleted beside the production service, each after its own approval; the result was shown, the other 9 files identical by SHA-256, the SwiftPM project built again, nothing open in `cleanup recover`. The Product Owner chose the folder in the macOS panel, Claude pressed the rest |
| V-4011 | open. A first reading on 2026-12-26, 11 h after the start with sleep in between, **window open**: app 0.8 % of one core and 114 MB, service 0.3 % and 6.8 MB (one sample of 60 s). The closed window was not measured |
| Checks by hand (V-2901, V-4012) | done 2026-12-26, reported by the Product Owner as a whole, without findings ([list, Turkish](../../docs/phases/v1.6.0-manual-checklist.md)) |
| Publication | open, on the Product Owner's instruction. `loadvian.acceptedCommit` is set by the PO only |

## Known limitations

- The window for a runtime removal was not tried with a real runtime.
- TD-4018, TD-4020: long daily use. TD-4029 to TD-4032: open items of the review.

## Installation record (2026-12-26)

| Step | Result |
|---|---|
| Before | 1.5.0 running. Store: schema 6, `integrity_check` ok; 0 leases, sessions, workloads and open cleanup operations; activation off; no build, no booted simulator |
| Backup | `~/Library/Application Support/Loadvian/authority-v1.5.0-pre-v1.6.0-20261226`, identical (`diff -r`), taken after the app and the service had ended. Older backups untouched |
| 1.5.0 kept | Moved to `~/Applications/Loadvian-1.5.0.app`, signature valid |
| Install | DMG checksum matched; the installed app is identical to the one in the DMG; `codesign` and `spctl` (Notarized Developer ID) passed |
| Service | `loadviand 1.6.0 protocol 8`, default namespace, mode normal, schema v6, no migration |
| Data | Row counts identical except the start itself (`daemon_instances` 25 → 26, `audit_events` 183 → 184); activation still off; settings unchanged |
| Not checked at installation | The checks by hand (V-2901, V-4012; done later the same day), long use (V-4011) |

Way back: quit, move 1.6.0 away, put 1.5.0 back. The store has the same schema, so the backup is not needed. First let `loadvian cleanup recover` show nothing open (`docs/upgrade-and-rollback.md` §14).
