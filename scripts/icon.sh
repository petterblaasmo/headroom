#!/usr/bin/env bash
# Compiles Resources/AppIcon.icon, the icon's source, into the two files the app carries, and draws the
# README's picture of it. Run it after changing the icon and commit what it makes. Needs Xcode 26 or later.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcrun actool Resources/AppIcon.icon --compile "$OUT" --app-icon AppIcon --platform macosx --target-device mac \
  --minimum-deployment-target 15.0 --output-partial-info-plist "$OUT/icon.plist" >/dev/null
cp "$OUT/AppIcon.icns" "$OUT/Assets.car" Resources/

ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for LOOK in Default Dark; do
  NAME="$(tr '[:upper:]' '[:lower:]' <<< "${LOOK/Default/light}")"
  "$ICTOOL" Resources/AppIcon.icon --export-image --output-file "docs/images/icon-$NAME.png" \
    --platform macOS --rendition "$LOOK" --width 256 --height 256 --scale 1 >/dev/null
done
echo "Wrote Resources/AppIcon.icns, Resources/Assets.car and docs/images/icon-{light,dark}.png"
