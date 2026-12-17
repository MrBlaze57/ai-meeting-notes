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
        detailLabel.frame = NSRect(x: 28, y: 246, width: 414, height: 53)
        captionLabel.frame = NSRect(x: 28, y: 176, width: 414, height: 68)
        captionLabel.font = .systemFont(ofSize: 13)
        captionLabel.lineBreakMode = .byWordWrapping
        captionLabel.maximumNumberOfLines = 4
        captionLabel.stringValue = afterStopDescription + " Pausing discards incoming audio while the inputs stay connected."
        view.addSubview(captionLabel)
        let picker = NSPopUpButton(frame: NSRect(x: 28, y: 132, width: 282, height: 30), pullsDown: false)
        picker.setAccessibilityLabel("Replacement microphone")
        picker.isEnabled = false
        view.addSubview(picker)
        replacementPicker = picker
        NotificationCenter.default.addObserver(self, selector: #selector(willChooseReplacement(_:)),
                                               name: NSPopUpButton.willPopUpNotification, object: picker)
        switchInputButton = button("Use input", x: 316, y: 130, width: 126, action: #selector(switchMicrophone))
        let label = mode == "online" ? "Mac audio" : "microphone"
        captionsButton = button("Live captions · " + label, x: 28, y: 89, width: 220, action: #selector(toggleCaptions))
        captionsButton?.toolTip = "On-device preview only. Your saved transcript is prepared after Stop."
        captions.onText = { [weak self] text in
            self?.captionLabel.stringValue = String(text.suffix(155))
            self?.captionLabel.toolTip = text
        }
    }

    var afterStopDescription: String {
        reviewRequired ? "Stop to prepare notes for review in Sync Center." : "Stop to save notes, transcript and audio to Meetings."
    }

    @objc private func willChooseReplacement(_ event: Notification) { refreshReplacementPicker() }

    func refreshReplacementPicker() {
        guard let picker = replacementPicker else { return }
        let selected = picker.numberOfItems == 0
            ? CapturePreflight.selectedUID : picker.selectedItem?.representedObject as? String
        CapturePreflight.populate(picker, selected: selected, showDisconnected: false)
    }

    @MainActor func inputLost(_ reason: String) {
        guard !finishing, !microphoneLost else { return }
        microphoneLost = true
        inputs?.stopMicrophone()
        inputInterruptions.append(elapsed)
        microphoneMeter.reset()
        storage.checkpoint(microphoneOnly: true) { [weak self] message in self?.fail(message) }
        refreshReplacementPicker()
        titleLabel.stringValue = "Choose a microphone"
        detailLabel.stringValue = reason + (mode == "online" && !paused
            ? " Mac audio continues. Choose an input below and click Use input."
            : " Choose an input below and click Use input, or stop to save.")
        detailLabel.toolTip = detailLabel.stringValue
        recordingIndicator?.setWarning("Mic lost")
        showProcessing()
    }

    @MainActor @objc func switchMicrophone() {
        guard state == "recording", !finishing, let inputs, let picker = replacementPicker else { return }
        let selected = picker.selectedItem?.representedObject as? String
        do {
            try inputs.useMicrophone(selected)
            microphoneMeter.reset()
            meterStart = ProcessInfo.processInfo.systemUptime
            CapturePreflight.select(selected)
            microphoneLost = false
            checkingReplacement = true
            titleLabel.stringValue = paused ? "Meeting paused" : "Recording your meeting"
            detailLabel.stringValue = paused ? "The new input will be checked when you resume." : "Waiting for the new microphone…"
            detailLabel.toolTip = nil
            recordingIndicator?.setWarning(nil)
            tick()
        } catch {
            if !microphoneLost && !inputs.microphoneRunning { inputLost(error.localizedDescription) }
            else {
                detailLabel.stringValue = error.localizedDescription + " Choose another microphone."
                detailLabel.toolTip = detailLabel.stringValue
                refreshReplacementPicker()
            }
        }
    }

    @MainActor @objc func togglePause() {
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
            storage.checkpoint(microphoneOnly: false) { [weak self] message in self?.fail(message) }
            captions.stop()
            captionLabel.stringValue = "Paused. Incoming audio is discarded. The microphone and Mac audio inputs stay connected."
        } else if captionsEnabled {
            captions.start()
        } else {
            captionLabel.stringValue = afterStopDescription
        }
        if !microphoneLost && !callMayHaveEnded {
            titleLabel.stringValue = paused ? "Meeting paused" : "Recording your meeting"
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
