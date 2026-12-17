import AppKit
import EventKit
import UniformTypeIdentifiers

extension ToolModel {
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
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        perform(["operation": "import", "path": url.path, "title": name.stringValue,
             "date": format.string(from: date.dateValue)], status: "Importing…")
    }

    func retry(_ row: SyncRow) {
        guard !row.needsReview, row.retry else { return }
        let alert = NSAlert()
        alert.messageText = row.partial ? "Process the recovered audio?" : "Process this meeting?"
        let warning = row.partial ? "Playback may be incomplete. Listen to the saved tracks before continuing.\n\n" : ""
        alert.informativeText = row.title + "\n\n" + warning +
            "Codex receives the transcript. The configured Meetings page receives notes, transcript and available audio after any required review."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            perform(["operation": "retry", "meeting": row.meeting], status: "Starting processing…")
        }
    }

    func verify(_ row: SyncRow) {
        let alert = NSAlert()
        alert.messageText = "Check this meeting in Spaces?"
        alert.informativeText = row.title + "\n\nCodex will check the published meeting and its attachments using the connected Pages app. Saved Page edits are preserved."
        alert.addButton(withTitle: "Check in Spaces")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(["operation": "verify", "meeting": row.id], status: "Checking Spaces…")
    }

    func approve(_ row: SyncRow, notesRevision: String) {
        guard row.needsReview, row.id == selected, row.notesRevision == notesRevision,
              insights?.notesRevision == notesRevision, let url = insights?.reviewURL,
              let target = insights?.destination else { return }
        let alert = NSAlert()
        alert.messageText = "Publish this version to Spaces?"
        alert.informativeText = row.title + "\n\nThese notes, the complete transcript and available audio will be published under " +
            url.absoluteString + ". Local drafts, speaker corrections and action status stay on this Mac."
        alert.addButton(withTitle: "Publish to Spaces")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(["operation": "approve", "meeting": row.id, "notesRevision": notesRevision,
                 "destination": target], status: "Approving this version…")
    }

    func revise(_ row: SyncRow, notesRevision: String, instructions: String) {
        guard row.needsReview, row.id == selected, row.notesRevision == notesRevision,
              insights?.notesRevision == notesRevision else { return }
        perform(["operation": "revise", "meeting": row.id, "notesRevision": notesRevision,
                 "instructions": instructions], status: "Requesting a revision…")
    }

    func identifySpeakers() {
        guard let selected else { return }
        let alert = NSAlert()
        alert.messageText = "Group similar voices on this Mac?"
        alert.informativeText = "The local analyzer compares the recorded voices in this meeting. Review each group before naming it. A group can include multiple people, especially when voices overlap. Saving a voice for future suggestions requires a separate choice."
        alert.addButton(withTitle: "Analyze on This Mac")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform(["operation": "speakers", "meeting": selected], status: "Comparing voices…", returnsInsights: true)
    }

    func label(_ speaker: SpeakerGroup, revision: String, name: String, remember: Bool, forget: Bool = false) {
        guard let selected, insights?.revision == revision else { return }
        if forget {
            let alert = NSAlert()
            alert.messageText = "Forget the saved voice for “" + name + "”?"
            alert.informativeText = "This removes the saved voice from future suggestions. Existing meeting labels remain."
            alert.addButton(withTitle: "Forget Voice")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        perform(["operation": "label", "meeting": selected, "revision": revision, "id": speaker.id,
                 "name": name, "remember": remember && !forget, "forget": forget],
                status: "Updating speaker…", returnsInsights: true)
    }

    func setSeries(_ title: String) {
        guard let selected else { return }
        perform(["operation": "series", "meeting": selected, "title": title], status: "Updating series…")
    }

    func copyText(_ text: String) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        message = clipboard.setString(text, forType: .string) ? "Copied to the clipboard." : "Couldn’t copy the text."
    }
}
