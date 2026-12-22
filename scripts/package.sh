#!/usr/bin/env bash
# Packages PulseDeck for sharing: a release build signed with your Developer ID
# (hardened runtime + secure timestamp) inside a designed drag-to-Applications DMG
# with a short read-me (artwork and window layout: scripts/dmg-window.swift). Optionally notarizes and staples it so it opens on any Mac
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
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
# Notices of the libraries compiled into the app (see Sources/CAbletonLink/vendor/README.md).
mkdir -p "$APP/Contents/Resources/Licenses"
cp Sources/CAbletonLink/vendor/link/LICENSE.md "$APP/Contents/Resources/Licenses/Ableton Link.md"
cp Sources/CAbletonLink/vendor/asio/LICENSE_1_0.txt "$APP/Contents/Resources/Licenses/Asio.txt"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ codesign (Developer ID, hardened runtime)"
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" \
  --entitlements Resources/PulseDeck.entitlements \
  --options runtime --timestamp "$APP"
codesign --verify --strict --deep --verbose=1 "$APP"

notarize() {   # submits one file and stops the script (with Apple's log) unless it is accepted
  local out id
  out="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || { echo "$out" >&2; exit 1; }
  if ! grep -q 'status: Accepted' <<<"$out"; then
    echo "$out" >&2
    id="$(awk '/ id: / {print $2; exit}' <<<"$out")"
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
    exit 1
  fi
}

if [ -n "${NOTARY_PROFILE:-}" ]; then
  # The app gets its own ticket, so it opens without internet after being copied out of the DMG.
  echo "▸ notarizing the app (profile: $NOTARY_PROFILE) — usually a few minutes"
  ditto -c -k --keepParent "$APP" "$DIST/app.zip"
  notarize "$DIST/app.zip"
  rm "$DIST/app.zip"
  xcrun stapler staple "$APP"
  spctl -a -t exec -vv "$APP"
  sed '/^  If macOS says it/,/^    3\. /d' scripts/dist-readme.txt | cat -s > "$STAGE/Read Me First.txt"
else
  cp scripts/dist-readme.txt "$STAGE/Read Me First.txt"
fi
ln -s /Applications "$STAGE/Applications"

echo "▸ hdiutil → $DMG"
# Built read-write first so the mounted disk can carry the app icon and the window layout.
RW="$DIST/rw.dmg"; MNT="$DIST/mnt"
trap 'hdiutil detach "$MNT" -force >/dev/null 2>&1 || true' EXIT   # don't leave the disk mounted if a step fails
cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"
mkdir "$STAGE/.background"
cp Resources/DMGBackground.tiff "$STAGE/.background/background.tiff"
hdiutil create -volname "PulseDeck $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
mkdir -p "$MNT"
hdiutil attach "$RW" -nobrowse -noautoopen -mountpoint "$MNT" >/dev/null
xattr -wx com.apple.FinderInfo "$(printf '0%.0s' {1..16})0400$(printf '0%.0s' {1..44})" "$MNT"   # "has custom icon"
swift -suppress-warnings scripts/dmg-window.swift layout "$MNT"
hdiutil detach "$MNT" >/dev/null
hdiutil convert "$RW" -format UDZO -ov -o "$DMG" >/dev/null
# Reopen what will actually ship: no DMG is left behind unless its window is styled.
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MNT" >/dev/null
swift -suppress-warnings scripts/dmg-window.swift check "$MNT" || { rm -f "$DMG"; exit 1; }
hdiutil detach "$MNT" >/dev/null
trap - EXIT
rm -rf "$RW" "$MNT"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
rm -rf "$STAGE"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ notarizing the DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -vv "$DMG"
else
  echo "  (not notarized: the recipient opens it once via System Settings → Privacy & Security → Open Anyway)"
fi

echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
