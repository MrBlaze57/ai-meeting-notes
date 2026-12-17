"""Offline fixtures only. Never inspect, replace or launch the installed app."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "plugins/ai-meeting-notes/server"))
import updates as u
from core import MeetingError, Store, write_json

spec = importlib.util.spec_from_file_location("unified_release", ROOT / "scripts/release-unified.py")
release_script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release_script)
TEAM = "ABCDE12345"
VERSION = "1.2.3"
NEXT = "1.2.4"
PID = 10001


def fixture(parent, version):
    """Only synthetic text files. There is no runnable application in these directories."""
    app = parent / u.APP
    for binary, identifier, path in [(u.LAUNCHER, u.LAUNCHER_ID, app), (u.RECORDER, u.RECORDER_ID, app / u.HELPER)]:
        (app / binary).parent.mkdir(parents=True, exist_ok=True)
        (app / binary).write_bytes(b"nonexecutable fixture")
        (app / binary).chmod(0o755)
        info = dict(CFBundleShortVersionString=version, CFBundleIdentifier=identifier, CFBundleExecutable=binary.name,
                    CFBundlePackageType="APPL", LSMinimumSystemVersion="15.0", LSUIElement=identifier == u.RECORDER_ID)
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    runtime = app / u.RUNTIME
    (runtime / "server").mkdir(parents=True)
    (runtime / "plugin.json").write_text(json.dumps({"version": version}))
    for name in ("main", "core", "control", "updates", "worker", "storage"):
        (runtime / "server" / (name + ".py")).write_text("# synthetic\n")
    return app


def current(app):
    return json.loads((app / u.RUNTIME / "plugin.json").read_text())["version"]


def release_data(payload=b"data", version=NEXT):
    filename = u.asset_name(version, "arm64")
    url = f"https://github.com/{u.REPO}/releases/download/v{version}/{filename}"
    asset = dict(name=filename, browser_download_url=url, size=len(payload), state="uploaded",
                 digest="sha256:" + hashlib.sha256(payload).hexdigest())
    return dict(tag_name="v" + version, assets=[asset], draft=False, prerelease=False)


class ReleaseFixture(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = fixture(self.root / "Applications", VERSION)
        self.store = Store(self.root / "cache")
        self.state = self.root / "private-state"
        self.state.mkdir(mode=0o700)
        self.calls = []
        self.team = TEAM
        self.helper_team = TEAM
        self.arch = b"arm64"
        self.authority = "Developer ID Application: Synthetic"
        self.entitlements = {"com.apple.security.device.audio-input": True}
        self.assessment = b"source=Notarized Developer ID\n"
        self.runtime = "CodeDirectory flags=0x10000(runtime)"
        self.patch(u, "_app", return_value=self.app)
        self.patch(u, "_state", return_value=self.state)
        self.patch(u, "_tool", side_effect=self.tools)
        self.network = self.patch(u, "_fetch", side_effect=AssertionError("No network in update tests"))
        self.patch(u.platform, "machine", return_value="arm64")
        self.patch(u.platform, "mac_ver", return_value=("15.2.1", "", ""))
        self.launch = self.patch(u, "_launch", side_effect=AssertionError("No live launches in update tests"))
        self.patch(u, "_process_path", return_value=self.app / u.LAUNCHER)
        self.busy = self.patch(u, "_in_use", return_value=False)
        self.patch(u, "alive", return_value=False)

    def patch(self, obj, key, **kwargs):
        token = patch.object(obj, key, **kwargs)
        self.addCleanup(token.stop)
        return token.start()

    def tools(self, *args):
        self.calls.append(args)
        stdout, stderr = b"", b""
        if args[0] == "/usr/bin/lipo":
            stdout = self.arch
        elif args[0] == "/usr/sbin/spctl":
            stderr = self.assessment
        elif "--entitlements" in args:
            stdout = plistlib.dumps(self.entitlements) if args[-1].name == "MeetingRecorder.app" else b""
        elif "--display" in args:
            team = self.helper_team if args[-1].name == "MeetingRecorder.app" else self.team
            stderr = f"TeamIdentifier={team}\nAuthority={self.authority}\nTimestamp=2026\n{self.runtime}\n".encode()
        elif args[0] == "/usr/bin/codesign":
            self.assertTrue(all(flag in args for flag in ("--verify", "--strict", "--deep", "--all-architectures")))
            requirement = next(arg for arg in args if arg.startswith("-R="))
            self.assertIn("anchor apple generic", requirement)
            self.assertIn("certificate leaf[subject.OU]", requirement)
            self.assertIn("1.2.840.113635.100.6.1.13", requirement)
            self.assertIn(u.RECORDER_ID if args[-1].name == "MeetingRecorder.app" else u.LAUNCHER_ID, requirement)
        else:
            self.assertEqual(args[:3], ("/usr/bin/xcrun", "stapler", "validate"))
        return subprocess.CompletedProcess(args, 0, stdout, stderr)

    def server(self, data, payload=b"data"):
        def fake(url, limit, consume, *, metadata=False):
            if metadata:
                self.assertEqual(url, "https://api.github.com/repos/MrBlaze57/ai-meeting-notes/releases/latest")
                consume(json.dumps(data).encode())
            else:
                self.assertEqual(url, data["assets"][0]["browser_download_url"])
                consume(payload)
        self.network.side_effect = fake

    def test_validates_both_binaries_and_roundtrips_sealed_runtime(self):
        archive = self.root / "valid.zip"
        u.pack(self.app, archive)
        copy = u.unpack(archive, self.root / "candidate")
        self.assertEqual(u.verify(copy, TEAM, VERSION), u.Identity(VERSION, TEAM, "arm64"))
        self.assertTrue(os.access(copy / u.LAUNCHER, os.X_OK))
        self.assertTrue(os.access(copy / u.RECORDER, os.X_OK))
        self.assertFalse(os.access(copy / u.RUNTIME / "server/core.py", os.X_OK))
        self.assertEqual(sum("--verify" in command for command in self.calls), 2)
        self.assertTrue(any("stapler" in command for command in self.calls))
        self.assertTrue(any("--assess" in command for command in self.calls))

    def test_bad_signatures_architecture_debug_and_gatekeeper_refused(self):
        for field, value in (
            ("team", "OTHER12345"), ("helper_team", "OTHER12345"), ("authority", "Apple Development: Synthetic"),
            ("runtime", "CodeDirectory flags=0x0(none)"), ("arch", b"x86_64"),
            ("entitlements", {}), ("entitlements", {**self.entitlements, "com.apple.security.get-task-allow": True}),
            ("assessment", b"source=Developer ID\n")):
            with self.subTest(field=field), patch.object(self, field, value), self.assertRaises(MeetingError):
                u.verify(self.app, TEAM, VERSION)

    def test_version_id_and_minimum_os_enforced_before_activation(self):
        plist = self.app / u.HELPER / "Contents/Info.plist"
        original = plistlib.loads(plist.read_bytes())
        for field, value in (("CFBundleIdentifier", "com.example"), ("CFBundleShortVersionString", NEXT),
                             ("CFBundleExecutable", "Other"), ("LSMinimumSystemVersion", "16.0")):
            with self.subTest(field=field):
                plist.write_bytes(plistlib.dumps({**original, field: value}))
                with self.assertRaises(MeetingError):
                    u.verify(self.app)

    def test_rejects_unsafe_zip_members_before_writing_any_content(self):
        valid = u.APP + "/Contents/Info.plist"
        file_mode = stat.S_IFREG | 0o644
        for name, mode in (("../outside", file_mode), ("/absolute", file_mode), (u.APP + "/../bad", file_mode),
                           (valid, file_mode), (valid.upper().replace(u.APP.upper(), u.APP), file_mode),
                           (u.APP + "/a\\b", file_mode), (u.APP + "/a:b", file_mode),
                           (u.APP + "/Other.app/Contents/Info.plist", file_mode),
                           (u.APP + "/postinstall.sh", stat.S_IFREG | 0o755),
                           (u.APP + "/symlink", stat.S_IFLNK | 0o777), (u.APP + "/socket", stat.S_IFSOCK),
                           (u.APP + "/setuid", file_mode | 0o4000)):
            with self.subTest(name=name), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                archive = Path(tmp) / "unsafe.zip"
                with zipfile.ZipFile(archive, "w") as z:
                    if name != valid:
                        z.write(self.app / "Contents/Info.plist", valid)
                    member = zipfile.ZipInfo(name)
                    member.external_attr = mode << 16
                    if name == valid:
                        member.flag_bits = 0
                        member.external_attr = (stat.S_IFLNK | 0o777) << 16
                    z.writestr(member, b"not trusted")
                with self.assertRaises(MeetingError):
                    u.unpack(archive, Path(tmp) / "extract")
                self.assertEqual(list((Path(tmp) / "extract").iterdir()), [])

    def test_rejects_expansion_over_budget(self):
        archive = self.root / "budget.zip"
        u.pack(self.app, archive)
        with patch.object(u, "MAX_CONTENTS", 16), self.assertRaises(MeetingError):
            u.unpack(archive, self.root / "extract")

    def test_checks_official_release_and_orders_versions_numerically(self):
        self.server(release_data(version="1.10.0"))
        self.assertEqual(u.request(self.store, "checkUpdate", {})["availableVersion"], "1.10.0")
        self.server(release_data(version="1.2.2"))
        self.assertNotIn("availableVersion", u.request(self.store, "checkUpdate", {}))
        for version in ("1.2", "v1.2.3", "1.02.3", "2.0.0-beta", "../bad", True, "1.2.3\n"):
            with self.subTest(version=version), self.assertRaises(MeetingError):
                u.version_key(version)

    def test_draft_other_repository_wrong_asset_and_missing_digest_refused(self):
        for key, value in (("draft", True), ("prerelease", True), ("tag_name", "v1.2.4-rc1"),
                           ("browser_download_url", "https://github.com/other/asset.zip"),
                           ("digest", None), ("size", u.MAX_DOWNLOAD + 1), ("state", "pending"),
                           ("name", "other.zip")):
            data = release_data()
            (data if key in data else data["assets"][0])[key] = value
            self.server(data)
            with self.subTest(key=key), self.assertRaises(MeetingError):
                u.request(self.store, "checkUpdate", {})

    def test_wrong_digest_never_reaches_archive_parser(self):
        self.server(release_data(), payload=b"nope")
        with self.assertRaisesRegex(MeetingError, "SHA-256"):
            u.download(u.latest(u.verify(self.app)), self.root / "bad.zip")

    def test_installation_requires_launcher_parent_and_waits_for_idle(self):
        with patch.object(u, "_spawn") as spawn, self.assertRaises(MeetingError):
            u.request(self.store, "installUpdate", {"version": NEXT, "pid": -1})
        spawn.assert_not_called()
        write_json(self.store.home / "watcher.json", {"state": "watching", "pid": os.getpid()})
        with self.assertRaisesRegex(MeetingError, "detection"):
            u._install(self.store, "installUpdate", NEXT, PID, self.fail)
        write_json(self.store.home / "watcher.json", {"state": "disabled"})
        folder, _ = self.store.create("Synthetic", "online")
        write_json(folder / "recorder.json", {"state": "recording", "pid": os.getpid()})
        with self.assertRaisesRegex(MeetingError, "processing"):
            u._install(self.store, "installUpdate", NEXT, PID, self.fail)
        write_json(folder / "recorder.json", {"state": "stopped"})
        write_json(folder / "finish-job.json", {"state": "running", "pid": os.getpid()})
        with self.assertRaisesRegex(MeetingError, "processing"):
            u._install(self.store, "installUpdate", NEXT, PID, self.fail)
        write_json(folder / "finish-job.json", {"state": "complete"})
        self.busy.return_value = True
        with self.assertRaisesRegex(MeetingError, "windows"):
            u._install(self.store, "installUpdate", NEXT, PID, self.fail)
        self.network.assert_not_called()

    def simulate_update(self):
        remote = fixture(self.root / "remote", NEXT)
        payload = self.root / "release.zip"
        u.pack(remote, payload)
        data = payload.read_bytes()
        self.server(release_data(data), payload=data)

        def swap(left, right):
            self.assertEqual(left, self.app)
            self.assertEqual(right.name, self.app.name)
            holding = self.root / "simulated-swap"
            left.rename(holding)
            right.rename(left)
            holding.rename(right)

        self.swap = self.patch(u, "_swap", side_effect=swap)
        self.ready = []
        self.launch_check = self.patch(u, "_launch_and_check", return_value=None)

    def test_automatic_install_retains_archive_and_manual_rollback_avoids_loop(self):
        self.simulate_update()
        u._install(self.store, "installUpdate", NEXT, PID, self.ready.append)
        self.assertEqual(current(self.app), NEXT)
        self.assertTrue(self.ready[0]["restart"])
        self.assertTrue((self.state / "previous.zip").is_file())
        self.assertEqual(list(self.app.parent.iterdir()), [self.app])
        u._install(self.store, "rollback", None, PID, self.ready.append)
        self.assertEqual(current(self.app), VERSION)
        self.assertNotIn("availableVersion", u.request(self.store, "checkUpdate", {}))
        self.assertEqual(self.swap.call_count, 2)
        self.assertEqual(self.launch_check.call_count, 2)
        self.assertEqual(list(self.app.parent.iterdir()), [self.app])

    def test_startup_failure_reverts_automatically_without_another_live_bundle(self):
        self.simulate_update()
        self.launch_check.side_effect = [MeetingError("did not start"), None]
        u._install(self.store, "installUpdate", NEXT, PID, self.ready.append)
        self.assertEqual(current(self.app), VERSION)
        self.assertEqual(self.swap.call_count, 2)
        self.assertEqual(self.launch_check.call_count, 2)
        self.assertEqual(list(self.app.parent.iterdir()), [self.app])
        self.assertNotIn("availableVersion", u.request(self.store, "checkUpdate", {}))

    def test_does_not_replace_running_candidate_during_startup_failure(self):
        self.simulate_update()
        def began_meeting(*_args):
            self.busy.return_value = True
            raise MeetingError("window did not signal")
        self.launch_check.side_effect = began_meeting
        with self.assertRaises(MeetingError):
            u._install(self.store, "installUpdate", NEXT, PID, self.ready.append)
        self.assertEqual(current(self.app), NEXT)
        self.assertTrue((self.state / "previous.zip").is_file())
        self.assertEqual(self.swap.call_count, 1)

    def test_explicit_version_must_still_match_before_restart(self):
        self.simulate_update()
        with self.assertRaisesRegex(MeetingError, "changed"):
            u._install(self.store, "installUpdate", "1.2.5", PID, self.ready.append)
        self.assertEqual(self.ready, [])
        self.swap.assert_not_called()

    def test_failed_atomic_operation_preserves_previous_verified_archive(self):
        self.simulate_update()
        previous = self.state / "previous.zip"
        previous.write_bytes(b"existing backup")
        self.swap.side_effect = MeetingError("atomic exchange unavailable")
        self.launch.side_effect = None
        with self.assertRaisesRegex(MeetingError, "atomic exchange"):
            u._install(self.store, "installUpdate", NEXT, PID, self.ready.append)
        self.assertEqual(current(self.app), VERSION)
        self.assertEqual(previous.read_bytes(), b"existing backup")
        self.assertEqual(u.request(self.store, "checkUpdate", {})["availableVersion"], NEXT)

    def test_install_can_defer_after_readiness_if_a_meeting_starts(self):
        self.simulate_update()
        def starting(_reply):
            self.busy.return_value = True
        with self.assertRaisesRegex(MeetingError, "windows"):
            u._install(self.store, "installUpdate", NEXT, PID, starting)
        self.swap.assert_not_called()
        self.assertEqual(current(self.app), VERSION)
        self.assertEqual(u.request(self.store, "checkUpdate", {})["availableVersion"], NEXT)

    def test_never_swap_while_previous_launcher_is_alive(self):
        self.simulate_update()
        with patch.object(u, "alive", return_value=True), \
                patch.object(u.time, "monotonic", side_effect=[0, 46]), \
                self.assertRaisesRegex(MeetingError, "still open"):
            u._install(self.store, "installUpdate", NEXT, PID, self.ready.append)
        self.swap.assert_not_called()
        self.assertEqual(current(self.app), VERSION)

    def test_requires_fresh_matching_readiness_pid_and_rechecks_it(self):
        self.launch.side_effect = None
        marker = self.store.home / "launcher-ready"
        for signal in (str(PID), "bad", "-4"):
            marker.write_text(signal)
            with patch.object(u.time, "monotonic", side_effect=[0, 1, 46]), \
                    patch.object(u.time, "sleep"), patch.object(u, "_process_path", return_value=None), \
                    self.assertRaisesRegex(MeetingError, "working window"):
                u._launch_and_check(self.store, self.app, PID)
        marker.write_text(str(PID + 1))
        with patch.object(u.time, "sleep"), patch.object(u, "_process_path", return_value=self.app / u.LAUNCHER) as path:
            u._launch_and_check(self.store, self.app, PID)
            self.assertEqual(path.call_count, 2)

    def test_no_parallel_installer(self):
        with u._exclusive(self.state), self.assertRaisesRegex(MeetingError, "in progress"):
            with u._exclusive(self.state):
                self.fail("An overlapping update acquired the lock")

    def test_release_packaging_roundtrip_never_notarizes_without_opt_in(self):
        source = self.root / ".build/launcher" / u.APP
        source.parent.mkdir(parents=True)
        self.app.rename(source)
        checkout = self.root / "plugins/ai-meeting-notes"
        u.shutil.copytree(source / u.RUNTIME, checkout)
        write_json(checkout / ".codex-plugin/plugin.json", {"version": VERSION})
        with patch.object(release_script, "ROOT", self.root), patch.object(release_script.sys, "platform", "darwin"), \
                patch.object(release_script, "notarize") as apple, \
                patch.object(release_script.subprocess, "check_output", return_value=""), contextlib.redirect_stdout(io.StringIO()):
            target = release_script.release(TEAM)
            self.assertEqual(target.name, u.asset_name(VERSION, "arm64"))
            self.assertIn(u.digest(target), target.with_suffix(".zip.sha256").read_text())
            with self.assertRaisesRegex(MeetingError, "already exists"):
                release_script.release(TEAM)
        apple.assert_not_called()


class TransportFixture(unittest.TestCase):
    def test_cross_host_and_insecure_redirects_are_rejected_offline(self):
        for location in ("http://release-assets.githubusercontent.com/download", "https://github.com.bad.invalid/path",
                         "https://release-assets.githubusercontent.com@bad.invalid/path", "file:///tmp/unsafe"):
            with self.subTest(location=location), patch.object(u.http.client, "HTTPSConnection") as connection:
                result = connection.return_value.getresponse.return_value.__enter__.return_value
                result.status = 302
                result.getheader.return_value = location
                with self.assertRaisesRegex(MeetingError, "unexpected"):
                    u._fetch("https://github.com/allowed", 20, self.fail)
                self.assertEqual(connection.call_count, 1)

    @unittest.skipUnless(sys.platform == "darwin", "Darwin atomic exchange")
    def test_rename_swap_only_on_two_temporary_text_directories(self):
        with tempfile.TemporaryDirectory() as temp:
            left, right = Path(temp) / "a", Path(temp) / "b"
            for path in (left, right):
                path.mkdir()
                (path / "marker").write_text(path.name)
            u._swap(left, right)
            self.assertEqual((left / "marker").read_text(), "b")
            self.assertEqual((right / "marker").read_text(), "a")
