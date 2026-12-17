"""Compile the actual Swift library against synthetic meetings and the local Python bridge."""
from pathlib import Path
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "plugins/ai-meeting-notes"
NATIVE = PLUGIN / "native"
sys.path.insert(0, str(PLUGIN / "server"))
from core import Store, write_json


def seed(cache):
    """No calls to Codex, live media, Calendar or Spaces."""
    store = Store(cache)
    store.configure_destination("page_Demo")
    for day in [4, 11]:
        folder, meta = store.create("Operations review", "import", meeting_date=f"2026-12-{day:02d}", review=True)
        transcript = store.put_transcript(folder, [
            dict(text="We reviewed passenger arrivals.", start=1.5, end=3),
            dict(text="We agreed to add a shuttle.", start=5.25, end=8),
            dict(text="Send the updated schedule.", start=8.5, end=10),
            dict(text="Who will confirm availability?"),
        ], "fixture")
        store.save_notes(meta["id"], transcript["revision"], dict(
            summary=[dict(text="Reviewed arrivals", evidence=[0])],
            topics=[dict(topic="Shuttle coverage", points=[dict(text="Add a shuttle", evidence=[1, 2])])],
            decisions=[dict(text="Add one shuttle", evidence=[1])],
            actions=[dict(task="Send the updated schedule", owner="Casey", due_date="2026-12-21", evidence=[2])],
            open_questions=[dict(text="Check availability", evidence=[3])], uncertainties=[]))
        write_json(folder / ".speaker-groups.json", dict(revision=transcript["revision"], groups=[
            dict(id="demo", segments=[0, 2], seconds=1.5, name="Sam")]))
        write_json(folder / ".speaker-labels.json", dict(revision=transcript["revision"], labels={"0": "Sam", "2": "Sam"}))
    return folder


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Requires macOS and Swift")
class LibraryAssistantTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        temp = Path(cls.tmp.name)
        cls.binary = temp / "library-assistant"
        sources = [*sorted(NATIVE.glob("Library*.swift")), NATIVE / "MeetingTools.swift",
                   NATIVE / "MeetingLibrary.swift", ROOT / "tests/test_library_assistant.swift"]
        subprocess.run(["swiftc", "-j", "4", "-target", platform.machine() + "-apple-macos15.0",
                        "-swift-version", "5", "-parse-as-library", "-module-cache-path", str(temp / "modules"),
                        *map(str, sources), "-o", str(cls.binary)], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.cache = self.base / "cache"
        self.current = seed(self.cache)
        self.original = {name: (self.current / name).read_bytes()
                         for name in ["meeting.json", "notes.md", "notes.json", "transcript.json", "publication.json"]}

    def fixture(self, name):
        env = os.environ.copy()
        env.pop("MEETING_NOTES_AUTOMATION_ID", None)
        subprocess.run([str(self.binary), name, str(self.cache), str(PLUGIN), self.current.name],
                       env=env, check=True, timeout=45)
        for file, original in self.original.items():
            self.assertEqual((self.current / file).read_bytes(), original, file)

    def test_real_bridge_review_revision_and_deduplicated_series(self):
        self.fixture("review")

    def test_reader_routes_and_untimed_sources(self):
        self.fixture("reader")

    def test_speaker_names_and_local_follow_up_revision(self):
        self.fixture("labels")
        labels = json.loads((self.current / ".speaker-labels.json").read_text())
        self.assertEqual(labels["labels"], {"0": "Alex", "2": "Alex"})
        memory = self.cache / ".speaker-memory.json"
        self.assertFalse(memory.exists() and json.loads(memory.read_text()))

    def test_citation_formats_links_and_invalid_sources(self):
        self.fixture("links")

    def test_markdown_docx_pdf_complete_and_protected(self):
        self.fixture("export")
        for ext in ["md", "pdf", "docx"]:
            self.assertGreater((self.base / f"meeting.{ext}").stat().st_size, 500)
        markdown = (self.base / "meeting.md").read_text()
        self.assertIn("## Transcript", markdown)
        self.assertIn("Final passage", markdown)
        self.assertNotIn("Personal reminders", markdown)
        self.assertNotIn("Speaker name", markdown)
        with zipfile.ZipFile(self.base / "meeting.docx") as archive:
            document = ET.fromstring(archive.read("word/document.xml"))
            content = "".join(document.itertext())
            self.assertIn("Final passage", content)
            self.assertIn("Speaker name", content)
            self.assertIn("Personal reminders", content)
            self.assertIn("Résumé", content)
