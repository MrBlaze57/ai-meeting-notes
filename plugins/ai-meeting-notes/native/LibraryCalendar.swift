import EventKit
import SwiftUI

struct LibraryCalendar: View {
    @ObservedObject var tools: ToolModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Next seven days").font(.title2.bold())
                Spacer()
                if tools.upcoming != nil {
                    Button("Disconnect") { tools.disconnectCalendar() }
                        .help("Stop showing calendar events in Meetings")
                }
                Button(tools.upcoming == nil ? "Connect Calendar" : "Refresh Calendar") {
                    Task { await tools.loadEvents() }
                }
            }
            Text("View timed events from Calendar on this Mac. Preparing a meeting opens the controls for you to confirm recording.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let events = tools.upcoming {
                if events.isEmpty { ContentUnavailableView("No upcoming meetings", systemImage: "calendar") }
                List(Array(events.enumerated()), id: \.offset) { _, event in
                    eventRow(event)
                }.listStyle(.inset)
            } else {
                ContentUnavailableView("Prepare for a meeting", systemImage: "calendar.badge.clock",
                    description: Text("Connect Calendar to find decisions, open questions and tasks from previous meetings."))
            }
        }.padding(20)
        .sheet(isPresented: Binding(get: { tools.briefTitle != nil }, set: { if !$0 { tools.dismissBrief() } })) {
            CalendarBrief(tools: tools)
        }
    }

    private func eventRow(_ event: EKEvent) -> some View {
        let name = event.title ?? "Meeting"
        return VStack(alignment: .leading, spacing: 7) {
            Text(event.startDate.formatted(date: .abbreviated, time: .shortened))
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text(name).font(.headline)
            if let names = event.attendees?.compactMap({ $0.name }), !names.isEmpty {
                Text("Invited · " + names.joined(separator: ", ")).lineLimit(2).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Prepare brief") { tools.prepareBrief(name) }
                Button("Prepare recording…") { tools.prepareRecording(name) }.disabled(!tools.setupAvailable)
                if let url = supportedMeetingURL(event.url) { Link("Join", destination: url) }
            }.buttonStyle(.bordered)
        }.padding(.vertical, 10)
    }
}

private struct CalendarBrief: View {
    @ObservedObject var tools: ToolModel
    private var title: String { tools.briefTitle ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).lineLimit(2)
            Picker("Prior meeting", selection: Binding(
                get: { tools.briefPrior },
                set: { tools.prepareBrief(title, matching: $0) }
            )) {
                Text("Match by title").tag(String?.none)
                ForEach(tools.meetings.filter(\.isReadable)) { row in
                    Text(row.date + " · " + row.title).tag(Optional(row.id))
                }
            }
            Text("Confirm the series before using this brief. Different meetings can share a title.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if tools.loadingBrief {
                ProgressView("Preparing brief…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let brief = tools.brief {
                ScrollView {
                    SeriesBriefView(tools: tools, series: brief, beforeOpening: { tools.dismissBrief() })
                        .padding(.vertical, 6)
                }
            } else {
                ContentUnavailableView("No brief available", systemImage: "calendar",
                    description: Text(tools.message.isEmpty ? "Choose the previous meeting to try again." : tools.message))
            }
            Divider()
            HStack {
                Button("Done") { tools.dismissBrief() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Prepare recording…") {
                    let eventTitle = title
                    tools.dismissBrief()
                    tools.prepareRecording(eventTitle)
                }.disabled(!tools.setupAvailable)
            }
        }.frame(width: 550, height: 445).padding(20)
    }
}

struct SeriesBriefView: View {
    @ObservedObject var tools: ToolModel
    let series: SeriesBrief
    var beforeOpening: () -> Void = {}

    private var related: [SyncRow] {
        if let ids = series.ids {
            let included = Set(ids)
            return tools.meetings.filter { included.contains($0.id) }
        }
        return tools.meetings.filter { $0.seriesTitle.localizedCaseInsensitiveCompare(series.title) == .orderedSame }
    }
    private var outstanding: [TaskRow] {
        if let actions = series.actions { return actions }
        let ids = Set(related.map(\.id))
        return tools.openActions.filter { ids.contains($0.meeting) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(series.title).font(.headline).lineLimit(2)
                Spacer()
                Text(series.meetings == 1 ? "1 meeting" : "\(series.meetings) meetings")
                    .foregroundStyle(.secondary)
            }
            if series.meetings == 0 {
                Text("No matching meetings on this Mac. Choose another meeting or give related meetings a shared series name.")
                    .foregroundStyle(.secondary)
            }
            lines(series.agenda, title: "Suggested agenda", icon: "list.bullet")
            lines(series.progress, title: "Progress", icon: "chart.line.uptrend.xyaxis")
            if !outstanding.isEmpty {
                Label("Open commitments", systemImage: "checklist").font(.headline)
                ForEach(outstanding) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.task).textSelection(.enabled)
                        HStack {
                            Text(row.owner ?? "Unassigned").lineLimit(1)
                            Text(row.dueLabel).foregroundStyle(row.overdue ? Color.red : .secondary)
                            Button(row.title + " · " + row.date) {
                                beforeOpening()
                                tools.show(row.meeting, row.seconds, segment: row.segment)
                            }.buttonStyle(.link).lineLimit(1)
                        }.font(.callout)
                    }
                }
            }
            citations(series.decisions, title: "Decisions", icon: "checkmark.circle")
            citations(series.questions, title: "Questions to revisit", icon: "questionmark.bubble")
            if !related.isEmpty {
                Label("Meeting history", systemImage: "clock.arrow.circlepath").font(.headline)
                ForEach(related.filter(\.isReadable)) { row in
                    Button {
                        beforeOpening()
                        tools.show(row.id)
                    } label: {
                        HStack {
                            Text(row.title).lineLimit(1)
                            Spacer()
                            Text(row.date).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.link)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func lines(_ items: [String], title: String, icon: String) -> some View {
        if !items.isEmpty {
            Label(title, systemImage: icon).font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { _, text in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("•").foregroundStyle(.secondary)
                    Text(text).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private func citations(_ sources: [Citation], title: String, icon: String) -> some View {
        if !sources.isEmpty {
            Label(title, systemImage: icon).font(.headline)
            ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                SourceCard(citation: source) {
                    beforeOpening()
                    tools.show(source)
                }
            }
        }
    }
}
