#!/bin/zsh
# Builds the app bundle locally: "build/Loadvian.app" (D-115).
# Contents/MacOS/SRMApp (SwiftUI app), Contents/Helpers/loadviand (daemon, started only on explicit user
# action), Contents/Resources/<SwiftPM resource bundle> (String Catalog: en, tr).
# Local use only: ad-hoc signed, not notarized (release signing is M5). No install, no LaunchAgent.
set -euo pipefail

CONFIGURATION="${1:-release}"
case "$CONFIGURATION" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac

ROOT="${0:A:h:h}"
cd "$ROOT"
JOBS="${SRM_BUILD_JOBS:-2}"   # 16 GB reference host: limited parallelism by default

swift build -c "$CONFIGURATION" -j "$JOBS" --product SRMApp
swift build -c "$CONFIGURATION" -j "$JOBS" --product loadviand
BIN="$(swift build -c "$CONFIGURATION" --show-bin-path)"

APP="$ROOT/build/Loadvian.app"
# Only the bundle this script produced is replaced.
if [[ -d "$APP" ]]; then rm -rf -- "$APP"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/SRMApp" "$APP/Contents/MacOS/SRMApp"
cp "$BIN/loadviand" "$APP/Contents/Helpers/loadviand"
cp -R "$BIN/SimulatorResourceManager_SRMApp.bundle" "$APP/Contents/Resources/"

VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SRMCore/Identity.swift)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>SRMApp</string>
  <key>CFBundleIdentifier</key><string>com.onemsoft.labs.loadvian</string>
  <key>CFBundleName</key><string>Loadvian</string>
  <key>CFBundleDisplayName</key><string>Loadvian</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION%%+*}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST

codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/loadviand"
codesign --force --sign - --timestamp=none "$APP"
echo "Built: $APP"
