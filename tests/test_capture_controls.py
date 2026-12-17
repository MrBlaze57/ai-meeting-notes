import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest


NATIVE = Path(__file__).resolve().parents[1] / "plugins/ai-meeting-notes/native"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "macOS and Swift required")
class CaptureControlsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.executable = Path(temp.name) / "capture-controls-fixture"
        sources = [NATIVE / name for name in ("CaptureTimeline.swift", "CaptureSegments.swift",
                                            "CaptureSources.swift", "RecordingUI.swift", "MeetingDetector.swift")]
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                        "-target", platform.machine() + "-apple-macos15.0",
                        "-module-cache-path", Path(temp.name) / "modules", *sources,
                        Path(__file__).with_suffix(".swift"), Path(__file__).with_name("test_capture_segments.swift"),
                        "-o", cls.executable], check=True)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        (self.folder / "meeting.json").write_text('{"mode":"in_person"}')
        self.receipt = self.folder / "recorder.json"
        self.receipt.write_text('{"state":"recording","pid":99999999,"tracks":{}}')

    def recover(self, success=True):
        process = subprocess.run([self.executable, "recover", self.folder], capture_output=True, text=True)
        self.assertEqual(process.returncode, 0 if success else 2, process.stderr)
        return json.loads(process.stdout) if success else process.stderr

    def test_offline_audio_timeline_meters_markers_and_end_prompt(self):
        subprocess.run([self.executable], check=True)

    def test_two_track_rollover_mic_replacement_and_gap(self):
        subprocess.run([self.executable, "complete", self.folder], check=True)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg tools required")
    def test_finalized_segments_are_consumable_by_the_real_audio_normalizer(self):
        import wave
        sys.path.insert(0, str(NATIVE.parent / "server"))
        self.addCleanup(sys.path.pop, 0)
        from core import Store
        from worker import normalize
        store = Store(self.folder / "cache")
        folder, _ = store.create("Synthetic", "online")
        subprocess.run([self.executable, "complete", folder], check=True, timeout=20)
        receipt = json.loads((folder / "fixture-receipt.json").read_text())
        (folder / "recorder.json").write_text(json.dumps({**receipt, "state": "stopped"}))
        with wave.open(str(normalize(store, folder)), "rb") as stream:
            self.assertEqual(stream.getnchannels(), 1)
            self.assertEqual(stream.getframerate(), 16000)
            self.assertAlmostEqual(stream.getnframes() / stream.getframerate(), 16.4, delta=0.02)
        self.assertFalse((folder / "AUTO-PROCESS").exists())

    def test_async_checkpoint_omits_paused_time_and_converts_input_format(self):
        subprocess.run([self.executable, "checkpoint", self.folder], check=True, timeout=20)

    def test_stop_racing_write_error_preserves_original_warning_and_sound(self):
        subprocess.run([self.executable, "write-error", self.folder], check=True, timeout=20)

    def test_unreadable_segment_keeps_valid_audio_and_reports_gap(self):
        subprocess.run([self.executable, "damaged", self.folder], check=True)

    def test_crash_before_heartbeat_recovers_closed_prefix_without_publishing(self):
        subprocess.run([self.executable, "interrupted", self.folder], check=True)
        before = self.receipt.read_bytes()
        recovered = self.recover()
        self.assertEqual(set(recovered["tracks"]), {"microphone"})
        self.assertGreaterEqual(recovered["duration_seconds"], 3.25)
        self.assertLessEqual(recovered["duration_seconds"], 4.75)
        self.assertEqual(recovered["tracks"]["microphone"]["start_seconds"], 0.25)
        self.assertTrue((self.folder / "microphone.caf").stat().st_size > 1000)
        self.assertEqual(self.recover(), recovered)
        self.assertEqual(self.receipt.read_bytes(), before)
        self.assertFalse((self.folder / "AUTO-PROCESS").exists())
        self.assertTrue((self.folder / "microphone.segments").is_dir())

    def test_recovery_refuses_active_recorder_and_normal_stop(self):
        subprocess.run([self.executable, "interrupted", self.folder], check=True)
        for state in ("starting", "recording", "stopping", "stopped"):
            with self.subTest(state=state):
                self.receipt.write_text(json.dumps({"state": state, "pid": os.getpid()}))
                self.recover(success=False)
                self.assertFalse((self.folder / "microphone.caf").exists())

    def test_recovery_preserves_unrelated_files_and_rejects_links(self):
        subprocess.run([self.executable, "interrupted", self.folder], check=True)
        final = self.folder / "microphone.caf"
        final.write_bytes(b"original")
        self.recover(success=False)
        self.assertEqual(final.read_bytes(), b"original")
        final.unlink()
        segment = next((self.folder / "microphone.segments").glob("*.caf"))
        segment.unlink()
        segment.symlink_to(self.receipt)
        self.recover(success=False)
        self.assertFalse(final.exists())
        folder = self.folder / "microphone.segments"
        folder.rename(self.folder / "other")
        folder.symlink_to(self.folder / "other", target_is_directory=True)
        self.recover(success=False)
        self.assertFalse(final.exists())
