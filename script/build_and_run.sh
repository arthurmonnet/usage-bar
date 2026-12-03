#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-run}"
APP='/Applications/Usage Bar.app'
BACKUP='local-backups/Usage Bar.original.app'
if [[ ! -d "$BACKUP" && -d "$APP" ]]; then
  mkdir -p local-backups
  ditto "$APP" "$BACKUP"
fi
INSTALL=0 ./build.sh
codesign --verify --deep --strict 'build/Usage Bar.app'
pkill -x UsageBar || true
for attempt in {1..30}; do
  if ! pgrep -x UsageBar >/dev/null; then break; fi
  sleep 0.1
done
if pgrep -x UsageBar >/dev/null; then
  echo 'Usage Bar did not quit; installation stopped.' >&2
  exit 1
fi
if [[ -d "$APP" ]]; then mv "$APP" 'build/Usage Bar.previous.app'; fi
if ! ditto 'build/Usage Bar.app' "$APP"; then
  [[ ! -d 'build/Usage Bar.previous.app' ]] || mv 'build/Usage Bar.previous.app' "$APP"
  exit 1
fi
case "$MODE" in
  run|--verify) open -g -n "$APP" ;;
  --capture) open -g -n "$APP" --args --capture-live "$2" ;;
  --debug) lldb -- "$APP/Contents/MacOS/UsageBar" ;;
  --logs|--telemetry)
    open -g -n "$APP"
    /usr/bin/log stream --info --style compact --predicate 'process == "UsageBar"' ;;
  *) echo 'usage: build_and_run.sh [run|--verify|--capture output-directory|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
if [[ "$MODE" == '--verify' || "$MODE" == '--capture' ]]; then
  sleep 1
  pgrep -x UsageBar
fi
