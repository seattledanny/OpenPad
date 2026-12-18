#!/bin/bash
# Build OpenPad.app from source (Xcode Command Line Tools are enough; no full Xcode).
#   bash tools/build-app.sh              → dist/OpenPad.app (tests first, then ad-hoc signed: runs on this Mac)
#   bash tools/build-app.sh --zip        → also dist/OpenPad-<version>-b<build>.zip
#   OPENPAD_SKIP_TESTS=1                 → skip the test step (faster; not for releases)
# Signing: ad-hoc by default. To sign with your own Developer ID (hardened runtime, ready to notarize):
#   OPENPAD_SIGN_ID="Developer ID Application: Your Name (TEAMID)" bash tools/build-app.sh --zip
# Notarizing is up to you (xcrun notarytool submit dist/OpenPad-*.zip --keychain-profile <yours> --wait).
set -euo pipefail
A="$(builtin cd "$(dirname "$0")/.." && pwd)"
APP="$A/dist/OpenPad.app"
BUNDLE_ID="${OPENPAD_BUNDLE_ID:-org.openpad.OpenPad}"
VER=$(/usr/bin/grep -o 'let VERSION = "[^"]*"' "$A/Sources/OpenPadCore/Util.swift" | cut -d'"' -f2)
BUILD=$(/usr/bin/grep -o 'let BUILD = [0-9]*' "$A/Sources/OpenPadCore/Util.swift" | /usr/bin/awk '{print $4}')
builtin cd "$A"

echo "Step 1 of 4: compile $VER build $BUILD (release, $(uname -m))"
swift build -c release 2>&1 | tail -1

echo "Step 2 of 4: tests"
if [ "${OPENPAD_SKIP_TESTS:-}" = "1" ]; then echo "  skipped (OPENPAD_SKIP_TESTS=1)"
else
  .build/release/openpad-test | tail -1 | grep -q "ALL PASS" || { echo "FAILED: engine tests. Run: .build/release/openpad-test"; exit 1; }
  for t in ga gc g h he l; do   # tags, auto-tag client, engine + fixture library, save/share, piece E, Lights (fixture parts skip without fixtures/)
    .build/release/openpad-test $t | tail -1 | grep -q "ALL PASS" || { echo "FAILED: openpad-test $t"; exit 1; }
  done
  if [ -f "fixtures/OpenPad Sounds/_tags.json" ] && command -v node >/dev/null; then
    node tools/search-test.js | tail -1 | grep -q " 0 failed" || { echo "FAILED: tools/search-test.js"; exit 1; }
  else echo "  search-test skipped (needs node + python3 tools/make-fixtures.py)"; fi
fi

echo "Step 3 of 4: assemble app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/OpenPad "$APP/Contents/MacOS/OpenPad"
cp Resources/default-config.json "$APP/Contents/Resources/"
/usr/bin/rsync -a Resources/samples "$APP/Contents/Resources/"
/usr/bin/rsync -a --exclude '*.md' Resources/profiles "$APP/Contents/Resources/"   # controller profiles
/usr/bin/rsync -a --delete --exclude test-index.json --include '*/' --include '*.json' --exclude '*' community/ "$APP/Contents/Resources/community/"   # v0.8: offline copy of the community list
/usr/bin/rsync -a --delete --exclude shots --exclude '*.md' --exclude 'dev-*.js' --exclude '*.bak*' ui/ "$APP/Contents/Resources/ui/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>OpenPad</string>
  <key>CFBundleDisplayName</key><string>OpenPad</string>
  <key>CFBundleExecutable</key><string>OpenPad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VER#v}</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright (C) 2026 Danny Goldfarb and contributors. Free software, GPL-3.0-or-later.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>Ableton Link: shares tempo and bar timing with Serato or djay on this Mac and your network.</string>
</dict></plist>
PLIST

echo "Step 4 of 4: sign"
if [ -n "${OPENPAD_SIGN_ID:-}" ]; then
  /usr/bin/codesign --force --options runtime --timestamp --sign "$OPENPAD_SIGN_ID" --identifier "$BUNDLE_ID" "$APP"
  echo "  signed with: $OPENPAD_SIGN_ID"
else
  /usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  echo "  ad-hoc (set OPENPAD_SIGN_ID to sign with your own Developer ID)"
fi
echo "done → $APP ($(du -sh "$APP" | cut -f1))"
if [ "${1:-}" = "--zip" ]; then
  Z="$A/dist/OpenPad-${VER#v}-b$BUILD.zip"; rm -f "$Z"
  (builtin cd "$A/dist" && /usr/bin/ditto -c -k --keepParent OpenPad.app "$Z")
  echo "zip → $Z"
fi
