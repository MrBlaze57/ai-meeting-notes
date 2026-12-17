import AppKit
import SwiftUI

struct LibraryTasks: View {
    @ObservedObject var tools: ToolModel

    private var tasks: [TaskRow] {
        tools.actions.filter { tools.overdueOnly ? $0.overdue : tools.includeDone || !$0.done }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tasks.count == 1 ? "1 task" : "\(tasks.count) tasks").font(.title2.bold())
                Spacer()
                Toggle("Overdue only", isOn: $tools.overdueOnly)
                Toggle("Show completed", isOn: $tools.includeDone).disabled(tools.overdueOnly)
            }
            Text("Priority and completion stay on this Mac. Click a meeting to check the source.")
                .foregroundStyle(.secondary)
            if tasks.isEmpty {
                ContentUnavailableView(tools.data == nil ? "Loading actions…" : "No matching tasks", systemImage: "checklist")
            } else {
                List(tasks) { row in
                    HStack(alignment: .top, spacing: 12) {
                        Button { tools.update(row, done: !row.done) } label: {
                            Image(systemName: row.done ? "checkmark.circle.fill" : "circle").font(.title2)
                                .foregroundStyle(row.done ? Color.green : .secondary)
                        }.buttonStyle(.plain)
                            .accessibilityLabel((row.done ? "Reopen " : "Complete ") + row.task)
                            .disabled(tools.busy)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.task).font(.headline).strikethrough(row.done).textSelection(.enabled)
                            HStack {
                                Text(row.owner ?? "Unassigned").lineLimit(1)
                                Text(row.overdue ? "Overdue · " + row.dueLabel : row.dueLabel)
                                    .foregroundStyle(row.overdue ? Color.red : Color.secondary)
                            }.font(.callout)
                            Button(row.title + " · " + LibraryDate.format(row.date, as: LibraryDate.day)) {
                                tools.show(row.meeting, row.seconds, segment: row.segment)
                            }
                                .buttonStyle(.link).lineLimit(1)
                        }
                        Spacer()
                        Menu(row.priority) {
                            ForEach(["High", "Normal", "Low"], id: \.self) { priority in
                                Button(priority) { tools.update(row, priority: priority) }
                            }
                        }.fixedSize().disabled(tools.busy).accessibilityLabel("Priority, " + row.priority)
                        Button { Task { await tools.reminder(row) } } label: { Image(systemName: "bell.badge") }
                            .help("Add to Reminders").accessibilityLabel("Add to Reminders")
                    }.padding(.vertical, 8)
                }.listStyle(.inset)
            }
        }.padding(20)
    }
}

