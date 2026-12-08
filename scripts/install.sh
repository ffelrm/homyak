#!/bin/bash
set -euo pipefail
URL="${HOMYAK_ZIP_URL:-https://github.com/ffelrm/homyak/releases/latest/download/Hamster.zip}"
PREVIOUS_URL="https://github.com/ffelrm/homyak/releases/latest/download/Homyak.zip"
NAMES="Hamster.app Homyak.app Pult.app"
ours() {
  [ -d "$1" ] && [ ! -L "$1" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null)" = local.pult ]
}
installed_in() {
  local NAME
  for NAME in $NAMES; do
    if ours "$1/$NAME"; then
      return 0
    fi
  done
  return 1
}
if [ -n "${HOMYAK_DEST:-}" ]; then
  DEST="$HOMYAK_DEST"
elif installed_in "$HOME/Applications"; then
  DEST="$HOME/Applications"
elif installed_in /Applications || [ -w /Applications ]; then
  DEST="/Applications"
else
  DEST="$HOME/Applications"
fi
APP="$DEST/Hamster.app"
refuse_foreign() {
  if { [ -e "$APP" ] || [ -L "$APP" ]; } && ! ours "$APP"; then
    echo "В папке $DEST уже есть другая программа Hamster.app. Переименуйте или уберите её и повторите установку." >&2
    exit 1
  fi
}
refuse_foreign
main_program() {
  local NAME
  for NAME in $NAMES; do
    if [ "$1" = "$DEST/$NAME/Contents/MacOS/Pult" ]; then
      return 0
    fi
  done
  return 1
}
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Скачиваю Хомяка…"
if ! curl --max-time 120 -fL --progress-bar "$URL" -o "$TMP/app.zip"; then
  [ -z "${HOMYAK_ZIP_URL:-}" ] || exit 1
  curl --max-time 120 -fL --progress-bar "$PREVIOUS_URL" -o "$TMP/app.zip"
fi
ditto -x -k "$TMP/app.zip" "$TMP/unpacked"
SOURCE="$TMP/unpacked/Hamster.app"
[ -d "$SOURCE" ] || SOURCE="$TMP/unpacked/Homyak.app"
codesign --verify --strict --deep "$SOURCE"
refuse_foreign
CURRENT_UID="$(id -u)"
process_path() {
  local FILES RECORD MATCH=""
  FILES="$(lsof -a -p "$1" -d txt -Fn 2>/dev/null)" || return 1
  while IFS= read -r RECORD; do
    case "$RECORD" in
      n/*/"$2")
        RECORD="${RECORD#n}"
        if [ -n "$MATCH" ] && [ "$MATCH" != "$RECORD" ]; then
          return 1
        fi
        MATCH="$RECORD"
        ;;
    esac
  done <<< "$FILES"
  [ -n "$MATCH" ] || return 1
  echo "$MATCH"
}
bundle_pids() {
  ps -axo pid=,comm= | while read -r PID COMMAND; do
    case "$COMMAND" in
      Contents/MacOS/Pult|Contents/Helpers/PultUpdater.app/Contents/MacOS/PultUpdater|Contents/Helpers/HomyakUpdater.app/Contents/MacOS/HomyakUpdater|Contents/Helpers/Brath.app/Contents/MacOS/Brath)
        if [ "${1:-all}" != all ] && [ "$COMMAND" != Contents/MacOS/Pult ]; then
          continue
        fi
        if ! COMMAND="$(process_path "$PID" "$COMMAND")"; then
          PID_STATUS=0
          ps -p "$PID" -o pid= >/dev/null 2>&1 || PID_STATUS=$?
          if [ "$PID_STATUS" -eq 1 ]; then
            continue
          fi
          echo "Не удалось определить полный путь процесса $PID. Завершите Хомяка и повторите установку." >&2
          return 1
        fi
        ;;
      Contents/*) continue ;;
    esac
    case "$COMMAND" in
      "$DEST/Hamster.app/Contents/"*|"$DEST/Homyak.app/Contents/"*|"$DEST/Pult.app/Contents/"*)
        if [ "${1:-all}" = all ] || main_program "$COMMAND"; then
          echo "$PID"
        fi
        ;;
    esac
  done
}
wait_for_bundle() {
  local ATTEMPTS=0 PIDS
  while true; do
    PIDS="$(bundle_pids "$1")" || exit 1
    [ -n "$PIDS" ] || break
    if [ "$ATTEMPTS" -ge 150 ]; then
      echo "Хомяк ещё работает. Завершите его и повторите установку." >&2
      exit 1
    fi
    sleep 0.2
    ATTEMPTS=$((ATTEMPTS + 1))
  done
}
SERVICE="gui/$CURRENT_UID/local.pult.agent"
SERVICE_LOADED=0
if SERVICE_INFO="$(launchctl print "$SERVICE" 2>/dev/null)"; then
  SERVICE_LOADED=1
  PROGRAM="$(echo "$SERVICE_INFO" | sed -n 's/^[[:space:]]*program = //p')"
  PROGRAM="${PROGRAM#\"}"
  PROGRAM="${PROGRAM%\"}"
  if [ -z "$PROGRAM" ]; then
    IDENTIFIER="$(echo "$SERVICE_INFO" | sed -n 's/^[[:space:]]*program identifier = //p' | sed 's/ (mode: [0-9][0-9]*)$//')"
    BUNDLE="$(echo "$SERVICE_INFO" | sed -n 's/^[[:space:]]*parent bundle identifier = //p')"
    SERVICE_PID="$(echo "$SERVICE_INFO" | sed -n 's/^[[:space:]]*pid = //p')"
    case "$SERVICE_PID" in
      ''|*[!0-9]*) SERVICE_PID=0 ;;
    esac
    if [ "$IDENTIFIER" != Contents/MacOS/Pult ] || [ "$BUNDLE" != local.pult ] || [ "$SERVICE_PID" -le 0 ] || ! PROGRAM="$(process_path "$SERVICE_PID" Contents/MacOS/Pult)"; then
      echo "Не удалось определить копию Хомяка для агента. Запустите установленную копию и повторите установку с её папкой в HOMYAK_DEST." >&2
      exit 1
    fi
  fi
  if ! main_program "$PROGRAM"; then
    echo "Агент относится к другой копии Хомяка. Укажите её папку через HOMYAK_DEST." >&2
    exit 1
  fi
fi
PIDS="$(bundle_pids main)" || exit 1
if [ -n "$PIDS" ]; then
  osascript -e 'with timeout of 20 seconds' -e 'tell application id "local.pult" to quit' -e 'end timeout'
  wait_for_bundle main
fi
if [ "$SERVICE_LOADED" = 1 ]; then
  launchctl bootout "$SERVICE"
fi
wait_for_bundle all
mkdir -p "$DEST"
refuse_foreign
rm -rf "$APP"
ditto "$SOURCE" "$APP"
for NAME in Homyak.app Pult.app; do
  OLD="$DEST/$NAME"
  if ours "$OLD"; then
    rm -rf "$OLD"
    echo "Прежняя копия удалена: $OLD"
  fi
done
echo "Хомяк установлен: $APP"
if [ "${HOMYAK_OPEN:-1}" = 1 ]; then
  open "$APP" --args --login-installed
fi
