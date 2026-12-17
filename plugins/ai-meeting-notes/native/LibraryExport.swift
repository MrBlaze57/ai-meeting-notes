import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

/// A self-contained copy of the selected documents. A background export cannot
/// pick up a different meeting if the selection changes mid-save.
struct LibraryExport: Identifiable {
    let id = UUID()
    enum Format: String, CaseIterable {
        case pdf = "PDF", docx = "Word", markdown = "Markdown"
        var suffix: String {
            switch self {
            case .pdf: "pdf"
            case .docx: "docx"
            case .markdown: "md"
            }
        }
    }

    struct Options {
        var format = Format.pdf
        var notes = true
        var transcript = false
        var draft = false
        var speakers = false
    }

    let title, date: String
    let notes: String?
    let transcript: LibraryTranscript?
    let workspace: LibraryWorkspace
    var hasTranscript: Bool { transcript?.segments.isEmpty == false }
    var hasNotes: Bool { notes?.isEmpty == false }
    var hasDraft: Bool { workspace.draft?.isEmpty == false }
    var available: Bool { hasTranscript || hasNotes || hasDraft }

    private enum Style { case title, date, heading, section, body, source }
    private struct Line {
        let text: String
        let style: Style
        init(_ text: String, _ style: Style = .body) {
            self.text = text
            self.style = style
        }
    }

    var filename: String {
        let source = (date + " — " + title).components(separatedBy: CharacterSet(charactersIn: "/:\\")
            .union(.controlCharacters)).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var value = ""
        for character in source {
            if value.utf8.count + character.utf8.count > 180 { break }
            value.append(character)
        }
        return value.isEmpty ? "Meeting" : value
    }

    static func validateDestination(_ destination: URL, outside cache: URL) throws {
        // NSSavePanel usually returns a new filename. Foundation cannot fully
        // resolve aliases when the final component does not yet exist.
        let parent = destination.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let resolved = parent.appendingPathComponent(destination.lastPathComponent)
        let home = cache.standardizedFileURL.resolvingSymlinksInPath()
        let inside = resolved.pathComponents.count >= home.pathComponents.count &&
            zip(resolved.pathComponents, home.pathComponents).allSatisfy {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }
        guard destination.isFileURL, !inside,
              (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw LibraryAssistant.Failure("Choose a regular file outside the meeting cache.")
        }
    }

