#!/bin/zsh
# Builds the app bundle locally: "build/Loadvian.app" (D-115).
# Contents/MacOS/SRMApp (SwiftUI app), Contents/Helpers/loadviand (daemon, started only on explicit user
# action), Contents/Helpers/loadvian (CLI and MCP server for agents, M5-C), Contents/Resources/<SwiftPM resource bundle> (String Catalog: en, tr; brand SVGs) and the
# compiled app icon (Assets.car, AppIcon.icns).
# Local development build: ad-hoc signed, not notarized. Public releases: scripts/release/package-release.sh
# (Developer ID + Hardened Runtime + notarization). No install, no LaunchAgent.
set -euo pipefail

CONFIGURATION="${1:-release}"
case "$CONFIGURATION" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac

ROOT="${0:A:h:h}"
cd "$ROOT"
JOBS="${SRM_BUILD_JOBS:-2}"   # 16 GB reference host: limited parallelism by default

swift build -c "$CONFIGURATION" -j "$JOBS" --product SRMApp
swift build -c "$CONFIGURATION" -j "$JOBS" --product loadviand
swift build -c "$CONFIGURATION" -j "$JOBS" --product loadvian
BIN="$(swift build -c "$CONFIGURATION" --show-bin-path)"

APP="$ROOT/build/Loadvian.app"
# Only the bundle this script produced is replaced.
if [[ -d "$APP" ]]; then rm -rf -- "$APP"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/SRMApp" "$APP/Contents/MacOS/SRMApp"
cp "$BIN/loadviand" "$APP/Contents/Helpers/loadviand"
cp "$BIN/loadvian" "$APP/Contents/Helpers/loadvian"
cp -R "$BIN/SimulatorResourceManager_SRMApp.bundle" "$APP/Contents/Resources/"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"

# App icon (D-118): the Icon Composer document is compiled by Xcode's actool into Assets.car (layered
# macOS 26+ icon) plus AppIcon.icns (fallback). Source: assets/brand/app-icon/AppIcon.icon.
ICON_PARTIAL="$(mktemp -t loadvian-icon).plist"
xcrun actool "$ROOT/assets/brand/app-icon/AppIcon.icon" --compile "$APP/Contents/Resources" \
  --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon --include-all-app-icons \
  --output-partial-info-plist "$ICON_PARTIAL" --output-format human-readable-text > /dev/null
rm -f -- "$ICON_PARTIAL"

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
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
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
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/loadvian"
codesign --force --sign - --timestamp=none "$APP"
echo "Built: $APP"
