import AppKit

/// Per-meeting overrides. Merely opening the recorder never opts someone out
/// of a review requirement they set in another window.
final class CaptureOptions: NSView {
    private let templates = NSPopUpButton()
    private let review = NSButton(checkboxWithTitle: "Review notes before publishing to Spaces", target: nil, action: nil)
    private var changedReview = false
    private var changedTemplate = false
    var hasOverrides: Bool { changedReview || changedTemplate }

    init(cache: URL) {
        super.init(frame: NSRect(x: 0, y: 0, width: 414, height: 78))
        let data = try? Data(contentsOf: cache.appendingPathComponent("preferences.json"))
        let preferences = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let selected = preferences?["template"] as? String ?? "general"
        let custom = (preferences?["customTemplate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = NSTextField(labelWithString: "Note template")
        label.frame = NSRect(x: 0, y: 45, width: 106, height: 22)
        addSubview(label)
        templates.setAccessibilityLabel("Note template")
        templates.frame = NSRect(x: 108, y: 41, width: 306, height: 30)
        for (key, title) in [("general", "General"), ("client", "Client meeting"), ("operations", "Operations"),
                             ("one_on_one", "One-on-one"), ("brainstorm", "Brainstorm"), ("custom", "Custom")]
            where key != "custom" || !custom.isEmpty {
            templates.addItem(withTitle: title)
            templates.lastItem?.representedObject = key
            if key == selected { templates.selectItem(at: templates.numberOfItems - 1) }
        }
        templates.target = self
        templates.action = #selector(changeTemplate)
        addSubview(templates)
        review.frame = NSRect(x: 0, y: 3, width: 414, height: 28)
        review.state = preferences?["review"] as? Bool == true ? .on : .off
        review.toolTip = "Codex still receives the transcript to draft notes. Publication waits for approval in Sync Center."
        review.target = self
        review.action = #selector(changeReview)
        addSubview(review)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func changeTemplate() { changedTemplate = true }
    @objc private func changeReview() { changedReview = true }
    var arguments: [String] {
        var result: [String] = []
        if changedTemplate, let value = templates.selectedItem?.representedObject as? String {
            result += ["--template", value]
        }
        if review.state == .on { result.append("--review") }
        else if changedReview { result.append("--auto-publish") }
        return result
    }
}
