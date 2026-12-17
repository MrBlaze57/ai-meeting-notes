#!/bin/bash
# Build the foreground app using the library UI that matches the installed plugin.
set -euo pipefail
cd "$(dirname "$0")/.."
plugin=plugins/ai-meeting-notes
app=".build/launcher/AI Meeting Notes.app"
identifier=com.johnhernandez.ai-meeting-notes.launcher
version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$plugin/plugin.json")"
installed="$HOME/.codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes/$version"
library="$installed/native/MeetingLibrary.swift"
if [[ ! -f "$library" || ! -x "$installed/bin/MeetingRecorder.app/Contents/MacOS/MeetingRecorder" ]]; then
  echo "Install the matching local recorder before building the Applications app." >&2
  exit 1
fi
if [[ "${1:-}" == --test-navigation ]]; then
  mkdir -p .build/launcher
  fixture="$(mktemp -d "$PWD/.build/launcher/navigation.XXXXXX")"
  trap 'rm -rf "$fixture"' EXIT
  mkdir "$fixture/cache"
  swiftc -swift-version 5 -parse-as-library -D NAVIGATION_FIXTURE -target "$(uname -m)-apple-macos15.0" \
      -module-cache-path "$PWD/.build/launcher/modules" script/ApplicationsLauncher.swift \
      "$plugin/native/LibraryNavigation.swift" "$library" tests/NavigationFixture.swift -o "$fixture/test"
  "$fixture/test" "$fixture/cache"
  exit 0
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$plugin/plugin.json" "$app/Contents/Info.plist" "$identifier" <<'PY'
import json, pathlib, plistlib, sys
version = json.loads(pathlib.Path(sys.argv[1]).read_text())["version"]
pathlib.Path(sys.argv[2]).write_bytes(plistlib.dumps({
    "CFBundleName": "AI Meeting Notes", "CFBundleExecutable": "MeetingNotesLauncher",
    "CFBundleIdentifier": sys.argv[3], "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": version, "CFBundleVersion": "3",
    "CFBundleIconFile": "AppIcon.icns", "LSMinimumSystemVersion": "15.0",
    "LSMultipleInstancesProhibited": True,
}))
PY
cp "$plugin/assets/AppIcon.icns" "$app/Contents/Resources/"
swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macos15.0" \
    -module-cache-path "$PWD/.build/launcher/modules" script/ApplicationsLauncher.swift \
    "$plugin/native/LibraryNavigation.swift" "$library" \
    -o "$app/Contents/MacOS/MeetingNotesLauncher"
codesign --force --sign - --identifier "$identifier" "$app"
codesign --verify --strict "$app"
echo "Built $app"
