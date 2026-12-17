import AppKit
import Combine
import SwiftUI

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
            case .followUp:
                Text("Follow-up email draft").font(.headline)
                TextEditor(text: $editor.text)
                    .font(.body).frame(minWidth: 500, minHeight: 260)
                    .accessibilityLabel("Follow-up email draft")
                Text("Clear the text to use the generated version again. Nothing is sent.")
                    .foregroundStyle(.secondary)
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
    @ObservedObject var tools: ToolModel
    var setAppearance: (NSAppearance?) -> Void = { _ in }
    @AppStorage("meetings.appearance") private var appearance = LibraryAppearance.system
    @AppStorage("meetings.accent") private var accent = LibraryAccent.system
    @AppStorage("meetings.textSize") private var textSize = LibraryTextSize.standard
    @AppStorage("meetings.compact") private var compact = false
    @AppStorage("meetings.motion") private var motion = true
    @AppStorage("meetings.sidebarHidden") private var sidebarHidden = false
    @LibraryState private var customizing = false
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let refreshTimer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    private var animation: Animation? {
        motion && !reduceMotion ? .easeInOut(duration: 0.19) : nil
    }

    var body: some View {
        HSplitView {
            if !sidebarHidden {
                Group {
                    if tools.page == .library { sidebar }
                    else { ToolSidebar(tools: tools, spaces: model.spaces) }
                }
                .frame(minWidth: 225, idealWidth: 248, maxWidth: 300)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                pageToolbar
                Divider()
                if !tools.message.isEmpty { notice }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            }
            .frame(minWidth: 510, maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(accent.color)
        .animation(animation, value: tools.page)
        .sheet(item: $model.editor) { editor in
            LibraryEditorSheet(editor: editor, save: { model.saveEdits(editor) }, cancel: { model.editor = nil })
        }
        .sheet(item: $model.export) { item in LibraryExportSheet(item: item, cache: model.cache) }
        .alert("Meeting library", isPresented: Binding(
            get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } }
        )) { Button("OK") { model.saveError = nil } } message: { Text(model.saveError ?? "") }
        .onChange(of: appearance, initial: true) { _, value in setAppearance(value.windowAppearance) }
        .onChange(of: tools.page) { _, value in
            if value != .library { model.pause(); model.stopIdentifying() }
        }
        .onReceive(refreshTimer) { _ in
            if tools.windowActive && tools.meetings.contains(where: { $0.busy || ["Recording", "Paused"].contains($0.state) }) {
                tools.refresh()
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch tools.page {
        case .home: LibraryDashboard(tools: tools, accent: accent.color)
        case .library: detail
        case .calendar: LibraryCalendar(tools: tools)
        case .actions: LibraryTasks(tools: tools)
        case .ask: LibraryAsk(tools: tools)
        case .sync: LibrarySyncCenter(tools: tools)
        }
    }

    private var pageToolbar: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(animation) { sidebarHidden.toggle() }
            } label: {
                Label(sidebarHidden ? "Show sidebar" : "Hide sidebar", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
            }.keyboardShortcut("s", modifiers: [.command, .option]).help("Toggle sidebar (⌥⌘S)")
            if tools.page == .library {
                Button { tools.navigate(tools.returnPage) } label: {
                    Label(tools.returnPage.rawValue, systemImage: "chevron.backward")
                }.help("Return to " + tools.returnPage.rawValue)
                Divider().frame(height: 16)
            }
            Menu {
                ForEach(ToolPage.allCases, id: \.self) { page in
                    Button { tools.navigate(page) } label: { Label(page.rawValue, systemImage: page.icon) }
                }
                if tools.hasSettings {
                    Divider()
                    Button("Settings…") { tools.openSettings() }
                }
            } label: {
                Text(tools.page.rawValue).font(.headline)
            }.menuStyle(.borderlessButton).fixedSize().help("Choose a view")
            Spacer(minLength: 4)
            if tools.loadingData || tools.loadingInsights || tools.busy {
                if tools.busy {
                    Text(tools.workingMessage).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        .help(tools.workingMessage)
                }
                ProgressView().controlSize(.small)
            }
            if tools.page == .home {
                Button { customizing = true } label: {
                    Label("Customize Home", systemImage: "rectangle.3.group").labelStyle(.iconOnly)
                }.help("Customize Home")
                    .popover(isPresented: $customizing) { DashboardSettings() }
            } else {
                Button { tools.navigate(.home) } label: {
                    Label("Home", systemImage: "house").labelStyle(.iconOnly)
                }.keyboardShortcut("k", modifiers: .command).help("Home (⌘K)")
            }
            Button {
                sidebarHidden = false
                tools.navigate(.library)
                DispatchQueue.main.async { searchFocused = true }
            } label: {
                Label("Find meeting", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.keyboardShortcut("f", modifiers: .command).help("Search this Mac (⌘F)")
            Button {
                tools.message = ""
                if tools.page == .library { model.reload() } else { model.loadSettings() }
                tools.refresh()
                tools.refreshCalendarIfConnected()
            } label: {
                Label("Refresh meetings", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }.disabled(tools.busy).keyboardShortcut("r", modifiers: .command).help("Refresh meetings (⌘R)")
            displayMenu
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18).padding(.vertical, compact ? 7 : 11)
        .background(.bar)
    }

    private var notice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(accent.color)
            Text(tools.message).lineLimit(4).textSelection(.enabled).help(tools.message)
            Spacer()
            Button { tools.message = "" } label: { Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 9).background(accent.color.opacity(0.08))
    }

    private var sidebar: some View {
        let filtered = model.visibleEntries
        let months = Dictionary(grouping: filtered) { String($0.meeting.date.prefix(7)) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Meetings").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { tools.importMeeting() } label: {
                    Label("Import", systemImage: "square.and.arrow.down").labelStyle(.iconOnly)
                }.disabled(tools.busy).buttonStyle(.borderless).help("Import audio or a transcript")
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
            TextField("Search meetings", text: $model.search)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search meetings")
                .focused($searchFocused)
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
                MeetingReadingPane(model: model, tools: tools, entry: entry, document: $model.document,
                                   accent: accent.color, textSize: textSize, animation: animation)
                    .id(entry.id)
                MeetingPlaybackBar(model: model, entry: entry, accent: accent.color, animation: animation)
            }
        } else {
            ContentUnavailableView {
                Label("Select a meeting", systemImage: "text.bubble")
            } description: {
                Text("Open a meeting from the sidebar or import audio or a transcript.")
            } actions: {
                Button("Import…") { tools.importMeeting() }.disabled(tools.busy)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
                Button { model.startExport(entry) } label: {
                    Label("Export meeting", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                }.help("Export PDF, Word or Markdown (⇧⌘E)")
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .buttonStyle(.borderless)
                    .disabled(model.displayedNotes == nil && model.transcript.isEmpty && entry.workspace.draft == nil)
                Menu {
                    Button("Ask about this meeting") {
                        tools.askScope = .selected
                        tools.askMeeting = entry.id
                        tools.navigate(.ask)
                    }
                    Button(entry.workspace.draft == nil ? "Create local draft…" : "Edit local draft…") {
                        model.editor = LibraryEditor(entry: entry, mode: .draft,
                                                    text: entry.workspace.draft ?? model.displayedNotes ?? "")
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
    @ObservedObject var tools: ToolModel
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
            if tools.selectedRow?.needsReview == true {
                ReviewControls(model: model, tools: tools, accent: accent)
            }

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
        case .insights: LibraryInsights(model: model, tools: tools, entry: entry, accent: accent)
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
        if let notes = model.displayedNotes {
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
            let content = LibraryEvidence(line.dropFirst(task ? 6 : 2), transcriptCount: model.transcript.count)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(task ? "☐" : "•").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    noteText(content.body)
                    if let first = content.segments.first {
                        HStack(spacing: 12) {
                            EvidenceButton(model: model, index: first, accent: accent)
                            if content.segments.count > 1 {
                                Menu("More sources (\(content.segments.count - 1))") {
                                    ForEach(Array(content.segments.dropFirst()), id: \.self) { index in
                                        Button(sourceLabel(model.transcript[index].start, segment: index) ?? "Open source") {
                                            model.followEvidence(index, play: model.canPlay(index))
                                        }
                                    }
                                }.menuStyle(.borderlessButton).fixedSize().font(.caption)
                            }
                        }
                    }
                }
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
                    guard let index, model.playing || (model.hit == nil && model.jumpIndex == nil) else { return }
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
        let estimate = source.revision == tools.insights?.revision ? tools.speakerNames[index] : nil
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
                } else if let estimate {
                    Label(estimate, systemImage: "person.wave.2").font(.callout.weight(.medium))
                        .foregroundStyle(accent).help("Estimated speaker group. Review in Insights.")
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
    private let tools: ToolModel

    init(cache: URL, plugin: URL? = nil) {
        let tools = ToolModel(cache: cache, plugin: plugin)
        self.tools = tools
        let model = LibraryModel(cache: cache, tools: tools)
        self.model = model
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1152, height: 780)
        let size = NSSize(width: min(1100, max(750, visible.width - 72)),
                          height: min(730, max(430, visible.height - 92)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Meetings"
        window.contentMinSize = NSSize(width: 750, height: 430)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MeetingLibraryView(model: model, tools: tools) { [weak window] appearance in
            window?.appearance = appearance
        })
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func open(meetingID: String? = nil) {
        tools.start(.library)
        model.reload(select: meetingID)
        appear()
    }

    func openDashboard() {
        model.pause()
        model.loadSettings()
        tools.start(.home)
        appear()
    }

    func openSyncCenter(meetingID: String? = nil) {
        model.pause()
        model.loadSettings()
        tools.start(.sync, focus: meetingID)
        appear()
    }

    private func appear() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.clearForClose()
    }
}
