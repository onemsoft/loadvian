# Release Signing, Notarization and User Verification

Status (2026-12-10): **all signing prerequisites closed; v1.0.0 DMG notarized and stapled.** Nothing has been published.

| Item | Result |
|---|---|
| Source revision | `a9f9dd5` (no source, package or script file changed after the DMG was built) |
| Artifact | `build/release/Loadvian-1.0.0.dmg`, 10,428,677 bytes (local only, git-ignored) |
| SHA-256 (stapled) | `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31` |
| Notarization | Submission `32226d73-a2c2-4270-ad79-74e7e382382b`: **Accepted**, log has 0 issues |
| Stapling | `stapler staple` and `stapler validate` succeeded |
| Gatekeeper | DMG: accepted, source "Notarized Developer ID". App inside the DMG: accepted, "Notarized Developer ID" |
| Signatures | App `com.onemsoft.labs.loadvian`, service `com.onemsoft.labs.loadvian.loadviand` and CLI `com.onemsoft.labs.loadvian.cli`: Developer ID Application (team `V8UM4MK8DB`), Hardened Runtime, secure timestamp, `--strict --deep` valid |
| Launch | A copy of the app from the DMG launched and connected to its bundled service. CLI reported `loadvian 1.0.0`; active management stayed **disabled**. All test processes were stopped |

The checksum changed from the pre-notarization build (`173c70…`) because stapling writes the ticket into the DMG.

## 1. Prerequisites (Product Owner)

| # | Item | How | Check (shows no secrets) |
|---|---|---|---|
| P-1 | ✅ Apple Developer Program membership (Account Holder or Admin role) | developer.apple.com | — |
| P-2 | ✅ **Developer ID Application** certificate with its private key in the login keychain of the reference Mac | Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application | `security find-identity -v -p codesigning \| grep -c "Developer ID Application"` returns 1 or more |
| P-3 | ✅ Notarization credentials stored as a keychain profile (app-specific password or App Store Connect API key) | `xcrun notarytool store-credentials loadvian-notary` (interactive; the secret is typed by you and stays in the keychain). Done by the PO. | `xcrun notarytool history --keychain-profile loadvian-notary` succeeds |
| P-4 | ✅ Explicit authorization to upload to Apple's notary service | Product Owner message | — |

A Developer ID **Installer** certificate is not needed: Loadvian is distributed as a DMG, not as a `.pkg`.

## 2. Build, sign, notarize (after P-1 to P-4)

```sh
LOADVIAN_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
NOTARIZE=1 NOTARY_PROFILE=loadvian-notary scripts/release/package-release.sh
```

The script does the following:
- Builds the release bundle.
- Signs from the inside out: `Contents/Helpers/loadviand`, then `Contents/Helpers/loadvian`, then the app. It uses Hardened Runtime and a secure timestamp, with no entitlements.
- Builds `build/release/Loadvian-1.0.0.dmg` and signs it.
- Submits the DMG to the notary service and waits for the result, then staples the ticket to the DMG.
- Prints the SHA-256 of the DMG.

Without `NOTARIZE=1`, nothing is uploaded.

## 3. Validation of the distributed artifact

Run these against the DMG, not the build folder:

```sh
DMG=build/release/Loadvian-1.0.0.dmg
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
MNT=$(mktemp -d); hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG"
codesign --verify --strict --deep --verbose=2 "$MNT/Loadvian.app"
codesign -dv --verbose=2 "$MNT/Loadvian.app/Contents/Helpers/loadviand" 2>&1 | grep -E "Authority=Developer ID|flags=.*runtime|Timestamp"
codesign -dv --verbose=2 "$MNT/Loadvian.app/Contents/Helpers/loadvian"  2>&1 | grep -E "Authority=Developer ID|flags=.*runtime|Timestamp"
spctl --assess --type execute -vv "$MNT/Loadvian.app"
hdiutil detach "$MNT"
```

Each `spctl` command must report `accepted` with `source=Notarized Developer ID`.

**Launch test:**
1. Copy `Loadvian.app` from the mounted DMG to `/Applications`.
2. Open it with a double click. The first launch must show the standard "downloaded from the internet" dialog without a malware warning.
3. Then run `/Applications/Loadvian.app/Contents/Helpers/loadvian version`. It must print `loadvian 1.0.0`.

## 4. User verification (Product Owner, on the signed build)

These steps change system preferences, so only the user performs them.

**Notifications**
1. Settings → Notifications → turn on "Local notifications".
2. Click "Request permission" and allow it in the macOS prompt. The status must read "Permission granted."
3. Optional: System Settings → Notifications → Loadvian shows the app under its new name.
4. Click "Send test notification": a Loadvian notification must appear in Notification Center. Category notifications (for example memory pressure) fire only on real changes; when one appears, clicking it must open the matching page.

