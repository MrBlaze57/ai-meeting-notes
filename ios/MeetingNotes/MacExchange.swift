import Foundation

/// Explicit authority for one Files directory. Reconnecting never authorizes old queued
/// audio for the newly selected folder. The user can choose to resubmit an item.
struct MacDestination: Codable, Sendable, Hashable, Identifiable {
    let id: UUID
    let bookmark: Data
    let name: String
    var automatic = false
    var includeWatch = false
    var review = false

    init(folder: URL) throws {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try MacExchange.checkFolder(folder)
        id = UUID()
        name = folder.lastPathComponent
        bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func access<T>(_ body: (URL) throws -> T) throws -> T {
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw ExchangeError.reconnect }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try MacExchange.checkFolder(folder)
        return try body(folder)
    }
}

enum ExchangeError: LocalizedError {
    case busy, reconnect, unsafePath, invalidAudio, invalidTitle, largeNotes, conflict, invalidResult, incomplete, tooLarge

    var errorDescription: String? {
        switch self {
        case .busy: "Wait for the current transfer to finish."
        case .reconnect: "Reconnect your private folder and review any queued meetings."
        case .unsafePath: "Choose a regular, private folder in Files. Linked files and folders are unsupported."
        case .invalidAudio: "Choose a saved audio file up to 2 GiB."
        case .invalidTitle: "Use a single-line title with up to 200 characters."
        case .largeNotes: "Notes exceed 128 KiB. Send audio without your notes."
        case .conflict: "The folder contains a different copy of this meeting. The original was left intact."
        case .invalidResult: "The Mac response didn’t match this meeting. Check the shared folder."
        case .incomplete: "Incomplete recordings must be reviewed and shared manually."
        case .tooLarge: "The Mac response is too large to display. Review the meeting in Spaces."
        }
    }
}

/// Local, durable snapshot of precisely what the user agreed to send. Once sent, a
/// receipt is polled without recopying a large recording or changing the request.
struct PhoneDelivery: Codable, Sendable, Hashable {
    let destination: UUID
    let title: String
    let date: Date
    let notes: String
    let review: Bool
    var sha256: String?
    var response: MacResult?
    var priorPublication: MacResult?

    var content: MacResult? { isPublished ? response : priorPublication }

    init(item: PhoneMeeting, destination: UUID, includeNotes: Bool = false, review: Bool) throws {
        guard item.capture != .pending, item.capture != .interrupted else { throw ExchangeError.incomplete }
        guard let ext = item.audioExtension, PhoneImport.audio.extensions.contains(ext) else { throw ExchangeError.invalidAudio }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.unicodeScalars.count <= 200,
              title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw ExchangeError.invalidTitle
        }
        guard !includeNotes || item.notes.utf8.count <= 128 * 1024 else { throw ExchangeError.largeNotes }
        self.destination = destination
        self.title = title
        self.date = item.date
        self.notes = includeNotes ? item.notes : ""
        self.review = review
    }

    var status: String {
        switch response?.status {
        case .imported: "Imported on Mac"
        case .processing: "Processing on Mac"
        case .published: "Published in Spaces"
        case .review: "Review on Mac"
        case .error: "Check Mac"
        case nil: sha256 == nil ? "Queued for Mac" : "Waiting for Mac"
        }
    }

    var isPublished: Bool { response?.status == .published }
}

struct MacResult: Codable, Hashable, Sendable {
    enum Status: String, Codable, Sendable { case imported, processing, review, published, error }

    let version: Int
    let id: String
    let sha256: String
    let status: Status
    let url: String?
    let notes: String?
    let transcript: String?
    let message: String?

    var page: URL? { status == .published ? url.flatMap(MeetingContent.spacesPage(from:)) : nil }

    func validated(id: UUID, sha256: String) throws -> MacResult {
        guard self.version == 1, self.id == id.uuidString.lowercased(), self.sha256 == sha256,
              status != .published || (page != nil && page?.absoluteString == url),
              (message?.utf8.count ?? 0) <= 4096 else { throw ExchangeError.invalidResult }
        return self
    }
}

struct MacRequest: Codable, Equatable, Sendable {
    let version: Int
    let id: String
    let title: String
    let date: String
    let audio: String
    let bytes: Int
    let sha256: String
    let notes: String
    let review: Bool
}

struct MacExchange: Sendable {
    let folder: URL
    private var files: FileManager { .default }
    static let maxAudio = RecordingHash.limit
    static let maxReceipt = 24 * 1024 * 1024

    static func checkFolder(_ url: URL) throws {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard url.isFileURL, values.isDirectory == true, values.isSymbolicLink != true else {
            throw ExchangeError.unsafePath
        }
    }

    private static func size(_ url: URL) throws -> Int {
        var url = url
        url.removeAllCachedResourceValues()
        let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, let count = v.fileSize else {
            throw ExchangeError.unsafePath
        }
        return count
    }

    private static func digest(_ url: URL) throws -> (Int, String) {
        let count = try size(url)
        guard count > 0, count <= maxAudio else { throw ExchangeError.invalidAudio }
        do { return try RecordingHash.digest(url) }
        catch is WatchTransferError { throw ExchangeError.invalidAudio }
    }

    private static func read<T: Decodable>(_ type: T.Type, _ url: URL, limit: Int) throws -> T {
        guard try size(url) <= limit else { throw ExchangeError.tooLarge }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var data = Data()
        while let chunk = try input.read(upToCount: min(65536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw ExchangeError.tooLarge }
        }
        return try JSONDecoder().decode(type, from: data)
    }