struct LibraryAsk: View {
    @ObservedObject var tools: ToolModel
    private var query: String { tools.question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { query.unicodeScalars.count > 1200 }
    private var readable: [SyncRow] { tools.meetings.filter(\.isReadable) }
    private var validScope: Bool {
        tools.askScope != .selected || readable.contains { $0.id == tools.askMeeting }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ask about your meetings").font(.title2.bold())
            Picker("Search in", selection: $tools.askScope) {
                ForEach(AskScope.allCases, id: \.self) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }.labelsHidden().pickerStyle(.segmented).disabled(tools.asking)
            if tools.askScope == .selected {
                Picker("Meeting", selection: $tools.askMeeting) {
                    Text("Choose a meeting").tag(String?.none)
                    ForEach(readable) { row in Text(row.title + " · " + row.date).tag(Optional(row.id)) }
                }.disabled(tools.asking)
            }
            Text(tools.askScope == .spaces
                 ? "Ask Codex to search your configured Meetings page in Spaces. Follow the links to check the sources."
                 : "Codex receives your question and selected transcript excerpts. Check the cited passages before relying on the answer.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("What did we decide? What’s still open?", text: $tools.question, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder).controlSize(.large).disabled(tools.asking)
                Button("Ask") { tools.ask() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .controlSize(.large).disabled(tools.asking || !validScope || query.isEmpty || tooLong)
            }
            if tooLong { Text("Use 1,200 characters or fewer.").foregroundStyle(.orange) }
            Divider()
            if tools.asking {
                ProgressView(tools.askScope == .spaces ? "Searching Spaces…" : "Checking transcript excerpts…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let reply = tools.reply {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(reply.answer ?? "").font(.body).lineSpacing(4).textSelection(.enabled)
                        if reply.limited == true {
                            Label("Only a selection of sources was reviewed.", systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        if let citations = reply.citations, !citations.isEmpty {
                            Text("Sources").font(.headline)
                            ForEach(Array(citations.enumerated()), id: \.offset) { _, source in
                                SourceCard(citation: source, open: { tools.show(source) })
                            }
                        }
                    }.frame(maxWidth: 780, alignment: .leading).padding(4)
                }
            } else {
                ContentUnavailableView("Start a question", systemImage: "text.bubble",
                    description: Text("Try “What commitments did we make last month?”"))
            }
        }.padding(20)
    }
}

struct SourceCard: View {
    let citation: Citation
    let open: () -> Void

    private var label: String {
        let location = sourceLabel(citation.seconds, segment: citation.segment)
        return [citation.title, citation.date, location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: open) {
                Label(label, systemImage: citation.pageURL != nil ? "arrow.up.right" : "text.quote")
                    .multilineTextAlignment(.leading)
            }.buttonStyle(.link).disabled(citation.pageURL == nil && citation.meeting == nil)
            Text(citation.quote).textSelection(.enabled).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LibrarySyncCenter: View {
    @ObservedObject var tools: ToolModel
    private var rows: [SyncRow] {
        let query = tools.syncQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return tools.meetings.filter { row in
            (!tools.needsAttention || row.needsAttention) &&
                (query.isEmpty || [row.title, row.date, row.state].contains { LibraryHit.matches($0, query) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Publication status").font(.title2.bold())
                Spacer()
                Toggle("Needs attention", isOn: $tools.needsAttention)
                Button("Import…") { tools.importMeeting() }.disabled(tools.busy)
            }
            if tools.data?.configured == false {
                Text("Configure a Meetings page in Codex before publishing.").foregroundStyle(.orange)
            }
            if let missing = tools.data?.missing, !missing.isEmpty {
                Text("Missing tools · " + missing.joined(separator: ", ")).foregroundStyle(.orange)
            }
            Text("Status reflects saved receipts. Use Check in Spaces to verify the page and attachments again.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Filter by title, date or status", text: $tools.syncQuery).textFieldStyle(.roundedBorder)
            if rows.isEmpty {
                ContentUnavailableView(tools.data == nil ? "Loading saved meetings…" : "No matching meetings", systemImage: "tray")
            } else {
                ScrollViewReader { scroll in
                    List(rows) { row in
                        syncRow(row).id(row.id)
                            .listRowBackground(row.id == tools.focusMeeting ? Color.accentColor.opacity(0.08) : Color.clear)
                    }
                    .listStyle(.inset)
                    .onChange(of: tools.focusMeeting, initial: true) { _, id in
                        if let id { scroll.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: rows.map(\.id)) { _, ids in
                        if let id = tools.focusMeeting, ids.contains(id) { scroll.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }.padding(20)
    }

    private func syncRow(_ row: SyncRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SyncIcon(row: row).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.title).font(.headline).lineLimit(2)
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([tools.cache.appendingPathComponent(row.id)])
                    } label: { Image(systemName: "folder") }.accessibilityLabel("Show saved files").help("Show saved files")
                }
                Text(row.date + " · " + row.state).foregroundStyle(.secondary)
                if let checked = row.checked, !checked.isEmpty {
                    Text("Last check · " + formattedCheck(checked)).font(.caption).foregroundStyle(.secondary)
                }
                if !row.detail.isEmpty && !row.verified && row.detail != row.checkError {
                    Text(row.detail).font(.callout).textSelection(.enabled)
                }
                if let failure = row.checkError, !failure.isEmpty {
                    Text(failure).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    if row.isReadable {
                        if row.needsReview {
                            Button("Review notes") { tools.show(row.id) }.buttonStyle(.borderedProminent)
                        } else {
                            Button("Open meeting") { tools.show(row.id) }.buttonStyle(.bordered)
                        }
                    }
                    if row.retry && !row.needsReview {
                        Button(row.partial ? "Recover…" : "Process…") { tools.retry(row) }
                            .disabled(tools.busy || (tools.data?.configured != true && row.draftOnly != true))
                    }
                    if let url = row.pageURL {
                        Link("Spaces", destination: url)
                        if !row.busy && !row.needsReview {
                            Button("Check in Spaces…") { tools.verify(row) }.disabled(tools.busy)
                        }
                    }
                }.buttonStyle(.bordered)
            }
        }.padding(.vertical, 8)
    }

    private func formattedCheck(_ raw: String) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let when = format.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        return when?.formatted(date: .abbreviated, time: .shortened) ?? raw
    }
}
