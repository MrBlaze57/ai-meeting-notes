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

    var displayDate: String { LibraryDate.format(date, as: LibraryDate.full) }
}

private enum LibraryDate {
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

private struct LibrarySettings: Decodable {
    let meetings_page_url: String?
}

private struct LibrarySource: Decodable {
    let file: String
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
        let source = transcript.flatMap { readLibraryJSON(LibraryTranscript.self, at: $0) }
        let content: String? = notes.flatMap { url in
            if let revision = source?.revision, let revisionURL = noteRevision,
               let saved = readLibraryJSON(LibraryNotes.self, at: revisionURL),
               saved.transcript_revision != revision { return nil }
            let saved = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return saved?.isEmpty == false ? saved : nil
        }
        return (source, content)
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

private enum LibraryDocument: String, CaseIterable {
    case notes = "Notes"
    case transcript = "Transcript"
    case draft = "Draft"

    var icon: String {
        switch self {
        case .notes: "doc.text"
        case .transcript: "text.alignleft"
        case .draft: "square.and.pencil"
        }
    }
}

private enum LibraryAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var windowAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

private enum LibraryAccent: String, CaseIterable {
    case system = "System"
    case blue = "Blue"
    case teal = "Teal"
    case indigo = "Indigo"

    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: adaptive(light: 0x2359C4, dark: 0x8AB4FF)
        case .teal: adaptive(light: 0x006A70, dark: 0x72D9CE)
        case .indigo: adaptive(light: 0x5143A7, dark: 0xBBAEFF)
        }
    }

    private func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

private enum LibraryTextSize: String, CaseIterable {
    case small = "Small"
    case standard = "Standard"
    case large = "Large"

    var points: CGFloat {
        switch self {
        case .small: 13
        case .standard: 15
        case .large: 18
        }
    }
}

private final class LibraryEditor: ObservableObject, Identifiable {
    enum Mode {
        case organize, draft, speaker(String, Int)
    }
    let entry: LibraryEntry
    let mode: Mode
    @Published var folder: String
    @Published var tags: String
    @Published var text: String
    @Published var error: String?

    init(entry: LibraryEntry, mode: Mode, text: String = "") {
        self.entry = entry
        self.mode = mode
        self.text = text
        folder = entry.workspace.folder
        tags = entry.workspace.tags.joined(separator: ", ")
    }

