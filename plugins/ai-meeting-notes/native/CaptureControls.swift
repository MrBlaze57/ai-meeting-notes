import AppKit
import CoreMedia

extension Recorder {
    private var hostSeconds: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    // The main thread owns all mutations, synchronized with audioQueue when
    // recording. Read-only UI updates never wait for disk I/O on audioQueue.
    var elapsed: Double { timeline.elapsed(at: hostSeconds) }

    func startClock() {
        baseline = hostSeconds
        startTime = Date()
        meterStart = ProcessInfo.processInfo.systemUptime
        timeline = CaptureTimeline(baseline: baseline)
    }

    func setupCaptureControls() {
        guard let view = window?.contentView else { return }
        func button(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat, action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.frame = NSRect(x: x, y: y, width: width, height: 34)
            button.isEnabled = false
            view.addSubview(button)
            return button
        }
        pauseButton = button("Pause", x: 212, y: 24, width: 106, action: #selector(togglePause))
        bookmarkButton = button("Bookmark", x: 322, y: 24, width: 120, action: #selector(addBookmark))
        detailLabel.frame = NSRect(x: 28, y: 195, width: 414, height: 50)
        captionLabel.frame = NSRect(x: 28, y: 125, width: 414, height: 68)
        captionLabel.font = .systemFont(ofSize: 13)
        captionLabel.lineBreakMode = .byWordWrapping
        captionLabel.maximumNumberOfLines = 4
        captionLabel.stringValue = "Stop to save notes, transcript and audio to Meetings. Pausing discards incoming audio while the inputs stay connected."
        view.addSubview(captionLabel)
        let label = mode == "online" ? "Mac audio" : "microphone"
        captionsButton = button("Live captions · " + label, x: 28, y: 89, width: 220, action: #selector(toggleCaptions))
        captionsButton?.toolTip = "On-device preview only. Your saved transcript is prepared after Stop."
        captions.onText = { [weak self] text in
            self?.captionLabel.stringValue = String(text.suffix(155))
            self?.captionLabel.toolTip = text
        }
    }

    @objc func togglePause() {
        guard state == "recording", !finishing else { return }
        audioQueue.sync { timeline.toggle(at: hostSeconds) }
        paused = timeline.paused
        recordingIndicator?.setPaused(paused)
        pauseButton?.title = paused ? "Resume" : "Pause"
        bookmarkButton?.isEnabled = !paused
        captionsButton?.isEnabled = !paused
        microphoneMeter.reset()
        systemMeter.reset()
        meterStart = ProcessInfo.processInfo.systemUptime
        captionLabel.toolTip = nil
        if paused {
            captions.stop()
            captionLabel.stringValue = "Paused. Incoming audio is discarded. The microphone and Mac audio inputs stay connected."
        } else if captionsEnabled {
            captions.start()
        } else {
            captionLabel.stringValue = "Stop to save notes, transcript and audio to Meetings."
        }
        tick()
    }

    @objc func toggleCaptions() {
        guard state == "recording", !finishing, !paused else { return }
        captionsEnabled.toggle()
        let label = mode == "online" ? "Mac audio" : "microphone"
        captionsButton?.title = captionsEnabled ? "Hide captions" : "Live captions · " + label
        if captionsEnabled {
            captions.start()
        } else {
            captions.stop()
            captionLabel.stringValue = "Live captions are off."
            captionLabel.toolTip = nil
        }
    }

    @objc func addBookmark() {
        guard state == "recording", !finishing, !paused, let directory else { return }
        let next = bookmarks + [CaptureBookmark(seconds: elapsed, title: "Bookmark \(bookmarks.count + 1)")]
        do {
            try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("bookmarks.json"), options: .atomic)
            bookmarks = next
            bookmarkButton?.title = "Bookmark (\(next.count))"
            recordingIndicator?.confirmBookmark()
        } catch {
            detailLabel.stringValue = "Couldn’t save the bookmark. " + error.localizedDescription
            showProcessing()
        }
    }
}
