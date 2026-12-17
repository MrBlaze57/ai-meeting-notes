"""Build one self-contained application from one source tree, without touching installed copies."""
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "plugins/ai-meeting-notes"
OUT = ROOT / ".build/launcher"
APP = OUT / "AI Meeting Notes.app"
HELPER = PLUGIN / "bin/MeetingRecorder.app"
IDENTIFIER = "com.johnhernandez.ai-meeting-notes.launcher"
SOURCES = sorted((ROOT / "script").glob("*.swift")) + sorted((PLUGIN / "native").glob("Library*.swift")) + [
    PLUGIN / "native/MeetingLibrary.swift", PLUGIN / "native/MeetingTools.swift", PLUGIN / "native/CaptureOptions.swift"]


def compiler():
    return ["swiftc", "-swift-version", "5", "-parse-as-library", "-target",
            platform.machine() + "-apple-macos15.0", "-module-cache-path", str(OUT / "modules"),
            *map(str, SOURCES)]


def test_navigation():
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        binary = Path(tmp) / "fixture"
        cache = Path(tmp) / "cache"
        cache.mkdir()
        subprocess.run(compiler() + ["-D", "NAVIGATION_FIXTURE", str(ROOT / "tests/NavigationFixture.swift"),
                                    "-o", str(binary)], check=True)
        subprocess.run([str(binary), str(cache), str(PLUGIN)], check=True, timeout=60)


def verify(app):
    return subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
                          capture_output=True).returncode == 0


def build():
    info = plistlib.loads((HELPER / "Contents/Info.plist").read_bytes())
    version = json.loads((PLUGIN / "plugin.json").read_text())["version"]
    if not verify(HELPER) or version != info["CFBundleShortVersionString"]:
        raise RuntimeError("Rebuild the matching signed recorder first.")
    signer = json.loads((PLUGIN / ".build/recorder-build.json").read_text())["signer"]
    # Code and writing instructions are sealed in Resources. No personal cache, model,
    # environment file or installed plugin content can enter this bundle.
    resources = [PLUGIN / name for name in ("config.json", "plugin.json", "skills/meeting-notes/SKILL.md",
                 "skills/meeting-notes/references/spaces.md")] + sorted((PLUGIN / "server").glob("*.py"))
    fingerprint = hashlib.sha256(json.dumps([version, signer, platform.machine()]).encode())
    for path in [Path(__file__), ROOT / "LICENSE", PLUGIN / "assets/AppIcon.icns",
                 *SOURCES, *resources, *sorted(HELPER.rglob("*"))]:
        if path.is_symlink():
            raise ValueError("Refusing unexpected symbolic link: " + str(path))
        if path.is_file():
            fingerprint.update(str(path.relative_to(ROOT)).encode())
            fingerprint.update(path.read_bytes())
    stamp = OUT / "build.sha256"
    if stamp.exists() and stamp.read_text() == fingerprint.hexdigest() and verify(APP):
        print("Reused verified unified app", APP)
        return
    with tempfile.TemporaryDirectory(prefix=".launcher-", dir=OUT) as tmp:
        candidate = Path(tmp) / APP.name
        contents = candidate / "Contents"
        executable = contents / "MacOS/MeetingNotesLauncher"
        executable.parent.mkdir(parents=True)
        subprocess.run(compiler() + ["-O", "-o", str(executable)], check=True)
        info = {k: v for k, v in info.items() if k in ("CFBundleIconFile", "CFBundlePackageType",
                "LSMinimumSystemVersion", "NSHighResolutionCapable", "NSPrincipalClass",
                "NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription")}
        info.update(CFBundleExecutable=executable.name, CFBundleIdentifier=IDENTIFIER,
                    CFBundleName="AI Meeting Notes", CFBundleShortVersionString=version, CFBundleVersion="4",
                    LSMultipleInstancesProhibited=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        shutil.copytree(HELPER, contents / "Helpers/MeetingRecorder.app")
        for source in resources:
            target = contents / "Resources/MeetingRuntime" / source.relative_to(PLUGIN)
            target.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(source, target)
        shutil.copyfile(ROOT / "LICENSE", contents / "Resources/LICENSE")
        shutil.copyfile(PLUGIN / "assets/AppIcon.icns", contents / "Resources/AppIcon.icns")
        command = ["/usr/bin/codesign", "--force", "--sign", signer, "--identifier", IDENTIFIER]
        if signer.startswith("Developer ID Application:"):
            command += ["--options", "runtime", "--timestamp"]
        subprocess.run(command + [str(candidate)], check=True)
        if not verify(candidate):
            raise RuntimeError("Launcher or embedded recorder signature failed.")
        prior = Path(tmp) / "prior.app"
        if APP.exists():
            APP.rename(prior)
        try:
            candidate.rename(APP)
        except BaseException:
            if prior.exists():
                prior.rename(APP)
            raise
        stamp.write_text(fingerprint.hexdigest())
    print("Built unified app", APP)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    if "--test-navigation" in sys.argv:
        test_navigation()
    else:
        build()
