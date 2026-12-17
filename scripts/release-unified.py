#!/usr/bin/env python3
"""Package the verified unified Mac app. Never install or publish a release."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "plugins/ai-meeting-notes/server"))

from core import MeetingError, digest
from updates import APP, RUNTIME, asset_name, pack, unpack, verify


def notarize(app, profile, directory):
    # Only --notarize together with a named profile invokes Apple's service.
    source = directory / "apple-submission.zip"
    pack(app, source)
    response = subprocess.run(["/usr/bin/xcrun", "notarytool", "submit", str(source), "--keychain-profile",
                               profile, "--wait", "--output-format", "json"], check=True,
                              capture_output=True, text=True, timeout=3600)
    result = json.loads(response.stdout)
    print("Apple submission", result.get("id", "unknown"), result.get("status", "unknown"))
    if result.get("status") != "Accepted":
        raise MeetingError("Apple did not accept the app. No archive was released.")
    subprocess.run(["/usr/bin/xcrun", "stapler", "staple", str(app)], check=True, timeout=120)


def release(team_id, profile=None):
    if sys.platform != "darwin":
        raise MeetingError("Create unified Mac releases on macOS.")
    if not re.fullmatch(r"[A-Z0-9]{10}", team_id):
        raise MeetingError("Supply the ten-character Apple team ID used to sign both binaries.")
    if profile is not None and (not profile.strip() or profile.startswith("-")):
        raise MeetingError("Supply a valid notarization keychain profile.")
    changed = subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=all", "--",
                                       "script", "plugins/ai-meeting-notes", "scripts/release-unified.py", "LICENSE"],
                                      cwd=ROOT, text=True)
    if changed:
        raise MeetingError("Package the reviewed release from a clean checkout.")
    source = ROOT / ".build/launcher" / APP
    identity = verify(source, team_id, notarized=False)
    plugin = ROOT / "plugins/ai-meeting-notes"
    for manifest in ("plugin.json", ".codex-plugin/plugin.json"):
        if json.loads((plugin / manifest).read_text())["version"] != identity.version:
            raise MeetingError("Check the manifest versions and rebuild the app.")
    for path in (source / RUNTIME).rglob("*"):
        if path.is_file():
            expected = plugin / path.relative_to(source / RUNTIME)
            if expected.is_symlink() or not expected.is_file() or digest(expected) != digest(path):
                raise MeetingError("The sealed runtime differs from this checkout. Rebuild the app.")
    output = ROOT / "dist"
    output.mkdir(exist_ok=True)
    if output.is_symlink():
        raise MeetingError("Refusing a linked release directory.")
    target = output / asset_name(identity.version, identity.arch)
    checksum = target.with_suffix(".zip.sha256")
    if any(path.is_symlink() or path.exists() for path in (target, checksum)):
        raise MeetingError("A release with this name already exists.")
    with tempfile.TemporaryDirectory(prefix=".unified-", dir=output) as tmp:
        stage = Path(tmp)
        app = stage / APP
        shutil.copytree(source, app, symlinks=True)
        verify(app, team_id, identity.version, notarized=False)
        if profile is not None:
            notarize(app, profile, stage)
        verify(app, team_id, identity.version)
        archive = stage / target.name
        pack(app, archive)
        verify(unpack(archive, stage / "roundtrip"), team_id, identity.version)
        # Publish only files that passed the same extraction and validation
        # code used by an installed app. Never overwrite an earlier release.
        with archive.open("rb") as source_stream, target.open("xb") as target_stream:
            shutil.copyfileobj(source_stream, target_stream)
        with checksum.open("x", encoding="ascii") as stream:
            stream.write(f"{digest(target)}  {target.name}\n")
    print(f"Created {target} and {checksum}. No app was installed or published.")
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--team-id", required=True)
    parser.add_argument("--notarize", action="store_true", help="Upload only the staged signed app to Apple.")
    parser.add_argument("--profile", help="Existing notarytool keychain profile. Use with --notarize.")
    args = parser.parse_args()
    if args.notarize != (args.profile is not None):
        parser.error("--notarize and --profile must be supplied together")
    try:
        release(args.team_id, args.profile)
    except (MeetingError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        parser.exit(1, str(exc) + "\n")


if __name__ == "__main__":
    main()
