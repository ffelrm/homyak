#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
swift build -c release --arch arm64 --disable-sandbox --cache-path .build/cache
BIN="$(swift build -c release --arch arm64 --disable-sandbox --cache-path .build/cache --show-bin-path)"
APP="${HOMYAK_APP:-$ROOT/build/app.noindex/Hamster.app}"
case "$APP" in
  *.app) ;;
  *) echo "HOMYAK_APP должен оканчиваться на .app" >&2; exit 2 ;;
esac
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents"
cp "$ROOT/Resources/local.pult.agent.plist" "$APP/Contents/Library/LaunchAgents/local.pult.agent.plist"
cp "$BIN/Homyak" "$APP/Contents/MacOS/Pult"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
KEY_FILE="${HOMYAK_SPARKLE_PUBLIC_KEY_FILE:-$ROOT/Resources/sparkle-public-ed-key.txt}"
python3 "$ROOT/scripts/release_support.py" configure-key "$APP/Contents/Info.plist" "$KEY_FILE"
FRAMEWORK="$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
HELPER="$APP/Contents/Helpers/HomyakUpdater.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Frameworks" "$HELPER/Contents/Resources"
cp "$BIN/HomyakUpdater" "$HELPER/Contents/MacOS/HomyakUpdater"
cp "$ROOT/Resources/HomyakUpdater-Info.plist" "$HELPER/Contents/Info.plist"
cp "$ROOT/Resources/cancel-appcast.xml" "$HELPER/Contents/Resources/cancel-appcast.xml"
BRATH="$APP/Contents/Helpers/Brath.app"
mkdir -p "$BRATH/Contents/MacOS"
cp "$BIN/Brath" "$BRATH/Contents/MacOS/Brath"
cp "$ROOT/Resources/Brath-Info.plist" "$BRATH/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/Resources/layout-lexicon-shared.txt" "$APP/Contents/Resources/layout-lexicon-shared.txt"
cp "$ROOT/Resources/whats-new.txt" "$APP/Contents/Resources/whats-new.txt"
mkdir -p "$APP/Contents/Resources/ThirdParty"
cp "$ROOT/Resources/ThirdParty/LiveKit-Aura-NOTICE.txt" "$APP/Contents/Resources/ThirdParty/LiveKit-Aura-NOTICE.txt"
for LANGUAGE in ru en; do
  cp -R "$ROOT/Resources/$LANGUAGE.lproj" "$APP/Contents/Resources/"
  cp -R "$ROOT/Resources/$LANGUAGE.lproj" "$HELPER/Contents/Resources/"
done
ditto "$FRAMEWORK" "$HELPER/Contents/Frameworks/Sparkle.framework"
rm -rf "$HELPER/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$HELPER/Contents/Frameworks/Sparkle.framework/XPCServices"
if [ -n "${HOMYAK_FEED_URL:-}" ]; then
  python3 "$ROOT/scripts/release_support.py" configure-feed "$APP/Contents/Info.plist" "$HELPER/Contents/Info.plist" "$HOMYAK_FEED_URL"
fi
if [ "${HOMYAK_WITH_SEED:-1}" = 1 ]; then
  if [ -f "$ROOT/local/layout-seed.txt" ]; then
    cp "$ROOT/local/layout-seed.txt" "$APP/Contents/Resources/layout-seed.txt"
  fi
  if [ -f "$ROOT/local/layout-lexicon.txt" ]; then
    cp "$ROOT/local/layout-lexicon.txt" "$APP/Contents/Resources/layout-lexicon-personal.txt"
  fi
fi
IDENTITY="${HOMYAK_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  if security find-identity -p codesigning | grep -q '"Homyak Local Signing"'; then
    IDENTITY="Homyak Local Signing"
  elif security find-identity -p codesigning | grep -q '"Pult Local Signing"'; then
    IDENTITY="Pult Local Signing"
  fi
fi
TIMESTAMP=""
if [ "${HOMYAK_TIMESTAMP:-0}" = 1 ]; then
  TIMESTAMP="--timestamp"
fi
SPARKLE="$HELPER/Contents/Frameworks/Sparkle.framework"
for CODE in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app"; do
  codesign --force --options runtime $TIMESTAMP --sign "${IDENTITY:--}" "$CODE"
done
codesign --force --options runtime $TIMESTAMP --sign "${IDENTITY:--}" "$SPARKLE"
SIGNING_DIR="$(mktemp -d "$ROOT/.build/homyak-signing.XXXXXX")"
trap 'rm -rf "$SIGNING_DIR"' EXIT
codesign -dv --verbose=4 "$SPARKLE" 2> "$SIGNING_DIR/metadata.txt"
python3 "$ROOT/scripts/release_support.py" signing-entitlements "$ROOT/Resources/HomyakUpdater.entitlements" "$SIGNING_DIR/metadata.txt" "$SIGNING_DIR/HomyakUpdater.entitlements"
codesign --force --options runtime $TIMESTAMP --entitlements "$SIGNING_DIR/HomyakUpdater.entitlements" --sign "${IDENTITY:--}" "$HELPER"
codesign --force --options runtime $TIMESTAMP --entitlements "$ROOT/Resources/Brath.entitlements" --sign "${IDENTITY:--}" "$BRATH"
codesign --force --options runtime $TIMESTAMP --entitlements "$ROOT/Resources/Homyak.entitlements" --sign "${IDENTITY:--}" "$APP"
codesign --verify --deep --strict "$APP"
python3 "$ROOT/scripts/check_display_names.py" "$APP"
echo "$APP"
