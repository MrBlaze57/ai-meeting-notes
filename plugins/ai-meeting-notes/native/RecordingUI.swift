import AppKit
import AVFoundation

// Shared between capture callbacks and the UI. No audio samples are retained.
final class MicrophoneMeter {
    private let lock = NSLock()
    private var measured: Float = 0
    private var sampledAt: TimeInterval?
    private var audibleAt: TimeInterval?

    func update(_ buffer: AVAudioPCMBuffer, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        var squares = 0.0
        var count = 0
        func add(_ value: Double) {
            let sample = value.isFinite ? max(-1, min(1, value)) : 0
            squares += sample * sample
            count += 1
        }
        for region in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            guard let data = region.mData else { continue }
            let frames = Int(buffer.frameLength) * Int(region.mNumberChannels)
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in 0..<min(frames, Int(region.mDataByteSize) / MemoryLayout<Float>.stride) { add(Double(samples[index])) }
            case .pcmFormatFloat64:
                let samples = data.assumingMemoryBound(to: Double.self)
                for index in 0..<min(frames, Int(region.mDataByteSize) / MemoryLayout<Double>.stride) { add(samples[index]) }
            case .pcmFormatInt16:
                let samples = data.assumingMemoryBound(to: Int16.self)
                for index in 0..<min(frames, Int(region.mDataByteSize) / MemoryLayout<Int16>.stride) { add(Double(samples[index]) / 32768) }
            case .pcmFormatInt32:
                let samples = data.assumingMemoryBound(to: Int32.self)
                for index in 0..<min(frames, Int(region.mDataByteSize) / MemoryLayout<Int32>.stride) { add(Double(samples[index]) / 2147483648) }
            default: break
            }
        }
        let rms = count > 0 ? sqrt(squares / Double(count)) : 0
        // A logarithmic scale makes quiet speech readable; silence stays flat.
        let level = rms > 0.001 ? Float(max(0, min(1, (20 * log10(rms) + 60) / 60))) : 0
        lock.lock()
        measured = level
        sampledAt = time
        if level > 0 { audibleAt = time }
        lock.unlock()
    }

    func level(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Float {
        lock.lock()
        defer { lock.unlock() }
        guard let sampledAt = sampledAt, time - sampledAt < 0.35 else { return 0 }
        return measured
    }

    func quiet(since start: TimeInterval, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return now - max(start, audibleAt ?? start) >= 20
    }

    // Silent buffers mean the device is still delivering audio. A dead tap
    // is a different failure and needs a picker, not a "speak louder" hint.
    func missing(since start: TimeInterval, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return now - max(start, sampledAt ?? start) >= 5
    }

    enum TestResult: String {
        case noSignal = "No audio data"
        case quiet = "Connected, quiet"
        case audible = "Sound detected"
    }

    var testResult: TestResult {
        lock.lock()
        defer { lock.unlock() }
        if audibleAt != nil { return .audible }
        return sampledAt != nil ? .quiet : .noSignal
    }

    func reset() {
        lock.lock()
        measured = 0
        sampledAt = nil
        audibleAt = nil
        lock.unlock()
    }
}

final class MicrophoneWaveform: NSView {
    private var history = Array(repeating: Float(0), count: 24)