**Open at login**
1. Settings → Startup → turn on "Open Loadvian at login".
2. If the status shows "Waiting for your approval", open System Settings → General → Login Items and allow Loadvian. When you return to the app, the switch must show on.
3. Log out and back in: Loadvian opens (the menu bar icon appears).
4. Turn the switch off; Loadvian disappears from Login Items.

**Background service**
1. Settings → Startup → turn on "Start the background service when Loadvian opens".
2. Quit Loadvian and open it again. Within a few seconds the sidebar must show "Service connected".
3. Open Loadvian a second time from Finder; there must still be exactly one `loadviand` (`pgrep -x loadviand | wc -l` prints 1).
4. Quit Loadvian; with "Stop the service Loadvian started when quitting" on, `pgrep -x loadviand` prints nothing.
5. Active management must still be off: `loadvian production status` shows `enabled: false`.

## 5. v1.1.0 final release candidate (M7-D, 2026-12-11)

Status: notarized and stapled locally; **not installed, not published** (no tag, no GitHub Release, no Homebrew). Verified.

| Item | Value |
|---|---|
| Source commit | `cd0e66b8a2eed29a083a8e4285473a972bcefd01` (exported with `git archive`, built with `scripts/release/package-release.sh` without `NOTARIZE`) |
| Pre-notarization DMG | SHA-256 `0f14aaf641258b96461b201ac73678c446e35ef71055b58579b8797006b54cd0`, 12,069,488 bytes (kept as `build/release/v1.1.0/Loadvian-1.1.0.pre-notarization.dmg`; not for distribution) |
| Notarization | `xcrun notarytool submit … --keychain-profile loadvian-notary --wait` on the verified DMG, no rebuild. Submission ID `77dff521-3653-4b68-8a76-17d7b0935ac9`: `Accepted`, log "Ready for distribution", 0 issues |
| Final artifact | `build/release/v1.1.0/Loadvian-1.1.0.dmg` (git-ignored), ticket stapled |
| Final SHA-256 / size | `0d2983a269690c7c68c1210c199793d7dbbf5b60012c5e1efc2d4d5bfe4b11a0` · 12,071,262 bytes (`release/v1.1.0/Loadvian-1.1.0.dmg.sha256`) |
| Stapler | `stapler staple` and `stapler validate`: worked |
| Gatekeeper | DMG `spctl -a -t open --context context:primary-signature`: accepted, `source=Notarized Developer ID`; app inside the mounted DMG `spctl -a -t exec`: accepted, `source=Notarized Developer ID` |
| Signature | `codesign --verify --deep --strict` OK; Developer ID Application: Onur KIRICI (V8UM4MK8DB); secure timestamp; Hardened Runtime (`flags=0x10000(runtime)`) on the app, `loadviand` and `loadvian` |
| Identifiers / versions | `com.onemsoft.labs.loadvian` (+ `.loadviand`, `.cli`); 1.1.0 (1.1.0); `loadviand 1.1.0 protocol 5`; `loadvian 1.1.0`; arm64; `LSMinimumSystemVersion` 26.0 |
| Compile-out | 0 `DerivedDataStager` symbols in the release `loadviand` |

The v1.0.0 artifact and its notarization records in `build/release/` were not touched.

## 6. v1.2.0 release-candidate configuration (M8-F.1, 2026-12-11, D-201)

Status: **configuration review only.** Nothing has been built for release, signed, notarized, packaged, uploaded or installed. Signing identities, keychain items and the notarization profile were not touched or read.

| Item | Value | How it is derived | Checked |
|---|---|---|---|
| Public version | 1.2.0 | `SRMIdentity.version`; the scripts read it with `sed` | `loadvian --version` → `loadvian 1.2.0`; `loadviand --version` → `loadviand 1.2.0 protocol 5` (debug build) |
| App bundle version | `CFBundleShortVersionString` 1.2.0, `CFBundleVersion` 1.2.0 | `scripts/build-app.sh` Info.plist template | Template reviewed; not built in release configuration (host memory pressure WARN, deferred to F.2) |
| Bundle IDs | `com.onemsoft.labs.loadvian`, `.loadviand`, `.cli` | `build-app.sh`, `package-release.sh` | Unchanged since v1.0.0 |
| Entitlements | none (no JIT, no unsigned memory, no library-validation exceptions) | `package-release.sh` | Unchanged |
| Hardened Runtime, timestamp | yes, inside-out signing (helper, CLI, app, DMG) | `package-release.sh` | Unchanged |
| Deployment target / supported | macOS 26.0 (`Package.swift` `.macOS("26.0")`, `LSMinimumSystemVersion` 26.0); tested on macOS 27.2 (reference Mac) | — | Only tested combinations are called supported |
| Architecture | arm64 (host-native SwiftPM build; Apple silicon only) | — | Unchanged |
| IPC / JSON / store schema | protocol 5 (accepts 2–5) / JSON schema 1 / store schema 6 | separate constants | Unchanged protocol; schema 6 needs RB-F1-01 |
| Artifact name | `build/release/Loadvian-1.2.0.dmg` (move to `build/release/v1.2.0/` as for v1.1.0) | `package-release.sh` | — |
| Checksum | `shasum -a 256` of the stapled DMG into `release/v1.2.0/Loadvian-1.2.0.dmg.sha256` | as §5 | — |
| Notarization | `NOTARIZE=1 NOTARY_PROFILE=<existing profile>`; staple; `spctl` on the DMG and the app inside | as §5 | Needs explicit PO authorization (upload to Apple) |
| Install / upgrade / uninstall | Drag-and-drop DMG; no LaunchAgent, no privileged helper, no installer package. Upgrade: `docs/upgrade-and-rollback.md` §7. Uninstall: quit, remove `Loadvian.app`; state stays in `~/Library/Application Support/Loadvian/` until the user removes it (`docs/installation.md`) | — | Procedure only |

