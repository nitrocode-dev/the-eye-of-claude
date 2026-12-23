#!/bin/bash
# Checks, builds and installs "/Applications/Claude Watcher.app"
set -euo pipefail
cd "$(dirname "$0")"
command -v node >/dev/null && node check.js   # tests, skipped without Node
APP="Claude Watcher.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O main.swift -o "$APP/Contents/MacOS/ClaudeWatcher"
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
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.claudewatcher</string>
<key>CFBundleName</key><string>Claude Watcher</string>
<key>CFBundleExecutable</key><string>ClaudeWatcher</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force -s - "$APP"
rm -rf "/Applications/$APP"; mv "$APP" /Applications/
echo "installed /Applications/$APP"
