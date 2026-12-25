# Loadvian 1.5.0 — release candidate 1 manifest (2026-12-25)

**Not accepted, not signed, not notarized, not installed, not published.** No artifact exists yet.

| Item | v1.5.0-rc.1 |
|---|---|
| Source | `3d01d10af71b1b8627f9c52e9bdf512c8d355e06`, branch `claude/project-thread-wrh08v`, local. Later commits change documents only |
| Base | `735a406c1951333048627e919ab30e499fd2daf4` (D-416) |
| Version | app, CLI and service 1.5.0; IPC 8; store schema 6 (no migration); arm64, macOS 26.0+ |
| Artifact | None. Planned folder with `LOADVIAN_BUILD_LABEL=rc.1`: `build/release/v1.5.0/rc.1-<commit>` |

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
| Signing, notarization, installation, publication | open, each on the Product Owner's instruction; requirements in `docs/release-signing.md` §9 (D-420) |
| Acceptance of a SHA (`loadvian.acceptedCommit`) | open (PO) |

## To be filled in when the candidate is packaged (D-420)

| Item | Value |
|---|---|
| Accepted source | `3d01d10af71b1b8627f9c52e9bdf512c8d355e06` |
| Packaging `HEAD` | — (documents only after the accepted source; the empty difference is recorded here) |
| Artifact, size, SHA-256 | — |
| Signature, notarization ID, staple | — |
| Short check on the signed binaries | — |