    var edited: LibraryWorkspace {
        var updated = entry.workspace
        switch mode {
        case .organize:
            updated.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.tags = LibraryWorkspace.tags(from: tags)
        case .draft:
            updated.draft = text
        case .speaker(let revision, let index):
            updated.label(text, revision: revision, index: index)
        }
        return updated
    }
}

private final class LibraryModel: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var directoryError: String?
    @Published private(set) var spaces: URL?
    @Published var search = "" { didSet { searchLibrary() } }
    @Published var scope: LibraryScope = .all
    @Published private(set) var hits: [String: LibraryHit] = [:]
    @Published private(set) var searching = false
    @Published var editor: LibraryEditor?
    @Published var saveError: String?
    @Published private(set) var sourceLabels: [Int: String] = [:]
    private var labelTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var generation = 0
    private var timeline = LibraryTimeline()
    private(set) var source: LibraryTranscript?
    var transcript: [LibraryTranscript.Segment] { source?.segments ?? [] }
    var activeIndex: Int? { duration > 0 && position < duration ? timeline.index(at: position) : nil }
    var hit: LibraryHit? { selection.flatMap { hits[$0] } }
    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var visibleEntries: [LibraryEntry] {
        entries.filter { scope.includes($0.workspace) && (query.isEmpty || hits[$0.id] != nil) }
    }
    @Published var jumpIndex: Int?
    @Published var playbackRate: Float = 1 {
        didSet { player?.rate = playbackRate }
    }
    @Published var selection: String? {
        didSet {
            if oldValue != selection { loadSelection(resetDocument: true) }
        }
    }
    @Published var document = LibraryDocument.notes
    @Published private(set) var track: URL?
    @Published private(set) var notes: String?
    @Published private(set) var playbackError: String?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    private var player: AVAudioPlayer?
    let cache: URL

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
        if let id, entries.contains(where: { $0.id == id }) {
            scope = .all
            search = ""
        } else {
            searchLibrary()
        }
        let next = [id, selection, entries.first?.id].compactMap { $0 }.first { candidate in
            entries.contains { $0.id == candidate }
        }
        if selection == next { loadSelection() } else { selection = next }
    }

    private func loadSelection(resetDocument: Bool = false) {
        let entry = selected
        let content = entry?.readDocuments()
        labelTask?.cancel()
        labelTask = nil
        sourceLabels = [:]
        source = content?.transcript
        notes = content?.notes
        timeline = LibraryTimeline(transcript)
        jumpIndex = nil
        if resetDocument || (document == .draft && entry?.workspace.draft == nil) {
            document = notes == nil && !transcript.isEmpty ? .transcript : .notes
        }
        showMatch()
        loadAudio(entry?.audio.first?.url)
        if document == .transcript { identifyTracks() }
    }

    func identifyTracks() {
        guard labelTask == nil, let entry = selected, let source, !source.segments.isEmpty else { return }
        labelTask = Task.detached(priority: .utility) { [weak self] in
            let labels = LibraryTrackAttribution.labels(directory: entry.directory, segments: source.segments)
            await MainActor.run { [weak self] in
                guard !Task.isCancelled, self?.selection == entry.id else { return }
                self?.sourceLabels = labels
            }
        }
    }

    func stopIdentifying() {
        labelTask?.cancel()
        labelTask = nil
    }

    private func searchLibrary() {
        searchTask?.cancel()
        generation += 1
        hits = [:]
        searching = !query.isEmpty
        guard searching else { return }
        let snapshot = entries
        let keyword = query
        let ticket = generation
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            var results: [String: LibraryHit] = [:]
            for entry in snapshot {
                if Task.isCancelled { return }
                let content = entry.readDocuments()
                let metadata = [entry.meeting.title, entry.meeting.date, entry.meeting.displayDate]
                results[entry.id] = LibraryHit.find(keyword, metadata: metadata, workspace: entry.workspace,
                                                   transcript: content.transcript, notes: content.notes)
            }
            await MainActor.run { [weak self, results] in
                guard let self, self.generation == ticket else { return }
                self.hits = results
                self.searching = false
                self.showMatch()
            }
        }
    }

    private func showMatch() {
        switch hit {
        case .notes: document = .notes
        case .transcript: document = .transcript
        case .draft: document = .draft
        default: break
        }
    }

    func openSource(_ id: String, seconds: Double?) {
        reload(select: id)
        guard selection == id else {
            saveError = "This meeting is unavailable on this Mac."
            return
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else {
            document = notes == nil ? .transcript : .notes
            return
        }
        document = .transcript
        seek(to: seconds)
        jumpIndex = timeline.index(at: seconds)
    }

    func toggleFavorite(_ entry: LibraryEntry) {
        var updated = entry.workspace
        updated.favorite.toggle()
        do { try save(updated, for: entry) }
        catch { saveError = error.localizedDescription }
    }

    private func save(_ updated: LibraryWorkspace, for entry: LibraryEntry) throws {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            throw LibraryWorkspace.SaveError.changed
        }
        try updated.save(in: entry.directory, replacing: entry.workspace)
        entries[index].workspace = updated
        if !entries.contains(where: { scope.includes($0.workspace) }) { scope = .all }
        searchLibrary()
    }

    func saveEdits(_ editor: LibraryEditor) {
        do {
            try save(editor.edited, for: editor.entry)
            if case .draft = editor.mode { document = .draft }
            self.editor = nil
        } catch {
            editor.error = error.localizedDescription
        }
    }

    func copyDraft(_ draft: String, open page: URL) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.setString(draft, forType: .string) else {
            saveError = "Couldn’t copy the draft. Your local changes are still saved."
            return
        }
        if !NSWorkspace.shared.open(page) {
            saveError = "Draft copied. Open the meeting in Spaces to paste your changes."
        }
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
            decoded.enableRate = true
            decoded.rate = playbackRate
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
        guard let player, seconds.isFinite else { return }
        jumpIndex = nil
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

