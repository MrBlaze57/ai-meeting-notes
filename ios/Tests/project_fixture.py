"""Inspect all three native targets even on a Mac with only the Command Line Tools."""
import json
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

project = Path("MeetingNotes.xcodeproj")
spec = json.loads(subprocess.check_output([
    "plutil", "-convert", "json", "-o", "-", str(project / "project.pbxproj")
]))
objects = spec["objects"]
scheme = ET.parse(project / "xcshareddata/xcschemes/MeetingNotes.xcscheme")
root = objects[spec["rootObject"]]
targets = {objects[key]["name"]: key for key in root["targets"]}
assert set(targets) == {"MeetingNotes", "RecordingActivity", "MeetingWatch"}
assert scheme.find(".//BuildableReference").attrib["BlueprintIdentifier"] == targets["MeetingNotes"]
host = objects[targets["MeetingNotes"]]
assert {objects[dep]["target"] for dep in host["dependencies"]} == set(targets.values()) - {targets["MeetingNotes"]}
assert all(objects[objects[dep]["targetProxy"]]["remoteGlobalIDString"] == objects[dep]["target"]
           for dep in host["dependencies"])
paths = {}
for item in objects.values():
    if item["isa"] != "PBXGroup" or "path" not in item:
        continue
    for child in item["children"]:
        assert child not in paths
        paths[child] = Path(item["path"]) / objects[child]["path"]
        assert paths[child].exists(), paths[child]

def phase_files(phase):
    return [objects[key]["fileRef"] for key in phase["files"]]


def settings(target):
    keys = objects[target["buildConfigurationList"]]["buildConfigurations"]
    assert {objects[k]["name"] for k in keys} == {"Debug", "Release"}
    return [objects[k]["buildSettings"] for k in keys]


phone_sources = set(Path("MeetingNotes").glob("*.swift")) | set(Path("Shared").glob("*.swift"))
watch_sources = set(Path("Watch").glob("*.swift")) | {Path("Shared/InPersonMicrophone.swift"),
                                                         Path("Shared/WatchTransfer.swift")}
widget_sources = set(Path("LiveActivity").glob("*.swift")) | {Path("Shared/RecordingActivity.swift")}
expected = {"MeetingNotes": phone_sources, "MeetingWatch": watch_sources, "RecordingActivity": widget_sources}
assert all(cfg["MEETING_PHONE_ID"] and cfg["IPHONEOS_DEPLOYMENT_TARGET"] == "17.0" for cfg in settings(root))
for name, key in targets.items():
    target = objects[key]
    phases = [objects[k] for k in target["buildPhases"]]
    sources = [paths[k] for phase in phases if phase["isa"] == "PBXSourcesBuildPhase" for k in phase_files(phase)]
    assert len(sources) == len(set(sources)) and set(sources) == expected[name], (name, sources)
    resources = {paths[k] for phase in phases if phase["isa"] == "PBXResourcesBuildPhase" for k in phase_files(phase)}
    if name == "MeetingNotes":
        assert Path("MeetingNotes/PrivacyInfo.xcprivacy") in resources
        embeds = {int(phase["dstSubfolderSpec"]): phase_files(phase)
                  for phase in phases if phase["isa"] == "PBXCopyFilesBuildPhase"}
        assert embeds[13] == [objects[targets["RecordingActivity"]]["productReference"]]
        assert embeds[16] == [objects[targets["MeetingWatch"]]["productReference"]]
    for cfg in settings(target):
        info = plistlib.loads(Path(cfg["INFOPLIST_FILE"]).read_bytes())
        assert cfg["PRODUCT_BUNDLE_IDENTIFIER"].startswith("$(MEETING_PHONE_ID)")
        assert cfg["MARKETING_VERSION"] == settings(host)[0]["MARKETING_VERSION"]
        assert cfg["CURRENT_PROJECT_VERSION"] == settings(host)[0]["CURRENT_PROJECT_VERSION"]
        if name == "RecordingActivity":
            assert target["productType"] == "com.apple.product-type.app-extension"
            assert cfg["APPLICATION_EXTENSION_API_ONLY"] == "YES"
            assert info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
        else:
            assert cfg["INFOPLIST_KEY_NSMicrophoneUsageDescription"].strip()
            assert info["UIBackgroundModes"] == ["audio"]
            assert Path("MeetingNotes/Assets.xcassets") in resources
            if name == "MeetingWatch":
                assert info["WKApplication"] and info["WKCompanionAppBundleIdentifier"] == "$(MEETING_PHONE_ID)"
                assert cfg["SDKROOT"] == "watchos" and cfg["WATCHOS_DEPLOYMENT_TARGET"] == "10.0"
            else:
                assert info["NSSupportsLiveActivities"] is True

catalog = Path("MeetingNotes/Assets.xcassets/AppIcon.appiconset")
icons = json.loads((catalog / "Contents.json").read_text())["images"]
assert {icon["platform"] for icon in icons} == {"ios", "watchos"}
assert all((catalog / icon["filename"]).is_file() for icon in icons)
print("iPhone app, watchOS app, widget, embedding, source membership and privacy settings passed.")
