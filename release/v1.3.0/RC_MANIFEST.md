# Loadvian 1.3.0 — local release candidate manifest (M14, 2026-12-23)

Not published. **Not installed.** Installation needs a separate Product Owner approval of exactly this source commit and artifact.

| Item | rc-0510304 |
|---|---|
| Source | `0510304b143842bb4a8e91a8bc0e7a2351cf2123` (branch `claude/project-thread-ytrfog`, local, not pushed) |
| Artifact | `build/release/v1.3.0/rc-0510304/Loadvian-1.3.0.dmg` |
| Size | 20,048,687 bytes |
| SHA-256 | `4478e91a8aae84140a2860916df74579ba7341efa248d19f7e8d4b082eb15b6b` |
| Signature | Developer ID Application (V8UM4MK8DB), Hardened Runtime, secure timestamp, no entitlements; `codesign --verify --strict --deep` passed |
| Notarization | `9bc89798-c259-47ad-8c53-b6ad9b452b6a`, Accepted, stapled; `stapler validate` and `spctl` (Notarized Developer ID) passed |

Common: app, CLI and service 1.3.0, IPC 8, store schema 6 (no migration from 1.2.0 rc2), arm64, macOS 26.0+.

## What this build does

- Session optimization is **on** (D-285) for iOS 26.5 (23F73) iPhone simulators only; every other system build and every iPad is refused. Stop commands are bound to one start of the simulator (D-284).
- Cleanup is plan and preview only: `loadvian cleanup run` answers `feature_disabled` (checked on this build).
- The development option `--observe-simulators` is refused (checked on this build).

## Evidence

- Review of `e1a286b` (D-279) and the targeted audit of `40325aa..cbb7baa` in a separate session (D-286): may ship with the gate open, conditions met in `0510304`.
- Full run at `8dffb21`: 865 tests, 0 failures. Targeted runs afterwards: 266 tests at `cbb7baa`, 60 tests at `0510304`, 0 failures. No full run on `0510304` (PO instruction).
- Physical: V-2504, V-2501, V-2506, V-2507, V-2508 on disposable iOS 26.5 iPhones (`docs/simslim-integration.md` §11).

## Known limits

- Binding relies on `simctl spawn -w` of Xcode; checked with Xcode 27.3 (27C47) only. One physical run per scenario.
- Not checked by hand: cleanup screens (V-2602), Recommendations and menu bar (V-2701, V-2801), Cursor and Codex sessions (V-2802, V-2803), accessibility and release performance (V-2901, V-2902, S-3006).
- The installed build has not been started on the production store; the upgrade from 1.2.0 rc2 is the same schema, checked on isolated stores only.

## Installation (only after PO approval)

1. Backup: stop the installed service, copy `~/Library/Application Support/Loadvian/authority` to `authority-v1.2.0-rc2-pre-v1.3.0-<date>`; keep `/Applications/Loadvian.app` (1.2.0 rc2) as `~/Applications/Loadvian-1.2.0-rc2.app`. Existing backups and older bundles stay.
2. Verify the DMG against the SHA-256 above, then replace the app and start it.
3. Read back: version 1.3.0, schema 6, history and settings present.

## Rollback to 1.2.0 rc2

`docs/upgrade-and-rollback.md` §11: `loadvian optimize downgrade-check` must report that an older version can be used; otherwise `optimize recover` and restore (a restart of that simulator) first. Stop the service, put the kept rc2 bundle back, start it. If it reports `unsupported_schema`, return to 1.3.0 and repeat the check. Restoring the store backup is the last resort and bypasses the fence: run the check first.
