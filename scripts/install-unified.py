"""Inspect or explicitly install the unified Mac app and point the installed local MCP plugin at it."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "plugins/ai-meeting-notes"
CANDIDATE = ROOT / ".build/launcher/AI Meeting Notes.app"
IDENTIFIER = "com.johnhernandez.ai-meeting-notes.launcher"
sys.path.insert(0, str(PLUGIN / "server"))
from core import Store, digest, write_json
from storage import ensure_idle


def signature(app):
    if app.is_symlink():
        raise ValueError("An existing app is a link. Check its original location first.")
    plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if plist["CFBundleIdentifier"] != IDENTIFIER:
        raise ValueError("Unexpected app identifier. Refusing to replace a different application.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    details = subprocess.run(["/usr/bin/codesign", "-dvvv", str(app)], check=True, text=True, capture_output=True).stderr
    team = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", details, re.M)
    fingerprint = re.search(r"^CDHash=([a-f0-9]{40,64})$", details, re.M)
    if not fingerprint:
        raise ValueError("Cannot pin the app code signature.")
    requirement = 'identifier "' + IDENTIFIER + '" and '
    if team and "Authority=Developer ID Application:" in details:
        requirement += ('anchor apple generic and certificate leaf[subject.OU] = "' + team[1] +
                        '" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    else:
        requirement += "cdhash H\"" + fingerprint[1] + "\""
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + requirement, str(app)], check=True)
    return requirement, team[1] if team else None


def busy():
    for name in ("MeetingRecorder", "MeetingNotesLauncher"):
        if subprocess.run(["/usr/bin/pgrep", "-x", name], capture_output=True).returncode != 1:
            return True
    return False


def archive(path, target):
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", str(path), str(target)], check=True)
    subprocess.run(["/usr/bin/unzip", "-tq", str(target)], check=True, capture_output=True)


def install(args):
    version = json.loads((PLUGIN / "plugin.json").read_text())["version"]
    plugin = Path.home() / ".codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes" / version
    destinations = [Path("/Applications") / CANDIDATE.name, Path.home() / "Applications" / CANDIDATE.name]
    target = destinations[int(args.user)]
    if any(p != target and (p.exists() or p.is_symlink()) for p in destinations):
        raise ValueError("A second location would create a duplicate app. Choose the existing location.")
    requirement, team = signature(CANDIDATE)
    if target.exists():
        _, existing = signature(target)
        if existing and existing != team:
            raise ValueError("The existing app has a different signing team. Refusing an identity change.")
    if not (CANDIDATE / "Contents/Helpers/MeetingRecorder.app/Contents/MacOS/MeetingRecorder").is_file():
        raise ValueError("The embedded recorder is missing.")
    bridge = plugin / "scripts/launch-mcp"
    config = plugin / ".mcp.json"
    if plugin.exists() and (not bridge.is_file() or bridge.is_symlink() or not config.is_file()):
        raise ValueError("Check the installed desktop plugin before continuing.")
    env = {}
    if config.exists():
        server = json.loads(config.read_text())["mcpServers"]["meeting-notes"]
        if server.get("command") != "./scripts/launch-mcp":
            raise ValueError("The installed MCP entry point is customized. Check it before installation.")
        env = server.get("env", {})
    print("Target:", target)
    print("Signature:", team or "local ad hoc, may require microphone, system audio and detection reapproval")
    print("MCP:", "link installed local plugin" if bridge.is_file() else "standalone, local plugin not installed")
    if not args.install:
        print("Preflight only. No applications or settings were changed.")
        return
    if not team and not args.allow_adhoc:
        raise ValueError("Choose a certificate to retain identity, or explicitly approve a local --allow-adhoc installation.")
    if busy():
        raise ValueError("Quit AI Meeting Notes and turn off its detector before installing. No active processes were stopped.")
    home = env.get("MEETING_NOTES_HOME")
    store = Store(home)
    ensure_idle(store)
    target.parent.mkdir(parents=True, exist_ok=True)
    # Keep versioned, non-launchable rollback archives outside the Applications directory.
    backup = Path.home() / "Library/Application Support/AI Meeting Notes/Install backups" / str(time.time_ns())
    backup.mkdir(mode=0o700, parents=True)
    marker = plugin / ".build/launcher-target.json"
    if target.exists():
        archive(target, backup / "launcher.zip")
    if bridge.is_file():
        shutil.copy2(bridge, backup / "launch-mcp")
        if marker.exists():
            shutil.copy2(marker, backup / marker.name)
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=".meeting-install-") as tmp:
        candidate = Path(tmp) / CANDIDATE.name
        prior = Path(tmp) / "prior.app"
        subprocess.run(["/usr/bin/ditto", str(CANDIDATE), str(candidate)], check=True)
        if signature(candidate) != (requirement, team) or busy():
            raise ValueError("The app changed or became busy. The prior app is intact.")
        with store.lock():
            ensure_idle(store)
            if target.exists():
                target.rename(prior)
            try:
                candidate.rename(target)
                if signature(target) != (requirement, team):
                    raise ValueError("Installed signature mismatch.")
                if bridge.is_file():
                    write_json(marker, dict(app=str(target), requirement=requirement))
                    stage = bridge.with_name(".bridge-" + backup.name)
                    shutil.copy2(PLUGIN / "scripts/launch-mcp", stage)
                    stage.replace(bridge)
                    if digest(bridge) != digest(PLUGIN / "scripts/launch-mcp"):
                        raise ValueError("Failed to verify installed MCP bridge.")
            except BaseException:
                if target.exists():
                    target.rename(candidate)
                if prior.exists():
                    prior.rename(target)
                if bridge.is_file():
                    shutil.copy2(backup / "launch-mcp", bridge)
                    if (backup / marker.name).exists():
                        shutil.copy2(backup / marker.name, marker)
                    else:
                        marker.unlink(missing_ok=True)
                raise
    print("Verified installed app and saved rollback files at", backup)
    print("Restart Codex to reload the plugin. Check access in Settings before recording.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--user", action="store_true", help="Use ~/Applications instead of /Applications")
    parser.add_argument("--install", action="store_true", help="Explicitly replace the idle installation after backup")
    parser.add_argument("--allow-adhoc", action="store_true", help="Permit a local build with a changed privacy identity")
    install(parser.parse_args())
