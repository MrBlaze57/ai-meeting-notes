import AppKit
import AVFoundation
import Combine

enum LibraryDocument: String, CaseIterable {
    case notes = "Notes"
    case transcript = "Transcript"
    case insights = "Insights"
    case draft = "Draft"

    var icon: String {
        switch self {
        case .notes: "doc.text"
        case .transcript: "text.alignleft"
        case .insights: "sparkles"
        case .draft: "square.and.pencil"
        }
    }
}

final class LibraryEditor: ObservableObject, Identifiable {
    enum Mode {
        case organize, draft, followUp(String?), speaker(String, Int)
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
        case .followUp(let revision):
            updated.followUp = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            updated.followUpRevision = updated.followUp == nil ? nil : revision
        case .speaker(let revision, let index):
            updated.label(text, revision: revision, index: index)
        }
        return updated
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var directoryError: String?
    @Published private(set) var spaces: URL?
    @Published var search = "" { didSet { searchLibrary() } }
    @Published var scope: LibraryScope = .all
    @Published private(set) var hits: [String: LibraryHit] = [:]
    @Published private(set) var searching = false
    @Published var editor: LibraryEditor?
    @Published var export: LibraryExport?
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

    let tools: ToolModel

    init(cache: URL, tools: ToolModel) {
        self.cache = cache
        self.tools = tools
        tools.showSource = { [weak self] id, seconds, segment in
            self?.openSource(id, seconds: seconds, segment: segment)
        }
        tools.reloadLibrary = { [weak self] in self?.reload() }
        tools.reloadLabels = { [weak self] in self?.refreshSpeakerNames() }
    }

    private func refreshSpeakerNames() {
        guard let updated = selected?.readTranscript(), updated.revision == source?.revision else { return }
        objectWillChange.send()
        source = updated
        if !query.isEmpty { searchLibrary() }
    }

    var review: ReviewPreview? {
        ReviewPreview(row: tools.selectedRow, result: tools.insights, transcriptRevision: source?.revision)
    }
    var displayedNotes: String? { review?.body ?? notes }

    func startExport(_ entry: LibraryEntry) {
        export = LibraryExport(title: entry.meeting.title, date: entry.meeting.date, notes: displayedNotes,
                               transcript: source, workspace: entry.workspace)
    }

    var selected: LibraryEntry? { entries.first { $0.id == selection } }

    /// The window controller is reused after Back. Release both the audio file
    /// handle (needed for locking the vault) and private reading state on close.
    func clearForClose() {
        stopIdentifying()
        search = ""
        scope = .all
        editor = nil
        export = nil
        saveError = nil
        spaces = nil
        directoryError = nil
        entries = []
        selection = nil
        document = .notes
        loadAudio(nil)
        tools.clearForClose()
    }

    func loadSettings() {
        spaces = spacesPageURL(readLibraryJSON(LibrarySettings.self, at: cache.appendingPathComponent("settings.json"))?.meetings_page_url)
    }

    func reload(select id: String? = nil) {
        loadSettings()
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
        tools.select(entry?.id)
        tools.clearInsights()
        if source?.revision != nil, tools.page == .library { tools.refreshInsights() }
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

    func canPlay(_ index: Int) -> Bool {
        guard transcript.indices.contains(index), let start = transcript[index].start else { return false }
        return start.isFinite && start >= 0 && start < duration
    }

    func followEvidence(_ index: Int, play: Bool) {
        guard transcript.indices.contains(index) else {
            saveError = "The source changed. Refresh the meeting before opening this passage."
            return
        }
        document = .transcript
        if canPlay(index), let seconds = transcript[index].start {
            seek(to: seconds)
            if play && !playing { togglePlayback() }
        } else { pause() }
        jumpIndex = index
    }

    func openSource(_ id: String, seconds: Double?, segment: Int? = nil) {
        reload(select: id)
        guard selection == id else {
            saveError = "This meeting is unavailable on this Mac."
            return
        }
        if let segment, transcript.indices.contains(segment) {
            followEvidence(segment, play: false)
            return
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else {
            document = notes == nil && !transcript.isEmpty ? .transcript : .notes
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