    /// Coordinate folder publication with Files. An interruption before move leaves no
    /// visible request. A retry after move verifies content before acknowledging it.
    func send(item: PhoneMeeting, source: URL, delivery: PhoneDelivery) throws -> PhoneDelivery {
        guard item.capture != .pending, item.capture != .interrupted else { throw ExchangeError.incomplete }
        guard let ext = item.audioExtension, PhoneImport.audio.extensions.contains(ext),
              ext == source.pathExtension.lowercased() else { throw ExchangeError.invalidAudio }
        let (bytes, sha256) = try Self.digest(source)
        let request = MacRequest(
            version: 1, id: item.id.uuidString.lowercased(), title: delivery.title,
            date: ISO8601DateFormatter().string(from: delivery.date), audio: "audio.\(ext)",
            bytes: bytes, sha256: sha256, notes: delivery.notes, review: delivery.review
        )
        var issue: NSError?
        var outcome: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &issue) { root in
            outcome = Result {
                try Self.checkFolder(root)
                let incoming = root.appendingPathComponent("incoming", isDirectory: true)
                if !files.fileExists(atPath: incoming.path) {
                    try files.createDirectory(at: incoming, withIntermediateDirectories: false)
                }
                try Self.checkFolder(incoming)
                let destination = incoming.appendingPathComponent(request.id, isDirectory: true)
                if files.fileExists(atPath: destination.path) {
                    try Self.checkFolder(destination)
                    let manifest = destination.appendingPathComponent("request.json")
                    let prior = try Self.read(MacRequest.self, manifest, limit: 1024 * 1024)
                    guard prior == request,
                          try Self.digest(destination.appendingPathComponent(request.audio)) == (bytes, sha256) else {
                        throw ExchangeError.conflict
                    }
                    return
                }
                let stage = incoming.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
                try files.createDirectory(at: stage, withIntermediateDirectories: false)
                defer { try? files.removeItem(at: stage) }
                let recording = stage.appendingPathComponent(request.audio)
                try files.copyItem(at: source, to: recording)
                guard try Self.digest(recording) == (bytes, sha256) else { throw ExchangeError.conflict }
                try JSONEncoder().encode(request).write(to: stage.appendingPathComponent("request.json"), options: .atomic)
                try files.moveItem(at: stage, to: destination)
            }
        }
        if let issue { throw issue }
        guard let outcome else { throw ExchangeError.reconnect }
        try outcome.get()
        var updated = delivery
        updated.sha256 = sha256
        return updated
    }

    func receive(id: UUID, delivery: PhoneDelivery) throws -> PhoneDelivery {
        guard let digest = delivery.sha256 else { return delivery }
        try Self.checkFolder(folder)
        let results = folder.appendingPathComponent("results", isDirectory: true)
        guard files.fileExists(atPath: results.path) else { return delivery }
        try Self.checkFolder(results)
        let url = results.appendingPathComponent("\(id.uuidString.lowercased()).json")
        guard files.fileExists(atPath: url.path) else { return delivery }
        var issue: NSError?
        var response: Result<MacResult, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &issue) { source in
            response = Result {
                try Self.read(MacResult.self, source, limit: Self.maxReceipt).validated(id: id, sha256: digest)
            }
        }
        if let issue { throw issue }
        guard let response else { throw ExchangeError.reconnect }
        var updated = delivery
        let latest = try response.get()
        if latest.status == .published {
            updated.priorPublication = nil
        } else if delivery.isPublished {
            // A remote check may flag a previously verified publication. Preserve
            // the local copy while withdrawing the unverified link.
            updated.priorPublication = delivery.response
        }
        updated.response = latest
        return updated
    }
}


extension PhoneArchive {
    private var connection: URL { directory.appendingPathComponent("mac-destination.json") }

    func saveDestination(_ destination: MacDestination?) throws {
        if let destination {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(destination).write(to: connection, options: .atomic)
        } else if FileManager.default.fileExists(atPath: connection.path) {
            try FileManager.default.removeItem(at: connection)
        }
    }

    func loadDestination() throws -> MacDestination? {
        guard FileManager.default.fileExists(atPath: connection.path) else { return nil }
        return try JSONDecoder().decode(MacDestination.self, from: Data(contentsOf: connection))
    }
}

struct PublishedMeeting: Codable, Identifiable, Equatable, Sendable {
    let title: String
    let date: String
    let url: String

    var id: String { url }
    var page: URL? { MeetingContent.spacesPage(from: url) }

    var valid: Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.unicodeScalars.count <= 200,
              title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              page?.absoluteString == url,
              date.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else {
            return false
        }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 && DateComponents(year: parts[0], month: parts[1], day: parts[2])
            .isValidDate(in: Calendar(identifier: .gregorian))
    }
}

extension MacExchange {
    struct History: Codable {
        let version: Int
        let meetings: [PublishedMeeting]
    }

    func published() throws -> [PublishedMeeting]? {
        try Self.checkFolder(folder)
        let results = folder.appendingPathComponent("results", isDirectory: true)
        guard files.fileExists(atPath: results.path) else { return nil }
        try Self.checkFolder(results)
        let file = results.appendingPathComponent("history.json")
        guard files.fileExists(atPath: file.path) else { return nil }
        var issue: NSError?
        var response: Result<History, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &issue) { source in
            response = Result { try Self.read(History.self, source, limit: 2 * 1024 * 1024) }
        }
        if let issue { throw issue }
        guard let response else { throw ExchangeError.reconnect }
        let history = try response.get()
        guard history.version == 1, history.meetings.count <= 1000,
              history.meetings.allSatisfy(\.valid) else { throw ExchangeError.invalidResult }
        var seen = Set<String>()
        return history.meetings.filter { seen.insert($0.url).inserted }.sorted { $0.date > $1.date }
    }
}
