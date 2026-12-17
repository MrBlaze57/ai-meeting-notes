import AppKit
import OSLog

// Own the windows in the pinned application. The installed plugin still owns
// detection, capture and publishing. No normal open ever launches its setup app.
@main
final class ApplicationsLauncher: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.johnhernandez.ai-meeting-notes.launcher", category: "Windows")
    private let plugin: URL = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes")
            .appendingPathComponent(version)
    }()
    private var recorder: URL { plugin.appendingPathComponent("bin/MeetingRecorder.app") }
    private lazy var cache: URL = {
        if let data = try? Data(contentsOf: plugin.appendingPathComponent(".mcp.json")),
           let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let servers = config["mcpServers"] as? [String: Any],
           let server = servers["meeting-notes"] as? [String: Any],
           let env = server["env"] as? [String: String], let path = env["MEETING_NOTES_HOME"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AI Meeting Notes/cache")
    }()
    private var setup: NSWindow!
    private var library: MeetingLibraryWindow?
    private var navigation: LibraryNavigation?
    private var backItem: NSMenuItem!
    private let titleField = NSTextField(string: "")
    private let modes = NSPopUpButton()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let detection = NSButton(checkboxWithTitle: "Ask to record online meetings", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let record = NSButton()
    private let retry = NSButton()
    private let worker = DispatchQueue(label: "ai-meeting-notes.controls")

    static func main() {
        let delegate = ApplicationsLauncher()
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
#if NAVIGATION_FIXTURE
        cache = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        NSApp.setActivationPolicy(.accessory)
#else
        UserDefaults.standard.addSuite(named: "com.johnhernandez.ai-meeting-notes.recorder")
        NSApp.setActivationPolicy(.regular)
#endif
        let menu = NSMenu()
        let appMenu = NSMenu()
        menu.addItem(withTitle: "AI Meeting Notes", action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "Recording controls", action: #selector(returnToSetup), keyEquivalent: "n").target = self
        let meetings = appMenu.addItem(withTitle: "Meetings…", action: #selector(showLibrary), keyEquivalent: "m")
        meetings.keyEquivalentModifierMask = [.command, .shift]
        meetings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit AI Meeting Notes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        for (name, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                    ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        let windowMenu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        backItem = windowMenu.addItem(withTitle: "Back to Recorder", action: #selector(LibraryNavigation.goBack), keyEquivalent: "[")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menu
        buildSetup()
        showSetup()
#if NAVIGATION_FIXTURE
        DispatchQueue.main.async {
            NavigationFixture.run(setup: self.setup, title: self.titleField, mode: self.modes, back: self.backItem)
            NSApp.terminate(nil)
        }
#endif
    }

    private func buildSetup() {
        setup = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 360),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        setup.title = "AI Meeting Notes"
        setup.isReleasedWhenClosed = false
        setup.center()
        func add(_ control: NSView, _ y: CGFloat, _ height: CGFloat, _ x: CGFloat = 28, _ width: CGFloat = 414) {
            control.frame = NSRect(x: x, y: y, width: width, height: height)
            setup.contentView?.addSubview(control)
        }
        let heading = NSTextField(labelWithString: "Ready when you are")
        heading.font = .systemFont(ofSize: 26, weight: .semibold)
        add(heading, 296, 36)
        details.font = .systemFont(ofSize: 14)
        add(details, 242, 46)
        titleField.placeholderString = "Meeting title (optional)"
        titleField.setAccessibilityLabel("Meeting title")
        add(titleField, 199, 28)
        modes.addItems(withTitles: ["Online · Microphone + Mac audio", "In person · Microphone only"])
        modes.setAccessibilityLabel("Recording mode")
        modes.target = self
        modes.action = #selector(updateMode)
        add(modes, 155, 30)
        updateMode()
        record.title = "Record"
        record.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        record.imagePosition = .imageLeading
        record.bezelStyle = .rounded
        record.target = self
        record.action = #selector(start)
        add(record, 103, 36, 28, 110)
        add(NSButton(title: "Meetings…", target: self, action: #selector(showLibrary)), 103, 36, 144, 101)
        retry.title = "Retry a saved meeting…"
        retry.bezelStyle = .rounded
        retry.target = self
        retry.action = #selector(chooseRetry)
        add(retry, 103, 36, 251, 191)
        detection.target = self
        detection.action = #selector(toggleDetection)
        add(detection, 56, 28)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        add(status, 24, 22)
    }

    @objc private func updateMode() {
        details.stringValue = modes.indexOfSelectedItem == 1
            ? "Microphone only for in-person conversations.\nStop when finished to save your meeting to Spaces."
            : "Microphone + Mac system audio.\nAudio from all Mac apps will be included."
    }

    @MainActor @objc private func returnToSetup() {
        if let window = library?.window, window.isVisible || window.isMiniaturized {
            navigation?.goBack()
        } else { showSetup() }
    }

    private func showSetup() {
        guard let setup else { return }
        backItem.target = nil
        refreshDetection()
        if setup.isMiniaturized { setup.deminiaturize(nil) }
        setup.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logger.notice("Setup visible: \(setup.isVisible, privacy: .public), window \(setup.windowNumber, privacy: .public)")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let window = library?.window, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else { showSetup() }
        return false
    }

    @MainActor @objc private func showLibrary() {
        if library == nil {
            library = MeetingLibraryWindow(cache: cache)
            if let window = library?.window {
                navigation = LibraryNavigation(window: window) { [weak self] in self?.showSetup() }
            }
        }
        guard let library, let window = library.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if window.isVisible { window.makeKeyAndOrderFront(nil) }
        else { library.open() }
        if window.isVisible {
            backItem.target = navigation
            setup.orderOut(nil)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { refreshDetection() }

    private func refreshDetection() {
        guard detection.isEnabled else { return }
        let data = try? Data(contentsOf: cache.appendingPathComponent("watcher.json"))
        let info = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let fresh = Date().timeIntervalSince1970 - (info?["heartbeat"] as? Double ?? 0) < 30
        let state = fresh ? info?["state"] as? String : nil
        detection.state = state == "watching" || state == "needs_accessibility" ? .on : .off
        status.stringValue = state == "needs_accessibility" ? "Allow Accessibility for MeetingRecorder to detect calls." :
            (state == "watching" ? "Meeting detection is on." : "Meeting detection is off.")
    }

    @objc private func toggleDetection() {
        let enable = detection.state == .on
        let code = "import sys; from core import Store; Store(sys.argv[1]).detection(enabled=sys.argv[2]=='on')"
        run(["-c", code, cache.path, enable ? "on" : "off"], button: detection) { _ in
            self.status.stringValue = enable ? "Starting detection…" : "Stopping detection…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.refreshDetection() }
        }
    }

    @objc private func start() {
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = modes.indexOfSelectedItem == 1 ? "in_person" : "online"
        run(["main.py", "--manual-start=" + (title.isEmpty ? "Meeting" : String(title.prefix(180))),
             "--mode", mode, "--home", cache.path], button: record) { _ in self.setup.orderOut(nil) }
    }

    private struct Saved: Decodable { let id, date, title: String }
    @objc private func chooseRetry() {
        run(["main.py", "--retryable-meetings", "--home", cache.path], button: retry) { data in
            let items = try JSONDecoder().decode([Saved].self, from: data)
            let alert = NSAlert()
            guard !items.isEmpty else {
                alert.messageText = "No saved meetings to retry"
                alert.runModal()
                return
            }
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 390, height: 32))
            for item in items { picker.menu?.addItem(NSMenuItem(title: "\(item.date) — \(item.title)", action: nil, keyEquivalent: "")) }
            picker.selectItem(at: 0)
            alert.messageText = "Retry a saved meeting"
            alert.accessoryView = picker
            alert.addButton(withTitle: "Retry save")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn, items.indices.contains(picker.indexOfSelectedItem) else { return }
            let id = items[picker.indexOfSelectedItem].id
            guard id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else { throw CocoaError(.fileReadCorruptFile) }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = ["--process-dir", self.cache.appendingPathComponent(id).path, "--cache", self.cache.path]
            NSWorkspace.shared.openApplication(at: self.recorder, configuration: configuration) { _, error in
                if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
            }
        }
    }

    private func run(_ arguments: [String], button: NSButton, completion: @escaping (Data) throws -> Void) {
        guard button.isEnabled else { return }
        button.isEnabled = false
        let directory = plugin.appendingPathComponent("server")
        worker.async {
            let result = Result<Data, Error> {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.currentDirectoryURL = directory
                process.arguments = ["python3"] + arguments
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
                process.environment = environment
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw NSError(domain: "MeetingNotes", code: 1, userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
                }
                return data
            }
            DispatchQueue.main.async {
                button.isEnabled = true
                do { try completion(result.get()) }
                catch { self.refreshDetection(); NSAlert(error: error).runModal() }
            }
        }
    }
}
