import Combine
import EventKit
import SwiftUI

struct ToolSidebar: View {
    @ObservedObject var tools: ToolModel
    let spaces: URL?
    @AppStorage("meetings.compact") private var compact = false

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding<ToolPage?>(get: { tools.page }, set: { if let page = $0 { tools.navigate(page) } })) {
                Section("Workspace") {
                    ForEach(ToolPage.allCases, id: \.self) { page in
                        Label(page.rawValue, systemImage: page.icon)
                            .padding(.vertical, compact ? 1 : 4)
                            .tag(page)
                    }
                }
                let recent = tools.meetings.filter { $0.isReadable }.prefix(4)
                if !recent.isEmpty {
                    Section("Recent") {
                        ForEach(recent) { row in
                            Button { tools.show(row.id) } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.title).lineLimit(1)
                                        Text(LibraryDate.format(row.date, as: LibraryDate.day))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: { Image(systemName: "doc.text") }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).padding(.vertical, compact ? 1 : 4)
                            .help(row.title + " · " + row.date)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            if spaces != nil || tools.hasSettings {
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    if let spaces {
                        Link(destination: spaces) { Label("Meetings in Spaces", systemImage: "arrow.up.right") }
                    }
                    if tools.hasSettings {
                        Button { tools.openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                            .buttonStyle(.plain)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }
        .background(.regularMaterial)
    }
}

struct DashboardSettings: View {
    @AppStorage("meetings.home.name") private var name = ""
    @AppStorage("meetings.home.metrics") private var metrics = true
    @AppStorage("meetings.home.schedule") private var schedule = true
    @AppStorage("meetings.home.tasks") private var tasks = true
    @AppStorage("meetings.home.recent") private var recent = true
    @AppStorage("meetings.home.sync") private var sync = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Customize Home").font(.headline)
            TextField("First name for greeting", text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { _, new in
                    if new.count > 32 { name = String(new.prefix(32)) }
                }
            Divider()
            Toggle("At a glance", isOn: $metrics)
            Toggle("Today’s schedule", isOn: $schedule)
            Toggle("Follow-ups", isOn: $tasks)
            Toggle("Recent meetings", isOn: $recent)
            Toggle("Sync status", isOn: $sync)
            Divider()
            HStack {
                Button("Reset") {
                    name = ""
                    metrics = true
                    schedule = true
                    tasks = true
                    recent = true
                    sync = true
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 232).padding(18)
    }
}

struct LibraryDashboard: View {
    @ObservedObject var tools: ToolModel
    let accent: Color
    @AppStorage("meetings.home.name") private var name = ""
    @AppStorage("meetings.home.metrics") private var metrics = true
    @AppStorage("meetings.home.schedule") private var schedule = true
    @AppStorage("meetings.home.tasks") private var tasks = true
    @AppStorage("meetings.home.recent") private var recent = true
    @AppStorage("meetings.home.sync") private var sync = true
    @AppStorage("meetings.compact") private var compact = false
    @AppStorage("meetings.automaticReleaseChecks") private var checkUpdates = false
    @LibraryState private var now = Date()
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: now)
        let phrase = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        let user = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? phrase : phrase + ", " + user
    }

    var body: some View {
        GeometryReader { frame in
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 16 : 24) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            welcome.fixedSize(horizontal: true, vertical: false)
                            Spacer()
                            shortcuts.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 12) { welcome; shortcuts }
                    }
                    if metrics { summary }
                    if schedule { agenda }
                    if tasks && recent && frame.size.width >= 750 {
                        HStack(alignment: .top, spacing: 32) {
                            followUp.frame(maxWidth: .infinity, alignment: .topLeading)
                            recentList.frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    } else {
                        if tasks { followUp }
                        if recent { recentList }
                    }
                    if sync { syncStatus }
                    if !metrics && !schedule && !tasks && !recent && !sync {
                        ContentUnavailableView("Your Home is clear", systemImage: "rectangle.3.group",
                            description: Text("Use Customize Home in the toolbar to bring back your widgets."))
                    }
                    if !tools.hasSettings { updates }
                }
                .frame(maxWidth: 1030, alignment: .leading)
                .padding(compact ? 18 : 26)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }.onReceive(timer) { date in
            now = date
            if schedule { tools.refreshCalendarIfConnected() }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(greeting).font(.system(size: compact ? 24 : 29, weight: .bold, design: .rounded))
                .lineLimit(2).accessibilityAddTraits(.isHeader)
        }
    }

    private var shortcuts: some View {
        HStack(spacing: 9) {
            Button { tools.prepareRecording() } label: {
                Label("Record…", systemImage: "record.circle")
            }.buttonStyle(.borderedProminent)
                .help("Choose a recording mode and confirm before recording")
                .disabled(!tools.setupAvailable)
            Button { tools.importMeeting() } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                .disabled(tools.busy).help("Import audio or a transcript")
        }.controlSize(compact ? .regular : .large)
    }

    private var summary: some View {
        let open = tools.openActions
        let overdue = open.filter(\.overdue)
        let ready = tools.data != nil
        return HStack(spacing: 0) {
            metric("Open tasks", "checklist", ready ? open.count : nil, accent) { tools.navigate(.actions) }
            Divider()
            metric("Overdue", "clock", ready ? overdue.count : nil, overdue.isEmpty ? .secondary : .orange) {
                tools.navigate(.actions, overdue: true)
            }
            Divider()
            metric("Pending sync", "arrow.triangle.2.circlepath", ready ? tools.pending.count : nil, accent) {
                tools.navigate(.sync, pending: true)
            }
        }
        .padding(.vertical, compact ? 10 : 14)
        .background(LinearGradient(colors: [accent.opacity(0.115), accent.opacity(0.045)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metric(_ name: String, _ icon: String, _ count: Int?, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: compact ? 2 : 5) {
                Label(name, systemImage: icon).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Text(count.map(String.init) ?? "—")
                    .font(.system(size: compact ? 21 : 25, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func sectionHeader(_ title: String, _ destination: ToolPage, label: String) -> some View {
        HStack {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(label) { tools.navigate(destination) }.buttonStyle(.link)
        }
    }

    private var agenda: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Today", .calendar, label: "Upcoming")
            if let upcoming = tools.upcoming {
                let today = upcoming.filter {
                    $0.endDate > now && ($0.startDate <= now || Calendar.current.isDate($0.startDate, inSameDayAs: now))
                }
                if today.isEmpty {
                    Text("Your calendar is clear for the rest of the day.").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(today.prefix(3).enumerated()), id: \.offset) { index, event in
                        if index > 0 { Divider() }
                        eventRow(event, first: index == 0)
                    }
                    if today.count > 3 {
                        Button("Show \(today.count - 3) more") { tools.navigate(.calendar) }.buttonStyle(.link)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock").font(.title2).foregroundStyle(accent)
                    Text("See your next call and prepare with prior meeting notes.").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Connect Calendar") { Task { await tools.loadEvents() } }.fixedSize()
                }
                .padding(compact ? 12 : 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func eventRow(_ event: EKEvent, first: Bool) -> some View {
        let title = event.title ?? "Meeting"
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(first ? accent : Color.secondary.opacity(0.45)).frame(width: 3, height: 30)
            Text(event.startDate, format: .dateTime.hour().minute()).monospacedDigit().frame(minWidth: 62, alignment: .leading)
                .foregroundStyle(first ? accent : Color.secondary)
            Text(title).font(.headline).lineLimit(2)
            Spacer(minLength: 0)
            if let link = supportedMeetingURL(event.url) { Link("Join", destination: link) }
            Button("Prepare") {
                tools.navigate(.calendar)
                tools.prepareBrief(title)
            }.help("Review previous decisions and open commitments")
        }.padding(.vertical, compact ? 0 : 4)
    }

    private var followUp: some View {
        let rows = tools.openActions
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Follow-ups", .actions, label: "All tasks")
            if rows.isEmpty {
                Text(tools.data == nil ? "Loading tasks…" : "No open tasks.").foregroundStyle(.secondary)
            }
            ForEach(rows.prefix(4)) { row in
                HStack(spacing: 10) {
                    Button { tools.update(row, done: true) } label: {
                        Image(systemName: "circle").font(.title3).foregroundStyle(.secondary)
                    }.disabled(tools.busy).accessibilityLabel("Complete " + row.task)
                    Button { tools.show(row.meeting, row.seconds, segment: row.segment) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.task).lineLimit(2).multilineTextAlignment(.leading)
                            Text((row.owner ?? row.title) + " · " + LibraryDate.format(row.date, as: LibraryDate.day))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    Text(row.dueLabel).font(.caption.weight(.medium))
                        .foregroundStyle(row.overdue ? Color.red : .secondary).fixedSize()
                }.buttonStyle(.plain).padding(.vertical, compact ? 2 : 5)
            }
        }
    }

    private var recentList: some View {
        let rows = tools.meetings.filter(\.isReadable).prefix(4)
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Recent meetings", .library, label: "Library")
            if rows.isEmpty {
                Text(tools.data == nil ? "Loading meetings…" : "Record or import your first meeting.").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                Button { tools.show(row.id) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: row.durationLabel == nil ? "doc.text" : "waveform").foregroundStyle(accent)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title).lineLimit(1)
                            Text(LibraryDate.format(row.date, as: LibraryDate.full)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let duration = row.durationLabel {
                            Text(duration).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        SyncIcon(row: row)
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.vertical, compact ? 2 : 5)
            }
        }
    }

    private var syncStatus: some View {
        let count = tools.pending.count
        let ready = tools.data?.configured == true && count == 0 && !tools.meetings.isEmpty
        return VStack(spacing: 12) {
            Divider()
            Button { tools.navigate(.sync) } label: {
                HStack {
                    Image(systemName: ready ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(ready ? Color.green : .secondary)
                    Group {
                        if tools.data == nil { Text("Checking local receipts…") }
                        else if tools.data?.configured == false { Text("Configure a Meetings page in Spaces") }
                        else if ready { Text("All local meetings have current Spaces receipts") }
                        else if tools.meetings.isEmpty { Text("No meetings to sync") }
                        else { Text("\(count) awaiting review or verification") }
                    }.foregroundStyle(.secondary)
                    Spacer()
                    Text("Sync Center").foregroundStyle(accent)
                    Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Button("Check for updates") { Task { await tools.checkRelease() } }.disabled(tools.checkingRelease)
                Text(tools.releaseMessage).foregroundStyle(.secondary)
                Spacer()
                if let url = URL(string: "https://github.com/MrBlaze57/ai-meeting-notes/releases") {
                    Link("GitHub releases", destination: url)
                }
            }
            Toggle("Check GitHub daily when opening Meetings", isOn: $checkUpdates).font(.callout)
        }
    }
}

struct SyncIcon: View {
    let row: SyncRow

    var body: some View {
        let icon = row.needsReview ? "doc.badge.clock" : row.busy ? "clock" :
            row.needsAttention ? "exclamationmark.circle" : "checkmark.circle.fill"
        Image(systemName: icon).foregroundStyle(row.busy ? Color.secondary : row.needsAttention ? .orange : .green)
            .accessibilityLabel(row.state).help(row.state)
    }
}
