import Foundation

struct LibraryMeeting: Identifiable, Decodable {
    let id: String
    let title: String
    let date: String

    enum CodingKeys: String, CodingKey {
        case id, title
        case date = "meeting_date"
    }

    var displayDate: String { LibraryDate.format(date, as: LibraryDate.full) }
}

enum LibraryDate {
    static let input: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let full = localized("MMMMdyyyy")
    static let day = localized("MMMMd")
    static let month = localized("MMMMyyyy")

    static func format(_ value: String, as formatter: DateFormatter) -> String {
        input.date(from: value).map { formatter.string(from: $0) } ?? value
    }

    private static func localized(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .gmt
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}

private struct LibraryRecording: Decodable {
    let state: String
}

private struct LibraryPublication: Decodable {
    let state: String
    let page_url: String?
}

struct LibrarySettings: Decodable {
    let meetings_page_url: String?
}

private struct LibrarySource: Decodable {
    let file: String
}

private struct LibraryNotes: Decodable {
    let transcript_revision: String
}

struct PlaybackFile: Identifiable {
    let title: String
    let url: URL
    var id: URL { url }
}

struct LibraryEntry: Identifiable {
    let directory: URL
    let meeting: LibraryMeeting
    var workspace: LibraryWorkspace
    let bookmarks: [LibraryBookmark]
    let transcript: URL?
    let notes: URL?
    let noteRevision: URL?
    let audio: [PlaybackFile]
    let page: URL?
    let captureEndedWithError: Bool
    var id: String { meeting.id }

    func readDocuments() -> (transcript: LibraryTranscript?, notes: String?) {
        let source = readTranscript()
        let content: String? = notes.flatMap { url in
            if let revision = source?.revision, let revisionURL = noteRevision,
               let saved = readLibraryJSON(LibraryNotes.self, at: revisionURL),
               saved.transcript_revision != revision { return nil }
            let saved = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return saved?.isEmpty == false ? saved : nil
        }
        return (source, content)
    }

    func readTranscript() -> LibraryTranscript? {
        let labels = localFile(".speaker-labels.json", in: directory).flatMap {
            readLibraryJSON(LibrarySpeakerLabels.self, at: $0)
        }
        return transcript.flatMap { readLibraryJSON(LibraryTranscript.self, at: $0) }?.applyingSpeakerLabels(labels)
    }

    init?(folder: URL) {
        guard let meeting = readLibraryJSON(LibraryMeeting.self, at: folder.appendingPathComponent("meeting.json")),
              meeting.id == folder.lastPathComponent else { return nil }
        let recording = readLibraryJSON(LibraryRecording.self, at: folder.appendingPathComponent("recorder.json"))
        guard !["starting", "recording", "stopping"].contains(recording?.state ?? "") else { return nil }
        let publication = readLibraryJSON(LibraryPublication.self, at: folder.appendingPathComponent("publication.json"))
        let page = publication?.state == "complete" ? spacesPageURL(publication?.page_url) : nil
        let transcript = localFile("transcript.json", in: folder)
        let notes = localFile("notes.md", in: folder)
        let audio: [PlaybackFile]
        if let mixed = localFile("audio.wav", in: folder) {
            audio = [PlaybackFile(title: "Meeting audio", url: mixed)]
        } else if let source = readLibraryJSON(LibrarySource.self, at: folder.appendingPathComponent("source.json")),
                  !["md", "txt"].contains(URL(fileURLWithPath: source.file).pathExtension.lowercased()),
                  let sourceURL = localFile(source.file, in: folder) {
            audio = [PlaybackFile(title: "Original audio", url: sourceURL)]
        } else {
            audio = [("system.caf", "Mac audio"), ("microphone.caf", "Microphone")].compactMap { name, title in
                localFile(name, in: folder).map { PlaybackFile(title: title, url: $0) }
            }
        }
        guard transcript != nil || notes != nil || !audio.isEmpty || page != nil else { return nil }
        self.directory = folder
        self.workspace = (try? LibraryWorkspace.read(in: folder)) ?? LibraryWorkspace()
        self.bookmarks = localFile("bookmarks.json", in: folder).flatMap {
            readLibraryJSON([LibraryBookmark].self, at: $0)
        } ?? []
        self.meeting = meeting
        self.transcript = transcript
        self.notes = notes
        self.noteRevision = localFile("notes.json", in: folder)
        self.audio = audio
        self.page = page
        self.captureEndedWithError = ["error", "interrupted"].contains(recording?.state ?? "")
    }
}

func readLibraryJSON<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
          values.isRegularFile == true, values.isSymbolicLink == false,
          let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private func localFile(_ name: String, in folder: URL) -> URL? {
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
    let url = folder.appendingPathComponent(name)
    guard let resources = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
          resources.isRegularFile == true, resources.isSymbolicLink == false, (resources.fileSize ?? 0) > 0 else { return nil }
    return url
}
