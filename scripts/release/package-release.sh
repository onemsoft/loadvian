#!/bin/zsh
# Loadvian public release packaging (M5-C). Builds the release app bundle, signs it with a Developer ID
# Application identity and the Hardened Runtime (helper first, then the app), builds a DMG, and
# optionally notarizes and staples it. It never falls back to ad-hoc signing and never uploads anything
# unless NOTARIZE=1 is set explicitly. Nothing is published.
#
# Prerequisites (Product Owner):
#   LOADVIAN_SIGN_IDENTITY  "Developer ID Application: <Name> (<TEAMID>)" present in the login keychain
#   NOTARY_PROFILE          notarytool keychain profile (xcrun notarytool store-credentials), only with NOTARIZE=1
#
# Usage: LOADVIAN_SIGN_IDENTITY="Developer ID Application: …" [NOTARIZE=1 NOTARY_PROFILE=…] scripts/release/package-release.sh
set -euo pipefail

ROOT="${0:A:h:h:h}"
cd "$ROOT"

IDENTITY="${LOADVIAN_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" || "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "error: set LOADVIAN_SIGN_IDENTITY to a 'Developer ID Application: …' identity; ad-hoc signing is not a release" >&2
  exit 78
fi
if ! security find-identity -v -p codesigning | grep -F "\"$IDENTITY\"" > /dev/null; then
  echo "error: signing identity not found in the keychain" >&2
  exit 78
fi

VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SRMCore/Identity.swift)"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "error: public releases need a plain semantic version (found '$VERSION')" >&2
  exit 65
fi

# One folder per packaged commit (D-280): an accepted artifact and its notarization record are never replaced.
if [[ -n "$(git status --porcelain)" ]]; then
  echo "error: the working tree has uncommitted changes; a release artifact names exactly one commit" >&2
  exit 65
fi
LABEL="${LOADVIAN_BUILD_LABEL:-rc}-$(git rev-parse --short=7 HEAD)"
OUT="$ROOT/build/release/v$VERSION/$LABEL"
if [[ -e "$OUT" ]]; then
  echo "error: $OUT exists; artifacts are never rebuilt in place (choose LOADVIAN_BUILD_LABEL or commit)" >&2
  exit 73
fi

./scripts/build-app.sh release
APP="$ROOT/build/Loadvian.app"
mkdir -p "$OUT"

# Inside-out signing: the embedded helper first, then the bundle. Hardened Runtime, secure timestamp,
# no entitlements (no JIT, no unsigned memory, no library validation exceptions).
codesign --force --options runtime --timestamp --identifier com.onemsoft.labs.loadvian.loadviand \
  --sign "$IDENTITY" "$APP/Contents/Helpers/loadviand"
codesign --force --options runtime --timestamp --identifier com.onemsoft.labs.loadvian.cli \
  --sign "$IDENTITY" "$APP/Contents/Helpers/loadvian"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"

DMG="$OUT/Loadvian-$VERSION.dmg"
STAGE="$(mktemp -d -t loadvian-dmg)"
trap 'rm -rf -- "$STAGE"' EXIT
ditto "$APP" "$STAGE/Loadvian.app"
ln -s /Applications "$STAGE/Applications"
rm -f -- "$DMG"
hdiutil create -volname "Loadvian $VERSION" -srcfolder "$STAGE" -fs APFS -format UDZO "$DMG" > /dev/null
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if [[ "${NOTARIZE:-0}" == "1" ]]; then
  : "${NOTARY_PROFILE:?NOTARY_PROFILE is required with NOTARIZE=1}"
  # Notarizing the DMG covers the app inside it; the ticket is stapled to the DMG. An app copied out of
  # the DMG is checked online by Gatekeeper on first launch (stapling the app itself needs a separate
  # app notarization before the DMG is built; deferred, S-1904).
  if ! xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$OUT/notary.json"; then
    cat "$OUT/notary.json" >&2
    echo "error: notarization failed; fetch details with: xcrun notarytool log <id> --keychain-profile \"$NOTARY_PROFILE\"" >&2
    exit 1
  fi
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -vv "$DMG"
else
  echo "note: not notarized (set NOTARIZE=1 and NOTARY_PROFILE); Gatekeeper will reject the DMG until it is"
fi
(cd "$OUT" && shasum -a 256 "Loadvian-$VERSION.dmg" | tee "Loadvian-$VERSION.dmg.sha256")
git rev-parse HEAD > "$OUT/SOURCE_COMMIT"
echo "Packaged: $DMG"
