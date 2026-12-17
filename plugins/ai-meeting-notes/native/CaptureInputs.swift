import AVFoundation
import CoreMedia
import ScreenCaptureKit

// The recorder and optional sound check use the same audio paths. Microphone
// replacement never tears down ScreenCaptureKit, even if the new input fails.
// Main-thread methods own the devices. The serial queue owns sample delivery.
final class CaptureInputs: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    typealias Sample = (AVAudioPCMBuffer, String, Double) -> Void
    private let queue: DispatchQueue
    private let sample: Sample
    private let failed: (Error) -> Void
    private let interrupted: (String) -> Void
    private var stream: SCStream?
    private var engine: AVAudioEngine?
    private var observations: [NSObjectProtocol] = []
    private var stopped = false
    private var micGeneration = 0
    private var deliveryGeneration = 0  // queue only
    private var delivering = false  // queue only
    @MainActor var microphoneRunning: Bool { engine?.isRunning == true }

    init(queue: DispatchQueue, sample: @escaping Sample, failed: @escaping (Error) -> Void,
         interrupted: @escaping (String) -> Void) {
        self.queue = queue
        self.sample = sample
        self.failed = failed
        self.interrupted = interrupted
    }

    private func error(_ message: String) -> NSError {
        NSError(domain: "MeetingRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    @MainActor func start(online: Bool, uid: String?, ready: () -> Void) async throws {
        guard !stopped else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard !stopped else { return }
        guard granted else {
            throw error("Microphone access was denied. Enable MeetingRecorder in System Settings → Privacy & Security → Microphone, then retry.")
        }
        if let uid, !CapturePreflight.microphones.contains(where: { $0.uniqueID == uid }) {
            throw error("The selected microphone is disconnected. Choose another in recording settings.")
        }
        if online {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !stopped else { return }
            guard let display = content.displays.first else { throw error("No Mac display is available for system audio capture.") }
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.captureMicrophone = false
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.showsCursor = false
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let newStream = SCStream(filter: filter, configuration: config, delegate: self)
            // No .screen or .microphone output. Only Mac audio reaches this callback.
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            stream = newStream
        }
        if let stream {
            try await stream.startCapture()
            if stopped {
                try? await stream.stopCapture()
                return
            }
        }
        try useMicrophone(uid)
        // Keep startup buffers out of the archive until both devices are
        // connected and the shared host clock is ready.
        ready()
        queue.sync { delivering = true }
    }

    @MainActor func useMicrophone(_ uid: String?) throws {
        guard !stopped else { throw error("Audio capture has already stopped.") }
        let available = CapturePreflight.microphones
        guard let deviceID = uid ?? AVCaptureDevice.default(for: .audio)?.uniqueID,
              available.contains(where: { $0.uniqueID == deviceID }) else {
            throw error("No microphone is available. Connect or select a microphone and retry.")
        }
        stopMicrophone()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let uid { try CapturePreflight.configure(input, uid: uid) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw error("This microphone is unavailable. Choose another input.")
        }
        let token = micGeneration
        let center = NotificationCenter.default
        observations = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] event in
                guard (event.object as? AVCaptureDevice)?.uniqueID == deviceID else { return }
                DispatchQueue.main.async { self?.lostMicrophone(token, reason: "Microphone disconnected.") }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                // Never destroy an engine from its own notification callback.
                DispatchQueue.main.async { self?.lostMicrophone(token, reason: "The audio device configuration changed.") }
            }
        ]
        let capacity = DispatchSemaphore(value: 12)
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, when in
            guard let self, buffer.frameLength > 0 else { return }
            // Don't wait for disk I/O on an audio callback. The tap's storage
            // can be reused after return, so copy a bounded number of buffers.
            guard capacity.wait(timeout: .now()) == .success else {
                DispatchQueue.main.async { self.lostMicrophone(token, reason: "The microphone could not keep up.") }
                return
            }
            guard let copy = CaptureCaptions.copyForRecognition(buffer) else {
                capacity.signal()
                DispatchQueue.main.async { self.lostMicrophone(token, reason: "The microphone format is not supported.") }
                return
            }
            let timestamp = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) :
                CMClockGetTime(CMClockGetHostTimeClock()).seconds
            self.queue.async {
                defer { capacity.signal() }
                guard self.delivering, token == self.deliveryGeneration else { return }
                self.sample(copy, "microphone", timestamp)
            }
        }
        self.engine = engine
        do { try engine.start() }
        catch {
            stopMicrophone()
            throw error
        }
    }

    @MainActor private func lostMicrophone(_ token: Int, reason: String) {
        guard token == micGeneration, !stopped, engine != nil else { return }
        stopMicrophone()
        interrupted(reason)
    }

    @MainActor func stopMicrophone() {
        micGeneration += 1
        let token = micGeneration
        queue.sync { deliveryGeneration = token }
        observations.forEach { NotificationCenter.default.removeObserver($0) }
        observations.removeAll()
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
    }

    @MainActor func stop() {
        guard !stopped else { return }
        stopped = true
        queue.sync { delivering = false }
        // Closing the streams is independent of saving or transcribing a file.
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        stopMicrophone()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard delivering, sampleBuffer.isValid, outputType == .audio else { return }
        do {
            try sampleBuffer.withAudioBufferList { list, _ in
                guard var asbd = sampleBuffer.formatDescription?.audioStreamBasicDescription,
                      let format = AVAudioFormat(streamDescription: &asbd),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
                sample(buffer, "system", sampleBuffer.presentationTimeStamp.seconds)
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.failed(error)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.failed(error)
        }
    }
}
