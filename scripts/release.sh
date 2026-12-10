#!/usr/bin/env bash
# Makes a release anyone can download and open: Headroom.app for both kinds of Mac, signed with a
# Developer ID, notarised by Apple, in a disk image and a ZIP, with the feed installed copies update from.
#
#   scripts/release.sh 1.2.0             builds build/release/Headroom.dmg, Headroom.zip and appcast.xml
#   scripts/release.sh 1.2.0 --publish   also tags v1.2.0 and publishes it on GitHub
#
# Needs, once:
#   - a "Developer ID Application" certificate in the login keychain (SIGN_IDENTITY names it)
#   - a notarytool profile: xcrun notarytool store-credentials "<name>" (NOTARY_PROFILE names it)
#   - the key updates are signed with, in the login keychain (see docs/releasing.md)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
PUBLISH="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: scripts/release.sh <major.minor.patch> [--publish]" >&2; exit 1; }

# The maintainer's; set your own to release a fork.
IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Petter Blaasmo (VQL4SPXAL3)}"
PROFILE="${NOTARY_PROFILE:-search}"
REPO="${REPO:-petterblaasmo/headroom}"
# The public half of the update key, and the name its private half has in the keychain. Every installed copy
# accepts only updates signed with it, so it must never change.
FEED_KEY="${FEED_KEY:-/+uDO3PRwl+n13smcYbChVz8+rzXQrJJ6YPxZkNx09U=}"
FEED_ACCOUNT="${FEED_ACCOUNT:-com.petterblaasmo.headroom}"
security find-identity -v -p codesigning | grep -qF "\"$IDENTITY\"" || { echo "no certificate named $IDENTITY in the keychain" >&2; exit 1; }

swift package resolve
SPARKLE=.build/artifacts/sparkle/Sparkle/bin
[[ "$("$SPARKLE/generate_keys" --account "$FEED_ACCOUNT" -p)" == "$FEED_KEY" ]] || { echo "the update key $FEED_ACCOUNT in the keychain is not the one the app trusts" >&2; exit 1; }

if [[ "$PUBLISH" == "--publish" ]]; then
  # A release is of what is on main, and of nothing that is not committed.
  git fetch -q origin main
  [[ -z "$(git status --porcelain)" ]] || { echo "uncommitted changes: commit or stash them first" >&2; exit 1; }
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "HEAD is not origin/main" >&2; exit 1; }
  if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || gh release view "v$VERSION" >/dev/null 2>&1; then
    echo "v$VERSION exists already" >&2; exit 1
  fi
fi

OUT="build/release"
APP="build/Headroom.app"
DMG="$OUT/Headroom.dmg"
ZIP="$OUT/Headroom.zip"
rm -rf "$OUT"
mkdir -p "$OUT"

VERSION="$VERSION" ARCHS="${ARCHS:-arm64 x86_64}" SIGN_IDENTITY="$IDENTITY" \
  FEED_URL="https://github.com/$REPO/releases/latest/download/appcast.xml" FEED_KEY="$FEED_KEY" scripts/bundle.sh
codesign --verify --deep --strict "$APP"

notarise() {
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait | tee "$OUT/notary.log"
  grep -q "status: Accepted" "$OUT/notary.log" || { echo "Apple did not accept $1" >&2; exit 1; }
}

# The app first, so its ticket is stapled to it and it opens offline wherever it is copied.
ditto -c -k --keepParent "$APP" "$OUT/submit.zip"
notarise "$OUT/submit.zip"
rm "$OUT/submit.zip"
xcrun stapler staple "$APP"
ditto -c -k --keepParent "$APP" "$ZIP"

# Then the image people download: the app beside a link to Applications.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/Headroom.app"
ln -s /Applications "$STAGE/Applications"
cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"
hdiutil create -quiet -volname "Headroom" -srcfolder "$STAGE" -format UDRW -ov "$OUT/writable.dmg"
rm -rf "$STAGE"
# The mark that says the volume has an icon of its own can only be set on the mounted volume.
MOUNT="$(mktemp -d)"
hdiutil attach -quiet -nobrowse -mountpoint "$MOUNT" "$OUT/writable.dmg"
xcrun SetFile -a C "$MOUNT"
hdiutil detach -quiet "$MOUNT"
rmdir "$MOUNT"
hdiutil convert -quiet "$OUT/writable.dmg" -format UDZO -ov -o "$DMG"
rm "$OUT/writable.dmg"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
notarise "$DMG"
xcrun stapler staple "$DMG"
rm -f "$OUT/notary.log"

spctl --assess --type execute "$APP"
spctl --assess --type open --context context:primary-signature "$DMG"
# The feed: one entry, this version, signed. Installed copies read it from the newest release on GitHub.
FEED="$(mktemp -d)"
cp "$ZIP" "$FEED/"
"$SPARKLE/generate_appcast" --account "$FEED_ACCOUNT" --maximum-deltas 0 --link "https://github.com/$REPO" \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
  --full-release-notes-url "https://github.com/$REPO/releases/tag/v$VERSION" "$FEED"
grep -q "sparkle:edSignature=" "$FEED/appcast.xml" || { echo "the feed is not signed" >&2; exit 1; }
mv "$FEED/appcast.xml" "$OUT/"
rm -rf "$FEED"
(cd "$OUT" && shasum -a 256 Headroom.dmg Headroom.zip > SHA256SUMS && cat SHA256SUMS)

if [[ "$PUBLISH" == "--publish" ]]; then
  gh release create "v$VERSION" "$DMG" "$ZIP" "$OUT/appcast.xml" "$OUT/SHA256SUMS" --target main --title "Headroom $VERSION" --generate-notes
else
  echo "Built $DMG, $ZIP and the feed. Add --publish to tag v$VERSION and put them on GitHub."
fi
