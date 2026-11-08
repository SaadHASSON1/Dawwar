#!/bin/zsh
# Builds Dawwar.app and installs it to /Applications.
#   ./build.sh            build + install + relaunch
#   ./build.sh --no-install   build only (into .build/Dawwar.app)
set -e
cd "$(dirname "$0")"
swift build -c release
APP=".build/Dawwar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Dawwar "$APP/Contents/MacOS/Dawwar"
TMP=$(mktemp -d)
swift Scripts/make_icon.swift "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Dawwar</string>
  <key>CFBundleDisplayName</key><string>دوّار</string>
  <key>CFBundleIdentifier</key><string>com.student.dawwar</string>
  <key>CFBundleExecutable</key><string>Dawwar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.1</string>
  <key>CFBundleVersion</key><string>21</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSServices</key><array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>حوّل بـ دوّار</string></dict>
    <key>NSMessage</key><string>openFiles</string>
    <key>NSPortName</key><string>Dawwar</string>
    <key>NSRequiredContext</key><dict/>
    <key>NSSendFileTypes</key><array><string>public.item</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.data</string></array>
  </dict></array>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "✓ Built $(pwd)/$APP"

if [[ "$1" != "--no-install" ]]; then
  pkill -x Dawwar 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/Dawwar.app
  ditto "$APP" /Applications/Dawwar.app
  /System/Library/CoreServices/pbs -update 2>/dev/null || true   # refresh the Services menu
  echo "✓ Installed /Applications/Dawwar.app"
  open /Applications/Dawwar.app
fi
