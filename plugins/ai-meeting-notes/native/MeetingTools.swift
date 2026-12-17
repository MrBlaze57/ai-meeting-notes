import AppKit
import Combine
import EventKit
import SwiftUI
import UniformTypeIdentifiers

private enum ToolPage: String, CaseIterable {
    case home = "Home", actions = "Action Items", ask = "Ask AI", calendar = "Upcoming", sync = "Sync Center"
    var icon: String {
        switch self {
        case .home: "house"
        case .actions: "checklist"
        case .ask: "sparkles"
        case .calendar: "calendar"
        case .sync: "arrow.triangle.2.circlepath"
        }
    }
}

private struct TaskRow: Decodable, Identifiable {
    let id, meeting, title, date, task, priority: String
    let owner, due: String?
    let done: Bool
    let seconds: Double?
    var overdue: Bool {
        guard let due, !done else { return false }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: due).map { $0 < Calendar.current.startOfDay(for: Date()) } ?? false
    }
}

private struct SyncRow: Decodable, Identifiable {
    let meeting, title, date, state, detail: String
    let verified, busy, retry, partial: Bool
    let decisions, questions: [String]?
    var id: String { meeting }
}

private struct Citation: Decodable {
    let meeting, title, date, quote: String
    let seconds: Double?
}

private struct ToolResult: Decodable {
    let actions: [TaskRow]?
    let meetings: [SyncRow]?
    let missing: [String]?
    let configured: Bool?
    let answer, error: String?
    let citations: [Citation]?
    let limited: Bool?
}

@MainActor
final class MeetingToolsWindow {
    static let shared = MeetingToolsWindow()
    private var window: NSWindow?
    private var model: ToolModel?

    func open(cache: URL, meetingID: String?) {
        if window == nil || model?.cache != cache {
            let state = ToolModel(cache: cache)
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 570),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            panel.title = "Meeting Tools"
            panel.contentMinSize = NSSize(width: 685, height: 415)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: ToolsView(model: state))
            panel.center()
            window = panel
            model = state
        }
        model?.select(meetingID)
        window?.makeKeyAndOrderFront(nil)
        model?.refresh()
        if let model, UserDefaults.standard.bool(forKey: "meetings.automaticReleaseChecks"),
           Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "meetings.lastReleaseCheck") > 86400 {
            Task { await model.checkRelease() }
        }
    }

    fileprivate func dismiss() { window?.orderOut(nil) }
}

@MainActor
private final class ToolModel: ObservableObject {
    let cache: URL
    let events = EKEventStore()
    @Published var page = ToolPage.home
    @Published var releaseMessage = ""
    @Published var checkingRelease = false
    @Published var data: ToolResult?
    @Published var reply: ToolResult?
    @Published var busy = false
    @Published var message = ""
    @Published var includeDone = false
    @Published var allMeetings = false
    @Published var question = ""
    @Published var upcoming: [EKEvent]?
    @Published var selected: String?
    @Published var needsAttention = false
    @Published var overdueOnly = false
    private var session = UUID()

    init(cache: URL) { self.cache = cache }

    func select(_ id: String?) {
        if selected != id {
            session = UUID()
            selected = id
            reply = nil
            question = ""
            message = ""
            allMeetings = false
        }
    }

    func refresh() { if !busy { run(["operation": "snapshot"]) } }

    func run(_ request: [String: Any]) {
        guard !busy, let input = try? JSONSerialization.data(withJSONObject: request) else { return }
        let asking = request["operation"] as? String == "ask"
        if asking { reply = nil }
        busy = true
        message = ""
        let token = session
        let home = cache.path
        let script = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("server/assistant.py")
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<ToolResult, Error> = Result {
                let process = Process()
                let output = Pipe(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = [script.path, home]
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
                process.environment = env
                process.standardInput = pipe
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                try process.run()
                try pipe.fileHandleForWriting.write(contentsOf: input)
                try pipe.fileHandleForWriting.close()
                let result = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return try JSONDecoder().decode(ToolResult.self, from: result)
            }
            DispatchQueue.main.async {
                self.busy = false
                guard token == self.session else { self.refresh(); return }
                switch outcome {
                case .success(let result):
                    if let error = result.error { self.message = error }
                    else if asking { self.reply = result }
                    else { self.data = result }
                case .failure(let error):
                    self.message = "Couldn’t load meeting tools. " + error.localizedDescription
                }
            }
        }
    }

