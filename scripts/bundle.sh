#!/usr/bin/env bash
# Builds build/PulseDeck.app from the SwiftPM package and signs it with a
# stable identity so macOS privacy (TCC) grants survive rebuilds.
#
#   scripts/bundle.sh            # release build
#   CONFIG=debug scripts/bundle.sh
#   SIGN_IDENTITY="-" scripts/bundle.sh   # force ad-hoc
#   INSTALL=1 scripts/bundle.sh          # also (re)install to /Applications (quits a running copy first)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
APP="build/PulseDeck.app"
BUNDLE_ID="com.pulsedeck.app"

echo "▸ swift build -c $CONFIG"
swift build -c "$CONFIG" --product PulseDeck
BIN="$(swift build -c "$CONFIG" --show-bin-path)/PulseDeck"

echo "▸ assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PulseDeck"
cp Resources/Info.plist "$APP/Contents/Info.plist"
ditto Resources/Fonts "$APP/Contents/Resources/Fonts"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
# Notices of the libraries compiled into the app (see Sources/CAbletonLink/vendor/README.md).
mkdir -p "$APP/Contents/Resources/Licenses"
cp Sources/CAbletonLink/vendor/link/LICENSE.md "$APP/Contents/Resources/Licenses/Ableton Link.md"
cp Sources/CAbletonLink/vendor/asio/LICENSE_1_0.txt "$APP/Contents/Resources/Licenses/Asio.txt"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Pick a signing identity: explicit > Apple Development > ad-hoc.
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Apple Development:/ {print $2; exit}')"
  # The same certificate can be listed twice; signing by SHA-1 avoids ambiguity.
  if [ -n "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk '/Apple Development:/ {print $2; exit}')"
  else
    SIGN_IDENTITY="-"
  fi
fi

echo "▸ codesign (identity: $SIGN_IDENTITY, id: $BUNDLE_ID)"
codesign --force --sign "$SIGN_IDENTITY" \
  --identifier "$BUNDLE_ID" \
  --entitlements Resources/PulseDeck.entitlements \
  --timestamp=none \
  "$APP"
codesign --verify --verbose=1 "$APP"
echo "✓ $APP"

if [ "${INSTALL:-0}" = "1" ]; then
  echo "▸ installing to /Applications"
  osascript -e 'tell application id "com.pulsedeck.app" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do pgrep -f "/Applications/PulseDeck.app/" >/dev/null || break; sleep 0.25; done
  rm -rf /Applications/PulseDeck.app
  ditto "$APP" /Applications/PulseDeck.app
  codesign --verify /Applications/PulseDeck.app
  echo "✓ /Applications/PulseDeck.app"
fi
