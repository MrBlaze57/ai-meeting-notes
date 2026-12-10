import AppKit
import AVFoundation
import Combine
import SwiftUI

private struct LibraryMeeting: Identifiable, Decodable {
    let id: String
    let title: String
    let date: String

    enum CodingKeys: String, CodingKey {
        case id, title
        case date = "meeting_date"
    }
}

private struct LibraryRecording: Decodable {
    let state: String
}

private struct LibraryPublication: Decodable {
    let state: String
    let page_url: String?
}

private struct LibrarySettings: Decodable {
    let meetings_page_url: String?
}

private struct LibrarySource: Decodable {
    let file: String
}

private struct LibraryTranscript: Decodable {
    struct Segment: Decodable {
        let start: Double?
        let text: String
    }
    let revision: String?
    let segments: [Segment]
}

private struct LibraryNotes: Decodable {
    let transcript_revision: String
}

private struct PlaybackFile: Identifiable {
    let title: String
    let url: URL
    var id: URL { url }
}

private struct LibraryEntry: Identifiable {
    let meeting: LibraryMeeting
    let transcript: URL?
    let notes: URL?
    let noteRevision: URL?
    let audio: [PlaybackFile]
    let page: URL?
    let captureEndedWithError: Bool
    var id: String { meeting.id }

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
        self.meeting = meeting
        self.transcript = transcript
        self.notes = notes
        self.noteRevision = localFile("notes.json", in: folder)
        self.audio = audio
        self.page = page
        self.captureEndedWithError = recording?.state == "error"
    }
}

private func readLibraryJSON<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private func localFile(_ name: String, in folder: URL) -> URL? {
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
    let url = folder.appendingPathComponent(name)
    guard let resources = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
          resources.isRegularFile == true, resources.isSymbolicLink == false, (resources.fileSize ?? 0) > 0 else { return nil }
    return url
}

private func spacesPageURL(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value), url.scheme == "https", url.host == "chatgpt.com",
          url.path.hasPrefix("/space/page_"), url.user == nil, url.password == nil else { return nil }
    return url
}

private func timeLabel(_ seconds: Double) -> String {
    let total = Int(seconds.isFinite ? max(0, min(seconds, Double(Int32.max))) : 0)
    if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
    return String(format: "%d:%02d", total / 60, total % 60)
}

private final class LibraryModel: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var directoryError: String?
    @Published private(set) var spaces: URL?
    @Published var search = ""
    @Published var selection: String? { didSet { if oldValue != selection { loadSelection() } } }
    @Published private(set) var track: URL?
    @Published private(set) var notes: String?
    @Published private(set) var transcript: String?
    @Published private(set) var playbackError: String?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    private var player: AVAudioPlayer?
    private let cache: URL

    init(cache: URL) { self.cache = cache }
    var selected: LibraryEntry? { entries.first { $0.id == selection } }

    func reload(select id: String? = nil) {
        spaces = spacesPageURL(readLibraryJSON(LibrarySettings.self, at: cache.appendingPathComponent("settings.json"))?.meetings_page_url)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        do {
            let folders = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            entries = folders.compactMap { folder in
                guard let resources = try? folder.resourceValues(forKeys: keys),
                      resources.isDirectory == true, resources.isSymbolicLink == false else { return nil }
                return LibraryEntry(folder: folder)
            }.sorted {
                if $0.meeting.date != $1.meeting.date { return $0.meeting.date > $1.meeting.date }
                return $0.meeting.title.localizedStandardCompare($1.meeting.title) == .orderedAscending
            }
            directoryError = nil
        } catch {
            entries = []
            directoryError = (error as NSError).code == NSFileReadNoSuchFileError ? nil : "Couldn’t read saved meetings."
        }
        let next = [id, selection, entries.first?.id].compactMap { $0 }.first { candidate in
            entries.contains { $0.id == candidate }
        }
        if selection == next { loadSelection() } else { selection = next }
    }

    private func loadSelection() {
        let entry = selected
        let document = entry?.transcript.flatMap { readLibraryJSON(LibraryTranscript.self, at: $0) }
        transcript = document?.segments.map { segment in
            guard let start = segment.start else { return segment.text }
            return "\(timeLabel(start))  \(segment.text)"
        }.joined(separator: "\n\n")
        notes = entry?.notes.flatMap { url in
            if let revision = document?.revision, let revisionURL = entry?.noteRevision,
               let saved = readLibraryJSON(LibraryNotes.self, at: revisionURL),
               saved.transcript_revision != revision { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }
        loadAudio(entry?.audio.first?.url)
    }

    func loadAudio(_ url: URL?) {
        pause()
        player = nil
        track = url
        duration = 0
        position = 0
        playbackError = nil
        guard let url else { return }
        do {
            let decoded = try AVAudioPlayer(contentsOf: url)
            guard decoded.duration.isFinite, decoded.duration > 0 else {
                playbackError = "This recording has no playable audio."
                return
            }
            player = decoded
            duration = decoded.duration
        } catch {
            playbackError = "This audio file couldn’t be played."
        }
    }

    func togglePlayback() {
        guard let player else { return }
        if player.isPlaying { pause() }
        else {
            if position >= duration { seek(to: 0) }
            playing = player.play()
            if !playing { playbackError = "Playback couldn’t start." }
        }
    }

    func pause() {
        player?.pause()
        playing = false
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        position = max(0, min(seconds, duration))
        player.currentTime = position
    }

    func updatePlayback() {
        guard playing, let player else { return }
        if player.isPlaying { position = player.currentTime }
        else {
            position = duration
            playing = false
        }
    }
}

