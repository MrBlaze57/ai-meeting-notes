import SwiftUI

struct EvidenceButton: View {
    @ObservedObject var model: LibraryModel
    let index: Int
    let accent: Color

    var body: some View {
        if model.transcript.indices.contains(index) {
            let playable = model.canPlay(index)
            let label = sourceLabel(model.transcript[index].start, segment: index) ?? "Source"
            let help = playable ? "Play from " + label : "Show transcript at " + label
            Button { model.followEvidence(index, play: playable) } label: {
                Label(label, systemImage: playable ? "play.circle" : "text.quote")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(accent).fixedSize()
            }.buttonStyle(.plain).accessibilityLabel(help).help(help)
        }
    }
}

struct LibraryInsights: View {
    private enum Section: String, CaseIterable {
        case chapters = "Chapters", followUp = "Follow-up", speakers = "Speakers", series = "Series"
    }

    @ObservedObject var model: LibraryModel
    @ObservedObject var tools: ToolModel
    let entry: LibraryEntry
    let accent: Color
    @LibraryState private var section = Section.chapters
    @LibraryState private var editingSeries = false

    var body: some View {
        VStack(spacing: 10) {
            Picker("Insights", selection: $section) {
                ForEach(Section.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 22)
            if let info = tools.insights, info.revision == model.source?.revision {
                ScrollView {
                    Group {
                        switch section {
                        case .chapters: chapters(info)
                        case .followUp: followUp(info)
                        case .speakers: SpeakerGroups(model: model, tools: tools, info: info, accent: accent)
                        case .series: series(info)
                        }
                    }
                    .frame(maxWidth: 750, alignment: .leading)
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .id(section)
            } else if tools.loadingInsights {
                ProgressView("Loading local notes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Insights unavailable", systemImage: "text.bubble")
                } description: {
                    Text("This view needs a current transcript on your Mac.")
                } actions: {
                    Button("Refresh meeting") { model.reload() }.disabled(tools.busy)
                }
            }
        }.padding(.top, 12)
    }

    private func chapters(_ info: ToolResult) -> some View {
        let chapters = info.chapters ?? []
        let points = info.points ?? []
        return VStack(alignment: .leading, spacing: 13) {
            if !chapters.isEmpty {
                Text("Chapters").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(Array(chapters.enumerated()), id: \.offset) { _, chapter in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        EvidenceButton(model: model, index: chapter.segment, accent: accent)
                        Text(chapter.title).font(.headline).textSelection(.enabled)
                    }
                }
                Divider().padding(.vertical, 3)
            }
            if !points.isEmpty {
                Text("Key moments").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(Array(points.enumerated()), id: \.offset) { position, point in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(point.kind).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            Spacer()
                            EvidenceButton(model: model, index: point.segment, accent: accent)
                        }
                        Text(point.text).textSelection(.enabled).lineSpacing(3)
                    }.padding(.bottom, 6).id("point-\(position)")
                }
            }
            if chapters.isEmpty && points.isEmpty {
                ContentUnavailableView("No chapters yet", systemImage: "list.bullet.rectangle",
                    description: Text("Chapters are based on topics in the current notes. Process this meeting from Sync Center to generate notes."))
            }
        }
    }

    private func followUp(_ info: ToolResult) -> some View {
        let saved = entry.workspace.followUp
        let generated = info.draft ?? ""
        let value = saved ?? generated
        return VStack(alignment: .leading, spacing: 13) {
            if value.isEmpty {
                ContentUnavailableView("No draft yet", systemImage: "envelope",
                    description: Text("Follow-up drafts use the current summary, decisions, commitments and questions."))
            } else {
                HStack {
                    Text("Follow-up email").font(.title3.bold())
                    Spacer()
                    Button("Edit…") {
                        model.editor = LibraryEditor(entry: entry, mode: .followUp(info.notesRevision), text: value)
                    }
                    Button { tools.copyText(value) } label: { Label("Copy", systemImage: "doc.on.doc") }
                }
                Text("Review the text and recipients before sharing. The app never sends email.")
                    .foregroundStyle(.secondary)
                if saved != nil && entry.workspace.followUpRevision != info.notesRevision {
                    Label("Notes have changed since this draft was saved.", systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.orange)
                }
                Divider()
                Text(value).lineSpacing(5).textSelection(.enabled)
                if saved != nil && !generated.isEmpty {
                    Divider()
                    DisclosureGroup("Original draft from current notes") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(generated).lineSpacing(4).textSelection(.enabled)
                            Button("Edit from this version…") {
                                model.editor = LibraryEditor(entry: entry, mode: .followUp(info.notesRevision), text: generated)
                            }
                        }.padding(.top, 8)
                    }
                }
            }
        }
    }

    private func series(_ info: ToolResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recurring meeting brief").font(.title3.bold())
                Spacer()
                Button("Edit series…") { editingSeries = true }.disabled(tools.busy)
            }
            Text("Related meetings use a shared series name or matching titles. Check the history below before relying on these notes.")
                .foregroundStyle(.secondary)
            Divider()
            if let series = info.series { SeriesBriefView(tools: tools, series: series) }
        }.sheet(isPresented: $editingSeries) {
            SeriesEditor(tools: tools, title: info.series?.title ?? entry.meeting.title)
        }
    }
}