Release blockers before a v1.2.0 build:
- **RB-F1-01:** `StateStore.defaultNamespaceUpgradeAuthorized` must be `true` (PO decision).
- **RB-F1-02:** update the history-unavailable texts (`ai.history.unavailable.message`, `settings.aiHistory.note`) in EN and TR in the same change. They currently say that the production store is not upgraded, which stops being true when RB-F1-01 is resolved. The new text says history is not recorded in release builds.
- **RB-F1-03:** the release-configuration compile-out checks:
  - 0 `DerivedDataStager` symbols in `loadviand`;
  - `AIHistoryFeatureGate.compiledIn == false`;
  - no AI cleanup execution path.

  Run these on the candidate build.

## 7. v1.2.0 signed local release candidate (M8-F.2B, 2026-12-12, D-208, D-209)

Status: signed, notarized and stapled locally; **not installed, not published** (no push, tag, GitHub Release, Homebrew or website change). Verified.

| Item | Value |
|---|---|
| Source commit | `c3dbe8c3aab6cac888c9ca6c5ca4047e3f350b87` (code in `e162901`; exported with `git archive`, built with `scripts/release/package-release.sh` without `NOTARIZE`) |
| Pre-notarization DMG | SHA-256 `df1df20ba01d71357222c8095cfb6f69f0f5be2e8756528e9cd9d9a0497db90b`, 16,736,871 bytes (`build/release/v1.2.0/Loadvian-1.2.0.pre-notarization.dmg`; not for distribution) |
| Notarization | `xcrun notarytool submit … --keychain-profile loadvian-notary --wait` on the verified DMG, no rebuild. Submission ID `b1538589-4978-4c1a-ac83-0af17304eba2`: `Accepted`, log "Ready for distribution", 0 issues |
| Final artifact | `build/release/v1.2.0/Loadvian-1.2.0.dmg` (git-ignored), ticket stapled |
| Final SHA-256 / size | `3b9e43466328d2a18cbd819f104e644d6b7186e20dcbdf8514c8c82bb085488c` · 16,738,645 bytes (`release/v1.2.0/Loadvian-1.2.0.dmg.sha256`) |
| Stapler | `stapler staple` and `stapler validate`: worked |
| Gatekeeper | DMG: accepted, `source=Notarized Developer ID`; app inside the mounted DMG `spctl -a -t exec`: accepted, `source=Notarized Developer ID` |
| Signature | `codesign --verify --deep --strict` OK; Developer ID Application: Onur KIRICI (V8UM4MK8DB); secure timestamp; Hardened Runtime (`flags=0x10000(runtime)`) on the app, `loadviand` and `loadvian`; no entitlements |
| Identifiers / versions | `com.onemsoft.labs.loadvian` (+ `.loadviand`, `.cli`); 1.2.0 (1.2.0); `loadviand 1.2.0 protocol 6`; `loadvian 1.2.0`; store schema 6; arm64; `LSMinimumSystemVersion` / minos 26.0 |
| Compile-out (RB-F1-03) | 0 `DerivedDataStager` symbols in the app, CLI and `loadviand`; history dev gate and cleanup execution compiled out of release; repository rule catalog without synthetic rules; EN/TR resources present |
| Smoke test | Signed `loadviand` in an isolated test namespace (temporary directory) with the signed CLI: project register, history list and confirmed reset through the trusted-surface check; clean stop. The installed v1.1 service was not touched |
| Migration gate | `defaultNamespaceUpgradeAuthorized = true` (RB-F1-01, D-209); verified on isolated v1.0.0/v1.1.0 fixtures only |

