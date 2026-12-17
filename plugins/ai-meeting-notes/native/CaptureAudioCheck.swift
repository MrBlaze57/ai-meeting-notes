import AppKit
import AVFoundation

/// Opening the check is passive. Only the explicit Start button connects to
/// microphone/system audio. No AudioTrack, file handles or workflow are used.
@MainActor
final class CaptureAudioCheck: NSObject, NSWindowDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 466, height: 406),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let mode = NSPopUpButton()
    private let picker = NSPopUpButton()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let action = NSButton()
    private let micBar = NSLevelIndicator()
    private let systemBar = NSLevelIndicator()
    private let micText = NSTextField(labelWithString: "")
    private let systemText = NSTextField(labelWithString: "")
    private let microphone = MicrophoneMeter()
    private let system = MicrophoneMeter()
    private let queue = DispatchQueue(label: "com.johnhernandez.meeting-notes.sound-check")
    private var inputs: CaptureInputs?
    private var timer: Timer?
    private var began: TimeInterval?
    private var lastMeetingCheck: TimeInterval = 0
    private let standalone: Bool
    private let canTest: () -> Bool
    var onSelectionChanged: (() -> Void)?
    private var online: Bool { mode.indexOfSelectedItem == 0 }

    init(standalone: Bool, canTest: @escaping () -> Bool) {
        self.standalone = standalone
        self.canTest = canTest
        super.init()
        panel.title = "Check recording sound"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.center()
        func add(_ control: NSView, x: CGFloat = 24, y: CGFloat, width: CGFloat = 418, height: CGFloat = 28) {
            control.frame = NSRect(x: x, y: y, width: width, height: height)
            panel.contentView?.addSubview(control)
        }
        let title = NSTextField(labelWithString: "Test your audio")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        add(title, y: 350, height: 31)
        let privacy = NSTextField(labelWithString: "10 seconds  ·  Local meters only  ·  No audio saved or sent")
        privacy.textColor = .secondaryLabelColor
        privacy.font = .systemFont(ofSize: 13)
        add(privacy, y: 322, height: 22)
        mode.addItems(withTitles: ["Online · Microphone + Mac audio", "In person · Microphone only"])
        mode.setAccessibilityLabel("Sound check mode")
        picker.setAccessibilityLabel("Microphone for test and future recordings")
        picker.toolTip = "This microphone will also be used for your next recording."
        for (selector, y) in [(mode, 277), (picker, 242)] {
            selector.target = self
            selector.action = #selector(selectionChanged(_:))
            add(selector, y: CGFloat(y))
        }
        for (label, bar, text, y) in [("Microphone", micBar, micText, 203), ("Mac audio", systemBar, systemText, 171)] {
            let name = NSTextField(labelWithString: label)
            add(name, y: CGFloat(y), width: 95, height: 20)
            bar.levelIndicatorStyle = .continuousCapacity
            bar.minValue = 0
            bar.maxValue = 1
            bar.setAccessibilityLabel(label + " sound level")
            add(bar, x: 119, y: CGFloat(y + 1), width: 155, height: 19)
            text.font = .systemFont(ofSize: 12, weight: .medium)
            text.alignment = .right
            add(text, x: 280, y: CGFloat(y), width: 162, height: 20)
        }
        details.font = .systemFont(ofSize: 13)
        details.maximumNumberOfLines = 5
        details.lineBreakMode = .byWordWrapping
        add(details, y: 75, height: 82)
        action.target = self
        action.action = #selector(toggleTest)
        action.bezelStyle = .rounded
        add(action, y: 23, width: 225, height: 34)
        add(NSButton(title: "Privacy Settings", target: self, action: #selector(openSettings)),
            x: 271, y: 23, width: 171, height: 34)
    }

    func open(online: Bool) {
        if inputs == nil {
            CapturePreflight.populate(picker, selected: CapturePreflight.selectedUID)
            mode.selectItem(at: online ? 0 : 1)
            reset()
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func selectionChanged(_ sender: NSPopUpButton) {
        if sender === picker {
            CapturePreflight.select(picker.selectedItem?.representedObject as? String)
            onSelectionChanged?()
        }
        reset()
    }

    private func reset() {
        details.toolTip = nil
        action.title = "Start 10-second test"
        action.contentTintColor = nil
        micText.stringValue = "Ready"
        systemText.stringValue = online ? "Ready" : "Off"
        micBar.doubleValue = 0
        systemBar.doubleValue = 0
        details.stringValue = online
            ? "Choose Start, speak a few words, then play sound in another app. The test includes all Mac audio and may request microphone and system audio access."
            : "Choose Start and speak a few words. The test uses only the selected microphone and may request microphone access."
    }

    @objc private func openSettings() {
        let pane = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && online
            ? "Privacy_ScreenCapture" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleTest() {
        guard inputs == nil else { finish("Test stopped. No audio was saved."); return }
        guard canTest() else { details.stringValue = "A meeting is in progress. Stop that recording before testing."; return }
        let uid = picker.selectedItem?.representedObject as? String
        reset()
        microphone.reset()
        system.reset()
        action.title = "Stop test"
        action.contentTintColor = .systemRed
        picker.isEnabled = false
        mode.isEnabled = false
        details.stringValue = "Waiting for audio access… You can stop this test at any time."
        let session = CaptureInputs(queue: queue, sample: { [microphone, system] buffer, name, _ in
            (name == "microphone" ? microphone : system).update(buffer)
        }, failed: { [weak self] error in self?.failure(error) },
           interrupted: { [weak self] reason in self?.finish(reason + " Choose a microphone and try again.") })
        inputs = session
        Task { @MainActor [self] in
            do {
                try await session.start(online: online, uid: uid) {
                    self.began = ProcessInfo.processInfo.systemUptime
                    self.details.stringValue = self.online
                        ? "Listening. Speak now and play sound in another app."
                        : "Listening. Speak now to check the microphone."
                    let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refresh() }
                    }
                    self.timer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            } catch {
                if inputs === session { failure(error) }
            }
        }
    }

    private func refresh() {
        guard let began else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - began
        if elapsed >= 10 { finish(); return }
        if now - lastMeetingCheck >= 1 {
            lastMeetingCheck = now
            if !canTest() { finish("A meeting started. Sound check stopped."); return }
        }
        let seconds = max(0, Int(ceil(10 - elapsed)))
        action.title = "Stop test  ·  \(seconds)s"
        micBar.floatValue = microphone.level()
        micText.stringValue = microphone.testResult.rawValue
        if online {
            systemBar.floatValue = system.level()
            systemText.stringValue = system.testResult.rawValue
        }
    }

    private func failure(_ error: Error) {
        finish(CapturePreflight.macAudioDenied(error)
            ? "Mac audio is blocked. Open Privacy Settings and allow Screen & System Audio Recording for MeetingRecorder."
            : error.localizedDescription)
    }

    func finish(_ message: String? = nil) {
        guard let session = inputs else { return }
        inputs = nil
        session.stop()
        timer?.invalidate()
        timer = nil
        began = nil
        action.title = "Test again"
        action.contentTintColor = nil
        mode.isEnabled = true
        picker.isEnabled = true
        let selected = picker.selectedItem?.representedObject as? String
        CapturePreflight.populate(picker, selected: selected)
        micBar.doubleValue = 0
        systemBar.doubleValue = 0
        micText.stringValue = microphone.testResult.rawValue
        systemText.stringValue = online ? system.testResult.rawValue : "Off"
        let results = online ? [microphone.testResult, system.testResult] : [microphone.testResult]
        if let message { details.stringValue = message }
        else if results.contains(.noSignal) {
            details.stringValue = "One or more inputs sent no data. Check access and your microphone connection, then try again."
        } else if results.contains(.quiet) {
            details.stringValue = "The inputs connected, but a signal was quiet. Try again while speaking\(online ? " and playing sound in another app" : "")."
        } else {
            details.stringValue = "Sound detected on \(online ? "both inputs" : "your microphone"). This test is complete. No audio was saved."
        }
        details.toolTip = details.stringValue
    }

    func windowWillClose(_ notification: Notification) {
        finish()
        if standalone { NSApp.terminate(nil) }
    }
}