private struct SeriesEditor: View {
    @ObservedObject var tools: ToolModel
    @LibraryState private var name: String
    @Environment(\.dismiss) private var dismiss

    init(tools: ToolModel, title: String) {
        self.tools = tools
        _name = LibraryState(initialValue: title)
    }

    var body: some View {
        let available = Set(tools.meetings.compactMap(\.series).filter { !$0.isEmpty }).sorted()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 14) {
            Text("Meeting series").font(.title2.bold())
            Text("Give related meetings the same name on this Mac. The meeting title and published Page stay unchanged.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Series name", text: $name)
                if !available.isEmpty {
                    Menu("Existing") {
                        ForEach(available, id: \.self) { choice in Button(choice) { name = choice } }
                    }.fixedSize()
                }
            }
            HStack {
                Button("Use meeting title") { tools.setSeries(""); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { tools.setSeries(title); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(title.isEmpty || title.unicodeScalars.count > 200)
            }
        }.frame(width: 395).padding(22)
    }
}

private struct SpeakerGroups: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var tools: ToolModel
    let info: ToolResult
    let accent: Color
    @LibraryState private var selected: SpeakerGroup?

    var body: some View {
        let groups = info.speakers ?? []
        return LazyVStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Estimated speakers").font(.title3.bold())
                Spacer()
                Button(groups.isEmpty ? "Analyze voices…" : "Analyze again…") { tools.identifySpeakers() }
                    .disabled(tools.busy || info.canAnalyze == false)
            }
            Text(info.canAnalyze == false
                 ? "Voice grouping needs processed audio with timed passages. You can still label transcript passages manually."
                 : "Review the samples before naming a group. Similar voices and overlapping speech can lead to mistakes. Individual transcript labels take precedence.")
                .foregroundStyle(.secondary)
            ForEach(groups) { person in
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(accent)
                        Text(person.name).font(.headline).textSelection(.enabled)
                        if person.remembered == true {
                            Image(systemName: "checkmark.circle").foregroundStyle(accent)
                                .accessibilityLabel("Voice saved on this Mac").help("Voice saved on this Mac")
                        }
                        Spacer()
                        Button(person.confirmed == true ? "Edit name…" : "Add name…") { selected = person }
                            .disabled(tools.busy)
                    }
                    if let suggestion = person.suggestion {
                        Text("Possible match · " + suggestion).foregroundStyle(.secondary)
                    }
                    if let first = person.segments.first { sample(first) }
                    if person.segments.count > 1 {
                        DisclosureGroup("More passages (\(person.segments.count - 1))") {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(person.segments.dropFirst(), id: \.self) { index in sample(index) }
                            }.padding(.top, 8)
                        }
                    }
                }
            }
        }.sheet(item: $selected) { person in
            if let revision = info.revision { SpeakerEditor(tools: tools, speaker: person, revision: revision) }
        }
    }

    @ViewBuilder private func sample(_ index: Int) -> some View {
        if model.transcript.indices.contains(index) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                EvidenceButton(model: model, index: index, accent: accent)
                Text(model.transcript[index].text).lineLimit(3).textSelection(.enabled)
            }
        }
    }
}

private struct SpeakerEditor: View {
    @ObservedObject var tools: ToolModel
    let speaker: SpeakerGroup
    let revision: String
    @LibraryState private var name: String
    @LibraryState private var remember = false
    @Environment(\.dismiss) private var dismiss

    init(tools: ToolModel, speaker: SpeakerGroup, revision: String) {
        self.tools = tools
        self.speaker = speaker
        self.revision = revision
        _name = LibraryState(initialValue: speaker.confirmed == true ? speaker.name : "")
    }

    var body: some View {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 14) {
            Text("Name this speaker").font(.title2.bold())
            Text("Applies to \(speaker.segments.count) estimated passages in this meeting. Individual corrections are preserved.")
                .foregroundStyle(.secondary)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            if let suggestion = speaker.suggestion {
                Button("Use suggested name · " + suggestion) { name = suggestion }.buttonStyle(.link)
            }
            Toggle("Remember this voice for future suggestions", isOn: $remember)
            Text("This saves a voice profile and name on this Mac. Only choose this with the speaker’s permission.")
                .font(.callout).foregroundStyle(.secondary)
            if speaker.remembered == true || speaker.suggestion != nil {
                Button("Forget saved voice…") {
                    tools.label(speaker, revision: revision, name: speaker.suggestion ?? speaker.name,
                                remember: false, forget: true)
                    dismiss()
                }
            }
            HStack {
                if speaker.confirmed == true {
                    Button("Remove label") {
                        tools.label(speaker, revision: revision, name: "", remember: false)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    tools.label(speaker, revision: revision, name: cleaned, remember: remember)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(cleaned.isEmpty || cleaned.unicodeScalars.count > 120)
            }
        }.padding(22).frame(width: 425)
    }
}
