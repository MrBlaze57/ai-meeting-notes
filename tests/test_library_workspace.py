"""Native workspace fixtures use temporary files only, with no capture or playback."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "plugins/ai-meeting-notes/native/LibraryWorkspace.swift"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Requires macOS and Swift")
class LibraryWorkspaceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        directory = Path(cls.temp.name)
        main = directory / "main.swift"
        main.write_text(FIXTURE)
        cls.binary = directory / "library-fixture"
        subprocess.run(["swiftc", "-swift-version", "5", "-module-cache-path", str(directory / "modules"),
                        str(SOURCE), str(SOURCE.with_name("LibraryTrackAttribution.swift")), str(main), "-o", str(cls.binary)], check=True)

    def run_fixture(self, name):
        with tempfile.TemporaryDirectory() as temp:
            subprocess.run([str(self.binary), name, temp], check=True)

    def test_track_estimates_require_clear_aligned_and_complete_audio(self):
        self.run_fixture("tracks")

    def test_seek_handles_gaps_untimed_segments_and_duplicate_timestamps(self):
        self.run_fixture("timeline")

    def test_search_includes_notes_drafts_speakers_tags_and_transcript(self):
        self.run_fixture("search")

    def test_local_changes_preserve_canonical_files_and_reject_stale_writes(self):
        self.run_fixture("persistence")


FIXTURE = r"""
import Foundation
import AVFoundation

let directory = URL(fileURLWithPath: CommandLine.arguments[2])
let transcript = LibraryTranscript(revision: "v1", segments: [
    .init(start: nil, end: nil, text: "Untimed", speaker: nil),
    .init(start: 1, end: 3, text: "Résumé", speaker: "Ellie"),
    .init(start: 5, end: nil, text: "Pricing", speaker: nil),
    .init(start: 5, end: nil, text: "Continued", speaker: nil),
    .init(start: 10, end: 12, text: "Review", speaker: nil)
])

var workspace = LibraryWorkspace()
workspace.favorite = true
workspace.folder = "Projects"
workspace.draft = "In progress"
workspace.tags = LibraryWorkspace.tags(from: " New, NEW, , Demo")
workspace.label("Pat", revision: "v1", index: 2)

switch CommandLine.arguments[1] {
case "tracks":
    func synthetic(_ name: String, levels: [Float]) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let url = directory.appendingPathComponent(name)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
        buffer.frameLength = 16000
        for level in levels {
            buffer.floatChannelData![0].update(repeating: level, count: 16000)
            try file.write(from: buffer)
        }
    }
    let metadata = #"{"tracks":{"microphone":{"file":"microphone.caf","start_seconds":1},"system":{"file":"system.caf","start_seconds":0}}}"#
    try Data(metadata.utf8).write(to: directory.appendingPathComponent("recorder.json"))
    let segments = (0...6).map { second in
        LibraryTranscript.Segment(start: Double(second), end: Double(second + 1), text: "test", speaker: nil)
    } + [.init(start: 1, end: 3, text: "mixed", speaker: nil)]
    try synthetic("microphone.caf", levels: [0.1, 0, 0.1, 0, 0.003, 0])
    precondition(LibraryTrackAttribution.labels(directory: directory, segments: segments).isEmpty)
    try synthetic("system.caf", levels: [0.1, 0, 0.1, 0.1, 0, 0.002])
    let labels = LibraryTrackAttribution.labels(directory: directory, segments: segments)
    precondition(labels == [1: "Microphone", 2: "Mac audio"], "Unexpected track estimates: \(labels)")
case "timeline":
    let timeline = LibraryTimeline(transcript.segments)
    precondition(timeline.index(at: 0) == nil)
    precondition(timeline.index(at: 1) == 1)
    precondition(timeline.index(at: 3) == nil)
    precondition(timeline.index(at: 5) == 2)
    precondition(timeline.index(at: 9.99) == 2)
    precondition(timeline.index(at: 10) == 4)
    precondition(timeline.index(at: 12) == nil)
    precondition(LibraryTimeline().index(at: 1) == nil)
case "search":
    func find(_ q: String) -> LibraryHit? {
        LibraryHit.find(q, metadata: ["Weekly"], workspace: workspace, transcript: transcript,
                        notes: "## Summary\n\nAction items")
    }
    precondition(find("weekly") == .metadata)
    precondition(find("action") == .notes(1))
    precondition(find("demo") == .metadata)
    precondition(find("resume") == .transcript(1))
    precondition(find("pat") == .transcript(2))
    precondition(find("ellie") == .transcript(1))
    precondition(find("progress") == .draft)
    precondition(find("absent") == nil)
    precondition(workspace.tags == ["New", "Demo"])
    precondition(LibraryScope.folder("Projects").includes(workspace))
    precondition(LibraryScope.tag("New").includes(workspace))
    precondition(LibraryScope.favorites.includes(workspace))
    precondition(LibraryScope.drafts.includes(workspace))
    precondition(workspace.speaker(revision: "v2", index: 2) == nil)
case "persistence":
    let files = ["publication.json", "transcript.json", "notes.md"].map { directory.appendingPathComponent($0) }
    for file in files { try Data("original".utf8).write(to: file) }
    let old = try LibraryWorkspace.read(in: directory)
    try workspace.save(in: directory, replacing: old)
    do {
        try old.save(in: directory, replacing: old)
        fatalError("Stale write accepted")
    } catch LibraryWorkspace.SaveError.changed {}
    let saved = try LibraryWorkspace.read(in: directory)
    precondition(saved == workspace)
    for file in files {
        let data = try Data(contentsOf: file)
        precondition(data == Data("original".utf8))
    }
default: fatalError()
}
"""
