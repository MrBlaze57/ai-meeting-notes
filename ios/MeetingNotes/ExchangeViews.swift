import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MacSettings: View {
    let library: PhoneLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var connecting = false
    @State private var disconnecting = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let destination = library.destination {
                        Label(destination.name, systemImage: "folder.fill")
                            .foregroundStyle(.indigo)
                        Toggle("Send new recordings after Stop", isOn: preference(\.automatic))
                        if destination.automatic {
                            Toggle("Include new Watch arrivals", isOn: preference(\.includeWatch))
                        }
                        Toggle("Review before publishing", isOn: preference(\.review))
                    } else {
                        Button("Choose private folder", systemImage: "folder.badge.plus") { choosing = true }
                    }
                } header: {
                    Text("Mac connection")
                } footer: {
                    Text("Choose the same private folder on this iPhone and your Mac, such as a dedicated folder in iCloud Drive. Your file provider can sync audio, title, date, returned notes and transcripts. Anyone with folder access can read them. Phone notes stay private unless you explicitly include them.")
                }
                .disabled(connecting || library.syncing != nil)

                if let destination = library.destination {
                    Section {
                        Button {
                            library.synchronize(includePublished: true)
                        } label: {
                            HStack {
                                Label("Sync now", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if library.syncing != nil { ProgressView() }
                            }
                        }
                        .disabled(library.syncing != nil)
                        if let check = library.lastCheck {
                            LabeledContent("Last check") { Text(check, style: .relative) }
                        }
                        let items = library.meetings.filter {
                            $0.delivery?.destination == destination.id && ($0.delivery?.isPublished != true || library.issues[$0.id] != nil)
                        }
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(library.issues[item.id] ?? item.delivery?.status ?? "")
                                    .font(.caption)
                                    .foregroundStyle(library.issues[item.id] == nil ? Color.secondary : .orange)
                            }
                        }
                    } header: {
                        Text("Transfers")
                    } footer: {
                        Text("Your Mac may send content to Codex and publish to Spaces automatically if enabled there. Review holds publication for your approval. Open this app to retry queued transfers when the folder is available.")
                    }
                    Button("Disconnect folder", role: .destructive) { disconnecting = true }
                        .disabled(library.syncing != nil)
                }
                if connecting { ProgressView("Connecting…") }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle("Mac transfer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(connecting)
                }
            }
            .interactiveDismissDisabled(connecting)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                connecting = true
                Task {
                    defer { connecting = false }
                    do {
                        try await library.select(result.get())
                        problem = nil
                    } catch { problem = error.localizedDescription }
                }
            }
            .confirmationDialog("Stop using this folder?", isPresented: $disconnecting, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    do { try library.configure(nil) } catch { problem = error.localizedDescription }
                }
            } message: {
                Text("Copies already in the folder or on the Mac remain there. Existing transfers pause until you reconnect and send each meeting again.")
            }
        }
    }

    private func preference(_ key: WritableKeyPath<MacDestination, Bool>) -> Binding<Bool> {
        Binding(
            get: { library.destination?[keyPath: key] ?? false },
            set: { value in
                guard var destination = library.destination else { return }
                destination[keyPath: key] = value
                if !destination.automatic { destination.includeWatch = false }
                do { try library.configure(destination) } catch { problem = error.localizedDescription }
            }
        )
    }
}

@MainActor
struct SendToMac: View {
    let item: PhoneMeeting
    let library: PhoneLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var includeNotes = false
    @State private var review = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(item.title, systemImage: "waveform")
                    if !item.notes.isEmpty {
                        Toggle("Include my notes", isOn: $includeNotes)
                    }
                    Toggle("Review before publishing", isOn: $review)
                } footer: {
                    Text("Audio, title and date are copied to \(library.destination?.name ?? "the selected folder"). Anyone with folder access can read the files. The Mac may process and publish to Spaces automatically if review is off. Changes made on this iPhone after sending stay local.")
                }
                if item.delivery != nil {
                    Text("A previous request may still be on your Mac. Check it first to avoid publishing a duplicate.")
                        .foregroundStyle(.orange)
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle("Send to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { review = library.destination?.review ?? false }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        do {
                            try library.queue(item.id, includeNotes: includeNotes, review: review)
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
        }
    }
}

/// Read-only snapshot of links opted into on the Mac. No history is retained on
/// disk here. Opening a link always uses the user's own Spaces account.
@MainActor
struct PublishedHistoryView: View {
    let destination: MacDestination
    @State private var meetings: [PublishedMeeting]?
    @State private var filter = ""
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        List {
            if loading {
                ProgressView("Checking Mac…")
            } else if let problem {
                Text(problem).foregroundStyle(.secondary)
                Button("Try again") { Task { await reload() } }
            } else if let meetings {
                let visible = meetings.filter {
                    filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.date.contains(filter)
                }
                if visible.isEmpty {
                    if filter.isEmpty {
                        ContentUnavailableView("No published meetings", systemImage: "checkmark.icloud")
                    } else { ContentUnavailableView.search(text: filter) }
                }
                Section {
                    ForEach(visible) { meeting in
                        if let page = meeting.page {
                            Link(destination: page) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(verbatim: meeting.title).foregroundStyle(.primary).lineLimit(3)
                                        Text(verbatim: meeting.date).foregroundStyle(.secondary).font(.subheadline)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right.square")
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Up to 1,000 recent meeting links shared by your Mac. Open a page to see the current version in Spaces.")
                }
            } else {
                ContentUnavailableView("No shared history", systemImage: "laptopcomputer",
                    description: Text("Enable sharing of published meeting titles and links on your Mac, then pull down to refresh."))
            }
        }
        .navigationTitle("Published meetings")
        .searchable(text: $filter, prompt: "Meeting title or date")
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let source = destination
            meetings = try await Task.detached(priority: .utility) {
                try source.access { try MacExchange(folder: $0).published() }
            }.value
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
