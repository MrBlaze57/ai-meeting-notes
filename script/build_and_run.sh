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
  PIN="$INSTALLED_PLUGIN/.build/launcher-target.json"
  if [[ -f "$PIN" ]]; then
    FRONTEND="$(/usr/bin/plutil -extract app raw "$PIN")"
    REQUIREMENT="$(/usr/bin/plutil -extract requirement raw "$PIN")"
    case "$FRONTEND" in
      "/Applications/AI Meeting Notes.app"|"$HOME/Applications/AI Meeting Notes.app") ;;
      *) echo "Unexpected app location. Check the unified installation." >&2; exit 1 ;;
    esac
    /usr/bin/codesign --verify --deep --strict -R="$REQUIREMENT" "$FRONTEND"
    exec /usr/bin/open "$FRONTEND"
  fi
  for FRONTEND in "/Applications/AI Meeting Notes.app" "$HOME/Applications/AI Meeting Notes.app"; do
    if [[ -f "$FRONTEND/Contents/Resources/MeetingRuntime/server/main.py" &&
          -x "$FRONTEND/Contents/MacOS/MeetingNotesLauncher" &&
          -x "$FRONTEND/Contents/Helpers/MeetingRecorder.app/Contents/MacOS/MeetingRecorder" ]]; then
      /usr/bin/codesign --verify --deep --strict -R='identifier "com.johnhernandez.ai-meeting-notes.launcher"' "$FRONTEND"
      exec /usr/bin/open "$FRONTEND"
    fi
  done
  if [[ -d "$INSTALLED_PLUGIN" ]]; then
    FRONTEND="/Applications/AI Meeting Notes.app"
    if [[ -x "$FRONTEND/Contents/MacOS/MeetingNotesLauncher" &&
          "$INSTALLED_PLUGIN" == "$HOME/.codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes/$RECORDER_VERSION" &&
          "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$FRONTEND/Contents/Info.plist")" == "$RECORDER_VERSION" &&
          "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$FRONTEND/Contents/Info.plist")" == com.johnhernandez.ai-meeting-notes.launcher ]]; then
      # A normal open reuses the pinned application, including after closing its window.
      exec /usr/bin/open "$FRONTEND"
    fi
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

# Never overwrite a running bundle. An installed detector can keep watching
# during a build-only check if every process uses a different executable.
recorder_in_use() {
  local pids pid executable lookup=0 target="$RECORDER_APP/Contents/MacOS/MeetingRecorder"
  pids="$(pgrep -x MeetingRecorder)" || lookup=$?
  case "$lookup" in
    1) return 1 ;; # No recorder running.
    0) [[ -n "$pids" ]] || return 0 ;;
    *) return 0 ;; # Unable to verify. Leave the bundle alone.
  esac
  [[ "$MODE" == --build-only ]] || return 0
  for pid in $pids; do
    executable="$(ps -ww -p "$pid" -o comm=)" || return 0
    [[ "$executable" == /*/MeetingRecorder.app/Contents/MacOS/MeetingRecorder && -x "$executable" ]] || return 0
    [[ "$executable" != "$target" && ! "$executable" -ef "$target" ]] || return 0
  done
  return 1
}
if recorder_in_use; then
  if [[ "$MODE" == run && -x "$RECORDER_APP/Contents/MacOS/MeetingRecorder" ]]; then
    exec /usr/bin/open -n "$RECORDER_APP"
  fi
  echo "Close the idle recorder or stop the active meeting before rebuilding." >&2
  exit 1
fi
"$TASK_PLUGIN_ROOT/scripts/build-recorder"
if [[ "$MODE" == "--build-only" ]]; then
  if [[ -x "$TASK_PROJECT_ROOT/script/build_launcher.sh" ]]; then
    "$TASK_PROJECT_ROOT/script/build_launcher.sh" --prepared
  fi
  exit 0
fi
if [[ "$MODE" == "--preview-indicator" ]]; then
  /usr/bin/open -n "$RECORDER_APP" --args --preview-indicator
elif [[ -x "$TASK_PROJECT_ROOT/script/build_launcher.sh" ]]; then
  "$TASK_PROJECT_ROOT/script/build_launcher.sh" --prepared
  exec /usr/bin/open "$TASK_PROJECT_ROOT/.build/launcher/AI Meeting Notes.app"
else
  /usr/bin/open -n "$RECORDER_APP"
fi
if [[ "$MODE" == "--verify" ]]; then
  sleep 1
  pgrep -x MeetingRecorder >/dev/null
  echo "Recorder setup window launched; recording has not started."
fi
