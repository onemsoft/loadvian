# Loadvian 1.4.0 — release candidate manifest (draft, M18)

No candidate is built yet. This file is completed when the Product Owner names the commit.

| Item | Value |
|---|---|
| Source | `Sources` must equal `bc412e696abacc2b4cd55b000ce0ed8d6e94cd12`; a gate change goes back to the auditor |
| Artifact | `build/release/v1.4.0/rc-<sha>/Loadvian-1.4.0.dmg` (one folder per commit, D-280) |
| Signature | Developer ID Application identity is present in the keychain (checked 2026-12-24) |
| Notarization | open; uploads the DMG to Apple and needs the PO's instruction |

Common: app, CLI and service 1.4.0, IPC 8, store schema 6 (no migration from 1.3.0), arm64, macOS 26.0+.

## Gates in this source

- `CleanupReleaseGate.defaultNamespaceExecution` is `false`: the candidate plans and previews, it deletes nothing. Opening it is a separate PO decision and a new commit; the release notes mark the affected lines with **[gate]**.
- `OptimizationReleaseGate.defaultNamespaceExecution` is `true` (D-285), iOS 26.5 (23F73) iPhone simulators only.

## Before the candidate is built

| Step | State |
|---|---|
| V-2601, first cleanup of one real folder | passed 2026-12-24 (`docs/storage-cleanup.md` §10.16) |
| Independent audit (D-302) | CONDITIONAL GO on `bc412e6` (`docs/reviews/v1.4.0-m18-independent-review.md`) |
| V-3104, optimize and restore with the built-in list on a disposable iOS 26.5 iPhone | open: PO approval of the device, or acceptance of the risk |
| Full run | 908 tests at `37b51f9`, 0 failures; targeted runs afterwards |
| Release configuration refuses every deleting command | checked at `30f3072` |
| V-3101 upgrade from 1.0.0 | passed on an isolated store (`docs/upgrade-and-rollback.md` §12) |
| V-2603 Xcode at release | the verified build 27.3 (27C47) is the installed one |
| V-3103 Smart Optimize by hand | passed (`docs/storage-cleanup.md` §10.15) |
| Decision on the cleanup gate | open (PO) |
| PO acceptance of a SHA (`loadvian.acceptedCommit`) | open (PO) |

## Build (only on instruction)

```sh
LOADVIAN_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" NOTARIZE=1 NOTARY_PROFILE=<profile> scripts/release/package-release.sh
```

Then: SHA-256 into this file and `Loadvian-1.4.0.dmg.sha256`, `codesign --verify --strict --deep`, `stapler validate`, `spctl`; on the built app `loadvian --version`, `cleanup run` refused, `--observe-simulators` refused. Installation on the reference Mac, tag, GitHub release and the Homebrew cask (`version`, `sha256`) each need their own instruction.

## Not checked

Optimization with the built-in service list on a real simulator (needs an approved disposable iOS 26.5 iPhone); "seems idle" with a running simulator; VoiceOver and release performance (V-2901, V-2902); Cursor and Codex as live MCP clients (V-2802, V-2803); `brew upgrade`.
