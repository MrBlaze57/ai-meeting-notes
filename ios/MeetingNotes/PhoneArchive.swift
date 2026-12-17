import Foundation

struct PhoneMeeting: Codable, Identifiable, Sendable, Hashable {
    enum Capture: String, Codable { case pending, saved, interrupted }
    let id: UUID
    var title: String
    var date: Date
    var audioExtension: String?
    var capture: Capture?
    var notes = ""
    var transcript = ""
    var delivery: PhoneDelivery?
    var watchDigest: String?
    var bookmarks: [TimeInterval]?

    // Keep edited phone documents separate from the copy returned by the Mac.
    var returnedNotes: String { delivery?.content?.notes ?? "" }
    var returnedTranscript: String { delivery?.content?.transcript ?? "" }
    var displayNotes: String { notes.isEmpty ? returnedNotes : notes }
    var displayTranscript: String { transcript.isEmpty ? returnedTranscript : transcript }

    init(id: UUID = UUID(), title: String, date: Date = Date(), audioExtension: String? = nil) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if self.title.isEmpty { self.title = "In-person meeting" }
        self.date = date
        self.audioExtension = audioExtension
    }

    struct Action: Identifiable {
        let id: Int
        let text: String
        let complete: Bool
    }

    // Line numbers also distinguish repeated tasks in the same document.
    var actions: [Action] {
        displayNotes.components(separatedBy: "\n").enumerated().compactMap { index, line in
            guard ["- [ ] ", "- [x] ", "- [X] "].contains(String(line.prefix(6))) else { return nil }
            let text = line.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Action(id: index, text: text, complete: !line.hasPrefix("- [ ] "))
        }
    }

    mutating func toggle(_ action: Action) {
        guard actions.contains(where: { $0.id == action.id && $0.text == action.text }) else { return }
        var lines = displayNotes.components(separatedBy: "\n")
        let prefix = lines[action.id].hasPrefix("- [ ] ") ? "- [x] " : "- [ ] "
        lines[action.id] = prefix + String(lines[action.id].dropFirst(6))
        notes = lines.joined(separator: "\n")
    }

    func matches(_ query: String) -> Bool {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty || [title, notes, transcript, returnedNotes, returnedTranscript].contains { $0.localizedCaseInsensitiveContains(key) }
    }
}

enum PhoneArchiveError: LocalizedError {
    case invalidFile, invalidText, tooLarge, invalidEntry, missingAudio, unsupportedAudio

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Choose a regular, nonempty file in Files."
        case .invalidText: "Choose a nonempty UTF-8 TXT or Markdown file."
        case .tooLarge: "Text files must be 10 MiB or smaller."
        case .invalidEntry: "The saved meeting could not be read."
        case .missingAudio: "No audio was saved."
        case .unsupportedAudio: "Choose an M4A, WAV, MP3, AAC, CAF, AIFF, or FLAC recording."
        }
    }
}

enum PhoneImport: String, CaseIterable, Identifiable, Sendable {
    case audio = "Recording or Voice Memo"
    case notes = "Notes"
    case transcript = "Transcript"

    var id: Self { self }
    var extensions: [String] {
        self == .audio ? ["m4a", "wav", "mp3", "aac", "caf", "aiff", "flac"] : ["txt", "md", "markdown"]
    }
}

struct PhoneArchive: Sendable {
    let directory: URL
    private var files: FileManager { .default }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Meetings", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func folder(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func audio(_ item: PhoneMeeting) -> URL? {
        guard let ext = item.audioExtension, PhoneImport.audio.extensions.contains(ext) else { return nil }
        let name = "Meeting-\(item.id.uuidString.prefix(8)).\(ext)"
        return folder(item.id).appendingPathComponent(name)
    }

    func save(_ item: PhoneMeeting) throws {
        let url = folder(item.id)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        // Finalize a recording the user began while unlocked, even from the Lock Screen.
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(item).write(to: url.appendingPathComponent("meeting.json"), options: options)
    }

    func readAll() throws -> (meetings: [PhoneMeeting], failures: Int) {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        var failures = 0
        var result = [PhoneMeeting]()
        for url in folders where UUID(uuidString: url.lastPathComponent) != nil {
            do {
                let data = try Data(contentsOf: url.appendingPathComponent("meeting.json"))
                var item = try JSONDecoder().decode(PhoneMeeting.self, from: data)
                guard item.id.uuidString == url.lastPathComponent,
                      item.audioExtension == nil || audio(item) != nil else { throw PhoneArchiveError.invalidEntry }
                // A previous launch may have ended before AVAudioRecorder finalized its file.
                if item.capture == .pending { item.capture = .interrupted }
                if item.capture == .interrupted { item.delivery = nil }
                result.append(item)
            } catch {
                failures += 1
            }
        }
        return (result.sorted { $0.date > $1.date }, failures)
    }

    func remove(_ id: UUID) throws {
        try files.removeItem(at: folder(id))
    }

    func hasAudio(_ item: PhoneMeeting) -> Bool {
        guard let url = audio(item),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0) > 0
    }

    // Security scope and coordination are held until the copy or bounded read has finished.
    func importing(_ kind: PhoneImport, source: URL, attachingTo existing: PhoneMeeting? = nil, persistText: Bool = true) throws -> PhoneMeeting {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let ext = source.pathExtension.lowercased()
        guard kind.extensions.contains(ext) else {
            throw kind == .audio ? PhoneArchiveError.unsupportedAudio : PhoneArchiveError.invalidText
        }
        var accessError: NSError?
        var result: Result<PhoneMeeting, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &accessError) { url in
            result = Result {
                var url = url
                url.removeAllCachedResourceValues()
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0
                else { throw PhoneArchiveError.invalidFile }
                var item = existing ?? PhoneMeeting(title: source.deletingPathExtension().lastPathComponent)
                switch kind {
                case .audio:
                    guard existing == nil else { throw PhoneArchiveError.invalidEntry }
                    item.audioExtension = ext
                    guard let target = audio(item) else { throw PhoneArchiveError.unsupportedAudio }
                    try files.createDirectory(at: folder(item.id), withIntermediateDirectories: true)
                    do {
                        try files.copyItem(at: url, to: target)
                        guard hasAudio(item) else { throw PhoneArchiveError.missingAudio }
                        try save(item)
                    } catch {
                        // Only this newly allocated import directory can be removed.
                        try? remove(item.id)
                        throw error
                    }
                case .notes, .transcript:
                    let text = try Self.readText(url)
                    if kind == .notes {
                        guard item.notes.isEmpty else { throw PhoneArchiveError.invalidEntry }
                        item.notes = text
                    } else {
                        guard item.transcript.isEmpty else { throw PhoneArchiveError.invalidEntry }
                        item.transcript = text
                    }
                    if persistText { try save(item) }
                }
                return item
            }
        }
        if let accessError { throw accessError }
        guard let result else { throw PhoneArchiveError.invalidFile }
        return try result.get()
    }

    private static func readText(_ url: URL) throws -> String {
        let limit = 10 * 1024 * 1024
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw PhoneArchiveError.tooLarge }
        }
        guard !data.isEmpty else { throw PhoneArchiveError.invalidFile }
        guard var text = String(data: data, encoding: .utf8) else { throw PhoneArchiveError.invalidText }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhoneArchiveError.invalidText
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
