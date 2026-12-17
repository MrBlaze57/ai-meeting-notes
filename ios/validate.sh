#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/phone-fixture.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
plutil -lint MeetingNotes.xcodeproj/project.pbxproj MeetingNotes/PrivacyInfo.xcprivacy
swiftc -frontend -parse MeetingNotes/*.swift
swiftc -module-cache-path "$PWD/.build/modules" -swift-version 5 -warnings-as-errors \
  MeetingNotes/PhoneArchive.swift MeetingNotes/MeetingContent.swift Tests/PhoneArchiveFixture.swift \
  -o "$stage/fixture"
"$stage/fixture" "$stage/test-files"
python3 - <<'PY'
import json
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET
project = Path("MeetingNotes.xcodeproj")
objects = json.loads(subprocess.check_output([
    "plutil", "-convert", "json", "-o", "-", str(project / "project.pbxproj")
]))["objects"]
scheme = ET.parse(project / "xcshareddata/xcschemes/MeetingNotes.xcscheme")
target = objects[scheme.find(".//BuildableReference").attrib["BlueprintIdentifier"]]
phases = [objects[key] for key in target["buildPhases"]]
phase_files = {p["isa"]:{objects[objects[f]["fileRef"]]["path"] for f in p["files"]} for p in phases}
assert phase_files["PBXSourcesBuildPhase"] == {p.name for p in Path("MeetingNotes").glob("*.swift")}
assert {"PrivacyInfo.xcprivacy", "Assets.xcassets"} <= phase_files["PBXResourcesBuildPhase"]
for key in objects[target["buildConfigurationList"]]["buildConfigurations"]:
    settings = objects[key]["buildSettings"]
    assert settings["INFOPLIST_KEY_NSMicrophoneUsageDescription"].strip()
print("Xcode scheme, source files, resources and microphone purpose string passed.")
PY
if xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
  xcodebuild -project MeetingNotes.xcodeproj -scheme MeetingNotes \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO build
else
  echo "Skipped the iOS build because the iOS Simulator SDK is unavailable."
fi
