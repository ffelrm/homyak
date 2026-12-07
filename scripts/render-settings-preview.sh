#!/bin/bash
set -euo pipefail
umask 077

if [ "$#" -lt 3 ]; then
  echo "usage: scripts/render-settings-preview.sh <output-directory> --appearance light|dark [--topic id | --focus id]" >&2
  exit 2
fi
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$1")"
shift
mkdir -p "$ROOT/.build/settings-preview"
PREVIEW_RUN="$(mktemp -d "$ROOT/.build/settings-preview/run.XXXXXX")"
APP="$PREVIEW_RUN/HomyakSettingsPreview.app"
FRAMES="$PREVIEW_RUN/frames"
cd "$ROOT"

if ! swift build --disable-sandbox --cache-path .build/cache --product Homyak > "$PREVIEW_RUN/build.log" 2>&1; then
  cat "$PREVIEW_RUN/build.log" >&2
  exit 1
fi
BIN="$(swift build --disable-sandbox --cache-path .build/cache --show-bin-path)"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/Homyak" "$APP/Contents/MacOS/HomyakSettingsPreview"
python3 - "$APP/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as output:
    plistlib.dump({
        'CFBundleIdentifier': 'local.homyak.settings.preview',
        'CFBundleExecutable': 'HomyakSettingsPreview',
        'CFBundleName': 'Homyak Settings Preview',
        'CFBundleDisplayName': 'Хомяк — настройки (preview)',
        'CFBundlePackageType': 'APPL',
        'CFBundleVersion': '1',
        'CFBundleShortVersionString': '1.0',
        'LSMinimumSystemVersion': '15.0',
        'NSPrincipalClass': 'NSApplication',
        'NSHighResolutionCapable': True,
        'NSQuitAlwaysKeepsWindows': False,
    }, output)
PY
/usr/bin/codesign --force --sign - "$APP" > "$PREVIEW_RUN/signing.log" 2>&1

# Native focus needs a foreground LaunchServices launch so macOS can grant
# cooperative activation. Other captures stay in the background.
# No production bundle, defaults, launch agent or installation is modified.
FOCUS_CAPTURE=false
for argument in "$@"; do
  if [ "$argument" = "--focus" ]; then FOCUS_CAPTURE=true; fi
done
if [ "$FOCUS_CAPTURE" = true ]; then
  swiftc "$ROOT/scripts/settings-capture-host.swift" -o "$PREVIEW_RUN/settings-capture-host"
  if ! "$PREVIEW_RUN/settings-capture-host" "$APP" "$FRAMES" "$PREVIEW_RUN/stdout.log" "$PREVIEW_RUN/stderr.log" --render-settings-frames "$FRAMES" "$@"; then
    [ ! -f "$PREVIEW_RUN/stderr.log" ] || cat "$PREVIEW_RUN/stderr.log" >&2
    exit 1
  fi
elif ! /usr/bin/open -n -W -g --stdout "$PREVIEW_RUN/stdout.log" --stderr "$PREVIEW_RUN/stderr.log" "$APP" --args --render-settings-frames "$FRAMES" "$@"; then
  echo "Could not launch settings preview: $APP" >&2
  exit 1
fi
if [ ! -f "$FRAMES/manifest.json" ]; then
  [ ! -f "$PREVIEW_RUN/stderr.log" ] || cat "$PREVIEW_RUN/stderr.log" >&2
  echo "Settings preview did not finish; logs: $PREVIEW_RUN" >&2
  exit 1
fi
# open -W does not forward the app's exit status. Only accept a fresh completed
# renderer manifest and its expected files, never old inactive focus images.
python3 - "$FRAMES" "$OUTPUT" "$@" <<'PY'
import argparse, json, shutil, sys
from pathlib import Path
frames, destination = map(Path, sys.argv[1:3])
parser = argparse.ArgumentParser()
parser.add_argument('--appearance', required=True, choices=['light', 'dark'])
states = parser.add_mutually_exclusive_group()
states.add_argument('--topic')
states.add_argument('--focus')
args = parser.parse_args(sys.argv[3:])
manifest = json.loads((frames / 'manifest.json').read_text())
assert manifest['appearance'] == args.appearance and manifest['topic'] == (args.topic or '') and manifest['focus'] == (args.focus or '')
names = ['general.png', 'clipboard.png', 'screenshots.png', 'layout.png', 'manifest.json', 'texts.json', 'geometry.json']
if args.topic:
    names += ['context-' + args.topic + '.png', 'help-' + args.topic + '.png']
if args.focus:
    names += ['focus-' + args.focus + '.png']
for name in names:
    assert (frames / name).is_file() and (frames / name).stat().st_size > 0, name
destination.mkdir(parents=True, exist_ok=True)
for name in names:
    shutil.copy2(frames / name, destination / name)
print(destination)
PY
