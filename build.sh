#!/bin/bash
# ./build.sh       checks, builds and installs "/Applications/The Eye Of Claude.app"
# ./build.sh dmg   makes the installer, "The Eye Of Claude.dmg", and installs nothing
set -euo pipefail
cd "$(dirname "$0")"
command -v node >/dev/null && node check.js   # tests, skipped without Node
APP="The Eye Of Claude.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# One app for Apple silicon and Intel, macOS 13 and newer.
T=$(mktemp -d)
swiftc -O -target arm64-apple-macos13 main.swift -o "$T/arm64" & ARM=$!
swiftc -O -target x86_64-apple-macos13 main.swift -o "$T/x86_64"
wait $ARM
lipo -create "$T/arm64" "$T/x86_64" -output "$APP/Contents/MacOS/TheEyeOfClaude"
cp index.html events.js "$APP/Contents/Resources/"
if [[ -f icon.png ]]; then
  S=$(mktemp -d)/i.iconset; mkdir "$S"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon.png --out "$S/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) icon.png --out "$S/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$S" -o "$APP/Contents/Resources/AppIcon.icns"
fi
# To ship an update: raise the version below, then publish a GitHub release tagged v<version>.
# The identifier keeps the old name on purpose: it holds saved settings.
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.claudewatcher</string>
<key>CFBundleName</key><string>The Eye Of Claude</string>
<key>CFBundleExecutable</key><string>TheEyeOfClaude</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.7</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSAppleEventsUsageDescription</key><string>Clicking a chat's name brings its terminal window to the front.</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force -s - "$APP"
if [[ "${1:-}" == dmg ]]; then
  mkdir "$T/dmg"; mv "$APP" "$T/dmg/"; ln -s /Applications "$T/dmg/Applications"
  hdiutil create -quiet -ov -format UDZO -volname "The Eye Of Claude" -srcfolder "$T/dmg" "The Eye Of Claude.dmg"
  echo "made $PWD/The Eye Of Claude.dmg"; exit
fi
rm -rf "/Applications/$APP"; mv "$APP" /Applications/
echo "installed /Applications/$APP"