    var source = "Microphone" { didSet { setAccessibilityLabel(source + " sound level") } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Microphone sound level")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ level: Float) {
        history.removeFirst()
        history.append(max(0, min(1, level)))
        setAccessibilityValue(level > 0 ? source + " receiving sound" : "Quiet")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let spacing = bounds.width / CGFloat(history.count)
        for (index, level) in history.enumerated() {
            let height = 2 + CGFloat(level) * (bounds.height - 2)
            let rect = NSRect(x: CGFloat(index) * spacing, y: (bounds.height - height) / 2,
                              width: max(2, spacing - 2), height: height)
            NSColor.white.withAlphaComponent(0.35 + Double(index) / Double(history.count) * 0.6).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

private final class IndicatorSurface: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

final class RecordingIndicator: NSPanel {
    private let elapsedLabel = NSTextField(labelWithString: "00:00")
    private let waveform = MicrophoneWaveform(frame: NSRect(x: 110, y: 20, width: 106, height: 24))
    private let systemWaveform = MicrophoneWaveform(frame: NSRect(x: 126, y: 12, width: 88, height: 17))
    private let status = NSTextField(labelWithString: "")
    private let dot = NSImageView(frame: NSRect(x: 13, y: 36, width: 8, height: 8))
    private let pauseButton = NSButton()
    private let bookmarkButton = NSButton()
    var onPause: (() -> Void)?
    var onBookmark: (() -> Void)?
    private var stop: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(preview: Bool = false, online: Bool = false, stop: @escaping () -> Void) {
        self.stop = stop
        super.init(contentRect: NSRect(x: 0, y: 0, width: 354, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = preview ? "Recording indicator preview" : "Meeting recording"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = NSAppearance(named: .darkAqua)
        let surface = IndicatorSurface(frame: NSRect(x: 0, y: 0, width: 354, height: 64))
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 18
        surface.layer?.masksToBounds = true
        contentView = surface

        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.contentTintColor = preview ? .systemGray : .systemRed
        surface.addSubview(dot)
        status.stringValue = preview ? "Preview" : "Recording"
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        status.textColor = .white
        status.frame = NSRect(x: 28, y: 32, width: 76, height: 18)
        surface.addSubview(status)
        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        elapsedLabel.textColor = .secondaryLabelColor
        elapsedLabel.frame = NSRect(x: 28, y: 14, width: 76, height: 18)
        surface.addSubview(elapsedLabel)
        if online {
            waveform.frame = NSRect(x: 126, y: 35, width: 88, height: 17)
            systemWaveform.source = "Mac audio"
            surface.addSubview(systemWaveform)
            for (icon, y) in [("mic.fill", 35), ("speaker.wave.2.fill", 12)] {
                let symbol = NSImageView(frame: NSRect(x: 103, y: y, width: 18, height: 17))
                symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
                symbol.contentTintColor = .secondaryLabelColor
                surface.addSubview(symbol)
            }
        }
        surface.addSubview(waveform)
        for (control, action, x) in [(pauseButton, #selector(pauseClicked), 238),
                                    (bookmarkButton, #selector(bookmarkClicked), 273)] {
            control.frame = NSRect(x: x, y: 16, width: 30, height: 32)
            control.bezelStyle = .circular
            control.imagePosition = .imageOnly
            control.target = self
            control.action = action
            control.isEnabled = !preview
            surface.addSubview(control)
        }
        setPaused(false)
        if preview {
            status.stringValue = "Preview"
            dot.contentTintColor = .systemGray
            bookmarkButton.isEnabled = false
        }
        bookmarkButton.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: "Add bookmark")
        bookmarkButton.toolTip = "Add bookmark"
        bookmarkButton.setAccessibilityLabel("Add bookmark")
        let separator = NSBox(frame: NSRect(x: 229, y: 16, width: 1, height: 32))
        separator.boxType = .separator
        surface.addSubview(separator)
        let button = NSButton(image: NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop recording")!,
                              target: self, action: #selector(stopClicked))
        button.frame = NSRect(x: 310, y: 16, width: 30, height: 32)
        button.bezelStyle = .circular
        button.contentTintColor = .systemRed
        button.toolTip = preview ? "Close preview" : "Stop recording and save to Meetings"
        button.setAccessibilityLabel(preview ? "Close preview" : "Stop recording")
        surface.addSubview(button)
        if let frame = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: max(frame.minX + 16, frame.maxX - 374), y: frame.minY + 24))
        }
    }

    func setPaused(_ paused: Bool) {
        status.stringValue = paused ? "Paused" : "Recording"
        dot.contentTintColor = paused ? .systemOrange : .systemRed
        let title = paused ? "Resume recording" : "Pause recording"
        pauseButton.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: title)
        pauseButton.toolTip = title
        pauseButton.setAccessibilityLabel(title)
        bookmarkButton.isEnabled = !paused
    }

    func update(seconds: Int, level: Float, system: Float = 0) {
        let seconds = max(0, seconds)
        elapsedLabel.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        waveform.update(level)
        if systemWaveform.superview != nil { systemWaveform.update(system) }
    }

    func setWarning(_ warning: String?) {
        dot.contentTintColor = warning == nil && status.stringValue != "Paused" ? .systemRed : .systemOrange
        status.toolTip = warning
        status.setAccessibilityHelp(warning)
        if status.stringValue != "Paused" {
            status.stringValue = warning == nil ? "Recording" : (warning == "Mic lost" ? "Mic lost" : "Rec ⚠︎")
        }
    }

    func confirmBookmark() {
        bookmarkButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Bookmark saved")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.bookmarkButton.image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: "Add bookmark")
        }
    }

    @objc private func pauseClicked() { onPause?() }
    @objc private func bookmarkClicked() { onBookmark?() }
    @objc private func stopClicked() { stop?() }
}
