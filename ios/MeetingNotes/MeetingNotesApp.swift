import SwiftUI
import UniformTypeIdentifiers

@main
struct MeetingNotesApp: App {
    var body: some Scene {
        WindowGroup {
            MeetingsView()
                .tint(.indigo)
        }
    }
}

@MainActor
@Observable
final class PhoneLibrary {
    let archive = PhoneArchive()
    private(set) var meetings = [PhoneMeeting]()
    private(set) var busy = false
    private(set) var loaded = false
    var error: String?

    func load() async {
        guard !loaded, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let archive = archive
            let result = try await Task.detached { try archive.readAll() }.value
            meetings = result.meetings
            loaded = true
            if result.failures > 0 {
                error = "Couldn’t load \(result.failures) saved meeting(s). Their files are still on this iPhone."
            }
        } catch { self.error = error.localizedDescription }
    }

    func show(_ item: PhoneMeeting) {
        if let index = meetings.firstIndex(where: { $0.id == item.id }) {
            meetings[index] = item
        } else {
            meetings.insert(item, at: 0)
        }
        meetings.sort { $0.date > $1.date }
    }

    func save(_ item: PhoneMeeting) throws {
        try archive.save(item)
        show(item)
    }

    func remove(_ id: UUID) throws {
        try archive.remove(id)
        meetings.removeAll { $0.id == id }
    }

    func importFile(_ source: URL, kind: PhoneImport, into item: PhoneMeeting?) async -> UUID? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        do {
            let archive = archive
            let saved = try await Task.detached(priority: .userInitiated) {
                try archive.importing(kind, source: source, attachingTo: item)
            }.value
            show(saved)
            return saved.id
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}

@MainActor
private struct MeetingsView: View {
    @AppStorage("meeting-notes.meetings-url") private var meetingsLink = ""
    @State private var library = PhoneLibrary()
    @State private var query = ""
    @State private var path = [UUID]()
    @State private var showTasks = false
    @State private var showLink = false
    @State private var showCapture = false
    @State private var pickedMeeting: PhoneMeeting?
    @State private var importKind = PhoneImport.transcript
    @State private var showPicker = false
    @State private var selectedAfterCapture: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.isEmpty { quickActions }
                Section("On this iPhone") {
                    let matches = library.meetings.filter { $0.matches(query) }
                    if matches.isEmpty && !library.busy {
                        if !library.loaded {
                            Button("Reload library") { Task { await library.load() } }
                        } else if query.isEmpty {
                            ContentUnavailableView("No local meetings", systemImage: "waveform",
                                description: Text("Record in person or import notes, a transcript, or a Voice Memo from Files."))
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                    ForEach(matches) { item in
                        NavigationLink(value: item.id) { MeetingRow(item: item) }
                    }
                }
            }
            .navigationTitle("Meetings")
            .searchable(text: $query, prompt: "Title, notes, or transcript")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Spaces link", systemImage: "link") { showLink = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Import", systemImage: "square.and.arrow.down") {
                        ForEach(PhoneImport.allCases) { kind in
                            Button(kind.rawValue) { chooseFile(kind, nil) }
                        }
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let item = library.meetings.first(where: { $0.id == id }) {
                    MeetingDetail(item: item, library: library, chooseFile: chooseFile)
                }
            }
            .navigationDestination(isPresented: $showTasks) {
                TasksView(library: library)
            }
        }
        .disabled(library.busy)
        .overlay {
            if library.busy {
                ProgressView("Opening…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .task { await library.load() }
        .sheet(isPresented: $showLink) { MeetingsLinkEditor(savedLink: $meetingsLink) }
        .fullScreenCover(isPresented: $showCapture, onDismiss: {
            if let id = selectedAfterCapture {
                path.append(id)
                selectedAfterCapture = nil
            }
        }) {
            CaptureView(archive: library.archive) { item in
                library.show(item)
                selectedAfterCapture = item.id
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: pickerTypes) { result in
            do {
                let source = try result.get()
                let target = pickedMeeting
                let kind = importKind
                Task {
                    if let id = await library.importFile(source, kind: kind, into: target), target == nil {
                        path.append(id)
                    }
                }
            } catch {
                library.error = error.localizedDescription
            }
        }
        .alert("Meeting library", isPresented: Binding(
            get: { library.error != nil }, set: { if !$0 { library.error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.error ?? "") }
    }

    private var quickActions: some View {
        Section {
            Button {
                showCapture = true
            } label: {
                Label("Record in person", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                    .font(.headline)
                    .padding(.vertical, 5)
            }
            Button {
                showTasks = true
            } label: {
                Label("Action items", systemImage: "checklist")
                    .badge(library.meetings.reduce(0) { $0 + $1.actions.filter { !$0.complete }.count })
            }
            if let url = MeetingContent.spacesPage(from: meetingsLink) {
                Link(destination: url) { Label("Meetings in Spaces", systemImage: "arrow.up.right.square") }
            } else {
                Button("Connect a Spaces link", systemImage: "link") { showLink = true }
            }
        } footer: {
            Text("Files stay on your iPhone until you share them. Open Spaces to see published meetings.")
        }
    }

    private var pickerTypes: [UTType] {
        importKind.extensions.compactMap { UTType(filenameExtension: $0) }
    }

    private func chooseFile(_ kind: PhoneImport, _ item: PhoneMeeting?) {
        pickedMeeting = item
        importKind = kind
        showPicker = true
    }
}

private struct MeetingRow: View {
    let item: PhoneMeeting
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.headline).lineLimit(2)
                Text(item.date, format: .dateTime.month().day().year().hour().minute())
                    .font(.subheadline).foregroundStyle(.secondary)
                if item.capture == .interrupted {
                    Text("Recording interrupted").font(.caption).foregroundStyle(.orange)
                }
            }
        } icon: {
            Image(systemName: item.audioExtension == nil ? "doc.text" : "waveform")
                .foregroundStyle(.indigo)
        }
        .padding(.vertical, 4)
    }
}
