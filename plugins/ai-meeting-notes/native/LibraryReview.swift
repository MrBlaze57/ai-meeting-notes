import SwiftUI

struct ReviewControls: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var tools: ToolModel
    let accent: Color
    @LibraryState private var revising = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.badge.clock").foregroundStyle(accent)
            if let preview = model.review {
                if model.document == .notes {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review before publishing").font(.headline)
                        if let url = preview.destination {
                            Link("Meetings in Spaces", destination: url)
                                .help(url.absoluteString)
                        } else {
                            Text("Set up your Meetings page in Codex.").foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Revise…") { revising = true }.disabled(tools.busy)
                    Button("Publish…") { tools.approve(preview.row, notesRevision: preview.revision) }
                        .buttonStyle(.borderedProminent)
                        .disabled(tools.busy || preview.destination == nil)
                    .sheet(isPresented: $revising) { RevisionEditor(tools: tools, preview: preview) }
                } else {
                    Text("This meeting is waiting for your review.")
                    Spacer()
                    Button("Review notes") { model.document = .notes }
                }
            } else if tools.loadingInsights {
                Text("Loading publication draft…")
                Spacer()
            } else {
                Text("Refresh to review the latest version.").foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { model.reload(); tools.refresh() }.disabled(tools.busy)
            }
        }.padding(.horizontal, 20).padding(.vertical, 9).background(accent.opacity(0.075))
    }
}

private struct RevisionEditor: View {
    @ObservedObject var tools: ToolModel
    let preview: ReviewPreview
    @LibraryState private var instructions = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = text.unicodeScalars.count
        let unchanged = preview.revision == tools.insights?.notesRevision && tools.selected == preview.row.id
        VStack(alignment: .leading, spacing: 12) {
            Text("Request changes").font(.title2.bold())
            Text(preview.row.title).font(.headline).lineLimit(2)
            Text("Codex will use these instructions and the transcript to revise the notes. You’ll review the new version before publishing.")
                .foregroundStyle(.secondary)
            TextEditor(text: $instructions).font(.body).frame(height: 135)
                .accessibilityLabel("Revision instructions")
                .padding(5).overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            HStack {
                Text("\(count) / 2,000").font(.caption).foregroundStyle(count > 2000 ? Color.red : .secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Request revision") {
                    tools.revise(preview.row, notesRevision: preview.revision, instructions: text)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!unchanged || text.isEmpty || count > 2000 || tools.busy)
            }
            if !unchanged { Text("This version changed. Refresh and review the latest notes.").foregroundStyle(.orange) }
        }.frame(width: 425).padding(22).interactiveDismissDisabled()
    }
}
