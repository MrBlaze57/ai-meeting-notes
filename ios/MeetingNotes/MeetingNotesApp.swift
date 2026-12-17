import SwiftUI
import UniformTypeIdentifiers

@main
struct MeetingNotesApp: App {
    init() {
        WatchReceiver.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            MeetingsView()
                .tint(.indigo)
        }
    }
}

@MainActor
private struct MeetingsView: View {
    @AppStorage("meeting-notes.meetings-url") private var meetingsLink = ""
    @Environment(\.scenePhase) private var phase
    @State private var library = PhoneLibrary.shared
    @State private var capture = PhoneCapture.shared
    @State private var showMac = false
    @State private var query = ""
    @State private var path = [UUID]()
    @State private var showTasks = false
    @State private var showLink = false
    @State private var showCapture = false
    @State private var pickedMeeting: PhoneMeeting?
    @State private var importKind = PhoneImport.transcript
    @State private var showPicker = false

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
            .refreshable { await library.syncNow(includePublished: true) }
            .navigationTitle("Meetings")
            .searchable(text: $query, prompt: "Title, notes, or transcript")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Connections", systemImage: "slider.horizontal.3") {
                        Button("Mac transfer", systemImage: "laptopcomputer") { showMac = true }
                        Button("Spaces link", systemImage: "link") { showLink = true }
                    }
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
        .safeAreaInset(edge: .top) {
            if let item = capture.active, !showCapture {
                HStack {
                    Button("Recording", systemImage: "record.circle.fill") { showCapture = true }
                    Spacer()
                    Button("Stop and save", systemImage: "stop.fill") { capture.stop(item.id) }
                        .buttonStyle(.borderedProminent)
                }
                .tint(.red)
                .padding()
                .background(.bar)
            }
        }
        .task {
            await library.load()
            await capture.clearOrphanedActivities()
            library.synchronize()
        }
        .task(id: phase) {
            guard phase == .active else { return }
            if library.loaded { library.synchronize() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if capture.active == nil { await library.syncNow() }
            }
        }
        .onChange(of: capture.requested, initial: true) { _, requested in
            if requested {
                capture.requested = false
                showCapture = true
            }
        }
        .onChange(of: capture.completed) { _, id in
            if showCapture {
                if id != nil { showCapture = false }
            } else if let id {
                path.append(id)
                capture.completed = nil
            }
        }
        .sheet(isPresented: $showLink) { MeetingsLinkEditor(savedLink: $meetingsLink) }
        .sheet(isPresented: $showMac) { MacSettings(library: library) }
        .fullScreenCover(isPresented: $showCapture, onDismiss: {
            if let id = capture.completed {
                path.append(id)
                capture.completed = nil
            }
        }) {
            CaptureView(capture: capture, destination: library.destination)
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
                if capture.active != nil { showCapture = true } else { capture.requestPresentation() }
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
            Button {
                showMac = true
            } label: {
                HStack {
                    Label("Mac transfer", systemImage: "laptopcomputer")
                    Spacer()
                    if library.syncing != nil {
                        ProgressView()
                    } else if !library.issues.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if library.destination == nil {
                        Text("Set up").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if let destination = library.destination {
                NavigationLink {
                    PublishedHistoryView(destination: destination)
                } label: {
                    Label("Published meetings", systemImage: "checkmark.icloud")
                }
            }
            if let url = MeetingContent.spacesPage(from: meetingsLink) {
                Link(destination: url) { Label("Meetings in Spaces", systemImage: "arrow.up.right.square") }
            } else {
                Button("Connect a Spaces link", systemImage: "link") { showLink = true }
            }
        } footer: {
            Text(library.destination == nil
                 ? "Files stay on this iPhone until you share them or set up Mac transfer."
                 : "Pull down to check Mac transfers. Open Spaces for published meetings and later edits.")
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
                } else if let delivery = item.delivery {
                    Label(delivery.status, systemImage: delivery.isPublished ? "checkmark.icloud" : "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(delivery.isPublished ? Color.green : .secondary)
                }
            }
        } icon: {
            Image(systemName: item.audioExtension == nil ? "doc.text" : "waveform")
                .foregroundStyle(.indigo)
        }
        .padding(.vertical, 4)
    }
}
