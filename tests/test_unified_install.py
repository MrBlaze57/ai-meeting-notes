"""Offline installer migration fixtures. Never access real apps, user settings or system tools."""
import argparse
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("unified_install", ROOT / "scripts/install-unified.py")
installer = importlib.util.module_from_spec(spec)
with patch.object(sys, "path", sys.path.copy()):
    spec.loader.exec_module(installer)
from core import MeetingError

TEAM = "ABCDE12345"
HELPER = Path("Contents/Helpers/MeetingRecorder.app/Contents/MacOS/MeetingRecorder")


def put(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data)
    return path


def app_fixture(app, version):
    put(app / HELPER, version)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=installer.IDENTIFIER)))
    return app


class UnifiedInstallTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.home = self.root / "home"
        self.cache = self.home / "custom-cache"
        self.backups = self.home / "Library/Application Support/AI Meeting Notes/Install backups"
        self.candidate = app_fixture(self.root / "build/AI Meeting Notes.app", "new")
        self.system = self.root / "Applications" / self.candidate.name
        self.user = self.home / "Applications" / self.candidate.name
        self.source = self.root / "source"
        put(self.source / "plugin.json", '{"version":"1.0.0"}')
        put(self.source / "scripts/launch-mcp", "new bridge").chmod(0o755)
        self.plugin = self.home / ".codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes/1.0.0"
        self.bridge = put(self.plugin / "scripts/launch-mcp", "prior bridge")
        self.marker = self.plugin / ".build/launcher-target.json"
        self.server = dict(command="./scripts/launch-mcp", env=dict(MEETING_NOTES_HOME=str(self.cache)))
        self.config = put(self.plugin / ".mcp.json", json.dumps({"mcpServers": {"meeting-notes": self.server}}))
        self.teams = {"old": TEAM, "new": TEAM}
        self.processes = {}
        self.archive_error = False

        # Redirect both installation locations, even the one inspected only for duplicates.
        patches = contextlib.ExitStack()
        self.addCleanup(patches.close)
        mock_path = patches.enter_context(patch.object(installer, "Path", side_effect=self.local_path))
        mock_path.home.return_value = self.home
        patches.enter_context(patch.object(installer, "CANDIDATE", self.candidate))
        patches.enter_context(patch.object(installer, "PLUGIN", self.source))
        patches.enter_context(patch.object(installer, "ROOT", self.root))
        patches.enter_context(patch.dict("os.environ", HOME=str(self.home), MEETING_NOTES_HOME=str(self.home / "fallback")))
        patches.enter_context(patch.object(subprocess, "Popen", side_effect=AssertionError("No live commands")))
        patches.enter_context(patch.object(subprocess, "run", side_effect=self.tools))

    def local_path(self, value):
        if value == "/Applications":
            return self.system.parent
        path = Path(value)
        self.assertIn(self.root, path.resolve().parents)
        return path

    def tools(self, command, **kwargs):
        tool = command[0]
        if tool == "/usr/bin/pgrep":
            self.assertEqual(command[1], "-x")
            return subprocess.CompletedProcess(command, self.processes.get(command[-1], 1))
        path = self.local_path(command[-1])
        stderr = ""
        if tool == "/usr/bin/codesign":
            team = self.teams[(path / HELPER).read_text()] if (path / HELPER).exists() else TEAM
            if "-dvvv" in command:
                stderr = "CDHash=" + "a" * 40 + "\n"
                if team:
                    stderr += f"TeamIdentifier={team}\nAuthority=Developer ID Application: Test\n"
            else:
                self.assertTrue({"--deep", "--strict", "--verify"}.issubset(command))
        elif tool == "/usr/bin/ditto":
            source = self.local_path(command[-2])
            if "-c" in command:
                with zipfile.ZipFile(path, "w") as archive:
                    archive.write(source / HELPER, str(Path(source.name) / HELPER))
            else:
                shutil.copytree(source, path)
        elif tool == "/usr/bin/unzip":
            if self.archive_error:
                raise subprocess.CalledProcessError(1, command)
            with zipfile.ZipFile(path) as archive:
                self.assertIsNone(archive.testzip())
        else:
            self.fail(f"Unexpected external tool {tool}")
        return subprocess.CompletedProcess(command, 0, stderr=stderr)

    def invoke(self, *, install=True, user=False, allow_adhoc=False):
        args = argparse.Namespace(install=install, user=user, allow_adhoc=allow_adhoc)
        with contextlib.redirect_stdout(io.StringIO()) as output:
            installer.install(args)
        return output.getvalue()

    def assert_original(self):
        self.assertEqual((self.system / HELPER).read_text(), "old")
        self.assertEqual(self.bridge.read_text(), "prior bridge")
        self.assertFalse(self.user.exists())
        self.assertEqual(list(self.system.parent.iterdir()), [self.system])

    def test_preflight_is_read_only(self):
        app_fixture(self.system, "old")
        self.assertIn("Preflight only", self.invoke(install=False))
        self.assert_original()
        self.assertFalse(any(p.exists() for p in (self.cache, self.marker, self.backups)))

    def test_upgrade_preserves_plugin_settings_and_archives_prior_installation(self):
        app_fixture(self.system, "old")
        put(self.marker, "old marker")
        settings = put(self.cache / "settings.json", '{"theme":"dark"}')
        config = self.config.read_bytes()
        self.invoke()
        self.assertEqual((self.system / HELPER).read_text(), "new")
        self.assertFalse(self.user.exists())
        self.assertEqual(self.config.read_bytes(), config)
        self.assertEqual(settings.read_text(), '{"theme":"dark"}')
        self.assertEqual(self.bridge.read_text(), "new bridge")
        self.assertTrue(self.bridge.stat().st_mode & 0o100)
        marker = json.loads(self.marker.read_text())
        self.assertEqual(marker["app"], str(self.system))
        self.assertIn(TEAM, marker["requirement"])
        self.assertIn("anchor apple generic", marker["requirement"])
        backup, = self.backups.iterdir()
        self.assertEqual((backup / "launch-mcp").read_text(), "prior bridge")
        self.assertEqual((backup / self.marker.name).read_text(), "old marker")
        with zipfile.ZipFile(backup / "launcher.zip") as archive:
            self.assertEqual(archive.read(str(Path(self.system.name) / HELPER)), b"old")
        self.assertEqual(list(self.system.parent.iterdir()), [self.system])

    def test_standalone_user_install_does_not_create_plugin(self):
        shutil.rmtree(self.plugin)
        self.invoke(user=True)
        self.assertEqual((self.user / HELPER).read_text(), "new")
        self.assertFalse(self.system.exists())
        self.assertFalse(self.plugin.exists())

    def test_duplicate_location_and_identity_changes_are_refused(self):
        app_fixture(self.system, "old")
        with self.assertRaisesRegex(ValueError, "duplicate"):
            self.invoke(user=True)
        self.teams["new"] = "OTHER12345"
        with self.assertRaisesRegex(ValueError, "different signing team"):
            self.invoke(allow_adhoc=True)
        self.assert_original()
        self.assertFalse(self.backups.exists())

    def test_adhoc_requires_explicit_consent_and_pins_hash(self):
        self.teams["new"] = None
        with self.assertRaisesRegex(ValueError, "allow-adhoc"):
            self.invoke()
        self.assertFalse(self.system.exists())
        self.invoke(allow_adhoc=True)
        self.assertIn('cdhash H"' + 'a' * 40 + '"', json.loads(self.marker.read_text())["requirement"])

    def test_custom_mcp_configuration_is_never_overwritten(self):
        custom = self.config.read_text().replace("./scripts/launch-mcp", "./custom")
        self.config.write_text(custom)
        with self.assertRaisesRegex(ValueError, "customized"):
            self.invoke()
        self.assertEqual(self.config.read_text(), custom)
        self.assertFalse(self.system.exists())
        self.assertFalse(self.marker.exists())

    def test_missing_helper_or_unrelated_app_fails_preflight(self):
        (self.candidate / HELPER).unlink()
        with self.assertRaisesRegex(ValueError, "embedded recorder"):
            self.invoke(install=False)
        put(self.candidate / HELPER, "new")
        app_fixture(self.system, "old")
        (self.system / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="other.app")))
        with self.assertRaisesRegex(ValueError, "identifier"):
            self.invoke(install=False)
        self.assert_original()

    def test_app_and_mcp_symlinks_block_replacement(self):
        other = app_fixture(self.root / "linked.app", "old")
        self.system.parent.mkdir()
        self.system.symlink_to(other)
        with self.assertRaisesRegex(ValueError, "link"):
            self.invoke()
        self.assertTrue(self.system.is_symlink())
        self.system.unlink()
        self.bridge.unlink()
        self.bridge.symlink_to(other / HELPER)
        with self.assertRaisesRegex(ValueError, "plugin"):
            self.invoke()
        self.assertEqual((other / HELPER).read_text(), "old")
        self.assertTrue(self.bridge.is_symlink())
        self.assertFalse(self.system.exists())

    def test_running_recorder_launcher_or_unavailable_process_check_blocks_install(self):
        for process, status in [("MeetingRecorder", 0), ("MeetingNotesLauncher", 0), ("MeetingRecorder", 2)]:
            with self.subTest(process=process, status=status):
                self.processes = {process: status}
                with self.assertRaisesRegex(ValueError, "Quit"):
                    self.invoke()
                self.assertFalse(self.system.exists())
                self.assertFalse(self.backups.exists())

    def test_detector_becoming_active_during_staging_aborts_before_swap(self):
        app_fixture(self.system, "old")
        archive = installer.archive

        def start_detector(*args):
            archive(*args)
            put(self.cache / "watcher.json", '{"state":"watching"}')

        with patch.object(installer, "archive", side_effect=start_detector):
            with self.assertRaisesRegex(MeetingError, "detection"):
                self.invoke()
        self.assert_original()
        self.assertFalse(self.marker.exists())

    def test_bad_backup_blocks_swap(self):
        app_fixture(self.system, "old")
        self.archive_error = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.invoke()
        self.assert_original()
        self.assertFalse(self.marker.exists())

    def test_installed_signature_mismatch_restores_previous_application(self):
        app_fixture(self.system, "old")
        signature = installer.signature

        def check(app):
            if app == self.system and (app / HELPER).read_text() == "new":
                return "changed requirement", TEAM
            return signature(app)

        with patch.object(installer, "signature", side_effect=check):
            with self.assertRaisesRegex(ValueError, "signature mismatch"):
                self.invoke()
        self.assert_original()
        self.assertFalse(self.marker.exists())

    def test_failed_bridge_verification_restores_app_bridge_and_marker(self):
        app_fixture(self.system, "old")
        put(self.marker, "previous target")
        with patch.object(installer, "digest", side_effect=["wrong", "expected"]):
            with self.assertRaisesRegex(ValueError, "verify installed MCP bridge"):
                self.invoke()
        self.assert_original()
        self.assertEqual(self.marker.read_text(), "previous target")

    def test_failed_first_install_leaves_no_new_app_or_marker(self):
        with patch.object(installer, "digest", side_effect=["wrong", "expected"]):
            with self.assertRaisesRegex(ValueError, "verify installed MCP bridge"):
                self.invoke(user=True)
        self.assertFalse(self.user.exists())
        self.assertFalse(self.marker.exists())
        self.assertEqual(self.bridge.read_text(), "prior bridge")


if __name__ == "__main__":
    unittest.main()
