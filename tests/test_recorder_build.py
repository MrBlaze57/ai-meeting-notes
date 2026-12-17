import hashlib
import importlib.util
import os
import plistlib
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1] / "plugins/ai-meeting-notes/scripts/build-recorder.py"
spec = importlib.util.spec_from_file_location("recorder_builder", SOURCE)
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class BuildTools:
    """Stand-ins for Swift and codesign; never launch an app or capture audio."""
    def __init__(self):
        self.compiles = 0
        self.signers = []
        self.sign_flags = []
        self.fail_signing = False

    def run(self, args, check=False, **kwargs):
        code, stdout, stderr = 0, "", ""
        if args[:2] == ["swiftc", "-version"]:
            stdout = "Swift fixture version 1"
        elif args[0] == "swiftc":
            self.compiles += 1
            output = Path(args[args.index("-o") + 1])
            output.write_bytes(b"compiled:" + b"".join(Path(p).read_bytes() for p in args if p.endswith(".swift")))
        elif args[0] == "/usr/bin/codesign":
            bundle = Path(args[-1])
            binary = bundle / "Contents/MacOS/MeetingRecorder"
            seal = bundle / "Contents/signature-fixture"
            if "--force" in args:
                self.signers.append(args[args.index("--sign") + 1])
                self.sign_flags.append(args)
                if "--entitlements" in args:
                    self.entitlements = plistlib.loads(Path(args[args.index("--entitlements")+1]).read_bytes())
                if self.fail_signing:
                    code = 1
                else:
                    seal.write_text(hashlib.sha256(binary.read_bytes()).hexdigest())
            elif "--verify" in args:
                code = int(not seal.exists() or seal.read_text() != hashlib.sha256(binary.read_bytes()).hexdigest())
            else:
                stderr = "Signature=adhoc"
        else:
            Path(args[-1]).write_text("fixture plist")
        if code and check:
            raise subprocess.CalledProcessError(code, args)
        return subprocess.CompletedProcess(args, code, stdout, stderr)


class RecorderBuildTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ("native/MeetingRecorder.swift", "native/MeetingDetector.swift", "native/RecordingUI.swift", "native/MeetingLibrary.swift", "scripts/write-plist.py", "scripts/build-recorder.py", "assets/AppIcon.icns"):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        self.tools = BuildTools()

    def build(self, identity=None):
        return builder.build(self.root, identity, self.tools.run)

    def test_build_only_keeps_running_apps_intact(self):
        def executable(path, body):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("#!/bin/bash\n" + body + "\n")
            path.chmod(0o755)
            return path

        script = executable(self.root / "script/build_and_run.sh",
                            (SOURCE.parents[3] / "script/build_and_run.sh").read_text())
        plugin = self.root / "plugins/ai-meeting-notes"
        executable(plugin / "scripts/build-recorder", "echo called-builder")
        relative = "bin/MeetingRecorder.app/Contents/MacOS/MeetingRecorder"
        current = executable(plugin / relative, "exit 1")
        installed = executable(self.root / "other copy" / relative, "exit 1")
        alias = self.root / "alias"
        alias.symlink_to(plugin, target_is_directory=True)
        executable(self.root / "pgrep", 'echo 11; echo 12; exit "$LOOKUP"')
        executable(self.root / "ps", 'if [[ $3 == 11 ]]; then echo "$FIRST"; else echo "$SECOND"; fi')
        for lookup, second, allowed in [(0, installed, True), (0, current, False),
                                         (0, alias / relative, False), (0, "unknown", False),
                                         (1, current, True), (3, installed, False)]:
            with self.subTest(lookup=lookup, second=second):
                env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                           LOOKUP=str(lookup), FIRST=str(installed), SECOND=str(second))
                result = subprocess.run([str(script), "--build-only"], env=env,
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0 if allowed else 1, result.stderr)
                self.assertEqual("called-builder" in result.stdout, allowed)

    def test_new_native_file_is_part_of_build_fingerprint(self):
        self.build()
        (self.root / "native/MeetingTools.swift").write_text("tools")
        bundle, changed = self.build()
        self.assertTrue(changed)
        self.assertIn(b"tools", (bundle / "Contents/MacOS/MeetingRecorder").read_bytes())

    def test_release_signing_uses_audio_input_and_runtime(self):
        self.build("Developer ID Application: Fixture (EXAMPLE123)")
        args = self.tools.sign_flags[-1]
        self.assertEqual(args[args.index("--options")+1], "runtime")
        self.assertIn("--timestamp", args)
        self.assertEqual(self.tools.entitlements, {"com.apple.security.device.audio-input": True})

    def test_unchanged_build_preserves_binary_and_signature(self):
        bundle, changed = self.build()
        binary = bundle / "Contents/MacOS/MeetingRecorder"
        before = binary.stat().st_ino, binary.stat().st_mtime_ns, binary.read_bytes()
        self.assertTrue(changed)
        self.assertEqual(self.build(), (bundle, False))
        self.assertEqual(before, (binary.stat().st_ino, binary.stat().st_mtime_ns, binary.read_bytes()))
        self.assertEqual(self.tools.compiles, 1)
        self.assertEqual(self.tools.signers, ["-"])

    def test_certificate_is_remembered_when_environment_selection_is_absent(self):
        self.build("Apple Development fixture")
        (self.root / "native/MeetingRecorder.swift").write_text("changed source")
        self.assertTrue(self.build()[1])
        self.assertEqual(self.tools.signers, ["Apple Development fixture"] * 2)

    def test_failed_update_preserves_previous_signed_app(self):
        bundle, _ = self.build("Apple Development fixture")
        binary = bundle / "Contents/MacOS/MeetingRecorder"
        before = binary.read_bytes()
        (self.root / "native/MeetingRecorder.swift").write_text("changed source")
        self.tools.fail_signing = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.build()
        self.assertEqual(binary.read_bytes(), before)

    def test_invalid_signature_is_rebuilt_instead_of_reused(self):
        bundle, _ = self.build()
        (bundle / "Contents/MacOS/MeetingRecorder").write_text("tampered binary")
        self.assertTrue(self.build()[1])
        self.assertEqual(self.tools.compiles, 2)

    def test_icon_changes_rebuild_and_package_the_new_resource(self):
        bundle, _ = self.build()
        resource = bundle / "Contents/Resources/AppIcon.icns"
        self.assertTrue(resource.is_file(), "The app bundle must include its Dock icon")
        (self.root / "assets/AppIcon.icns").write_bytes(b"updated icon fixture")
        self.assertTrue(self.build()[1])
        self.assertEqual(resource.read_bytes(), b"updated icon fixture")
        self.assertEqual(self.tools.compiles, 2)


if __name__ == "__main__":
    unittest.main()