private struct MeetingLibraryView: View {
    @ObservedObject var model: LibraryModel
    private let clock = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
            detail.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(clock) { _ in model.updatePlayback() }
    }

    private var sidebar: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Meetings").font(.title2.bold())
                Spacer()
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh meetings")
                    .help("Refresh meetings")
            }
            TextField("Search meetings", text: $model.search)
                .accessibilityLabel("Search meetings")
            List(selection: $model.selection) {
                ForEach(filteredEntries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.meeting.title).font(.body.weight(.medium)).lineLimit(2)
                        Text(entry.meeting.date).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .tag(entry.id)
                }
            }
            .listStyle(.sidebar)
            if filteredEntries.isEmpty {
                Text(model.directoryError ?? (model.search.isEmpty ? "No meetings saved on this Mac." : "No matching meetings."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let spaces = model.spaces {
                Link("Meetings in Spaces", destination: spaces)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
    }

    private var filteredEntries: [LibraryEntry] {
        let search = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return model.entries }
        return model.entries.filter {
            $0.meeting.title.localizedCaseInsensitiveContains(search) || $0.meeting.date.contains(search)
        }
    }

    @ViewBuilder private var detail: some View {
        if let entry = model.selected {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.meeting.title).font(.title2.bold()).textSelection(.enabled)
                        Text(entry.meeting.date).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let page = entry.page {
                        Link(destination: page) { Label("Open in Spaces", systemImage: "arrow.up.right") }
                    }
                }
                if entry.captureEndedWithError {
                    Label("Capture ended early. This meeting shows the audio that was saved.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                audioControls(entry)
                TabView {
                    notesContent(entry).tabItem { Text("Notes") }
                    transcriptContent(entry).tabItem { Text("Transcript") }
                }
                .id(entry.id)
            }
            .padding(22)
        } else {
            Text("Select a meeting").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func notesContent(_ entry: LibraryEntry) -> some View {
        if let notes = model.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = notes.split(whereSeparator: \.isNewline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(lines.indices, id: \.self) { index in
                        noteLine(lines[index])
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .accessibilityLabel("Meeting notes")
        } else {
            missingContent(entry.page == nil ? "No local notes are available yet." : "Read the latest notes in Spaces.")
        }
    }

    @ViewBuilder private func noteLine(_ line: Substring) -> some View {
        if line.hasPrefix("## ") {
            Text(line.dropFirst(3)).font(.headline).accessibilityAddTraits(.isHeader)
                .padding(.top, 5)
        } else if line.hasPrefix("### ") {
            Text(line.dropFirst(4)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("- ") {
            let task = line.hasPrefix("- [ ] ")
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(task ? "☐" : "•").accessibilityHidden(true)
                noteText(line.dropFirst(task ? 6 : 2))
            }
        } else {
            noteText(line)
        }
    }

    private func noteText(_ line: Substring) -> Text {
        let markdown = String(line)
        let inline = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(inline ?? AttributedString(markdown))
    }

    @ViewBuilder private func transcriptContent(_ entry: LibraryEntry) -> some View {
        if let transcript = model.transcript, !transcript.isEmpty {
            ScrollView {
                Text(transcript)
                    .textSelection(.enabled)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .accessibilityLabel("Meeting transcript")
        } else {
            missingContent(entry.page == nil ? "No local transcript is available yet." : "Read the transcript in Spaces.")
        }
    }

    private func missingContent(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
    }

    private func audioControls(_ entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if entry.audio.count > 1 {
                Picker("Audio track", selection: Binding(get: { model.track }, set: { model.loadAudio($0) })) {
                    ForEach(entry.audio) { file in Text(file.title).tag(Optional(file.url)) }
                }
            }
            if model.duration > 0 {
                HStack(spacing: 12) {
                    Button { model.togglePlayback() } label: {
                        Image(systemName: model.playing ? "pause.fill" : "play.fill")
                            .frame(width: 21, height: 21)
                    }
                    .accessibilityLabel(model.playing ? "Pause recording" : "Play recording")
                    .help(model.playing ? "Pause recording" : "Play recording")
                    Slider(value: Binding(get: { model.position }, set: { model.seek(to: $0) }), in: 0...model.duration)
                        .accessibilityLabel("Playback position")
                    Text("\(timeLabel(model.position)) / \(timeLabel(model.duration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("Playback time")
                        .accessibilityValue("\(timeLabel(model.position)) of \(timeLabel(model.duration))")
                }
            }
            if let error = model.playbackError {
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else if entry.audio.isEmpty {
                Text(entry.page == nil ? "No recording is available on this Mac." : "Any recording for this meeting is available in Spaces.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

final class MeetingLibraryWindow: NSWindowController, NSWindowDelegate {
    private let model: LibraryModel

    init(cache: URL) {
        let model = LibraryModel(cache: cache)
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Meetings"
        window.contentMinSize = NSSize(width: 725, height: 390)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MeetingLibraryView(model: model))
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func open(meetingID: String? = nil) {
        model.reload(select: meetingID)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { model.pause() }
}
