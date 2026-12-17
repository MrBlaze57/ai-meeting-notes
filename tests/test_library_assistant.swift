import Foundation
import PDFKit

/// Synthetic, local-only exercises. No NSApplication, playback, capture, host,
/// calendar requests, or remote publication are needed for these tests.
@main
@MainActor
enum LibraryAssistantFixture {
    static func main() async throws {
        let args = CommandLine.arguments
        let cache = URL(fileURLWithPath: args[2], isDirectory: true)
        let plugin = URL(fileURLWithPath: args[3], isDirectory: true)
        let meeting = args[4]
        let service = LibraryAssistant(cache: cache, plugin: plugin)
        switch args[1] {
        case "review": try await review(service, meeting)
        case "reader": try await reader(cache, plugin, meeting)
        case "labels": try await labels(cache, plugin, meeting)
        case "links": try links()
        case "export": try export(cache)
        default: fatalError("Unsupported fixture")
        }
    }

    static func review(_ service: LibraryAssistant, _ meeting: String) async throws {
        let snapshot = try await service.request(["operation": "snapshot"])
        let row = snapshot.meetings!.first { $0.id == meeting }!
        precondition(snapshot.meetings?.count == 2 && row.needsReview && row.isReadable)
        precondition(snapshot.actions?.first?.segment == 2 && snapshot.actions?.first?.seconds == 8.5)
        let info = try await service.request(["operation": "insights", "meeting": meeting])
        let preview = ReviewPreview(row: row, result: info, transcriptRevision: info.revision)!
        precondition(preview.destination?.absoluteString == "https://chatgpt.com/space/page_Demo")
        precondition(preview.body.contains("Add one shuttle") && preview.revision == row.notesRevision)
        precondition(ReviewPreview(row: row, result: info, transcriptRevision: "stale") == nil)
        let previous = snapshot.meetings!.first { $0.id != meeting }!
        precondition(ReviewPreview(row: previous, result: info, transcriptRevision: info.revision) == nil)
        precondition(info.chapters?.first?.segment == 1 && info.chapters?.first?.seconds == 5.25)
        precondition(info.points?.contains(where: { $0.kind == "Decision" && $0.segment == 1 }) == true)
        precondition(info.draft?.hasPrefix("Subject:") == true && info.draft?.contains("Casey") == true)
        precondition(info.series?.meetings == 2 && info.series?.actions?.count == 1 && info.series?.ids?.count == 2)
        let calendar = try await service.request(["operation": "brief", "title": "Operations review"])
        precondition(calendar.series?.questions.first?.segment == 3)
        let grouped = try await service.request(["operation": "series", "meeting": meeting, "title": "New group"])
        precondition(grouped.meetings?.first(where: { $0.id == meeting })?.series == "New group")
        let linked = try await service.request(["operation": "brief", "meeting": meeting, "title": "Calendar title"])
        precondition(linked.series?.meetings == 1 && linked.series?.title == "New group")
        // Do not run approval/revision commands. An invalid operation exercises
        // JSON error propagation without invoking publishing or the Codex CLI.
        do {
            _ = try await service.request(["operation": "fixture-unknown"])
            fatalError("Unknown operation was accepted")
        } catch is LibraryAssistant.Failure {}
    }