    func data(_ options: Options) throws -> Data {
        guard (options.notes && hasNotes) || (options.transcript && hasTranscript) || (options.draft && hasDraft)
        else { throw LibraryAssistant.Failure("Choose at least one available document.") }
        let rich = options.format != .markdown
        var lines = [Line(title, .title), Line(date, .date)]
        if options.notes, let notes {
            for line in notes.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("## ") { lines.append(Line(String(line.dropFirst(3)), .heading)) }
                else if line.hasPrefix("### ") { lines.append(Line(String(line.dropFirst(4)), .section)) }
                else if rich {
                    let bullet = line.hasPrefix("- [ ] ") ? "☐  " : line.hasPrefix("- ") ? "•  " : ""
                    let body = line.dropFirst(bullet.isEmpty ? 0 : line.hasPrefix("- [ ] ") ? 6 : 2)
                    let parsed = try? AttributedString(markdown: String(body),
                        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                    lines.append(Line(bullet + (parsed.map { String($0.characters) } ?? String(body))))
                } else { lines.append(Line(String(line))) }
            }
        }
        if options.draft, let draft = workspace.draft {
            lines.append(Line("Personal draft", .heading))
            lines.append(Line(draft))
        }
        if options.transcript, let transcript {
            lines.append(Line("Transcript", .heading))
            for (index, segment) in transcript.segments.enumerated() {
                var source = sourceLabel(segment.start, segment: index) ?? "Segment \(index)"
                if options.speakers, let name = transcript.speaker(at: index, workspace: workspace) {
                    source += "  ·  " + name
                }
                lines.append(Line(source, .source))
                lines.append(Line(rich ? segment.text : Self.markdownText(segment.text)))
            }
        }
        switch options.format {
        case .markdown:
            let body = lines.map { line in
                switch line.style {
                case .title: return "# " + Self.markdownText(line.text)
                case .heading: return "## " + line.text
                case .section: return "### " + line.text
                case .source: return "**" + Self.markdownText(line.text) + "**"
                default: return line.text
                }
            }.joined(separator: "\n\n") + "\n"
            return Data(body.utf8)
        case .docx:
            let body = Self.attributed(lines)
            return try body.data(from: NSRange(location: 0, length: body.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        case .pdf: return try Self.makePDF(Self.attributed(lines))
        }
    }

    private static func markdownText(_ value: String) -> String {
        value.replacingOccurrences(of: #"([\\\x60*_{}\[\]<>|#])"#, with: #"\\$1"#, options: .regularExpression)
    }

    private static func attributed(_ lines: [Line]) -> NSAttributedString {
        let document = NSMutableAttributedString()
        let ink = NSColor(srgbRed: 0.09, green: 0.12, blue: 0.17, alpha: 1)
        let accent = NSColor(srgbRed: 0.09, green: 0.32, blue: 0.49, alpha: 1)
        let subdued = NSColor(srgbRed: 0.33, green: 0.37, blue: 0.43, alpha: 1)
        for line in lines {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 7
            style.lineSpacing = 2
            var color = ink, font = NSFont.systemFont(ofSize: 11.5)
            switch line.style {
            case .title: font = .boldSystemFont(ofSize: 23)
            case .date: color = subdued
            case .heading:
                font = .boldSystemFont(ofSize: 16)
                color = accent
                style.paragraphSpacingBefore = 12
            case .section:
                font = .boldSystemFont(ofSize: 13)
                style.paragraphSpacingBefore = 5
            case .source:
                font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
                color = accent
                style.paragraphSpacing = 3
            case .body: break
            }
            document.append(NSAttributedString(string: line.text + "\n",
                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        return document
    }

    private static func makePDF(_ body: NSAttributedString) throws -> Data {
        let result = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: result),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil)
        else { throw LibraryAssistant.Failure("Couldn’t create the PDF.") }
        let frameSetter = CTFramesetterCreateWithAttributedString(body)
        let area = CGPath(rect: media.insetBy(dx: 52, dy: 64), transform: nil)
        var offset = 0, page = 1
        while offset < body.length {
            let frame = CTFramesetterCreateFrame(frameSetter, CFRange(location: offset, length: 0), area, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else {
                context.closePDF()
                throw LibraryAssistant.Failure("Part of the document couldn’t fit on the page.")
            }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            let footer = NSAttributedString(string: "AI Meeting Notes    /    \(page)",
                attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor.darkGray])
            context.textPosition = CGPoint(x: 52, y: 34)
            CTLineDraw(CTLineCreateWithAttributedString(footer), context)
            context.endPDFPage()
            offset += visible.length
            page += 1
        }
        context.closePDF()
        return result as Data
    }
}

struct LibraryExportSheet: View {
    let item: LibraryExport
    let cache: URL
    @LibraryState private var choices: LibraryExport.Options
    @LibraryState private var error: String?
    @LibraryState private var writing = false
    @Environment(\.dismiss) private var dismiss

    init(item: LibraryExport, cache: URL) {
        self.item = item
        self.cache = cache
        _choices = LibraryState(initialValue: LibraryExport.Options(notes: item.hasNotes,
            transcript: !item.hasNotes && item.hasTranscript, draft: !item.hasNotes && !item.hasTranscript && item.hasDraft))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export meeting").font(.title2.bold())
            Text(item.title).lineLimit(2)
            Picker("Format", selection: $choices.format) {
                ForEach(LibraryExport.Format.allCases, id: \.self) { format in
                    Text(format.rawValue + " (." + format.suffix + ")").tag(format)
                }
            }.pickerStyle(.segmented)
            Divider()
            Toggle("Meeting notes", isOn: $choices.notes).disabled(!item.hasNotes)
            Toggle("Full transcript", isOn: $choices.transcript).disabled(!item.hasTranscript)
            if choices.transcript {
                Toggle("Include saved speaker names", isOn: $choices.speakers).padding(.leading, 20)
            }
            if item.hasDraft { Toggle("Personal draft", isOn: $choices.draft) }
            Text("This copy uses files on your Mac. Later edits in Spaces may differ. Audio stays separate.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if writing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose Location…") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!(choices.notes || choices.transcript || choices.draft))
            }
        }.frame(width: 430).padding(24).disabled(writing).interactiveDismissDisabled(writing)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: choices.format.suffix) ?? .data]
        panel.nameFieldStringValue = item.filename + "." + choices.format.suffix
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        writing = true
        error = nil
        let selection = choices
        Task {
            do {
                let document = item
                let root = cache
                try await Task.detached(priority: .userInitiated) {
                    try LibraryExport.validateDestination(url, outside: root)
                    let data = try document.data(selection)
                    try data.write(to: url, options: .atomic)
                }.value
                dismiss()
            } catch {
                self.error = error.localizedDescription
                writing = false
            }
        }
    }
}
