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
