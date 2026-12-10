#!/usr/bin/env bash
# Builds Headroom.app. With --install, copies it to ~/Applications, links the CLI into
# ~/.local/bin and (re)starts the app.
set -euo pipefail
cd "$(dirname "$0")/.."

# Deliberately low: this app exists because parallel full-core builds swamp the machine.
JOBS="${JOBS:-4}"
APP="build/Headroom.app"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0)"

swift build -c release -j "$JOBS" --product HeadroomApp
swift build -c release -j "$JOBS" --product headroom
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers"
cp "$BIN/HeadroomApp" "$APP/Contents/MacOS/HeadroomApp"
cp "$BIN/headroom" "$APP/Contents/Helpers/headroom"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Headroom</string>
  <key>CFBundleDisplayName</key><string>Headroom</string>
  <key>CFBundleIdentifier</key><string>local.headroom</string>
  <key>CFBundleExecutable</key><string>HeadroomApp</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc by default. An ad-hoc signature changes with every build, so macOS asks again for access to
# ~/Documents after each reinstall; SIGN_IDENTITY="Developer ID Application: …" keeps the grant.
IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP/Contents/Helpers/headroom"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/Headroom.app"
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  pkill -x HeadroomApp 2>/dev/null || true
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  ln -sf "$DEST/Contents/Helpers/headroom" "$HOME/.local/bin/headroom"
  open "$DEST"
  echo "Installed $DEST and ~/.local/bin/headroom"
fi
