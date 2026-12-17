import Foundation

/// The launcher passes the installed plugin root. When opened inside the menu bar
/// recorder, its bundle lives at <plugin>/bin/MeetingRecorder.app.
struct LibraryAssistant {
    let cache: URL
    let script: URL

    init(cache: URL, plugin: URL?) {
        self.cache = cache
        let root = plugin ?? Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        script = root.appendingPathComponent("server/assistant.py")
    }

    func request(_ parameters: [String: Any]) async throws -> ToolResult {
        let input = try JSONSerialization.data(withJSONObject: parameters)
        // Use stdin for meeting text so that questions, labels and revisions
        // don't show up in process listings or command-line history.
        let result = try await Task.detached(priority: .userInitiated) { [self] in
            guard FileManager.default.isReadableFile(atPath: script.path) else {
                throw Failure("The meeting assistant is missing. Install the matching AI Meeting Notes plugin.")
            }
            let process = Process()
            let output = Pipe(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-B", script.path, cache.path]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            process.environment = env
            process.standardInput = pipe
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            do {
                try pipe.fileHandleForWriting.write(contentsOf: input)
                try pipe.fileHandleForWriting.close()
            } catch {
                try? pipe.fileHandleForWriting.close()
                throw error
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let result = try? JSONDecoder().decode(ToolResult.self, from: data) else {
                throw Failure("The meeting assistant couldn’t return a result. Check the plugin version, then refresh.")
            }
            if let error = result.error { throw Failure(error) }
            return result
        }.value
        return result
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { self.errorDescription = description }
    }
}

struct TaskRow: Decodable, Identifiable {
    let id, meeting, title, date, task, priority: String
    let owner, due: String?
    let done: Bool
    let seconds: Double?
    let segment: Int?

    var overdue: Bool { dueOn.map { !done && $0 < Calendar.current.startOfDay(for: Date()) } ?? false }
    var dueOn: Date? { due.flatMap { Self.formatter.date(from: $0) } }
    var dueLabel: String {
        guard let dueOn else { return "No due date" }
        if Calendar.current.isDateInToday(dueOn) { return "Today" }
        if Calendar.current.isDateInTomorrow(dueOn) { return "Tomorrow" }
        return dueOn.formatted(date: .abbreviated, time: .omitted)
    }

    private static let formatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .autoupdatingCurrent
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()
}

struct SyncRow: Decodable, Identifiable {
    let meeting, title, date, state, detail: String
    let verified, busy, retry, partial: Bool
    let decisions, questions: [String]?
    let url, series, checked, checkError, notesRevision: String?
    let review, readable: Bool?
    var draftOnly: Bool?
    let duration: Double?
    var id: String { meeting }
    var pageURL: URL? { spacesPageURL(url) }
    var needsReview: Bool { review == true && !busy && !verified }
    var needsAttention: Bool { !verified || checkError?.isEmpty == false }
    var isReadable: Bool {
        readable ?? !["Recording", "Paused", "Check local files", "Check audio files"].contains(state)
    }
    var seriesTitle: String { series?.isEmpty == false ? (series ?? title) : title }
    var durationLabel: String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return timeLabel(duration)
    }
}

struct Citation: Decodable {
    let meeting, url: String?
    let title, date, quote: String
    let seconds: Double?
    let segment: Int?
    var pageURL: URL? { spacesPageURL(url) }
}

struct MeetingChapter: Decodable {
    let title: String
    let seconds: Double?
    let segment: Int
}

struct MeetingPoint: Decodable {
    let kind, text: String
    let seconds: Double?
    let segment: Int
}

struct SeriesBrief: Decodable {
    let title: String
    let meetings: Int
    let decisions, questions: [Citation]
    let agenda, progress: [String]
    let actions: [TaskRow]?
    let ids: [String]?
}

struct SpeakerGroup: Decodable, Identifiable {
    let id, name: String
    let segments: [Int]
    let seconds: Double?
    let suggestion: String?
    let remembered, confirmed: Bool?
}

/// Approval controls only appear for an exact, current preview generated by
/// the server. Personal drafts and older local Markdown are never approvable.
struct ReviewPreview {
    let row: SyncRow
    let revision: String
    let body: String
    let destination: URL?

