#!/usr/bin/env bash
# Builds Headroom.app. With --install, copies it to ~/Applications, links the CLI into
# ~/.local/bin and (re)starts the app.
#
#   VERSION=1.2.0          the version the app reports (default: the last tag, or 0.1)
#   ARCHS="arm64 x86_64"   build for both kinds of Mac (default: this Mac's)
#   SIGN_IDENTITY="Developer ID Application: …"   sign for other Macs, with the hardened runtime
#   JOBS=4                 compiler jobs
#   FEED_URL=https://…     where the app looks for new versions, with FEED_KEY, the public key they are signed
#                          for (release.sh sets both; without them the app never replaces itself)
set -euo pipefail
cd "$(dirname "$0")/.."

# Deliberately low: this app exists because parallel full-core builds swamp the machine.
JOBS="${JOBS:-4}"
APP="build/Headroom.app"
TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
SHORT="${VERSION:-${TAG#v}}"
SHORT="${SHORT:-0.1}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

ARCH_FLAGS=()
for ARCH in ${ARCHS:-}; do ARCH_FLAGS+=(--arch "$ARCH"); done

swift build -c release -j "$JOBS" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product HeadroomApp
swift build -c release -j "$JOBS" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product headroom
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/HeadroomApp" "$APP/Contents/MacOS/HeadroomApp"
cp "$BIN/headroom" "$APP/Contents/Helpers/headroom"
# Compiled by scripts/icon.sh, so a build needs no newer Xcode than the code does.
cp Resources/AppIcon.icns Resources/Assets.car "$APP/Contents/Resources/"

# Sparkle installs new versions. Its XPC services are for sandboxed apps, and its headers for compiling.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN/Sparkle.framework" "$SPARKLE"
rm -rf "$SPARKLE"/{XPCServices,Headers,PrivateHeaders,Modules} "$SPARKLE"/Versions/B/{XPCServices,Headers,PrivateHeaders,Modules}
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/HeadroomApp" 2>/dev/null

UPDATES=""
if [[ -n "${FEED_URL:-}" ]]; then
  # On from the start, fetched in the background, and only what is signed with the release key: the list of
  # versions as well as the app itself.
  UPDATES="<key>SUFeedURL</key><string>${FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${FEED_KEY:?FEED_URL needs FEED_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SURequireSignedFeed</key><true/>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Headroom</string>
  <key>CFBundleDisplayName</key><string>Headroom</string>
  <key>CFBundleIdentifier</key><string>com.petterblaasmo.headroom</string>
  <key>CFBundleExecutable</key><string>HeadroomApp</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${SHORT}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  ${UPDATES}
</dict>
</plist>
PLIST

# Ad-hoc by default. An ad-hoc signature changes with every build, so macOS asks again for access to
# ~/Documents after each reinstall; SIGN_IDENTITY="Developer ID Application: …" keeps the grant.
IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then
  SIGN_FLAGS=(--timestamp=none)
else
  # What Apple's notary service asks of everything executable: the hardened runtime and a timestamp.
  SIGN_FLAGS=(--options runtime --timestamp)
fi
# From the inside out: what is signed last seals the rest.
for PART in Versions/B/Autoupdate Versions/B/Updater.app ""; do
  codesign --force --sign "$IDENTITY" "${SIGN_FLAGS[@]}" "$SPARKLE/$PART"
done
codesign --force --sign "$IDENTITY" "${SIGN_FLAGS[@]}" --identifier com.petterblaasmo.headroom.cli "$APP/Contents/Helpers/headroom"
codesign --force --sign "$IDENTITY" "${SIGN_FLAGS[@]}" "$APP"
echo "Built $APP ($SHORT, build $BUILD)"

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
