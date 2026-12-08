#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
MODE=apple
case "${1:-}" in
  "") ;;
  --local) MODE=local ;;
  --dry-run) MODE=dry ;;
  *) echo "использование: scripts/release.sh [--local | --dry-run]" >&2; exit 2 ;;
esac
python3 "$ROOT/scripts/release_support.py" check-release-environment "$MODE"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
DIST="$ROOT/build/release"
APP="$DIST/app.noindex/Hamster.app"
ZIP="$DIST/Hamster.zip"
PROFILE="${HOMYAK_NOTARY_PROFILE:-homyak-notary}"
SUPPORT="$ROOT/scripts/release_support.py"
NOTES="${HOMYAK_RELEASE_NOTES_FILE:-$ROOT/docs/releases/$VERSION.md}"
if [ ! -s "$NOTES" ]; then
  echo "нет заметок выпуска: $NOTES" >&2; exit 1
fi

if [ "$MODE" != dry ]; then
  if [ -n "$(git status --porcelain)" ]; then
    echo "в дереве есть незакоммиченные правки" >&2; exit 1
  fi
  if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "тег $TAG уже есть: поднимите CFBundleShortVersionString в Resources/Info.plist" >&2; exit 1
  fi
fi
if [ "$MODE" = apple ]; then
  IDENTITY="${HOMYAK_RELEASE_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)}"
  if [ -z "$IDENTITY" ]; then
    echo "в связке ключей нет сертификата «Developer ID Application», см. docs/release.md" >&2; exit 1
  fi
  export HOMYAK_SIGN_IDENTITY="$IDENTITY" HOMYAK_TIMESTAMP=1
fi
if [ "$MODE" = local ]; then
  IDENTITY="${HOMYAK_SIGN_IDENTITY:-}"
  if [ -z "$IDENTITY" ]; then
    if security find-identity -p codesigning | grep -q '"Homyak Local Signing"'; then
      IDENTITY="Homyak Local Signing"
    else
      IDENTITY="Pult Local Signing"
    fi
  fi
  if ! security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    echo "нет сертификата «$IDENTITY»: без постоянной подписи macOS забудет разрешения после обновления" >&2; exit 1
  fi
  export HOMYAK_SIGN_IDENTITY="$IDENTITY"
fi

rm -rf "$DIST"
mkdir -p "$DIST"
if [ "$MODE" != dry ]; then
  git show HEAD:Resources/sparkle-public-ed-key.txt > "$DIST/committed-sparkle-public-ed-key.txt"
  python3 "$SUPPORT" latest-version "$DIST/previous.plist"
  python3 "$SUPPORT" check-version "$ROOT/Resources/Info.plist" "$DIST/previous.plist"
fi
HOMYAK_APP="$APP" HOMYAK_WITH_SEED=0 "$ROOT/scripts/build.sh"
if [ "$MODE" != dry ]; then
  python3 "$SUPPORT" check-release-key "$APP/Contents/Info.plist" "$ROOT/Resources/sparkle-public-ed-key.txt" "$DIST/committed-sparkle-public-ed-key.txt"
fi

python3 "$SUPPORT" check-files "$APP"
python3 "$SUPPORT" check-security "$APP"
codesign --verify --strict --deep "$APP"
ditto -c -k --norsrc --keepParent "$APP" "$ZIP"

if [ "$MODE" = apple ]; then
  RESULT="$DIST/notary.json"
  if ! xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait --output-format json > "$RESULT"; then
    cat "$RESULT" >&2
    exit 1
  fi
  STATUS="$(plutil -extract status raw -o - "$RESULT")"
  if [ "$STATUS" != Accepted ]; then
    xcrun notarytool log "$(plutil -extract id raw -o - "$RESULT")" --keychain-profile "$PROFILE" >&2 || true
    echo "Apple не приняла сборку: $STATUS" >&2
    exit 1
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute -vv "$APP" > "$DIST/spctl.txt" 2>&1
  if ! grep -q "Notarized Developer ID" "$DIST/spctl.txt"; then
    cat "$DIST/spctl.txt" >&2
    echo "macOS не видит проверку Apple" >&2
    exit 1
  fi
  rm -f "$ZIP"
  ditto -c -k --norsrc --keepParent "$APP" "$ZIP"
fi

SIGN_UPDATE="$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update"
if [ -n "${HOMYAK_SPARKLE_KEY_FILE:-}" ]; then
  SIGNATURE="$("$SIGN_UPDATE" --ed-key-file "$HOMYAK_SPARKLE_KEY_FILE" -p "$ZIP")"
else
  SIGNATURE="$("$SIGN_UPDATE" -p "$ZIP")"
fi
PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")"
swift "$ROOT/scripts/update-crypto.swift" verify "$ZIP" "$SIGNATURE" "$PUBLIC_KEY"
APPCAST="$DIST/appcast.xml"
python3 "$SUPPORT" appcast "$APP/Contents/Info.plist" "$ZIP" "$SIGNATURE" "$NOTES" "$APPCAST"
echo "$ZIP"
shasum -a 256 "$ZIP"
if [ "$MODE" = dry ]; then
  echo "пробная сборка, не для выпуска"
else
  printf 'дальше: gh release create %q %q %q --title %q --notes-file %q\n' "$TAG" "$ZIP" "$APPCAST" "Хомяк $VERSION" "$NOTES"
fi