private struct LibraryEditorSheet: View {
    @ObservedObject var editor: LibraryEditor
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editor.entry.meeting.title).font(.title3.bold()).lineLimit(2)
            switch editor.mode {
            case .organize:
                TextField("Folder", text: $editor.folder)
                TextField("Tags, separated by commas", text: $editor.tags)
            case .draft:
                TextEditor(text: $editor.text)
                    .font(.body)
                    .frame(minWidth: 500, minHeight: 260)
                    .accessibilityLabel("Local notes draft")
            case .speaker:
                TextField("Speaker name for this segment", text: $editor.text)
                Text("Clear the name to remove your label.").foregroundStyle(.secondary)
            }
            Text("Saved on this Mac only. Your meeting in Spaces stays unchanged.")
                .font(.callout).foregroundStyle(.secondary)
            if let error = editor.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save locally", action: save).keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(minWidth: 360)
        .padding(24)
        .interactiveDismissDisabled()
    }
}

private struct MeetingLibraryView: View {
    @ObservedObject var model: LibraryModel
    var setAppearance: (NSAppearance?) -> Void = { _ in }
    @AppStorage("meetings.appearance") private var appearance = LibraryAppearance.system
    @AppStorage("meetings.accent") private var accent = LibraryAccent.system
    @AppStorage("meetings.textSize") private var textSize = LibraryTextSize.standard
    @AppStorage("meetings.compact") private var compact = false
    @AppStorage("meetings.motion") private var motion = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animation: Animation? {
        motion && !reduceMotion ? .easeInOut(duration: 0.19) : nil
    }

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 225, idealWidth: 260, maxWidth: 300)
            detail.frame(minWidth: 510, maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(accent.color)
        .sheet(item: $model.editor) { editor in
            LibraryEditorSheet(editor: editor, save: { model.saveEdits(editor) }, cancel: { model.editor = nil })
        }
        .alert("Meeting library", isPresented: Binding(
            get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } }
        )) { Button("OK") { model.saveError = nil } } message: { Text(model.saveError ?? "") }
        .onChange(of: appearance, initial: true) { _, value in setAppearance(value.windowAppearance) }
    }

    private var sidebar: some View {
        let filtered = model.visibleEntries
        let months = Dictionary(grouping: filtered) { String($0.meeting.date.prefix(7)) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Meetings").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.reload() } label: {
                    Label("Refresh meetings", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Refresh meetings")
                displayMenu
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            sidebarControls
            if model.searching {
                ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                Text(model.directoryError ?? (model.entries.isEmpty ? "No meetings saved on this Mac." : "No matching meetings."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
            } else {
                List(selection: $model.selection) {
                    ForEach(months.keys.sorted(by: >), id: \.self) { key in
                        if let entries = months[key], let first = entries.first {
                            Section(LibraryDate.format(first.meeting.date, as: LibraryDate.month)) {
                                ForEach(entries) { entry in
                                    meetingRow(entry)
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            if let spaces = model.spaces {
                Divider()
                Link(destination: spaces) {
                    Label("Meetings in Spaces", systemImage: "arrow.up.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(accent.color)
                .padding(14)
            }
        }
        .background(.regularMaterial)
    }

    private var sidebarControls: some View {
        let folders = Set(model.entries.map { $0.workspace.folder }.filter { !$0.isEmpty }).sorted()
        let tags = Set(model.entries.flatMap { $0.workspace.tags }).sorted()
        return VStack(spacing: 10) {
            Button {
                MeetingToolsWindow.shared.open(cache: model.cache, meetingID: model.selection)
            } label: {
                Label("Meeting tools", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("k", modifiers: .command)
            Picker("Show meetings", selection: $model.scope) {
                Text("All meetings").tag(LibraryScope.all)
                Label("Favorites", systemImage: "star").tag(LibraryScope.favorites)
                Label("Local drafts", systemImage: "square.and.pencil").tag(LibraryScope.drafts)
                if !folders.isEmpty {
                    Divider()
                    ForEach(folders, id: \.self) { name in
                        Label(name, systemImage: "folder").tag(LibraryScope.folder(name))
                    }
                }
                if !tags.isEmpty {
                    Divider()
                    ForEach(tags, id: \.self) { name in
                        Label(name, systemImage: "number").tag(LibraryScope.tag(name))
                    }
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var displayMenu: some View {
        Menu {
            Picker("Appearance", selection: $appearance) {
                ForEach(LibraryAppearance.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            Picker("Accent color", selection: $accent) {
                ForEach(LibraryAccent.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            Picker("Reading size", selection: $textSize) {
                ForEach(LibraryTextSize.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            Divider()
            Toggle("Compact layout", isOn: $compact)
            Toggle("Animate transitions", isOn: $motion)
                .disabled(reduceMotion)
        } label: {
            Label("Display settings", systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Display settings")
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search notes and transcripts", text: $model.search)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search meetings")
                .onExitCommand { model.search = "" }
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func meetingRow(_ entry: LibraryEntry) -> some View {
        HStack(spacing: 9) {
            Image(systemName: entry.audio.isEmpty ? "doc.text" : "waveform")
                .font(.system(size: 13))
                .frame(width: 17)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.meeting.title).font(.body.weight(.medium)).lineLimit(1)
                Text(LibraryDate.format(entry.meeting.date, as: LibraryDate.day))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 1)
            if entry.workspace.favorite {
                Image(systemName: "star.fill").accessibilityLabel("Favorite")
            }
        }
        .padding(.vertical, compact ? 1 : 5)
        .contextMenu {
            Button(entry.workspace.favorite ? "Remove favorite" : "Add favorite") { model.toggleFavorite(entry) }
            Button("Edit folder and tags…") { model.editor = LibraryEditor(entry: entry, mode: .organize) }
        }
        .tag(entry.id)
    }

    @ViewBuilder private var detail: some View {
        if let entry = model.selected {
            VStack(spacing: 0) {
                meetingHeader(entry)
                MeetingReadingPane(model: model, entry: entry, document: $model.document,
                                   accent: accent.color, textSize: textSize, animation: animation)
                    .id(entry.id)
                MeetingPlaybackBar(model: model, entry: entry, accent: accent.color, animation: animation)
            }
        } else {
            ContentUnavailableView("Select a meeting", systemImage: "text.bubble")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func meetingHeader(_ entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.meeting.displayDate)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(entry.meeting.title)
                        .font(.system(size: 27, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button { model.toggleFavorite(entry) } label: {
                    Image(systemName: entry.workspace.favorite ? "star.fill" : "star")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(entry.workspace.favorite ? "Remove favorite" : "Add favorite")
                .help(entry.workspace.favorite ? "Remove favorite" : "Add favorite")
                Menu {
                    Button(entry.workspace.draft == nil ? "Create local draft…" : "Edit local draft…") {
                        model.editor = LibraryEditor(entry: entry, mode: .draft,
                                                    text: entry.workspace.draft ?? model.notes ?? "")
                    }
                    Button("Edit folder and tags…") { model.editor = LibraryEditor(entry: entry, mode: .organize) }
                } label: {
                    Label("Manage meeting", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage meeting")
                if let page = entry.page {
                    Link(destination: page) {
                        Label("Open in Spaces", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(accent.color)
                    .fixedSize()
                }
            }

            if !compact && (!entry.workspace.folder.isEmpty || !entry.workspace.tags.isEmpty) {
                Text(([entry.workspace.folder] + entry.workspace.tags.map { "#" + $0 })
                    .filter { !$0.isEmpty }.joined(separator: "   "))
                    .lineLimit(1).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if entry.captureEndedWithError {
                Label("Capture ended early. This meeting shows the audio that was saved.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, compact ? 10 : 22)
        .padding(.bottom, compact ? 8 : 16)
    }
}

private struct MeetingReadingPane: View {
    @ObservedObject var model: LibraryModel
    let entry: LibraryEntry
    @AppStorage("meetings.followPlayback") private var follow = true
    let document: Binding<LibraryDocument>
    let accent: Color
    let textSize: LibraryTextSize
    let animation: Animation?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(LibraryDocument.allCases, id: \.self) { option in
                    if option != .draft || entry.workspace.draft != nil { documentButton(option) }
                }
                Spacer(minLength: 0)
                if document.wrappedValue == .transcript && model.duration > 0 {
                    Toggle("Follow", isOn: $follow).toggleStyle(.button)
                        .help("Scroll to the current sentence during playback")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Meeting document")
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            Divider()

            ZStack(alignment: .topLeading) {
                selectedContent
                    .id(document.wrappedValue)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func documentButton(_ option: LibraryDocument) -> some View {
        let selected = document.wrappedValue == option
        return Button {
            guard !selected else { return }
            withAnimation(animation) { document.wrappedValue = option }
        } label: {
            Label(option.rawValue, systemImage: option.icon)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.primary : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var selectedContent: some View {
        switch document.wrappedValue {
        case .notes: notesContent
        case .transcript: transcriptContent
        case .draft:
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Local draft", systemImage: "internaldrive").foregroundStyle(.secondary)
                        Spacer()
                        if let page = entry.page, let draft = entry.workspace.draft, !draft.isEmpty {
                            Button("Copy & open Spaces") { model.copyDraft(draft, open: page) }
                                .help("Copy this draft and open the published meeting. Review and paste your changes there to preserve edits made in Spaces.")
                        }
                        Button("Edit draft…") {
                            model.editor = LibraryEditor(entry: entry, mode: .draft, text: entry.workspace.draft ?? "")
                        }
                    }
                    Text(entry.workspace.draft ?? "").font(.system(size: textSize.points))
                        .lineSpacing(4).textSelection(.enabled)
                }
                .frame(maxWidth: 720, alignment: .leading).padding(24)
            }
        }
    }

    @ViewBuilder private var notesContent: some View {
        if let notes = model.notes {
            let lines = notes.split(whereSeparator: \.isNewline)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(lines.indices, id: \.self) { index in
                            noteLine(lines[index])
                                .background(model.hit == .notes(index) ? accent.opacity(0.13) : .clear)
                                .id(index)
                        }
                    }
                    .font(.system(size: textSize.points))
                    .textSelection(.enabled)
                    .lineSpacing(4)
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .accessibilityLabel("Meeting notes")
                .onChange(of: model.hit, initial: true) { _, match in
                    if case .notes(let index) = match { proxy.scrollTo(index, anchor: .center) }
                }
            }
        } else {
            emptyDocument("No local notes", icon: "doc.text", guidance: entry.page != nil ? "Read the latest notes in Spaces." : nil)
        }
    }

    @ViewBuilder private func noteLine(_ line: Substring) -> some View {
        if line.hasPrefix("## ") {
            noteText(line.dropFirst(3))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 7)
        } else if line.hasPrefix("### ") {
            noteText(line.dropFirst(4))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 2)
        } else if line.hasPrefix("- ") {
            let task = line.hasPrefix("- [ ] ")
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(task ? "☐" : "•")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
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

    @ViewBuilder private var transcriptContent: some View {
        if let source = model.source, !source.segments.isEmpty {
            let active = model.activeIndex
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(source.segments.indices, id: \.self) { index in
                            segmentRow(source, index: index, active: index == active)
                                .id(index)
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .accessibilityLabel("Meeting transcript")
                .onAppear { model.identifyTracks() }
                .onChange(of: source.revision) { _, _ in model.identifyTracks() }
                .onChange(of: model.hit, initial: true) { _, match in
                    if case .transcript(let index) = match { proxy.scrollTo(index, anchor: .center) }
                }
                .onChange(of: model.jumpIndex, initial: true) { _, index in
                    if let index { proxy.scrollTo(index, anchor: .center) }
                }
                .onChange(of: follow ? active : nil, initial: true) { _, index in
                    guard let index, model.playing || model.hit == nil else { return }
                    withAnimation(animation) { proxy.scrollTo(index, anchor: .center) }
                }
            }
        } else {
            emptyDocument("No local transcript", icon: "text.alignleft", guidance: entry.page != nil ? "Read the transcript in Spaces." : nil)
        }
    }

    private func segmentRow(_ source: LibraryTranscript, index: Int, active: Bool) -> some View {
        let segment = source.segments[index]
        let speaker = source.speaker(at: index, workspace: entry.workspace)
        let canSeek = segment.start.map { $0 >= 0 && $0 < model.duration } ?? false
        let matched = model.hit == .transcript(index) || model.jumpIndex == index
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let start = segment.start {
                Button(timeLabel(start)) { model.seek(to: start) }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(canSeek ? accent : .secondary)
                    .frame(minWidth: 54, alignment: .leading)
                    .disabled(!canSeek)
                    .accessibilityLabel(canSeek ? "Jump to " + timeLabel(start) : timeLabel(start))
            }
            VStack(alignment: .leading, spacing: 3) {
                if let speaker {
                    Text(speaker).font(.callout.bold()).foregroundStyle(accent)
                } else if let label = model.sourceLabels[index] {
                    Label(label, systemImage: label == "Microphone" ? "mic" : "desktopcomputer")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .help("Estimated source from recorded audio levels. Use the person button to name the speaker.")
                }
                Text(segment.text)
                    .font(.system(size: textSize.points))
                    .lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if canSeek, let start = segment.start { model.seek(to: start) }
            }
            if let revision = source.revision {
                Button {
                    model.editor = LibraryEditor(entry: entry, mode: .speaker(revision, index), text: speaker ?? "")
                } label: {
                    Image(systemName: speaker == nil ? "person.badge.plus" : "person.crop.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Label speaker for this segment")
                .help("Label speaker for this segment")
            }
        }
        .padding(10)
        .background(active ? accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(matched ? accent : .clear))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func emptyDocument(_ title: String, icon: String, guidance: String?) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let guidance { Text(guidance) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MeetingPlaybackBar: View {
    @ObservedObject var model: LibraryModel
    let entry: LibraryEntry
    let accent: Color
    let animation: Animation?
    private let clock = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                if model.duration > 0 {
                    playButton
                    playbackMenu
                    VStack(alignment: .leading, spacing: 4) {
                        trackLabel
                        Slider(value: Binding(get: { model.position }, set: { model.seek(to: $0) }), in: 0...model.duration)
                            .accessibilityLabel("Playback position")
                            .accessibilityValue("\(timeLabel(model.position)) of \(timeLabel(model.duration))")
                    }
                    Text("\(timeLabel(model.position)) / \(timeLabel(model.duration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                } else {
                    Label(model.playbackError ?? (entry.page == nil ? "No recording is available on this Mac." : "Any recording for this meeting is available in Spaces."),
                          systemImage: "waveform")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if entry.audio.count > 1 { trackLabel }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            if model.duration > 0, let error = model.playbackError {
                Text(error).font(.callout).foregroundStyle(.secondary)
                    .padding(.bottom, 12)
            }
        }
        .background(.bar)
        .onReceive(clock) { _ in model.updatePlayback() }
    }

    private var playbackMenu: some View {
        Menu {
            Button("Back 15 seconds") { model.seek(to: model.position - 15) }
            Button("Forward 15 seconds") { model.seek(to: model.position + 15) }
            Picker("Playback speed", selection: $model.playbackRate) {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                    Text(rate.formatted() + "×").tag(rate)
                }
            }
            if !entry.bookmarks.isEmpty {
                Divider()
                ForEach(entry.bookmarks.indices, id: \.self) { index in
                    let bookmark = entry.bookmarks[index]
                    Button(timeLabel(bookmark.seconds) + "   " + bookmark.title) {
                        model.seek(to: bookmark.seconds)
                    }
                    .disabled(bookmark.seconds < 0 || bookmark.seconds >= model.duration)
                }
            }
        } label: {
            Label(model.playbackRate.formatted() + "×", systemImage: entry.bookmarks.isEmpty ? "speedometer" : "bookmark.fill")
        }
        .fixedSize()
        .help("Playback speed, skip and bookmarks")
    }

    private var playButton: some View {
        Button { withAnimation(animation) { model.togglePlayback() } } label: {
            Image(systemName: model.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(animation == nil ? .identity : .symbolEffect(.replace))
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.15), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.playing ? "Pause recording" : "Play recording")
        .help(model.playing ? "Pause recording" : "Play recording")
    }

    @ViewBuilder private var trackLabel: some View {
        if entry.audio.count > 1 {
            Picker("Audio track", selection: Binding(get: { model.track }, set: { model.loadAudio($0) })) {
                ForEach(entry.audio) { file in Text(file.title).tag(Optional(file.url)) }
            }
            .labelsHidden()
            .fixedSize()
        } else {
            Text(entry.audio.first?.title ?? "Recording")
                .font(.caption.weight(.semibold))
        }
    }
}

final class MeetingLibraryWindow: NSWindowController, NSWindowDelegate {
    private let model: LibraryModel

    init(cache: URL) {
        let model = LibraryModel(cache: cache)
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 690),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Meetings"
        window.contentMinSize = NSSize(width: 750, height: 430)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MeetingLibraryView(model: model) { [weak window] appearance in
            window?.appearance = appearance
        })
        window.center()
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(showSource(_:)),
                                               name: .init("ShowMeetingSource"), object: nil)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func showSource(_ event: Notification) {
        guard let id = event.object as? String else { return }
        model.openSource(id, seconds: event.userInfo?["seconds"] as? Double)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func open(meetingID: String? = nil) {
        model.reload(select: meetingID)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.pause()
        model.stopIdentifying()
    }
}
