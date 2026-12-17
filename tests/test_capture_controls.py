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
    def test_offline_audio_timeline_meters_markers_and_end_prompt(self):
        with tempfile.TemporaryDirectory() as temp:
            executable = Path(temp) / "capture-controls-fixture"
            sources = [NATIVE / name for name in ("CaptureTimeline.swift", "CaptureSources.swift",
                                                "RecordingUI.swift", "MeetingDetector.swift")]
            subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library",
                            "-target", platform.machine() + "-apple-macos15.0",
                            "-module-cache-path", Path(temp) / "modules", *sources,
                            Path(__file__).with_suffix(".swift"), "-o", executable], check=True)
            subprocess.run([executable], check=True)