    func update(_ row: TaskRow, done: Bool? = nil, priority: String? = nil) {
        run(["operation": "update", "meeting": row.meeting, "id": row.id,
             "done": done ?? row.done, "priority": priority ?? row.priority])
    }

    func show(_ id: String, _ seconds: Double?) {
        MeetingToolsWindow.shared.dismiss()
        NotificationCenter.default.post(name: Notification.Name("ShowMeetingSource"), object: id,
                                        userInfo: seconds.map { ["seconds": $0] })
    }

    func ask() {
        var request: [String: Any] = ["operation": "ask", "question": question]
        if !allMeetings {
            guard let selected else { return }
            request["meeting"] = selected
        }
        run(request)
    }

    func loadEvents() async {
        do {
            guard try await events.requestFullAccessToEvents() else {
                message = "Allow Calendar access in System Settings to see upcoming meetings."
                return
            }
            let start = Date()
            let filter = events.predicateForEvents(withStart: start, end: start.addingTimeInterval(7 * 86400), calendars: nil)
            upcoming = events.events(matching: filter)
                .filter { !$0.isAllDay && $0.status != .canceled }
                .sorted { $0.startDate < $1.startDate }
            message = ""
        } catch { message = error.localizedDescription }
    }

    func reminder(_ row: TaskRow) async {
        let confirm = NSAlert()
        confirm.messageText = "Add to your default Reminders list?"
        confirm.informativeText = row.task + "\n\nThis creates a separate reminder. Its completion won’t sync back."
        let alarm = NSButton(checkboxWithTitle: "Notify me at 9 AM on the due date", target: nil, action: nil)
        if row.due != nil && !row.overdue { confirm.accessoryView = alarm }
        confirm.addButton(withTitle: "Add Reminder")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        do {
            guard try await events.requestFullAccessToReminders(), let list = events.defaultCalendarForNewReminders() else {
                message = "Reminders needs access and a default list."
                return
            }
            let item = EKReminder(eventStore: events)
            item.calendar = list
            item.title = row.task
            item.notes = row.title + " · " + row.date
            item.priority = row.priority == "High" ? 1 : row.priority == "Low" ? 9 : 5
            if let due = row.due {
                let parts = due.split(separator: "-").compactMap { Int($0) }
                if parts.count == 3 {
                    var dueDate = DateComponents(calendar: Calendar(identifier: .gregorian),
                                                 year: parts[0], month: parts[1], day: parts[2])
                    if alarm.state == .on {
                        dueDate.hour = 9
                        dueDate.minute = 0
                        guard let when = dueDate.date, when > Date() else {
                            message = "That alert time has passed. Add the reminder without an alert."
                            return
                        }
                        item.addAlarm(EKAlarm(absoluteDate: when))
                    }
                    item.dueDateComponents = dueDate
                }
            }
            try events.save(item, commit: true)
            message = "Added to Reminders."
        } catch { message = error.localizedDescription }
    }

