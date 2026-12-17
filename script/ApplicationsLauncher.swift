import AppKit
import OSLog
import SwiftUI

// One visible app. Recorder instances remain independent, stoppable accessory processes.
@main
@MainActor
final class ApplicationsLauncher: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.johnhernandez.ai-meeting-notes.launcher", category: "Windows")
    private let installed: URL = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/plugins/cache/ai-meeting-notes-local/ai-meeting-notes")
            .appendingPathComponent(version)
    }()
    private var plugin: URL {
#if NAVIGATION_FIXTURE
        URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
#else
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/MeetingRuntime")
#endif
    }
    private var recorder: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MeetingRecorder.app") }
    private lazy var cache: URL = {
        if let data = try? Data(contentsOf: installed.appendingPathComponent(".mcp.json")),
           let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let servers = config["mcpServers"] as? [String: Any],
           let server = servers["meeting-notes"] as? [String: Any],
           let env = server["env"] as? [String: String], let path = env["MEETING_NOTES_HOME"], path.hasPrefix("/") {
            UserDefaults.standard.set(path, forKey: "recorder.cachePath")
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let path = UserDefaults.standard.string(forKey: "recorder.cachePath"), path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AI Meeting Notes/cache")
    }()
    private var setup: NSWindow!
    private var options: CaptureOptions!
    private var settingsWindow: NSWindow?
    private lazy var settings = CompanionSettings(LauncherService(plugin: plugin, recorder: recorder, cache: cache))
    private var maintenanceTimer: Timer?
    private var ticks = 0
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
        appMenu.addItem(withTitle: "Dashboard", action: #selector(dashboard), keyEquivalent: "1").target = self
        appMenu.addItem(withTitle: "Sync Center", action: #selector(syncCenter), keyEquivalent: "2").target = self
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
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
#if NAVIGATION_FIXTURE
        showSetup()
        DispatchQueue.main.async {
            NavigationFixture.run(setup: self.setup, title: self.titleField, mode: self.modes, back: self.backItem)
            self.dashboard()
            precondition(self.library?.window?.isVisible == true && !self.setup.isVisible)
            self.syncCenter()
            self.returnToSetup()
            precondition(self.setup.isVisible && self.library?.window?.isVisible == false)
            self.showSettings()
            NavigationFixture.settings(self.settings, window: self.settingsWindow!, setup: self.setup)
            NSApp.terminate(nil)
        }
#else
        configureCompanion()
#endif
    }

    private func configureCompanion() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["recorder.openDashboard": true])
        NotificationCenter.default.addObserver(self, selector: #selector(prepareMeeting(_:)),
            name: Notification.Name("MeetingSetupRequested"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showSettings),
            name: Notification.Name("MeetingSettingsRequested"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showSettings),
            name: Notification.Name("com.johnhernandez.ai-meeting-notes.showSettings"), object: nil)
        settings.onCheck = { [weak self] in self?.testSound() }
        settings.onDone = { [weak self] in
            guard let self else { return }
            settings.clearSecrets()
            if settings.locked { NSApp.hide(nil); return }
            let first = !defaults.bool(forKey: "recorder.welcomed")
            defaults.set(true, forKey: "recorder.welcomed")
            settingsWindow?.orderOut(nil)
            if first && defaults.bool(forKey: "recorder.openDashboard") { dashboard() }
            else if library?.window?.isVisible != true { showSetup() }
        }
        settings.onVaultChange = { [weak self] in
            guard let self else { return }
            library?.close()
            navigation = nil
            library = nil
            titleField.stringValue = ""
            reloadOptions()
            if settings.locked {
                setup.orderOut(nil)
                if settingsWindow?.isVisible == true { showSettings() }
                return
            }
            showSettings()
        }
        settings.onChange = { [weak self] in
            if self?.options.hasOverrides == false { self?.reloadOptions() }
            self?.settings.sync("sync")
        }
        settings.canRestart = { [weak self] in
            guard let self else { return false }
            return titleField.stringValue.isEmpty && !options.hasOverrides && record.isEnabled &&
                retry.isEnabled && detection.isEnabled &&
                library?.window?.isVisible != true && library?.window?.isMiniaturized != true &&
                library?.window?.attachedSheet == nil &&
                !NSApp.windows.contains { $0.attachedSheet != nil || $0.isDocumentEdited }
        }
        settings.onReady = { [weak self] in
            guard let self else { return }
            if settings.locked {
                showSettings()
                return
            }
            if setup.isVisible || settingsWindow?.isVisible == true || library?.window?.isVisible == true {
                try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
                    .write(to: cache.appendingPathComponent("launcher-ready"), options: .atomic)
            }
            settings.sync("startup")
            checkUpdatesIfDue()
            if maintenanceTimer == nil {
                maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.maintain() }
                }
            }
        }
        settings.enableShortcut(settings.globalShortcut)
        let locked = (try? cache.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            && !FileManager.default.fileExists(atPath: cache.path)
        if locked || !defaults.bool(forKey: "recorder.welcomed") { showSettings() }
        else if defaults.bool(forKey: "recorder.openDashboard") { dashboard() }
        else { showSetup() }
        settings.run("inspect")
    }

    private func maintain() {
        guard !settings.locked, !settings.busy, !settings.updating else { return }
        ticks += 1
        checkUpdatesIfDue()
        guard !settings.updating else { return }
        if settings.saved.retentionDays > 0 && ticks % 10 == 0 { settings.sync("maintain") }
        else if !settings.saved.exchange.isEmpty { settings.sync("sync") }
    }

    private func checkUpdatesIfDue() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "recorder.autoUpdate"), !settings.updating,
              settings.autoRestartSafe,
              Date().timeIntervalSince1970 - defaults.double(forKey: "recorder.lastCheck") > 86400 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: "recorder.lastCheck")
        settings.update("checkUpdate", automatic: true)
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 620),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            panel.title = "AI Meeting Notes Settings"
            panel.contentMinSize = NSSize(width: 740, height: 545)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: SettingsView(model: settings))
            NotificationCenter.default.addObserver(self, selector: #selector(settingsClosing),
                name: NSWindow.willCloseNotification, object: panel)
            panel.center()
            settingsWindow = panel
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func settingsClosing() {
        settings.clearSecrets()
        if !settings.locked && !setup.isVisible && library?.window?.isVisible != true { showSetup() }
    }

    func applicationDidHide(_ notification: Notification) { settings.clearSecrets() }

    @objc private func testSound() {
        guard !settings.locked, !settings.changingVault else { showSettings(); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--audio-check", "--mode", modes.indexOfSelectedItem == 1 ? "in_person" : "online",
                                   "--cache", cache.path]
        NSWorkspace.shared.openApplication(at: recorder, configuration: configuration) { _, error in
            if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
        }
    }

    private func reloadOptions() {
        options?.removeFromSuperview()
        options = CaptureOptions(cache: cache)
        options.setFrameOrigin(NSPoint(x: 28, y: 183))
        setup.contentView?.addSubview(options)
    }

    @objc private func prepareMeeting(_ event: Notification) {
        if let title = event.object as? String { titleField.stringValue = String(title.prefix(180)) }
        returnToSetup()
    }

    private func buildSetup() {
        setup = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 482),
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
        add(heading, 422, 36)
        details.font = .systemFont(ofSize: 14)
        add(details, 370, 46)
        titleField.placeholderString = "Meeting title (optional)"
        titleField.setAccessibilityLabel("Meeting title")
        add(titleField, 330, 28)
        modes.addItems(withTitles: ["Online · Microphone + Mac audio", "In person · Microphone only"])
        modes.setAccessibilityLabel("Recording mode")
        modes.target = self
        modes.action = #selector(updateMode)
        add(modes, 285, 30)
        updateMode()
        reloadOptions()
        add(NSButton(title: "Sound test…", target: self, action: #selector(testSound)), 145, 32, 28, 130)
        add(NSButton(title: "Dashboard", target: self, action: #selector(dashboard)), 145, 32, 164, 134)
        add(NSButton(title: "Settings…", target: self, action: #selector(showSettings)), 145, 32, 304, 138)
        record.title = "Record"
        record.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        record.imagePosition = .imageLeading
        record.bezelStyle = .rounded
        record.bezelColor = .systemRed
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
            ? "Microphone only for in-person conversations.\nConfirm everyone agrees before recording."
            : "Microphone + Mac system audio.\nAudio from all Mac apps will be included."
    }

    @MainActor @objc private func returnToSetup() {
        if let window = library?.window, window.isVisible || window.isMiniaturized {
            navigation?.goBack()
        } else { showSetup() }
    }

    private func showSetup() {
        guard let setup else { return }
        if settings.locked || settings.changingVault { showSettings(); return }
        backItem.target = nil
        refreshDetection()
        if setup.isMiniaturized { setup.deminiaturize(nil) }
        setup.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logger.notice("Setup visible: \(setup.isVisible, privacy: .public), window \(setup.windowNumber, privacy: .public)")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if settings.locked || settingsWindow?.isVisible == true { showSettings(); return false }
        if let window = library?.window, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else { showSetup() }
        return false
    }

    @objc private func showLibrary() { present(.library) }
    @objc private func dashboard() { present(.home) }
    @objc private func syncCenter() { present(.sync) }

    private func present(_ page: ToolPage) {
        guard !settings.locked, !settings.changingVault else { showSettings(); return }
        if library == nil {
            library = MeetingLibraryWindow(cache: cache, plugin: plugin)
            if let window = library?.window {
                navigation = LibraryNavigation(window: window) { [weak self] in self?.showSetup() }
            }
        }
        guard let library, let window = library.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        switch page {
        case .home: library.openDashboard()
        case .sync: library.openSyncCenter()
        default: library.open()
        }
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
        guard !settings.locked, !settings.changingVault else { refreshDetection(); showSettings(); return }
        let enable = detection.state == .on
        let code = "import sys; from core import Store; Store(sys.argv[1]).detection(enabled=sys.argv[2]=='on')"
        run(["-c", code, cache.path, enable ? "on" : "off"], button: detection) { _ in
            self.status.stringValue = enable ? "Starting detection…" : "Stopping detection…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.refreshDetection() }
        }
    }

    @objc private func start() {
        guard !settings.locked, !settings.changingVault else { showSettings(); return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = modes.indexOfSelectedItem == 1 ? "in_person" : "online"
        run(["main.py", "--manual-start=" + (title.isEmpty ? "Meeting" : String(title.prefix(180))),
             "--mode", mode, "--home", cache.path] + options.arguments, button: record) { _ in
            self.setup.orderOut(nil)
            if self.titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == title {
                self.titleField.stringValue = ""
            }
            self.reloadOptions()
        }
    }

    private struct Saved: Decodable { let id, date, title: String }
    @objc private func chooseRetry() {
        guard !settings.locked, !settings.changingVault else { showSettings(); return }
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
                process.arguments = ["python3", "-B"] + arguments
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
