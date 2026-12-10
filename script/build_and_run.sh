#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TASK_PLUGIN_ROOT="$TASK_PROJECT_ROOT/plugins/ai-meeting-notes"
RECORDER_APP="$TASK_PLUGIN_ROOT/bin/MeetingRecorder.app"
MODE="${1:-run}"
case "$MODE" in
  run|--verify|--build-only|--preview-indicator) ;;
  *) echo "Usage: $0 [--build-only|--verify|--preview-indicator]" >&2; exit 2 ;;
esac
# Use the same bundle as the installed MCP server for everyday launches.
# An ad hoc workspace build can have a different macOS privacy identity.
if [[ "$MODE" == run || "$MODE" == --verify ]]; then
  RECORDER_VERSION="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$TASK_PLUGIN_ROOT/plugin.json")"
  INSTALLED_PLUGIN="${CODEX_HOME:-$HOME/.codex}/plugins/cache/ai-meeting-notes-local/ai-meeting-notes/$RECORDER_VERSION"
  if [[ -d "$INSTALLED_PLUGIN" ]]; then
    RECORDER_APP="$INSTALLED_PLUGIN/bin/MeetingRecorder.app"
    if [[ ! -x "$RECORDER_APP/Contents/MacOS/MeetingRecorder" ]]; then
      echo "Build the installed recorder first with python3 scripts/build-installed.py." >&2
      exit 1
    fi
    /usr/bin/open -n "$RECORDER_APP"
    if [[ "$MODE" == --verify ]]; then
      echo "Opened the installed recorder setup. Recording has not started."
    fi
    exit 0
  fi
fi

# Never rebuild while a recorder process is running.
if pgrep -x MeetingRecorder >/dev/null; then
  if [[ "$MODE" == run && -x "$RECORDER_APP/Contents/MacOS/MeetingRecorder" ]]; then
    exec /usr/bin/open -n "$RECORDER_APP"
  fi
  echo "Close the idle recorder or stop the active meeting before rebuilding." >&2
  exit 1
fi
"$TASK_PLUGIN_ROOT/scripts/build-recorder"
if [[ "$MODE" == "--build-only" ]]; then exit 0; fi
if [[ "$MODE" == "--preview-indicator" ]]; then
  /usr/bin/open -n "$RECORDER_APP" --args --preview-indicator
else
  /usr/bin/open -n "$RECORDER_APP"
fi
if [[ "$MODE" == "--verify" ]]; then
  sleep 1
  pgrep -x MeetingRecorder >/dev/null
  echo "Recorder setup window launched; recording has not started."
fi
