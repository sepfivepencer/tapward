#!/bin/bash
# Builds app/build/tapward.app: release binary, Info.plist, ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release 2>&1 | grep -v "ld: warning" | tail -3

APP=build/tapward.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Tapward "$APP/Contents/MacOS/tapward"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>io.github.sepfivepencer.tapward</string>
    <key>CFBundleName</key>
    <string>tapward</string>
    <key>CFBundleDisplayName</key>
    <string>tapward</string>
    <key>CFBundleExecutable</key>
    <string>tapward</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1
echo "built $(pwd)/$APP"