    func checkRelease() async {
        guard !checkingRelease else { return }
        checkingRelease = true
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "meetings.lastReleaseCheck")
        defer { checkingRelease = false }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard let endpoint = URL(string: "https://api.github.com/repos/MrBlaze57/ai-meeting-notes/releases/latest") else { return }
        do {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(
                for: URLRequest(url: endpoint, timeoutInterval: 12))
            guard let status = response as? HTTPURLResponse, status.statusCode == 200,
                  let release = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = release["tag_name"] as? String,
                  tag.range(of: #"^v?[0-9]+[.][0-9]+[.][0-9]+$"#, options: .regularExpression) != nil else {
                releaseMessage = "No comparable release found."
                return
            }
            let version = String(tag.drop(while: { $0 == "v" }))
            releaseMessage = version.compare(current, options: .numeric) == .orderedDescending
                ? "Version " + version + " available" : "No newer version found"
        } catch { releaseMessage = "Couldn’t check GitHub releases." }
    }

    func importMeeting() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .plainText, UTType(filenameExtension: "md") ?? .text]
        panel.message = "Copy audio or a transcript to this Mac. Publish separately from Sync Center."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let confirm = NSAlert()
        confirm.messageText = "Import a meeting"
        confirm.informativeText = "Check the meeting title and date before importing."
        let name = NSTextField(string: String(url.deletingPathExtension().lastPathComponent.prefix(200)))
        name.setAccessibilityLabel("Meeting title")
        let date = NSDatePicker()
        date.datePickerElements = [.yearMonthDay]
        date.dateValue = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        let stack = NSStackView(views: [name, date])
        stack.orientation = .vertical
        stack.alignment = .leading
        name.widthAnchor.constraint(equalToConstant: 320).isActive = true
        stack.frame.size = stack.fittingSize
        confirm.accessoryView = stack
        confirm.addButton(withTitle: "Import")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        run(["operation": "import", "path": url.path, "title": name.stringValue,
             "date": format.string(from: date.dateValue)])
    }

    func retry(_ row: SyncRow) {
        let alert = NSAlert()
        alert.messageText = row.partial ? "Process partial audio and publish to Spaces?" : "Resume processing and publish to Spaces?"
        alert.informativeText = row.title + "\n\nThe transcript goes to Codex. Notes, transcript and available audio will be saved to the configured Meetings page."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { run(["operation": "retry", "meeting": row.meeting]) }
    }
}