    static func settled(_ tools: ToolModel) async throws {
        for _ in 0..<300 {
            if !tools.loadingInsights && !tools.loadingData && !tools.busy {
                precondition(tools.message.isEmpty, tools.message)
                return
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        fatalError("Local fixture timed out")
    }

    static func reader(_ cache: URL, _ plugin: URL, _ meeting: String) async throws {
        let tools = ToolModel(cache: cache, plugin: plugin)
        let model = LibraryModel(cache: cache, tools: tools)
        tools.navigate(.sync)
        try await settled(tools)
        tools.show(meeting)
        try await settled(tools)
        precondition(tools.returnPage == .sync && tools.page == .library && model.selection == meeting)
        precondition(model.document == .notes && model.review != nil)
        precondition(model.displayedNotes == tools.insights?.reviewMarkdown)
        precondition(!model.canPlay(1))
        model.followEvidence(1, play: false)
        precondition(model.jumpIndex == 1 && model.document == .transcript && !model.playing)
        tools.navigate(.actions)
        tools.show(meeting, nil, segment: 3)
        try await settled(tools)
        precondition(model.jumpIndex == 3 && model.document == .transcript && tools.returnPage == .actions)
        let current = tools.selectedRow!
        tools.update(tools.actions.first(where: { $0.meeting == current.id })!, done: true)
        try await settled(tools)
        precondition(tools.openActions.count == 1)
        tools.navigate(.home)
        try await settled(tools)
        precondition(tools.page == .home)
        tools.show(meeting)
        tools.question = "Private question"
        tools.syncQuery = "Private meeting"
        tools.refresh()
        tools.prepareBrief("Operations review")
        model.search = "Private search"
        model.startExport(model.selected!)
        model.clearForClose()
        try await Task.sleep(nanoseconds: 500_000_000)
        precondition(model.entries.isEmpty && model.source == nil && model.notes == nil && model.track == nil)
        precondition(model.search.isEmpty && model.selection == nil && model.export == nil)
        precondition(tools.insights == nil && tools.brief == nil && tools.data == nil && tools.upcoming == nil)
        precondition(tools.question.isEmpty && tools.syncQuery.isEmpty && tools.selected == nil)
    }

    static func labels(_ cache: URL, _ plugin: URL, _ meeting: String) async throws {
        let tools = ToolModel(cache: cache, plugin: plugin)
        let model = LibraryModel(cache: cache, tools: tools)
        tools.show(meeting)
        try await settled(tools)
        let entry = model.selected!
        let revision = model.source!.revision!
        precondition(model.transcript[2].speaker == "Sam")
        let group = tools.insights!.speakers![0]
        precondition(group.confirmed == true && group.remembered == false && tools.speakerNames[2] == "Sam")
        tools.label(group, revision: revision, name: "Alex", remember: false)
        try await settled(tools)
        precondition(model.transcript[2].speaker == "Alex" && tools.speakerNames[2] == "Alex")
        let individual = LibraryEditor(entry: entry, mode: .speaker(revision, 2), text: "Pat")
        model.saveEdits(individual)
        precondition(model.source!.speaker(at: 2, workspace: model.selected!.workspace) == "Pat")
        let draft = LibraryEditor(entry: model.selected!, mode: .followUp("v1"), text: "My email")
        model.saveEdits(draft)
        let saved = try LibraryWorkspace.read(in: entry.directory)
        precondition(saved.followUpRevision == "v1" && saved.followUp == "My email" && saved.draft == nil)
        let stale = LibrarySpeakerLabels(revision: "old", labels: ["0": "Wrong speaker"])
        precondition(model.source!.applyingSpeakerLabels(stale).segments[0].speaker == "Alex")
        let before = #"{"favorite":true,"folder":"Test","tags":[],"speakers":{}}"#
        let legacy = try JSONDecoder().decode(LibraryWorkspace.self, from: Data(before.utf8))
        precondition(legacy.favorite && legacy.followUp == nil)
    }

    static func links() throws {
        let cases: [(String, [Int])] = [
            ("Action (00:02, segment 0; 01:00:02, segment 2)", [0, 2]),
            ("Question (untimed, segment 1)", [1]),
            ("Review ([00:09, segment 2](library-file:abc))", [2]),
            ("Bad index (00:02, segment 3)", []),
            ("Invalid timestamp (just a second, segment 1)", []),
            ("Incomplete (00:02, segment 0; no)", []),
            ("Other (comment)", [])
        ]
        for (value, ids) in cases {
            let evidence = LibraryEvidence(value[...], transcriptCount: 3)
            precondition(evidence.segments == ids)
            if ids.isEmpty { precondition(evidence.body == value) }
        }
        precondition(timeLabel(3601) == "1:00:01")
        precondition(sourceLabel(nil, segment: 0) == "Segment 0")
        let answer = #"{"answer":"OK","citations":[{"title":"Notes","date":"","quote":"OK","url":"https://chatgpt.com/space/page_remote"}]}"#
        let remote = try JSONDecoder().decode(ToolResult.self, from: Data(answer.utf8))
        precondition(remote.citations?.first?.pageURL != nil && remote.citations?.first?.meeting == nil)
        for bad in ["https://chatgpt.com.evil.test/space/page_foo", "http://chatgpt.com/space/page_foo",
                    "https://user@chatgpt.com/space/page_foo", "https://chatgpt.com/space/page_foo/other"] {
            precondition(spacesPageURL(bad) == nil)
        }
        precondition(supportedMeetingURL(URL(string: "https://teams.microsoft.com/l/meetup")) != nil)
        precondition(supportedMeetingURL(URL(string: "https://meet.google.com.evil.test")) == nil)
    }

    static func export(_ cache: URL) throws {
        let outside = cache.deletingLastPathComponent()
        var local = LibraryWorkspace()
        local.draft = "Personal reminders"
        local.label("Speaker name", revision: "v1", index: 0)
        let segments = (0..<400).map { index in
            LibraryTranscript.Segment(start: Double(index), end: nil,
                text: index == 399 ? "Final passage" : "Review \(index) on today's list.", speaker: nil)
        }
        let item = LibraryExport(title: "Résumé / <testing>: **", date: "2026-12-11",
            notes: "## Summary\n\n- Discussed arrivals", transcript: .init(revision: "v1", segments: segments),
            workspace: local)
        precondition(!item.filename.contains("/") && !item.filename.contains(":"))
        let alias = outside.appendingPathComponent("linked-cache")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cache)
        for path in [cache, alias] {
            do {
                try LibraryExport.validateDestination(path.appendingPathComponent("notes.md"), outside: cache)
                fatalError("Writing inside the cache was allowed")
            } catch is LibraryAssistant.Failure {}
        }
        for format in LibraryExport.Format.allCases {
            let url = outside.appendingPathComponent("meeting." + format.suffix)
            try LibraryExport.validateDestination(url, outside: cache)
            let data = try item.data(.init(format: format, notes: true, transcript: true,
                                           draft: format == .docx, speakers: format == .docx))
            if format == .pdf {
                let pdf = PDFDocument(data: data)!
                precondition(pdf.pageCount > 1)
                let all = pdf.string!
                precondition(all.contains("Final passage") && all.contains("Discussed arrivals"))
                precondition(!all.contains("Personal reminders") && !all.contains("Speaker name"))
            }
            try data.write(to: url)
        }
    }
}