A first signing attempt failed with "timestamps differ by 3106 seconds" because the keychain approval prompt kept `codesign` waiting for about 52 minutes; the system clock was in sync (`sntp time.apple.com` offset +0.0002 s). The script was rerun on the same exported source; nothing was uploaded from the failed attempt. The v1.0.0 and v1.1.0 artifacts were not touched.

## 8. v1.2.0 final local release candidate rc2 (M8-F.2D, 2026-12-12, D-212, D-213)

Status: signed, notarized and stapled; installed locally on the reference Mac; **not published**. Supersedes rc1 (§7), which is preserved unchanged at `build/release/v1.2.0/rc1-c3dbe8c/` and was installed as `~/Applications/Loadvian-1.2.0-rc1.app` for rollback.

| Item | Value |
|---|---|
| Source commit | `be978f57e62bbf3737bc2377dca6e9facfeef6b4` (code in `e2412b6`), exported with `git archive`, built with `scripts/release/package-release.sh` |
| Pre-notarization DMG | SHA-256 `c593b033f80c4bb2f6b3f73986bfd4ac079d47f2cd6878ae2037eaf6f72c2909`, 16,745,402 bytes |
| Notarization | submission `e5b720b6-9048-470a-aab2-e1ebf2b972c0`: `Accepted`, "Ready for distribution", 0 issues |
| Final artifact | `build/release/v1.2.0/rc2-be978f5/Loadvian-1.2.0.dmg` (git-ignored), stapled |
| Final SHA-256 / size | `c35f0183439025cfb0e42d83a203e4c96a8b8e2e60efd51c4d94e5b53fbb96a1` · 16,747,176 bytes (`release/v1.2.0/Loadvian-1.2.0.dmg.sha256`) |
| Gatekeeper | DMG and the app inside it: accepted, `source=Notarized Developer ID` |
| Signature | `codesign --verify --deep --strict` OK; Developer ID Application (V8UM4MK8DB); secure timestamp; Hardened Runtime on app, `loadviand`, `loadvian`; no entitlements |
| Versions | app/CLI/service 1.2.0, protocol 6, schema 6, arm64, minos 26.0; EN/TR resources; 0 `DerivedDataStager` / executor symbols; development features compiled out |

The rc1 artifact remains at `build/release/v1.2.0/Loadvian-1.2.0.dmg` (SHA-256 `3b9e4346…5488c`) and in `rc1-c3dbe8c/`; it is no longer the release candidate.

## 9. v1.5.0-rc.1: readiness (2026-12-25, D-420)

**Done on 2026-12-25 (D-421):** one run from `b9d1195`, notarization `fc44e6f8-51ae-4fa0-9cad-b8a0cfbf50a5` Accepted; results in `release/v1.5.0/RC_MANIFEST.md`. The text below is the state before that run.

Accepted source: `3d01d10af71b1b8627f9c52e9bdf512c8d355e06`. Nothing below was signed, submitted or installed. Each step needs the Product Owner's instruction.

| Item | State (read-only check, 2026-12-25) |
|---|---|
| Developer ID Application (V8UM4MK8DB) | In the login keychain, valid until 2028-01-09 |
| Notary profile `loadvian-notary` | Answers (`notarytool history`); last submission 1.4.0, Accepted |
| `package-release.sh` | Unchanged since 1.4.0; refuses without an identity (exit 78), with uncommitted changes and when the folder exists |
| Hardened Runtime, secure timestamp, no entitlements | Set in the script; the unsigned bundle carries no entitlements |
| `build/release/v1.5.0/` | Does not exist |
| Free disk space | 84 GiB |

Requirements for the run (D-420):

1. **One run** signs and notarizes: `LOADVIAN_BUILD_LABEL=rc.1 LOADVIAN_SIGN_IDENTITY="…" NOTARIZE=1 NOTARY_PROFILE=loadvian-notary scripts/release/package-release.sh`. The script builds every time; a second run is another artifact.
2. **Source and `HEAD`.** The folder is named after `HEAD`, which is a documentation commit. Before the run: `git diff 3d01d10 HEAD -- Sources Tests Package.swift scripts assets` is empty and the tree is clean. The manifest names both commits.
3. **Signed binaries are other bytes** than the ones the 31 checks ran on. Repeat the short check (`build/validation/release-binaries-3d01d10/e2e.py`) with the helpers from the DMG, on synthetic folders.
4. **Integrity.** `codesign --verify --strict --deep`, `stapler validate`, `spctl`; SHA-256 of the DMG into `release/v1.5.0/Loadvian-1.5.0.dmg.sha256` and the manifest. The DMG is never rebuilt and is the file that would be published.
5. Memory pressure normal before the build (`sysctl kern.memorystatus_vm_pressure_level`), nothing else building.
