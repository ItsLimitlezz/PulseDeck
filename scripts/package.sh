#!/usr/bin/env bash
# Packages PulseDeck for sharing: a release build signed with your Developer ID
# (hardened runtime + secure timestamp) inside a drag-to-Applications DMG with a
# short read-me. Optionally notarizes and staples it so it opens on any Mac
# without the "Open Anyway" step.
#
#   scripts/package.sh                         # → build/dist/PulseDeck-<version>.dmg
#   NOTARY_PROFILE=pulsedeck scripts/package.sh # also notarize + staple
#
# One-time notarization setup (you type your Apple ID + an app-specific password):
#   xcrun notarytool store-credentials pulsedeck --apple-id <you@example.com> --team-id <TEAMID>
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID="com.pulsedeck.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DIST="build/dist"
STAGE="$DIST/stage"
APP="$STAGE/PulseDeck.app"
DMG="$DIST/PulseDeck-$VERSION.dmg"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | awk '/Developer ID Application:/ {print $2; exit}')}"
if [ -z "$IDENTITY" ]; then
  echo "✗ No 'Developer ID Application' certificate in the keychain." >&2
  exit 1
fi

echo "▸ swift build -c release"
swift build -c release --product PulseDeck
BIN="$(swift build -c release --show-bin-path)/PulseDeck"

echo "▸ assembling $APP"
rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PulseDeck"
strip -S -x "$APP/Contents/MacOS/PulseDeck" 2>/dev/null || true
cp Resources/Info.plist "$APP/Contents/Info.plist"
ditto Resources/Fonts "$APP/Contents/Resources/Fonts"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ codesign (Developer ID, hardened runtime)"
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" \
  --entitlements Resources/PulseDeck.entitlements \
  --options runtime --timestamp "$APP"
codesign --verify --strict --deep --verbose=1 "$APP"

cp "scripts/dist-readme.txt" "$STAGE/Read Me First.txt"
ln -s /Applications "$STAGE/Applications"

echo "▸ hdiutil → $DMG"
# Built read-write first so the mounted disk can carry the app icon.
RW="$DIST/rw.dmg"; MNT="$DIST/mnt"
cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"
hdiutil create -volname "PulseDeck $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
mkdir -p "$MNT"
hdiutil attach "$RW" -nobrowse -noautoopen -mountpoint "$MNT" >/dev/null
xattr -wx com.apple.FinderInfo "$(printf '0%.0s' {1..16})0400$(printf '0%.0s' {1..44})" "$MNT"   # "has custom icon"
hdiutil detach "$MNT" >/dev/null
hdiutil convert "$RW" -format UDZO -ov -o "$DMG" >/dev/null
rm -rf "$RW" "$MNT"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
rm -rf "$STAGE"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ notarizing (profile: $NOTARY_PROFILE) — usually a few minutes"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG" || true
else
  echo "  (not notarized: the recipient opens it once via System Settings → Privacy & Security → Open Anyway)"
fi

echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