    init?(row: SyncRow?, result: ToolResult?, transcriptRevision: String?) {
        guard let row, row.needsReview, let revision = row.notesRevision, !revision.isEmpty,
              let transcriptRevision, !transcriptRevision.isEmpty,
              let result, result.review == true, result.revision == transcriptRevision,
              result.notesRevision == revision, let text = result.reviewMarkdown,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.row = row
        self.revision = revision
        body = text
        destination = result.reviewURL
    }
}

struct ToolResult: Decodable {
    let actions: [TaskRow]?
    let meetings: [SyncRow]?
    let missing: [String]?
    let configured: Bool?
    let answer, error: String?
    let citations: [Citation]?
    let limited: Bool?
    let chapters: [MeetingChapter]?
    let points: [MeetingPoint]?
    let draft: String?
    let series: SeriesBrief?
    let speakers: [SpeakerGroup]?
    let revision, notesRevision, reviewMarkdown, destination: String?
    let review, canAnalyze: Bool?

    var reviewURL: URL? {
        guard let destination, destination.range(of: "^page_[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        return spacesPageURL("https://chatgpt.com/space/" + destination)
    }

    /// Only unambiguous estimates can label an utterance. Manual, segment-specific
    /// corrections and imported names have higher priority in the reader.
    func speakerNames() -> [Int: String] {
        var names: [Int: String] = [:], conflicts: Set<Int> = []
        for person in speakers ?? [] where !person.name.isEmpty {
            for i in person.segments where i >= 0 {
                if let prior = names[i], prior != person.name { conflicts.insert(i) }
                names[i] = person.name
            }
        }
        for i in conflicts { names.removeValue(forKey: i) }
        return names
    }
}

func spacesPageURL(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value),
          url.scheme?.lowercased() == "https", url.host?.lowercased() == "chatgpt.com",
          url.path.range(of: "^/space/page_[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
          url.user == nil, url.password == nil,
          url.port == nil || url.port == 443 else { return nil }
    return url
}

func supportedMeetingURL(_ url: URL?) -> URL? {
    guard let url, let host = url.host?.lowercased(), url.scheme?.lowercased() == "https",
          url.user == nil, url.password == nil, url.port == nil || url.port == 443,
          ["meet.google.com", "teams.microsoft.com", "teams.live.com", "zoom.us"].contains(where: {
              host == $0 || host.hasSuffix("." + $0)
          }) else { return nil }
    return url
}

func timeLabel(_ seconds: Double) -> String {
    let total = Int(seconds.isFinite ? max(0, min(seconds, Double(Int32.max))) : 0)
    if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
    return String(format: "%d:%02d", total / 60, total % 60)
}

func sourceLabel(_ seconds: Double?, segment: Int?) -> String? {
    if let seconds, seconds.isFinite, seconds >= 0 { return timeLabel(seconds) }
    if let segment, segment >= 0 { return "Segment \(segment)" }
    return nil
}

/// Markdown is also used for Spaces. Only replace the worker's trailing list
/// of citations when every ID resolves in the current transcript revision.
struct LibraryEvidence {
    let body: Substring
    let segments: [Int]

    init(_ line: Substring, transcriptCount: Int) {
        func parse(_ marker: Substring) -> Int? {
            var label = marker
            if label.hasPrefix("[") {
                guard let end = label.range(of: "]("), label.hasSuffix(")") else { return nil }
                label = label[label.index(after: label.startIndex)..<end.lowerBound]
            }
            guard let split = label.range(of: ", segment "),
                  let i = Int(label[split.upperBound...]), (0..<transcriptCount).contains(i) else { return nil }
            let stamp = label[..<split.lowerBound]
            guard stamp == "untimed" || stamp.range(of: #"^([0-9]+:)?[0-9]{2}:[0-9]{2}$"#,
                                                       options: .regularExpression) != nil else { return nil }
            return i
        }
        if line.last == ")", let start = line.range(of: " (", options: .backwards) {
            let raw = line[start.upperBound...].dropLast().split(separator: ";")
            let ids = raw.compactMap { parse($0.drop(while: \.isWhitespace)) }
            if !ids.isEmpty, raw.count == ids.count {
                body = line[..<start.lowerBound]
                segments = ids
                return
            }
        }
        body = line
        segments = []
    }
}
