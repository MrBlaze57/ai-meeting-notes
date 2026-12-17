import Foundation
import Darwin

/// Local annotations are separate from the worker's immutable source material and publication receipts.
struct LibraryWorkspace: Codable, Equatable {
    var favorite = false
    var folder = ""
    var tags: [String] = []
    var draft: String?
    var followUp: String?
    var followUpRevision: String?
    private var speakers: [String: String] = [:]

    static func tags(from input: String) -> [String] {
        var seen = Set<String>()
        return input.split(separator: ",").compactMap {
            let tag = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !tag.isEmpty && seen.insert(tag.lowercased()).inserted ? tag : nil
        }
    }

    func speaker(revision: String?, index: Int) -> String? {
        guard let revision else { return nil }
        return speakers["\(revision)/\(index)"]
    }

    mutating func label(_ value: String, revision: String, index: Int) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        speakers["\(revision)/\(index)"] = clean.isEmpty ? nil : clean
    }

    enum SaveError: LocalizedError {
        case changed, unsafe
        var errorDescription: String? {
            switch self {
            case .changed: "Another window changed this meeting. Copy your edits, then refresh and try again."
            case .unsafe: "Unable to safely open the local meeting folder."
            }
        }
    }

    private static func file(in directory: URL) -> URL {
        directory.appendingPathComponent(".library-workspace.json")
    }

    static func read(in directory: URL) throws -> Self {
        let url = file(in: directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true && attrs.isSymbolicLink == false else { throw SaveError.unsafe }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func save(in directory: URL, replacing original: Self) throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw SaveError.unsafe }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try Self.read(in: directory) == original else {
            throw SaveError.changed
        }
        try JSONEncoder().encode(self).write(to: Self.file(in: directory), options: .atomic)
    }
}

struct LibraryBookmark: Decodable {
    let seconds: Double
    let title: String
}

struct LibraryTranscript: Decodable {
    struct Segment: Decodable {
        let start: Double?
        let end: Double?
        let text: String
        let speaker: String?
    }
    let revision: String?
    let segments: [Segment]

    /// Group labels are estimates confirmed for this transcript only. Keep
    /// direct corrections in LibraryWorkspace so they always take precedence.
    func applyingSpeakerLabels(_ labels: LibrarySpeakerLabels?) -> Self {
        guard let labels, revision == labels.revision else { return self }
        let updated = segments.enumerated().map { index, segment in
            guard let name = labels.labels[String(index)], !name.isEmpty else { return segment }
            return Segment(start: segment.start, end: segment.end, text: segment.text, speaker: name)
        }
        return Self(revision: revision, segments: updated)
    }

    func speaker(at index: Int, workspace: LibraryWorkspace) -> String? {
        workspace.speaker(revision: revision, index: index) ?? segments[index].speaker
    }
}

struct LibrarySpeakerLabels: Decodable {
    let revision: String
    let labels: [String: String]
}

/// Build once on selection. Playback ticks never rescan a long transcript.
struct LibraryTimeline {
    private struct Point {
        let index: Int
        let start: Double
        let end: Double?
    }
    private let points: [Point]

    init(_ segments: [LibraryTranscript.Segment] = []) {
        var timed: [Point] = []
        for (index, segment) in segments.enumerated() {
            guard let start = segment.start, start >= 0, start.isFinite else { continue }
            timed.append(Point(index: index, start: start, end: segment.end))
        }
        // Worker pagination can split one utterance across consecutive segments at the same time.
        points = timed.sorted { $0.start == $1.start ? $0.index > $1.index : $0.start < $1.start }
    }

    func index(at seconds: Double) -> Int? {
        var low = 0
        var high = points.count
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].start <= seconds { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let point = points[low - 1]
        if let end = point.end, end > point.start, seconds >= end { return nil }
        return point.index
    }
}

enum LibraryScope: Hashable {
    case all, favorites, drafts, folder(String), tag(String)

    var title: String {
        switch self {
        case .all: "All meetings"
        case .favorites: "Favorites"
        case .drafts: "Local drafts"
        case .folder(let name): name
        case .tag(let name): "#" + name
        }
    }

    func includes(_ workspace: LibraryWorkspace) -> Bool {
        switch self {
        case .all: true
        case .favorites: workspace.favorite
        case .drafts: workspace.draft != nil
        case .folder(let name): workspace.folder == name
        case .tag(let name): workspace.tags.contains(name)
        }
    }
}

enum LibraryHit: Equatable {
    case metadata
    case notes(Int)
    case transcript(Int)
    case draft

    static func matches(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
    }

    static func find(_ query: String, metadata: [String], workspace: LibraryWorkspace,
                     transcript: LibraryTranscript?, notes: String?) -> Self? {
        let matches: (String) -> Bool = { Self.matches($0, query) }
        if query.isEmpty || metadata.contains(where: matches) || matches(workspace.folder)
            || workspace.tags.contains(where: matches) { return .metadata }
        if let lines = notes?.split(whereSeparator: \.isNewline),
           let index = lines.firstIndex(where: { matches(String($0)) }) {
            return .notes(index)
        }
        if let transcript {
            for index in transcript.segments.indices {
                if matches(transcript.segments[index].text)
                    || matches(transcript.speaker(at: index, workspace: workspace) ?? "") {
                    return .transcript(index)
                }
            }
        }
        return workspace.draft.map(matches) == true ? .draft : nil
    }
}
