#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/phone-fixture.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
plutil -lint MeetingNotes.xcodeproj/project.pbxproj MeetingNotes/PrivacyInfo.xcprivacy \
  MeetingNotes/Info.plist Watch/Info.plist LiveActivity/Info.plist
python3 -B Tests/project_fixture.py
swiftc -frontend -parse MeetingNotes/*.swift Shared/*.swift
swiftc -frontend -parse Watch/*.swift Shared/{InPersonMicrophone,WatchTransfer}.swift
swiftc -frontend -parse LiveActivity/*.swift Shared/RecordingActivity.swift

compiler=(swiftc -module-cache-path "$PWD/.build/modules" -swift-version 5 -warnings-as-errors)
common=(Shared/WatchTransfer.swift MeetingNotes/{PhoneArchive,MeetingContent,MacExchange}.swift)
"${compiler[@]}" "${common[@]}" Tests/PhoneArchiveFixture.swift -o "$stage/phone"
"$stage/phone" "$stage/test-files"
"${compiler[@]}" "${common[@]}" Tests/ExchangeFixture.swift -o "$stage/exchange"
"$stage/exchange" "$stage/test-exchange"
"${compiler[@]}" "${common[@]}" Watch/WatchArchive.swift MeetingNotes/WatchImport.swift Tests/WatchFixture.swift -o "$stage/watch"
"$stage/watch" "$stage/test-watch"
"${compiler[@]}" "${common[@]}" MeetingNotes/PhoneLibrary.swift Tests/BridgeFixture.swift -o "$stage/bridge"
python3 -B Tests/bridge_fixture.py "$stage/test-bridge" "$stage/bridge"

# Recent macOS SDKs expose ActivityKit and App Intents, allowing these UI and
# routing checks without any microphone access or simulator.
sdk="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "${sdk%%.*}" -ge 26 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]]; then
  "${compiler[@]}" -typecheck Shared/RecordingActivity.swift LiveActivity/MeetingLiveActivity.swift
  "${compiler[@]}" Shared/RecordingActivity.swift MeetingNotes/MeetingShortcuts.swift Tests/ShortcutFixture.swift -o "$stage/intents"
  "$stage/intents"
else
  echo "Skipped the macOS ActivityKit checks. They need macOS 26 or later and a matching SDK."
fi

if xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1 && xcrun --sdk watchsimulator --show-sdk-path >/dev/null 2>&1; then
  xcodebuild -project MeetingNotes.xcodeproj -scheme MeetingNotes \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO build
  bundle=.build/ios/Build/Products/Debug-iphonesimulator/MeetingNotes.app
  test -x "$bundle/PlugIns/RecordingActivity.appex/RecordingActivity"
  test -x "$bundle/Watch/MeetingWatch.app/MeetingWatch"
else
  echo "Skipped the iPhone, widget and Apple Watch simulator build. Install the iOS and watchOS simulator SDKs in Xcode to enable it."
fi
