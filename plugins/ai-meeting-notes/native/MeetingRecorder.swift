import AppKit
import ApplicationServices
import AVFoundation
import CoreMedia
import ScreenCaptureKit

private struct SavedMeeting: Decodable {
    let id: String
    let title: String
    let date: String
}

final class Recorder: NSObject, NSApplicationDelegate {
    var directory: URL?
    var mode = "online"
    var maxMinutes = 180
    var inputs: CaptureInputs?
    var audioCheck: CaptureAudioCheck?
    var assembling = false
    var timer: Timer?
    var statusItem: NSStatusItem?
    var window: NSWindow?
    var meetingLibrary: MeetingLibraryWindow?
    private var libraryNavigation: LibraryNavigation?
    private var libraryBackItem: NSMenuItem?
    var state = "idle"
    var message = ""
    var terminalProgress = false
    var startTime = Date()
    var baseline = CMClockGetTime(CMClockGetHostTimeClock()).seconds
    var finishing = false
    var acceptingAudio = true // Access only on audioQueue.
    var processingTimer: Timer?
    var processingURL: URL?
    var processingLaunching = false
    var finalRecorderReceipt: Data?
    let storage = CaptureStorage()
    var audioQueue: DispatchQueue { storage.queue }
    let titleLabel = NSTextField(labelWithString: "AI Meeting Notes")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let durationLabel = NSTextField(labelWithString: "")
    var stopButton: NSButton?
    let microphoneMeter = MicrophoneMeter()
    let systemMeter = MicrophoneMeter()
    let captions = CaptureCaptions()
    var captionsEnabled = false
    var captionLabel = NSTextField(wrappingLabelWithString: "")
    var captionsButton: NSButton?
    var pauseButton: NSButton?
    var bookmarkButton: NSButton?
    var microphonePicker: NSPopUpButton?
    var replacementPicker: NSPopUpButton?
    var switchInputButton: NSButton?
    var microphoneLost = false
    var checkingReplacement = false
    var inputInterruptions: [Double] = []
    var manualOptions: CaptureOptions?
    var reviewRequired = false
    let preflightLabel = NSTextField(labelWithString: "")
    var bookmarks: [CaptureBookmark] = []
    var timeline = CaptureTimeline(baseline: CMClockGetTime(CMClockGetHostTimeClock()).seconds)
    var paused = false
    var lastSpaceCheck = ProcessInfo.processInfo.systemUptime
    var lowDiskSpace = false
    var meterStart = ProcessInfo.processInfo.systemUptime
    var callEndGate = CallEndGate()
    var observedRecording: URL?
    var callMayHaveEnded = false
    var recordingIndicator: RecordingIndicator?
    var indicatorTimer: Timer?
    var manualTitleField: NSTextField?
    var manualModePicker: NSPopUpButton?
    var recordButton: NSButton?
    var manualStartBusy = false
    var choosingSavedMeeting = false
    var detectionTimer: Timer?
    var detectionGate = DetectionGate()
    var detectionBusy = false
    var detectorLock: Int32 = -1
    var detectionEnabled = false
    let detectionQueue = DispatchQueue(label: "com.johnhernandez.meeting-notes.detect")
    var detectionCheckbox: NSButton?
    var accessibilityButton: NSButton?
    var lastDetectionStatus = "stopped"

    var containingApp: URL? {
        let helpers = Bundle.main.bundleURL.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }

    var pluginRoot: URL {
        if let containingApp { return containingApp.appendingPathComponent("Contents/Resources/MeetingRuntime") }
        return Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    }
    var cacheDirectory: URL {
        if let path = argument("--cache") { return URL(fileURLWithPath: path, isDirectory: true) }
        if let directory { return directory.deletingLastPathComponent() }
        if let data = try? Data(contentsOf: pluginRoot.appendingPathComponent(".mcp.json")),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let servers = json["mcpServers"] as? [String: Any], let server = servers["meeting-notes"] as? [String: Any],
           let env = server["env"] as? [String: String], let home = env["MEETING_NOTES_HOME"] {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AI Meeting Notes/cache")
    }

    func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        mode = argument("--mode") ?? "online"
        if CommandLine.arguments.contains("--audio-check") {
            NSApp.setActivationPolicy(.accessory)
            showAudioCheck()
            return
        }
        maxMinutes = Int(argument("--max-minutes") ?? "180") ?? 180
        if let path = argument("--capture-dir") { directory = URL(fileURLWithPath: path, isDirectory: true) }
        let backgroundDetection = directory == nil && CommandLine.arguments.contains("--watch")
        let indicatorPreview = CommandLine.arguments.contains("--preview-indicator")
        let libraryOnly = directory == nil && CommandLine.arguments.contains("--meetings")
        let helper = !libraryOnly && (backgroundDetection || directory != nil || argument("--process-dir") != nil || indicatorPreview || argument("--test-stop") != nil)
        // Only the launcher owns a Dock entry. Capture/progress windows and
        // the floating Stop control remain visible as accessory-app windows.
        NSApp.setActivationPolicy(helper || containingApp != nil ? .accessory : .regular)
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        let commands = NSMenu()
        let meetings = NSMenuItem(title: "Meetings…", action: #selector(showMeetingLibrary), keyEquivalent: "m")
        meetings.keyEquivalentModifierMask = [.command, .shift]
        meetings.target = self
        commands.addItem(meetings)
        libraryBackItem = commands.addItem(withTitle: "Back to Recorder", action: #selector(LibraryNavigation.goBack), keyEquivalent: "[")
        commands.addItem(NSMenuItem(title: "Quit AI Meeting Notes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = commands
        appMenu.addItem(appItem)
        NSApp.mainMenu = appMenu
        NotificationCenter.default.addObserver(self, selector: #selector(showRequestedSettings(_:)),
                                               name: Notification.Name("MeetingSettingsRequested"), object: nil)
        setupWindow(show: !backgroundDetection && !indicatorPreview && !libraryOnly)
        if indicatorPreview {
            // UI-only preview: never request permissions or initialize capture.
            showIndicator(preview: true)
            return
        }
        if let path = argument("--test-stop") {
            // Synthetic finalized-audio fixture only. This branch never calls startCapture.
            directory = URL(fileURLWithPath: path, isDirectory: true)
            mode = "in_person"
            finish(error: nil)
            return
        }
        if let path = argument("--process-dir") {
            directory = URL(fileURLWithPath: path, isDirectory: true)
            finishing = true
            acceptingAudio = false
            state = "stopped"
            let button = NSButton(title: "Retry", target: self, action: #selector(retryProcessing))
            button.bezelStyle = .rounded
            button.frame = NSRect(x: 28, y: 24, width: 180, height: 34)
            window?.contentView?.addSubview(button)
            stopButton = button
            beginProcessing(retry: true)
            return
        }
        if directory == nil {
            titleLabel.stringValue = "Ready when you are"
            setupManualControls()
            NotificationCenter.default.addObserver(self, selector: #selector(showRequestedSetup(_:)),
                                                   name: Notification.Name("MeetingSetupRequested"), object: nil)
            durationLabel.stringValue = "Recording has not started."
            let checkbox = NSButton(checkboxWithTitle: "Ask to record online meetings", target: self, action: #selector(toggleDetection))
            checkbox.frame = NSRect(x: 28, y: 24, width: 260, height: 30)
            window?.contentView?.addSubview(checkbox)
            detectionCheckbox = checkbox
            let permission = NSButton(title: "Enable Accessibility", target: self, action: #selector(requestDetectionAccess))
            permission.bezelStyle = .rounded
            permission.frame = NSRect(x: 292, y: 24, width: 155, height: 30)
            permission.isHidden = AXIsProcessTrusted()
            window?.contentView?.addSubview(permission)
            accessibilityButton = permission
            setupIdleMenu()
            if libraryOnly {
                showMeetingLibrary()
            } else if CommandLine.arguments.contains("--watch") {
                let forced = CommandLine.arguments.contains("--enable-detection")
                checkbox.state = !forced && UserDefaults.standard.object(forKey: "meetingDetectionEnabled") as? Bool == false ? .off : .on
                if forced { UserDefaults.standard.set(true, forKey: "meetingDetectionEnabled") }
                if checkbox.state == .on { enableDetection(prompt: false) }
            }
            return
        }
        guard ["online", "in_person"].contains(mode), (1...480).contains(maxMinutes) else {
            fail("Invalid capture mode or recording duration.")
            return
        }
        if let directory, let data = try? Data(contentsOf: directory.appendingPathComponent("meeting.json")),
           let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            reviewRequired = metadata["review"] as? Bool == true
        }
        state = "starting"
        detailLabel.stringValue = "Preparing \(mode == "online" ? "microphone and Mac audio" : "microphone")…\nGrant access in the macOS permission prompts."
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.title = "◉ Preparing"
        let menu = NSMenu()
        let item = NSMenuItem(title: "Stop meeting recording", action: #selector(stopFromUI), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        let controls = NSMenuItem(title: "Show recording controls", action: #selector(showProcessing), keyEquivalent: "")
        controls.target = self
        menu.addItem(controls)
        for (title, action, key) in [("Pause or resume", #selector(togglePause), "p"),
                                    ("Add bookmark", #selector(addBookmark), "b"),
                                    ("Stop and save", #selector(stopFromUI), "s")] {
            let shortcut = NSMenuItem(title: title, action: action, keyEquivalent: key)
            shortcut.target = self
            shortcut.keyEquivalentModifierMask = [.command, .shift]
            commands.addItem(shortcut)
            let control = NSMenuItem(title: title, action: action, keyEquivalent: "")
            control.target = self
            if key != "s" { menu.addItem(control) }
        }
        statusItem?.menu = menu
        let button = NSButton(title: "Stop recording", target: self, action: #selector(stopFromUI))
        button.bezelStyle = .rounded
        button.frame = NSRect(x: 28, y: 24, width: 180, height: 34)
        window?.contentView?.addSubview(button)
        stopButton = button
        setupCaptureControls()
        persist()
        let heartbeat = Timer(timeInterval: 1, target: self, selector: #selector(heartbeatTick), userInfo: nil, repeats: true)
        timer = heartbeat
        RunLoop.main.add(heartbeat, forMode: .common)
        Task { await self.startCapture() }
    }

    func setupWindow(show: Bool = true) {
        let idle = directory == nil && argument("--process-dir") == nil && argument("--test-stop") == nil
        let height: CGFloat = idle ? 580 : (directory == nil ? 330 : 382)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: height),
                           styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        win.title = "AI Meeting Notes"
        win.isReleasedWhenClosed = false
        titleLabel.font = .systemFont(ofSize: 26, weight: .semibold)
        titleLabel.frame = NSRect(x: 28, y: height - 72, width: 414, height: 36)
        detailLabel.font = .systemFont(ofSize: 14)
        detailLabel.frame = NSRect(x: 28, y: 90, width: 414, height: 150)
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        durationLabel.frame = NSRect(x: 28, y: 60, width: 414, height: 24)
        win.contentView?.addSubview(titleLabel)
        win.contentView?.addSubview(detailLabel)
        win.contentView?.addSubview(durationLabel)
        win.center()
        if show {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        window = win
    }

    @MainActor func setupManualControls() {
        detailLabel.frame = NSRect(x: 28, y: 441, width: 414, height: 54)
        let title = NSTextField(string: "")
        title.placeholderString = "Meeting title (optional)"
        title.setAccessibilityLabel("Meeting title")
        title.frame = NSRect(x: 28, y: 402, width: 414, height: 28)
        window?.contentView?.addSubview(title)
        manualTitleField = title
        let modes = NSPopUpButton(frame: NSRect(x: 28, y: 361, width: 414, height: 30), pullsDown: false)
        modes.addItems(withTitles: ["Online · Microphone + Mac audio", "In person · Microphone only"])
        modes.target = self
        modes.action = #selector(manualModeChanged)
        modes.setAccessibilityLabel("Recording mode")
        window?.contentView?.addSubview(modes)
        manualModePicker = modes
        let picker = NSPopUpButton(frame: NSRect(x: 28, y: 320, width: 294, height: 30), pullsDown: false)
        picker.target = self
        picker.action = #selector(selectMicrophone)
        picker.setAccessibilityLabel("Microphone input")
        window?.contentView?.addSubview(picker)
        microphonePicker = picker
        let check = NSButton(title: "Test sound…", target: self, action: #selector(showAudioCheck))
        check.frame = NSRect(x: 328, y: 320, width: 114, height: 30)
        window?.contentView?.addSubview(check)
        resetManualOptions()
        preflightLabel.frame = NSRect(x: 28, y: 193, width: 414, height: 22)
        preflightLabel.font = .systemFont(ofSize: 12)
        preflightLabel.textColor = .secondaryLabelColor
        preflightLabel.lineBreakMode = .byTruncatingTail
        window?.contentView?.addSubview(preflightLabel)
        if window?.isVisible == true { refreshInputs() }
        let button = NSButton(title: "Record", target: self, action: #selector(startManualRecording))
        button.setAccessibilityLabel("Record meeting")
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.frame = NSRect(x: 28, y: 145, width: 110, height: 36)
        window?.contentView?.addSubview(button)
        recordButton = button
        let retry = NSButton(title: "Retry a saved meeting…", target: self, action: #selector(chooseSavedMeeting))
        retry.bezelStyle = .rounded
        retry.frame = NSRect(x: 251, y: 145, width: 191, height: 36)
        window?.contentView?.addSubview(retry)
        let meetings = NSButton(title: "Meetings…", target: self, action: #selector(showMeetingLibrary))
        meetings.bezelStyle = .rounded
        meetings.frame = NSRect(x: 144, y: 145, width: 101, height: 36)
        window?.contentView?.addSubview(meetings)
        durationLabel.frame = NSRect(x: 28, y: 91, width: 414, height: 44)
        durationLabel.font = .systemFont(ofSize: 12)
        manualModeChanged()
    }

    @MainActor private func resetManualOptions() {
        manualOptions?.removeFromSuperview()
        let options = CaptureOptions(cache: cacheDirectory)
        options.frame.origin = NSPoint(x: 28, y: 230)
        window?.contentView?.addSubview(options)
        manualOptions = options
    }

    @objc func showRequestedSetup(_ notification: Notification) {
        manualTitleField?.stringValue = String(((notification.object as? String) ?? "").prefix(180))
        showDetectionSettings()
    }

    @MainActor @objc func showRequestedSettings(_ notification: Notification) {
        if let containingApp {
            NSWorkspace.shared.openApplication(at: containingApp, configuration: NSWorkspace.OpenConfiguration()) { app, _ in
                guard app != nil else { return }
                DistributedNotificationCenter.default().postNotificationName(
                    Notification.Name("com.johnhernandez.ai-meeting-notes.showSettings"),
                    object: nil, userInfo: nil, deliverImmediately: true)
            }
        } else if manualModePicker != nil {
            showDetectionSettings()
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = ["--cache", cacheDirectory.path]
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        }
    }

    func refreshInputs() {
        guard let picker = microphonePicker else { return }
        CapturePreflight.populate(picker, selected: CapturePreflight.selectedUID)
        manualModeChanged()
    }

    @objc func selectMicrophone() {
        CapturePreflight.select(microphonePicker?.selectedItem?.representedObject as? String)
        manualModeChanged()
    }

    @MainActor @objc func showAudioCheck() {
        let standalone = CommandLine.arguments.contains("--audio-check")
        if audioCheck == nil {
            audioCheck = CaptureAudioCheck(standalone: standalone) { [weak self] in
                guard let self else { return false }
                return !self.manualStartBusy && self.activeCapture() == nil
            }
            audioCheck?.onSelectionChanged = { [weak self] in self?.refreshInputs() }
        }
        audioCheck?.open(online: standalone ? mode == "online" : manualModePicker?.indexOfSelectedItem != 1)
    }

    @objc func manualModeChanged() {
        if window?.isVisible == true {
            preflightLabel.stringValue = CapturePreflight.summary(at: cacheDirectory, online: manualModePicker?.indexOfSelectedItem != 1)
            preflightLabel.toolTip = preflightLabel.stringValue
        }
        detailLabel.stringValue = manualModePicker?.indexOfSelectedItem == 1
            ? "Microphone only for in-person conversations.\nStop when finished to prepare your notes."
            : "Microphone + Mac system audio.\nAudio from all Mac apps will be included."
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if manualModePicker != nil, window?.isVisible == true { refreshInputs() }
    }

    @MainActor @objc func startManualRecording() {
        guard !manualStartBusy else { return }
        let value = manualTitleField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = value.isEmpty ? "Meeting" : String(value.prefix(180))
        let mode = manualModePicker?.indexOfSelectedItem == 1 ? "in_person" : "online"
        manualStartBusy = true
        recordButton?.isEnabled = false
        audioCheck?.finish("Sound check stopped before recording.")
        let options = manualOptions?.arguments ?? []
        launchRecording(title: title, mode: mode, manual: true, options: options)
    }

    @MainActor func showIndicator(preview: Bool = false) {
        let indicator = RecordingIndicator(preview: preview, online: mode == "online") { [weak self] in
            if preview { self?.indicatorTimer?.invalidate(); NSApp.terminate(nil) }
            else { self?.stopFromUI() }
        }
        if !preview {
            indicator.onPause = { [weak self] in self?.togglePause() }
            indicator.onBookmark = { [weak self] in self?.addBookmark() }
        }
        recordingIndicator = indicator
        indicator.orderFrontRegardless()
        window?.orderOut(nil)
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(refreshIndicator),
                          userInfo: preview ? ProcessInfo.processInfo.systemUptime : nil, repeats: true)
        indicatorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @MainActor @objc private func refreshIndicator(_ timer: Timer) {
        guard let indicator = recordingIndicator else { return }
        if let previewStart = timer.userInfo as? Double {
            let elapsed = ProcessInfo.processInfo.systemUptime - previewStart
            let level = Float(max(0, sin(elapsed * 2.7)) * (0.3 + 0.4 * abs(sin(elapsed * 7))))
            indicator.update(seconds: Int(elapsed), level: level, system: level * 0.6)
        } else {
            indicator.update(seconds: Int(elapsed), level: microphoneMeter.level(), system: systemMeter.level())
        }
    }

    @MainActor func startCapture() async {
        do {
            guard !finishing, let directory else { return }
            if let available = CapturePreflight.freeSpace(at: directory), available < CapturePreflight.minimumFreeSpace {
                throw captureError("Less than 256 MB of storage remains. Free up space before recording.")
            }
            let session = CaptureInputs(queue: audioQueue, sample: { [weak self] buffer, name, timestamp in
                self?.append(buffer, name: name, timestamp: timestamp)
            }, failed: { [weak self] error in self?.captureFailed(error) },
               interrupted: { [weak self] reason in self?.inputLost(reason) })
            inputs = session
            try await session.start(online: mode == "online", uid: CapturePreflight.selectedUID) { self.startClock() }
            guard !finishing else { return }
            state = "recording"
            titleLabel.stringValue = "Recording your meeting"
            pauseButton?.isEnabled = true
            bookmarkButton?.isEnabled = true
            captionsButton?.isEnabled = true
            replacementPicker?.isEnabled = true
            switchInputButton?.isEnabled = true
            refreshReplacementPicker()
            detailLabel.stringValue = mode == "online" ? "Microphone + all Mac audio. Use headphones to reduce echo." : "Microphone only. Keep it near the conversation."
            statusItem?.button?.contentTintColor = .systemRed
            showIndicator()
            if microphoneLost {
                titleLabel.stringValue = "Choose a microphone"
                detailLabel.stringValue = "The microphone disconnected. Choose a replacement below or stop to save."
                showProcessing()
            }
            persist()
        } catch { captureFailed(error) }
    }

    @MainActor private func captureFailed(_ error: Error) {
        if mode == "online", CapturePreflight.macAudioDenied(error) {
            finish(error: "macOS blocked Mac audio. " + CapturePreflight.macAudioHelp, showAudioHelp: true)
        } else {
            fail(error.localizedDescription)
        }
    }

    func captureError(_ message: String) -> NSError {
        NSError(domain: "MeetingRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func append(_ buffer: AVAudioPCMBuffer, name: String, timestamp: Double) {
        guard acceptingAudio, let directory, let adjusted = timeline.adjusted(timestamp) else { return }
        let meter = name == "microphone" ? microphoneMeter : systemMeter
        meter.update(buffer)
        if name == (mode == "online" ? "system" : "microphone") { captions.append(buffer) }
        do {
            try storage.append(buffer, name: name, directory: directory, baseline: baseline, at: adjusted)
        } catch {
            DispatchQueue.main.async { self.fail(error.localizedDescription) }
        }
    }

    @MainActor @objc private func heartbeatTick(_ timer: Timer) { tick() }

    @MainActor func tick() {
        guard let directory = directory, !finishing else { return }
        let seconds = Int(elapsed)
        if state == "recording" {
            let clock = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            let quiet = [microphoneMeter.quiet(since: meterStart) ? "mic" : nil,
                         mode == "online" && systemMeter.quiet(since: meterStart) ? "Mac audio" : nil].compactMap { $0 }
            let now = ProcessInfo.processInfo.systemUptime
            if checkingReplacement, !microphoneLost, microphoneMeter.testResult != .noSignal {
                checkingReplacement = false
                detailLabel.stringValue = "Receiving audio from the selected microphone."
            }
            if !paused, !microphoneLost, microphoneMeter.missing(since: meterStart, at: now) {
                inputLost("The microphone stopped sending audio.")
            }
            if now - lastSpaceCheck >= 15 {
                lastSpaceCheck = now
                if let free = CapturePreflight.freeSpace(at: directory) {
                    let reserve = storage.reserveBytes
                    lowDiskSpace = free - reserve < CapturePreflight.minimumFreeSpace
                    if free - reserve < 64 * 1024 * 1024 {
                        fail("Recording stopped to protect the captured audio. Free up storage, then retry saving.")
                        return
                    }
                }
            }
            let quietWarning = quiet.isEmpty || paused ? nil : "Quiet " + quiet.joined(separator: " + ")
            let warning = microphoneLost ? "Mic lost" : (lowDiskSpace ? "Low disk space" : quietWarning)
            let suffix = warning.map { " · " + $0 } ?? ""
            durationLabel.stringValue = clock + (paused ? " paused" : "") + suffix
            statusItem?.button?.title = (paused ? "⏸ " : "🔴 ") + clock + suffix
            recordingIndicator?.setWarning(warning)
            if !microphoneLost && !callMayHaveEnded && FileManager.default.fileExists(atPath: directory.appendingPathComponent("CALL-ENDED").path) {
                callMayHaveEnded = true
                titleLabel.stringValue = "Has your call ended?"
                detailLabel.stringValue = "Call controls disappeared. Stop to save, or close this window to continue."
                showProcessing()
            }
        } else {
            durationLabel.stringValue = "Waiting for permissions…"
        }
        persist()
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("STOP").path) || (state == "recording" && Date().timeIntervalSince(startTime) >= Double(maxMinutes * 60)) {
            stopFromUI()
        }
    }

    @MainActor func persist() {
        guard let directory = directory else { return }
        let trackData = storage.receipt
        var result: [String: Any] = ["state": state, "pid": ProcessInfo.processInfo.processIdentifier,
                                   "heartbeat": Date().timeIntervalSince1970, "mode": mode,
                                   "duration_seconds": elapsed, "paused": paused, "tracks": trackData]
        if !message.isEmpty { result["error"] = message }
        if !inputInterruptions.isEmpty { result["microphone_interruptions"] = inputInterruptions }
        do {
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            try data.write(to: directory.appendingPathComponent("recorder.json"), options: .atomic)
        } catch {
            // A write failure must end capture, otherwise the host cannot monitor/stop it.
            if !finishing { fail("Unable to save recording status: " + error.localizedDescription) }
        }
    }

    @MainActor @objc func stopFromUI() { finish(error: nil) }
    @MainActor func fail(_ message: String) { finish(error: message) }

    @MainActor func finish(error: String?, showAudioHelp: Bool = false) {
        guard !finishing, let directory else { return }
        finishing = true
        assembling = true
        let finalElapsed = elapsed
        // Stop delivering audio before any saving, assembly or workflow work.
        audioQueue.sync { acceptingAudio = false }
        inputs?.stop()
        inputs = nil
        captions.stop()
        for control in [pauseButton, bookmarkButton, captionsButton, switchInputButton] { control?.isHidden = true }
        replacementPicker?.isHidden = true
        captionLabel.isHidden = true
        detailLabel.frame = NSRect(x: 28, y: 90, width: 414, height: 192)
        detailLabel.toolTip = nil
        systemMeter.reset()
        indicatorTimer?.invalidate()
        indicatorTimer = nil
        recordingIndicator?.orderOut(nil)
        recordingIndicator = nil
        microphoneMeter.reset()
        timer?.invalidate()
        stopButton?.isEnabled = false
        titleLabel.stringValue = "Recording stopped"
        detailLabel.stringValue = "Closing and checking the saved audio…"
        statusItem?.button?.contentTintColor = nil
        statusItem?.button?.title = "◷ Finishing"
        state = "stopping"
        persist()
        if error == nil { window?.makeKeyAndOrderFront(nil) }
        // Joining a long meeting must not block the main thread or Stop.
        storage.finish(in: directory) { [weak self] archive, issue in
            self?.completeStop(archive, error: issue ?? error, elapsed: finalElapsed, showAudioHelp: showAudioHelp)
        }
    }

    @MainActor private func completeStop(_ archive: CaptureArchive?, error: String?, elapsed: Double, showAudioHelp: Bool) {
        assembling = false
        guard let directory else { return }
        let required = mode == "online" ? ["microphone", "system"] : ["microphone"]
        let complete = required.allSatisfy { (archive?.tracks[$0]?.frames ?? 0) > 0 }
        var issue = error
        if issue == nil, argument("--test-stop") == nil {
            if !complete { issue = "A required input did not deliver usable audio. Review the retained files." }
            else if archive?.hasDroppedSegments == true { issue = "Some audio segments could not be read. Review the partial recording before publishing." }
            else if microphoneLost || (checkingReplacement && !paused && microphoneMeter.testResult == .noSignal) {
                issue = "The microphone was disconnected when capture stopped. Review the partial recording before publishing."
            }
        }
        state = issue == nil ? "stopped" : "error"
        message = issue ?? ""
        do {
            let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(archive?.tracks ?? [:]))
            var result: [String: Any] = ["state": state, "pid": ProcessInfo.processInfo.processIdentifier,
                "heartbeat": Date().timeIntervalSince1970, "mode": mode, "tracks": saved,
                "duration_seconds": elapsed, "paused": false, "error": message]
            if !inputInterruptions.isEmpty { result["microphone_interruptions"] = inputInterruptions }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            finalRecorderReceipt = data
            try data.write(to: directory.appendingPathComponent("recorder.json"), options: .atomic)
            finalRecorderReceipt = nil
            if issue == nil, let archive {
                audioQueue.async { archive.discardCompletedSegments(in: directory) }
            }
        } catch {
            processingFailure("Recording stopped, but its final status could not be saved. " + error.localizedDescription)
            return
        }
        guard let issue else { beginProcessing(); return }
        terminalProgress = true
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item); statusItem = nil }
        titleLabel.stringValue = "Recording needs attention"
        detailLabel.stringValue = issue
        detailLabel.toolTip = issue
        let hasData = storage.hasData
        if complete || (archive == nil && hasData) {
            durationLabel.stringValue = "Inspect the retained audio before retrying."
            stopButton?.title = "Retry save"
            stopButton?.action = #selector(retryProcessing)
            stopButton?.isEnabled = true
        } else {
            durationLabel.stringValue = hasData ? "Some required audio is missing." : "No audio was saved."
            if showAudioHelp {
                stopButton?.title = "Open Privacy Settings"
                stopButton?.action = #selector(openAudioSettings)
                stopButton?.isEnabled = true
                let reveal = NSButton(title: "Show App in Finder", target: self, action: #selector(revealRecorder))
                reveal.frame = NSRect(x: 216, y: 24, width: 190, height: 34)
                window?.contentView?.addSubview(reveal)
            } else {
                stopButton?.title = "Recording controls"
                stopButton?.action = #selector(reopenRecorder)
                stopButton?.isEnabled = true
            }
        }
        if hasData && !showAudioHelp {
            let reveal = NSButton(title: "Inspect saved audio", target: self, action: #selector(showSavedAudio))
            reveal.frame = NSRect(x: 216, y: 24, width: 190, height: 34)
            window?.contentView?.addSubview(reveal)
        }
        showProcessing()
    }

    @objc func showSavedAudio() {
        guard let directory else { return }
        NSWorkspace.shared.open(directory)
    }

    @MainActor @objc private func reopenRecorder() {
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        window?.close()
    }

    func beginProcessing(retry: Bool = false) {
        guard let directory = directory else { return }
        terminalProgress = false
        if let data = try? Data(contentsOf: directory.appendingPathComponent("meeting.json")),
           let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            reviewRequired = metadata["review"] as? Bool == true
        }
        if let data = finalRecorderReceipt {
            do {
                try data.write(to: directory.appendingPathComponent("recorder.json"), options: .atomic)
                finalRecorderReceipt = nil
            } catch { processingFailure(error.localizedDescription); return }
        }
        if stopButton == nil {
            let button = NSButton(title: "Processing…", target: self, action: #selector(retryProcessing))
            button.bezelStyle = .rounded
            button.frame = NSRect(x: 28, y: 24, width: 180, height: 34)
            window?.contentView?.addSubview(button)
            stopButton = button
        }
        titleLabel.stringValue = "Recording stopped"
        detailLabel.stringValue = "Preparing your meeting notes…\n\n" + workflowDescription
        durationLabel.stringValue = captureCaution ?? "Your microphone and Mac audio capture are off."
        stopButton?.isEnabled = false
        stopButton?.title = "Processing…"
        processingLaunching = true
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        statusItem?.button?.contentTintColor = nil
        statusItem?.button?.title = "◷ Meeting notes"
        let menu = NSMenu()
        let show = NSMenuItem(title: "Show meeting progress", action: #selector(showProcessing), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let library = NSMenuItem(title: "View in Meetings App…", action: #selector(showMeetingLibrary), keyEquivalent: "")
        library.target = self
        menu.addItem(library)
        let open = NSMenuItem(title: "Open in Spaces", action: #selector(openNotes), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(NSMenuItem(title: "Close progress app", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        statusItem?.menu = menu
        processingTimer?.invalidate()
        processingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateProcessing() }
        // Persist the dispatch marker before launch so MCP startup can recover a crash here.
        do { try Data().write(to: directory.appendingPathComponent("AUTO-PROCESS"), options: .atomic) }
        catch { processingFailure("Could not queue processing: " + error.localizedDescription); return }
        detectionQueue.async {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", "-B", self.pluginRoot.appendingPathComponent("server/main.py").path,
                                 "--finish-meeting", "--meeting", directory.lastPathComponent,
                                 "--home", directory.deletingLastPathComponent().path] + (retry ? ["--retry"] : [])
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            process.environment = env
            process.standardOutput = output
            process.standardError = output
            do {
                try process.run()
                let result = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                DispatchQueue.main.async {
                    self.processingLaunching = false
                    if process.terminationStatus != 0 {
                        self.processingFailure(String(decoding: result, as: UTF8.self))
                    } else { self.updateProcessing() }
                }
            } catch { DispatchQueue.main.async { self.processingLaunching = false; self.processingFailure(error.localizedDescription) } }
        }
    }

    @objc func retryProcessing() { beginProcessing(retry: true) }

    var workflowDescription: String {
        reviewRequired
            ? "Codex will prepare a draft. Review it in Sync Center before publishing to Spaces. You can close this window."
            : "Notes, the full transcript, and recording will be saved to Meetings automatically. You can close this window."
    }

    private var captureCaution: String? {
        guard let time = inputInterruptions.first else { return nil }
        let seconds = max(0, Int(time))
        return String(format: "Mic interrupted at %02d:%02d. Check playback.", seconds / 60, seconds % 60)
    }

    @objc func chooseSavedMeeting() {
        guard !choosingSavedMeeting else { return }
        choosingSavedMeeting = true
        let cache = cacheDirectory
        let script = pluginRoot.appendingPathComponent("server/main.py")
        detectionQueue.async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-B", script.path, "--retryable-meetings", "--home", cache.path]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw self.captureError("Could not read saved meetings.") }
                let meetings = try JSONDecoder().decode([SavedMeeting].self, from: data)
                DispatchQueue.main.async { self.showSavedMeetingPicker(meetings, cache: cache) }
            } catch {
                DispatchQueue.main.async {
                    self.choosingSavedMeeting = false
                    self.showRetryError(error.localizedDescription)
                }
            }
        }
    }

    private func showSavedMeetingPicker(_ meetings: [SavedMeeting], cache: URL) {
        defer { choosingSavedMeeting = false }
        let alert = NSAlert()
        NSApp.activate(ignoringOtherApps: true)
        guard !meetings.isEmpty else {
            alert.messageText = "No saved meetings to retry"
            alert.runModal()
            return
        }
        alert.messageText = "Retry a saved meeting"
        alert.informativeText = "Choose a meeting to resume saving to Meetings."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 390, height: 32), pullsDown: false)
        picker.setAccessibilityLabel("Saved meeting")
        // Add items individually so two recordings with matching titles remain selectable.
        for meeting in meetings {
            picker.menu?.addItem(NSMenuItem(title: "\(meeting.date) — \(meeting.title)", action: nil, keyEquivalent: ""))
        }
        picker.selectItem(at: 0)
        alert.accessoryView = picker
        alert.addButton(withTitle: "Retry save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              meetings.indices.contains(picker.indexOfSelectedItem) else { return }
        let folder = cache.appendingPathComponent(meetings[picker.indexOfSelectedItem].id, isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--process-dir", folder.path, "--cache", cache.path]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if let error = error { DispatchQueue.main.async { self.showRetryError(error.localizedDescription) } }
        }
    }

    private func showRetryError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Could not retry the meeting"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    @objc func showProcessing() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @MainActor @objc func showMeetingLibrary() {
        if meetingLibrary == nil {
            meetingLibrary = MeetingLibraryWindow(cache: cacheDirectory, plugin: pluginRoot)
            // Capture and processing helpers own their own independent windows.
            if manualModePicker != nil, let libraryWindow = meetingLibrary?.window {
                libraryNavigation = LibraryNavigation(window: libraryWindow) { [weak self] in
                    self?.libraryBackItem?.target = nil
                    self?.showDetectionSettings()
                }
            }
        }
        if meetingLibrary?.window?.isMiniaturized == true { meetingLibrary?.window?.deminiaturize(nil) }
        meetingLibrary?.open(meetingID: directory?.lastPathComponent)
        if let libraryNavigation, meetingLibrary?.window?.isVisible == true {
            libraryBackItem?.target = libraryNavigation
            window?.orderOut(nil)
        }
    }
    @MainActor @objc func reviewNotes() {
        if meetingLibrary == nil { meetingLibrary = MeetingLibraryWindow(cache: cacheDirectory, plugin: pluginRoot) }
        meetingLibrary?.openSyncCenter(meetingID: directory?.lastPathComponent)
        window?.orderOut(nil)
    }
    @objc func openNotes() {
        if let url = processingURL { NSWorkspace.shared.open(url); return }
        if let data = try? Data(contentsOf: cacheDirectory.appendingPathComponent("settings.json")),
           let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let value = config["meetings_page_url"] as? String, let url = URL(string: value) {
            NSWorkspace.shared.open(url)
        }
    }

    func processingFailure(_ error: String) {
        processingLaunching = false
        terminalProgress = true
        processingTimer?.invalidate()
        titleLabel.stringValue = "Recording saved"
        detailLabel.stringValue = "Notes could not finish. Your audio and completed steps are saved.\n\n" + String(error.prefix(500))
        durationLabel.stringValue = "Click Retry to finish automatically."
        stopButton?.title = "Retry"
        stopButton?.action = #selector(retryProcessing)
        stopButton?.isEnabled = true
        statusItem?.button?.title = "⚠︎ Meeting notes"
        showProcessing()
    }

    func updateProcessing() {
        guard !processingLaunching else { return }
        guard let directory = directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent("finish-job.json")),
              let job = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let jobState = job["state"] as? String else { return }
        if jobState == "complete", let value = job["page_url"] as? String, let url = URL(string: value) {
            terminalProgress = true
            processingURL = url
            processingTimer?.invalidate()
            titleLabel.stringValue = "Saved to Meetings"
            detailLabel.stringValue = "Your meeting notes, full transcript, and recording are ready in Spaces."
            durationLabel.stringValue = captureCaution ?? "Recording is stopped."
            stopButton?.title = "Open notes"
            stopButton?.action = #selector(openNotes)
            stopButton?.isEnabled = true
            statusItem?.button?.title = "✓ Meeting saved"
            // A progress window closed during processing should not leave a
            // permanent background helper after successful publication.
            if window?.isVisible == false, window?.isMiniaturized == false, meetingLibrary?.window?.isVisible != true {
                NSApp.terminate(nil)
            }
        } else if jobState == "review" {
            terminalProgress = true
            titleLabel.stringValue = "Ready for review"
            detailLabel.stringValue = "Review the draft in Sync Center before publishing the notes, transcript and audio to Meetings in Spaces."
            durationLabel.stringValue = "Waiting for your approval."
            stopButton?.title = "Review notes"
            stopButton?.action = #selector(reviewNotes)
            stopButton?.isEnabled = true
            statusItem?.button?.title = "◷ Review notes"
        } else if jobState == "error" {
            processingFailure(job["error"] as? String ?? "Processing needs a retry.")
        } else {
            terminalProgress = false
            if let pid = job["pid"] as? Int32, kill(pid, 0) != 0,
               Date().timeIntervalSince1970 - (job["heartbeat"] as? Double ?? job["started_epoch"] as? Double ?? 0) > 10 {
                processingFailure("Processing was interrupted. Retry resumes the saved work.")
                return
            }
            let phase = job["phase"] as? String ?? "transcribe"
            let label: String
            switch phase {
            case "backoff": label = "Waiting to retry publication…"
            case "publish": label = "Saving to Meetings…"
            case "notes": label = "Writing meeting notes…"
            default: label = "Transcribing recording…"
            }
            titleLabel.stringValue = "Recording stopped"
            stopButton?.isEnabled = false
            stopButton?.title = "Processing…"
            detailLabel.stringValue = label + "\n\n" + (phase == "publish" ? "You can close this window." : workflowDescription)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        if let containingApp {
            NSWorkspace.shared.openApplication(at: containingApp, configuration: NSWorkspace.OpenConfiguration())
        } else if CommandLine.arguments.contains("--audio-check") {
            showAudioCheck()
        } else if directory != nil || CommandLine.arguments.contains("--preview-indicator") {
            // Finder can send an ordinary open to a recorder helper with the same bundle ID.
            // Route the click to a setup instance without forwarding capture or retry arguments.
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = ["--cache", cacheDirectory.path]
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        } else if CommandLine.arguments.contains("--meetings") {
            showMeetingLibrary()
        } else {
            showDetectionSettings()
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        terminalProgress
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        audioCheck?.finish()
        if assembling { return .terminateCancel }
        if directory != nil && !finishing {
            stopFromUI()
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc func toggleDetection() {
        let enabled = detectionCheckbox?.state == .on
        UserDefaults.standard.set(enabled, forKey: "meetingDetectionEnabled")
        if enabled { enableDetection(prompt: true) }
        else {
            detectionEnabled = false
            detectionTimer?.invalidate()
            saveDetectionStatus("disabled")
            if detectorLock >= 0 { close(detectorLock); detectorLock = -1 }
        }
    }

    func enableDetection(prompt: Bool) {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        if detectorLock == -1 {
            let fd = open(cacheDirectory.appendingPathComponent(".watcher-lock").path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                if fd >= 0 { close(fd) }
                durationLabel.stringValue = "Meeting detection is already running."
                return
            }
            detectorLock = fd
        }
        if prompt && !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        detectionEnabled = true
        setupIdleMenu()
        detectionTimer?.invalidate()
        detectionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.detectionTick() }
        detectionTick()
    }

    func setupIdleMenu() {
        statusItem = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.title = "🎙"
        let menu = NSMenu()
        let record = NSMenuItem(title: "Record a meeting…", action: #selector(showDetectionSettings), keyEquivalent: "")
        record.target = self
        menu.addItem(record)
        let library = NSMenuItem(title: "Meetings…", action: #selector(showMeetingLibrary), keyEquivalent: "")
        library.target = self
        menu.addItem(library)
        let retry = NSMenuItem(title: "Retry a saved meeting…", action: #selector(chooseSavedMeeting), keyEquivalent: "")
        retry.target = self
        menu.addItem(retry)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Meeting detection settings", action: #selector(showDetectionSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        let access = NSMenuItem(title: "Check recording access…", action: #selector(checkRecordingAccess), keyEquivalent: "")
        access.target = self
        menu.addItem(access)
        let sound = NSMenuItem(title: "Test recording sound…", action: #selector(showAudioCheck), keyEquivalent: "")
        sound.target = self
        menu.addItem(sound)
        let quit = NSMenuItem(title: "Quit AI Meeting Notes", action: #selector(quitDetection), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    @objc func openAudioSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func revealRecorder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    @objc func checkRecordingAccess() {
        let alert = NSAlert()
        alert.messageText = "Recording access on this Mac"
        let status = CapturePreflight.summary(at: cacheDirectory, online: true)
        alert.informativeText = status + "\n\nThis check doesn’t record or test sound. Online recording needs both inputs.\n\nIf macOS blocks Mac audio\n" + CapturePreflight.macAudioHelp
        alert.addButton(withTitle: "Done")
        alert.addButton(withTitle: "Open Privacy Settings")
        alert.addButton(withTitle: "Show App in Finder")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertSecondButtonReturn: openAudioSettings()
        case .alertThirdButtonReturn: revealRecorder()
        default: break
        }
    }

    @objc func requestDetectionAccess() {
        detectionCheckbox?.state = .on
        UserDefaults.standard.set(true, forKey: "meetingDetectionEnabled")
        enableDetection(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func showDetectionSettings() {
        showProcessing()
        refreshInputs()
    }
    @objc func quitDetection() {
        detectionEnabled = false
        UserDefaults.standard.set(false, forKey: "meetingDetectionEnabled")
        saveDetectionStatus("disabled")
        NSApp.terminate(nil)
    }

    func saveDetectionStatus(_ state: String) {
        lastDetectionStatus = state
        let value: [String: Any] = ["state": state, "pid": ProcessInfo.processInfo.processIdentifier,
                                  "heartbeat": Date().timeIntervalSince1970, "requires_accessibility": !AXIsProcessTrusted()]
        if let data = try? JSONSerialization.data(withJSONObject: value) {
            try? data.write(to: cacheDirectory.appendingPathComponent("watcher.json"), options: .atomic)
        }
    }

    func detectionTick() {
        guard detectionEnabled, !detectionBusy else { return }
        if FileManager.default.fileExists(atPath: cacheDirectory.appendingPathComponent("STOP-WATCHER").path) {
            UserDefaults.standard.set(false, forKey: "meetingDetectionEnabled")
            saveDetectionStatus("disabled")
            NSApp.terminate(nil)
            return
        }
        guard AXIsProcessTrusted() else {
            accessibilityButton?.isHidden = false
            durationLabel.stringValue = "Enable MeetingRecorder in Privacy & Security → Accessibility."
            saveDetectionStatus("needs_accessibility")
            return
        }
        accessibilityButton?.isHidden = true
        durationLabel.stringValue = "Meeting detection is on. Audio starts only after you choose Start."
        saveDetectionStatus("watching")
        detectionBusy = true
        detectionQueue.async {
            let candidates = MeetingAccessibility.scan()
            let active = self.activeCapture()
            DispatchQueue.main.async {
                guard self.detectionEnabled else { self.detectionBusy = false; return }
                if self.observedRecording != active?.folder {
                    self.observedRecording = active?.folder
                    self.callEndGate = CallEndGate()
                }
                if let active, active.online, AXIsProcessTrusted(),
                   self.callEndGate.observe(visible: !candidates.isEmpty, now: ProcessInfo.processInfo.systemUptime) {
                    try? Data().write(to: active.folder.appendingPathComponent("CALL-ENDED"), options: .atomic)
                }
                let event = self.detectionGate.observe(candidates, now: Date().timeIntervalSince1970, recording: active != nil)
                if let event = event { self.offerRecording(event) }
                self.detectionBusy = false
            }
        }
    }

    func activeCapture() -> (folder: URL, online: Bool)? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let folders = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: Array(keys)) else { return nil }
        for folder in folders {
            guard let resource = try? folder.resourceValues(forKeys: keys),
                  resource.isDirectory == true, resource.isSymbolicLink == false,
                  let data = try? Data(contentsOf: folder.appendingPathComponent("recorder.json")),
                  let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let state = info["state"] as? String, ["starting", "recording", "stopping"].contains(state) else { continue }
            if let pid = info["pid"] as? Int32 {
                guard pid > 0, kill(pid, 0) == 0 else { continue }
            } else if Date().timeIntervalSince1970 - (info["heartbeat"] as? Double ?? 0) >= 120 { continue }
            return (folder, state == "recording" && info["mode"] as? String == "online")
        }
        return nil
    }

    @MainActor func offerRecording(_ event: DetectedMeeting) {
        let alert = NSAlert()
        alert.messageText = "Record this \(event.provider) meeting?"
        alert.informativeText = "Record your microphone and all Mac audio. Stop prepares notes with Codex. Notes, transcript and audio publish to Meetings in Spaces unless you choose to review first."
        let options = CaptureOptions(cache: cacheDirectory)
        alert.accessoryView = options
        // Return should dismiss a surprise prompt if the user is typing.
        alert.addButton(withTitle: "Not now")
        alert.addButton(withTitle: "Start recording")
        alert.addButton(withTitle: "Disable detection")
        NSApp.activate(ignoringOtherApps: true)
        let choice = alert.runModal()
        if choice == .alertThirdButtonReturn {
            detectionCheckbox?.state = .off
            toggleDetection()
        } else if choice == .alertSecondButtonReturn {
            audioCheck?.finish("Sound check stopped before recording.")
            let arguments = options.arguments
            launchRecording(title: String(event.title.prefix(180)), mode: "online", options: arguments)
        }
    }

    @MainActor func launchRecording(title: String, mode: String, manual: Bool = false, options: [String] = []) {
        let arguments = ["python3", "-B", pluginRoot.appendingPathComponent("server/main.py").path,
                         "--manual-start=" + title, "--mode", mode, "--home", cacheDirectory.path] + options
        let complete: @MainActor @Sendable (String?) -> Void = { [weak self] issue in
            guard let self else { return }
            if manual {
                self.manualStartBusy = false
                self.recordButton?.isEnabled = true
            }
            if let issue {
                let alert = NSAlert()
                alert.messageText = "Could not start recording"
                alert.informativeText = issue
                alert.runModal()
            } else if manual {
                self.window?.orderOut(nil)
                // A one-off choice to bypass review cannot silently carry
                // over to the next meeting.
                self.resetManualOptions()
            }
        }
        detectionQueue.async {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            process.environment = env
            process.standardOutput = output
            process.standardError = output
            do {
                try process.run()
                let result = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let issue = process.terminationStatus == 0 ? nil : String(decoding: result, as: UTF8.self)
                DispatchQueue.main.async { complete(issue) }
            } catch {
                let issue = error.localizedDescription
                DispatchQueue.main.async { complete(issue) }
            }
        }
    }
}

@main struct MeetingRecorderApp {
    static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--speaker-analysis" {
            VoiceAnalysis.run(directory: URL(fileURLWithPath: args[2], isDirectory: true))
            return
        }
        if args.count > 1, ["--access-status", "--set-input", "--recover-segments"].contains(args[1]) {
            do {
                let data: Data
                switch (args[1], args.count) {
                case ("--access-status", 2): data = try CapturePreflight.status()
                case ("--set-input", 3): data = try CapturePreflight.status(selecting: args[2])
                case ("--recover-segments", 3):
                    data = try CaptureArchive.recover(in: URL(fileURLWithPath: args[2], isDirectory: true))
                default: throw CocoaError(.fileReadInvalidFileName)
                }
                print(String(decoding: data, as: UTF8.self))
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--check-accessibility") {
            // Query only: no prompt, setup window, detector, or capture.
            print("{\"accessibility_authorized\":\(AXIsProcessTrusted() ? "true" : "false")}")
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--test-detection"), index + 1 < CommandLine.arguments.count {
            do { try DetectionFixtures.run(path: CommandLine.arguments[index + 1]) }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        let app = NSApplication.shared
        let recorder = Recorder()
        app.delegate = recorder
        withExtendedLifetime(recorder) { app.run() }
    }
}
