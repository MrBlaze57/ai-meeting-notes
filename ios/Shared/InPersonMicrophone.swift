import AVFoundation
import Foundation

/// Permission and an explicit foreground tap are the caller's responsibility.
/// This object owns the audio lifetime independently of SwiftUI presentation.
@MainActor
final class InPersonMicrophone: NSObject, AVAudioRecorderDelegate {
    private var input: AVAudioRecorder?
    private var observers = [NSObjectProtocol]()
    private var onInterruption: (() -> Void)?
    private var watchdog: Task<Void, Never>?

    var elapsed: TimeInterval { input?.currentTime ?? 0 }
    var level: Double {
        guard let input else { return 0 }
        input.updateMeters()
        let db = Double(input.averagePower(forChannel: 0))
        return min(1, max(0, (db + 55) / 55))
    }

    func start(url: URL, interrupted: @escaping () -> Void) throws {
        guard input == nil else { throw MicrophoneError.alreadyActive }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            #if os(watchOS)
            // Compress the watch recording to limit battery and transfer costs.
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
            ]
            #else
            // PCM in a CAF container avoids a required final M4A index on interruption.
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ]
            #endif
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord() else { throw MicrophoneError.startFailed }
            #if os(iOS)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
            )
            #endif
            guard recorder.record() else { throw MicrophoneError.startFailed }
            input = recorder
            onInterruption = interrupted
            observe(recorder)
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    private func observe(_ recorder: AVAudioRecorder) {
        let identity = ObjectIdentifier(recorder)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in self?.interrupt(identity) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.interrupt(identity) }
        })
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let input = self.input, ObjectIdentifier(input) == identity else { return }
                if !input.isRecording {
                    self.interrupt(identity)
                    return
                }
            }
        }
    }

    func stop() -> Bool {
        guard let current = input else { return false }
        input = nil
        onInterruption = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        watchdog?.cancel()
        watchdog = nil
        let wasRecording = current.isRecording
        current.delegate = nil
        current.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard wasRecording, let audio = try? AVAudioFile(forReading: current.url) else { return false }
        return audio.length > 0
    }

    private func interrupt(_ identity: ObjectIdentifier) {
        guard let input, ObjectIdentifier(input) == identity else { return }
        onInterruption?()
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let source = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.interrupt(source) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let source = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.interrupt(source) }
    }
}

enum MicrophoneError: LocalizedError {
    case alreadyActive, startFailed
    var errorDescription: String? {
        switch self {
        case .alreadyActive: "Another recording is active."
        case .startFailed: "Recording couldn’t start. Check microphone access and available storage."
        }
    }
}
