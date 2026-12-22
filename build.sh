#!/bin/zsh
# Builds RevGauge.app next to this script. Needs only the Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/RevGauge.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -framework Cocoa main.swift Processes.swift -o "$APP/Contents/MacOS/RevGauge"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>RevGauge</string>
  <key>CFBundleIdentifier</key><string>local.revgauge</string>
  <key>CFBundleExecutable</key><string>RevGauge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
</dict>
</plist>
PLIST
codesign -s - --force "$APP"
echo "Built $APP"
