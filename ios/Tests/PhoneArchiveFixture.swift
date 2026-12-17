import Foundation

@main
struct PhoneArchiveFixture {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let archive = PhoneArchive(directory: root.appendingPathComponent("local"))
        let sample = root.appendingPathComponent("Review.M4A")
        // Copy-only, deliberately synthetic bytes. No audio session is opened.
        let data = Data([0, 1, 2, 3, 4, 5])
        try data.write(to: sample)
        let audio = try archive.importing(.audio, source: sample)
        precondition(audio.title == "Review")
        precondition(archive.hasAudio(audio))
        let copy = archive.audio(audio)!
        let bytes = try Data(contentsOf: copy)
        precondition(copy != sample && bytes == data)
        precondition(copy.pathExtension == "m4a")

        let notesSource = root.appendingPathComponent("notes.md")
        let markdown = """
        ## Summary
        A sample project

        ## Action items
        - [ ] Prepare next agenda — Owner: Alex; due: Not stated
        - [x] Invite the group
        - [ ] Prepare next agenda — Owner: Alex; due: Not stated
        """
        try Data(("\u{FEFF}" + markdown.replacingOccurrences(of: "\n", with: "\r\n")).utf8).write(to: notesSource)
        var item = try archive.importing(.notes, source: notesSource, attachingTo: audio)
        precondition(item.notes == markdown && item.actions.count == 3)
        precondition(item.matches("project") && item.matches("ALEX") && !item.matches("Wednesday"))
        precondition(!item.actions[0].complete && item.actions[1].complete)
        item.toggle(item.actions[2])
        precondition(item.actions[2].complete && !item.actions[0].complete)
        try archive.save(item)
        try expect(.invalidEntry) { try archive.importing(.notes, source: notesSource, attachingTo: item) }
        let textSource = root.appendingPathComponent("transcript.txt")
        try "0:25 We will meet on Wednesday.".write(to: textSource, atomically: true, encoding: .utf8)
        item = try archive.importing(.transcript, source: textSource, attachingTo: item)
        precondition(item.matches("Wednesday") && item.matches("review"))
        precondition(item.id == audio.id && archive.audio(item) == copy)

        var interrupted = PhoneMeeting(title: " ", date: .distantPast, audioExtension: "m4a")
        interrupted.capture = .pending
        try archive.save(interrupted)
        try data.write(to: archive.audio(interrupted)!)
        let restored = try PhoneArchive(directory: archive.directory).readAll()
        precondition(restored.meetings.count == 2 && restored.failures == 0)
        precondition(restored.meetings.first == item)
        precondition(restored.meetings.last?.capture == .interrupted && archive.hasAudio(interrupted))
        precondition(interrupted.title == "In-person meeting")
        var invalid = PhoneMeeting(title: "Bad entry", audioExtension: "../outside")
        precondition(archive.audio(invalid) == nil)
        invalid.capture = .pending
        try archive.save(invalid)
        let partial = try archive.readAll()
        precondition(partial.failures == 1 && partial.meetings.count == 2)

        try expect(.unsupportedAudio) { try archive.importing(.audio, source: textSource) }
        try Data().write(to: textSource)
        try expect(.invalidFile) { try archive.importing(.transcript, source: textSource) }
        try Data([0xff, 0xfe]).write(to: textSource)
        try expect(.invalidText) { try archive.importing(.transcript, source: textSource) }
        try Data(repeating: 65, count: 10 * 1024 * 1024 + 1).write(to: textSource)
        try expect(.tooLarge) { try archive.importing(.transcript, source: textSource) }
        try archive.remove(item.id)
        precondition(!files.fileExists(atPath: copy.path) && files.fileExists(atPath: sample.path))
        precondition(files.fileExists(atPath: notesSource.path) && files.fileExists(atPath: textSource.path))

        let valid = "https://chatgpt.com/space/page_sample"
        precondition(MeetingContent.spacesPage(from: " \(valid)/?id=ignored#fragment ")?.absoluteString == valid)
        for bad in ["http://chatgpt.com/space/page_x", "https://chatgpt.com.evil.example/space/page_x",
                    "https://example.com@chatgpt.com/space/page_x", valid + "%2Fx", valid + "/more"] {
            precondition(MeetingContent.spacesPage(from: bad) == nil)
        }
        print("Phone archive, recovery, search, task edits, import limits, deletion and Spaces links passed.")
    }

    private static func expect(_ expected: PhoneArchiveError, operation: () throws -> PhoneMeeting) throws {
        do {
            _ = try operation()
            preconditionFailure("Expected \(expected)")
        } catch let actual as PhoneArchiveError {
            precondition(actual == expected, "Expected \(expected), got \(actual)")
        }
    }
}
