#!/bin/zsh
# Builds PresenceDim.app (universal not needed — Apple Silicon only, DDC uses IOAVService).
# Usage: ./build.sh            -> build/PresenceDim.app
#        ./build.sh install    -> also copy to ~/Applications, enable launch at login, and (re)start it
set -euo pipefail
cd "$(dirname "$0")"

APP=build/PresenceDim.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target arm64-apple-macos13 \
  -framework AppKit -framework IOKit -framework CoreGraphics \
  Sources/*.swift -o "$APP/Contents/MacOS/PresenceDim"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.local.presencedim</string>
  <key>CFBundleName</key><string>PresenceDim</string>
  <key>CFBundleDisplayName</key><string>OLED Presence Dimmer</string>
  <key>CFBundleExecutable</key><string>PresenceDim</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Local build</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Applications/PresenceDim.app"
  pkill -x PresenceDim 2>/dev/null && sleep 1 || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  PLIST="$HOME/Library/LaunchAgents/com.local.presencedim.plist"
  mkdir -p "$HOME/Library/LaunchAgents"
  /usr/libexec/PlistBuddy -c "Clear dict" \
    -c "Add :Label string com.local.presencedim" \
    -c "Add :ProgramArguments array" \
    -c "Add :ProgramArguments:0 string $DEST/Contents/MacOS/PresenceDim" \
    -c "Add :RunAtLoad bool true" \
    -c "Add :LimitLoadToSessionType string Aqua" \
    -c "Add :ProcessType string Interactive" \
    "$PLIST" >/dev/null 2>&1 || true
  open "$DEST"
  echo "Installed to $DEST (launches at login)"
fi