private struct ToolsView: View {
    @ObservedObject var model: ToolModel
    @AppStorage("meetings.automaticReleaseChecks") private var checkUpdates = false
    private let timer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("View", selection: $model.page) {
                    ForEach(ToolPage.allCases, id: \.self) { page in
                        Label(page.rawValue, systemImage: page.icon).tag(page)
                    }
                }.pickerStyle(.segmented).labelsHidden()
                if model.busy { ProgressView().controlSize(.small) }
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.busy).help("Refresh local meetings").accessibilityLabel("Refresh local meetings")
            }
            if !model.message.isEmpty { Text(model.message).font(.callout).textSelection(.enabled) }
            switch model.page {
            case .home: home
            case .actions: actions
            case .ask: ask
            case .calendar: upcoming
            case .sync: sync
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(timer) { _ in
            if model.page == .sync, model.data?.meetings?.contains(where: { $0.busy }) == true { model.refresh() }
        }
    }

    private var home: some View {
        let open = (model.data?.actions ?? []).filter { !$0.done }
        let pending = (model.data?.meetings ?? []).filter { !$0.verified }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Your meetings").font(.largeTitle.bold())
                    Spacer()
                    Button("New recording…") {
                        NotificationCenter.default.post(name: Notification.Name("MeetingSetupRequested"), object: nil)
                    }.buttonStyle(.borderedProminent).disabled(!NotificationCenter.defaultSetupAvailable)
                }
                HStack(spacing: 12) {
                    metric("Open actions", open.count, .actions)
                    metric("Overdue", open.filter { $0.overdue }.count, .actions, overdue: true)
                    metric("Unverified", pending.count, .sync)
                }
                Text("Follow up").font(.headline)
                if open.isEmpty { Text("No open action items.").foregroundStyle(.secondary) }
                ForEach(open.prefix(4)) { row in
                    Button { model.show(row.meeting, row.seconds) } label: {
                        HStack {
                            Image(systemName: "circle")
                            Text(row.task).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            Text(row.due ?? "No due date").foregroundStyle(row.overdue ? Color.red : Color.secondary)
                        }
                    }.buttonStyle(.plain)
                }
                Divider()
                HStack {
                    Text("Recently saved").font(.headline)
                    Spacer()
                    Button("See Sync Center") { model.page = .sync }.buttonStyle(.link)
                }
                ForEach((model.data?.meetings ?? []).prefix(5)) { row in
                    HStack {
                        Text(row.date).foregroundStyle(.secondary)
                        Text(row.title).lineLimit(1)
                        Spacer()
                        Text(row.state).foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    Button("Check for updates") { Task { await model.checkRelease() } }
                        .disabled(model.checkingRelease)
                    Text(model.releaseMessage).foregroundStyle(.secondary)
                    Spacer()
                    if let url = URL(string: "https://github.com/MrBlaze57/ai-meeting-notes/releases") {
                        Link("GitHub releases", destination: url)
                    }
                }
                Toggle("Check GitHub for releases daily when opening Meeting Tools", isOn: $checkUpdates)
                    .font(.callout)
            }.padding(6)
        }
    }

    private func metric(_ label: String, _ count: Int, _ page: ToolPage, overdue: Bool = false) -> some View {
        Button {
            model.needsAttention = page == .sync
            model.includeDone = false
            model.overdueOnly = overdue
            model.page = page
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).foregroundStyle(.secondary)
                Text(String(count)).font(.title.bold().monospacedDigit())
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private var actions: some View {
        let tasks = (model.data?.actions ?? []).filter {
            model.overdueOnly ? $0.overdue : model.includeDone || !$0.done
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Action items").font(.title2.bold())
                Spacer()
                Toggle("Overdue only", isOn: $model.overdueOnly)
                Toggle("Show completed", isOn: $model.includeDone)
                    .disabled(model.overdueOnly)
            }
            Text("From saved notes. Priority and completion stay on this Mac.").foregroundStyle(.secondary)
            if tasks.isEmpty { ContentUnavailableView("No actions here", systemImage: "checklist") }
            else {
                List(tasks) { row in
                    HStack(spacing: 12) {
                        Button { model.update(row, done: !row.done) } label: {
                            Image(systemName: row.done ? "checkmark.circle.fill" : "circle").font(.title2)
                        }.buttonStyle(.plain).accessibilityLabel(row.done ? "Reopen" : "Complete")
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.task).font(.headline).strikethrough(row.done)
                            HStack {
                                Text(row.owner ?? "Unassigned")
                                Text(row.due ?? "No due date").foregroundStyle(row.overdue ? Color.red : Color.secondary)
                                Button(row.title) { model.show(row.meeting, row.seconds) }.buttonStyle(.link).lineLimit(1)
                            }.font(.callout)
                        }
                        Spacer()
                        Menu(row.priority) {
                            ForEach(["High", "Normal", "Low"], id: \.self) { p in
                                Button(p) { model.update(row, priority: p) }
                            }
                        }.fixedSize()
                        Button { Task { await model.reminder(row) } } label: { Image(systemName: "bell.badge") }
                            .help("Add to Reminders").accessibilityLabel("Add to Reminders")
                    }.padding(.vertical, 7).disabled(model.busy)
                }
            }
        }
    }

    private var ask: some View {
        let title = model.data?.meetings?.first { $0.id == model.selected }?.title
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ask AI").font(.title2.bold())
                Spacer()
                Picker("Search", selection: $model.allMeetings) {
                    Text(title ?? "Select a meeting").tag(false)
                    Text("All local transcripts").tag(true)
                }.frame(maxWidth: 340).disabled(model.busy)
            }
            Text("Ask sends your question and selected transcript excerpts to Codex. Check the sources before relying on the answer.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("What did we decide? What’s still open?", text: $model.question)
                    .textFieldStyle(.roundedBorder).controlSize(.large).disabled(model.busy)
                Button("Ask") { model.ask() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(model.busy || (!model.allMeetings && model.selected == nil) ||
                              model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let reply = model.reply {
                        Text(reply.answer ?? "").font(.body).lineSpacing(4).textSelection(.enabled)
                        if reply.limited == true { Text("Only a selection of excerpts was reviewed.").foregroundStyle(.secondary) }
                        ForEach(Array((reply.citations ?? []).enumerated()), id: \.offset) { _, source in
                            Divider()
                            Button { model.show(source.meeting, source.seconds) } label: {
                                Label(source.title + " · " + source.date + timestamp(source.seconds), systemImage: "text.quote")
                            }.buttonStyle(.link)
                            Text(source.quote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: model.allMeetings) { _, _ in model.reply = nil }
    }

    private func timestamp(_ time: Double?) -> String {
        guard let time, time.isFinite, time >= 0, time < 1e9 else { return "" }
        return String(format: " · %d:%02d", Int(time)/60, Int(time)%60)
    }

    private var upcoming: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Next seven days").font(.title2.bold())
                Spacer()
                Button(model.upcoming == nil ? "Connect Calendar" : "Refresh Calendar") {
                    Task { await model.loadEvents() }
                }
            }
            Text("Uses the calendars on this Mac, including any synced Outlook or Google calendars. Recording always requires your click.")
                .foregroundStyle(.secondary)
            if let events = model.upcoming {
                if events.isEmpty { ContentUnavailableView("No upcoming meetings", systemImage: "calendar") }
                List(Array(events.enumerated()), id: \.offset) { _, event in
                    eventRow(event)
                }
            } else {
                ContentUnavailableView("Prepare for your next meeting", systemImage: "calendar.badge.clock",
                    description: Text("Connect Calendar to see related meetings and open actions by matching title."))
            }
        }
    }

    private func eventRow(_ event: EKEvent) -> some View {
        let name = event.title ?? ""
        let tasks = (model.data?.actions ?? []).filter { !$0.done && $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
        let previous = model.data?.meetings?.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                if let url = event.url, url.scheme == "https", let host = url.host,
                   ["meet.google.com", "teams.microsoft.com", "teams.live.com", "zoom.us"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                    Link("Join", destination: url)
                }
                Button("Prepare recording") {
                    NotificationCenter.default.post(name: Notification.Name("MeetingSetupRequested"), object: name)
                }.disabled(!NotificationCenter.defaultSetupAvailable)
            }
            Text(event.startDate.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            if let names = event.attendees?.compactMap({ $0.name }), !names.isEmpty {
                Text(names.joined(separator: ", ")).lineLimit(2).foregroundStyle(.secondary)
            }
            if let previous {
                Button("Last meeting · " + previous.date) { model.show(previous.id, nil) }.buttonStyle(.link)
                ForEach(Array((previous.decisions ?? []).enumerated()), id: \.offset) { _, decision in
                    Text("Decided · " + decision).font(.callout)
                }
                ForEach(Array((previous.questions ?? []).enumerated()), id: \.offset) { _, question in
                    Text("Still open · " + question).font(.callout)
                }
            }
            ForEach(tasks) { row in
                Text("• " + row.task + " · " + (row.owner ?? "Unassigned")).font(.callout)
            }
        }.padding(.vertical, 6)
    }

    private var sync: some View {
        let rows = (model.data?.meetings ?? []).filter { !model.needsAttention || !$0.verified }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sync Center").font(.title2.bold())
                Spacer()
                Toggle("Unverified only", isOn: $model.needsAttention)
                Button("Import…") { model.importMeeting() }.disabled(model.busy)
            }
            if model.data?.configured == false { Text("Configure the Meetings page in Codex before publishing.").foregroundStyle(.orange) }
            if let missing = model.data?.missing, !missing.isEmpty {
                Text("Missing tools · " + missing.joined(separator: ", ")).foregroundStyle(.orange)
            }
            Text("Based on saved publication receipts. Open Spaces to check later edits.").foregroundStyle(.secondary)
            if rows.isEmpty { ContentUnavailableView("No matching meetings", systemImage: "tray") }
            List(rows) { row in
                HStack(spacing: 12) {
                    Image(systemName: row.verified ? "checkmark.circle.fill" : row.busy ? "clock" : "tray")
                        .foregroundStyle(row.verified ? Color.green : Color.secondary)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.title).font(.headline)
                        Text(row.date + " · " + row.state).foregroundStyle(.secondary)
                        if !row.detail.isEmpty && !row.verified {
                            Text(row.detail).font(.callout).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if row.retry {
                        Button(row.partial ? "Recover…" : "Process & publish…") { model.retry(row) }
                            .disabled(model.busy || model.data?.configured != true)
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([model.cache.appendingPathComponent(row.id)])
                    } label: { Image(systemName: "folder") }.accessibilityLabel("Show saved files").help("Show saved files")
                }.padding(.vertical, 6)
            }
        }
    }
}

private extension NotificationCenter {
    static var defaultSetupAvailable: Bool {
        !CommandLine.arguments.contains("--capture-dir") && !CommandLine.arguments.contains("--process-dir")
    }
}
