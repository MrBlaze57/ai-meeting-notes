import AppKit
import ApplicationServices
import AudioToolbox
import AVFoundation
import CoreAudio
import ScreenCaptureKit
import Speech

enum CapturePreflight {
    static let minimumFreeSpace: Int64 = 256 * 1024 * 1024

    static func macAudioDenied(_ error: Error) -> Bool {
        let failure = error as NSError
        return failure.domain == SCStreamError.errorDomain &&
            failure.code == SCStreamError.Code.userDeclined.rawValue
    }

    static let macAudioHelp = "In Privacy & Security → Screen & System Audio Recording, enable MeetingRecorder. If it’s already on after an update, remove its entry and add the copy shown in Finder. Quit and reopen the recorder before trying again."

    static func freeSpace(at url: URL) -> Int64? {
        var parent = url
        while !FileManager.default.fileExists(atPath: parent.path), parent.path != "/" {
            parent.deleteLastPathComponent()
        }
        return try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    static func summary(at url: URL, online: Bool) -> String {
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "Mic allowed"
        case .notDetermined: mic = "Mic permission needed"
        default: mic = "Mic blocked"
        }
        var checks = [mic]
        if online { checks.append(CGPreflightScreenCaptureAccess() ? "Mac audio allowed" : "Check Mac audio access") }
        if let bytes = freeSpace(at: url) {
            checks.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " free")
        }
        return checks.joined(separator: "  ·  ")
    }

    static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    static var selectedUID: String? { UserDefaults.standard.string(forKey: "capture.microphone") }

    static func select(_ uid: String?) {
        UserDefaults.standard.set(uid, forKey: "capture.microphone")
    }

    // Used by the Applications launcher. This is deliberately separate from
    // live diagnostics. Querying permissions must never request one.
    static func status(selecting uid: String? = nil) throws -> Data {
        let devices = microphones
        if let uid {
            guard uid == "default" || devices.contains(where: { $0.uniqueID == uid }) else {
                throw NSError(domain: "MeetingRecorder", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "That microphone is no longer connected."])
            }
            select(uid == "default" ? nil : uid)
            // The CLI exits immediately and a separate app process reads this value.
            UserDefaults.standard.synchronize()
        }
        var value: [String: Any] = [
            "microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            "system": CGPreflightScreenCaptureAccess(), "accessibility": AXIsProcessTrusted(),
            "inputs": devices.map { ["id": $0.uniqueID, "name": $0.localizedName] }
        ]
        if let selectedUID { value["input"] = selectedUID }
        return try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
    }

    static func populate(_ picker: NSPopUpButton, selected: String?, showDisconnected: Bool = true) {
        picker.removeAllItems()
        picker.addItem(withTitle: "System default microphone")
        for device in microphones {
            let item = NSMenuItem(title: device.localizedName, action: nil, keyEquivalent: "")
            item.representedObject = device.uniqueID
            picker.menu?.addItem(item)
            if device.uniqueID == selected { picker.select(item) }
        }
        if showDisconnected, let selected, picker.indexOfSelectedItem == 0 {
            picker.addItem(withTitle: "Selected microphone disconnected — choose another")
            picker.lastItem?.representedObject = selected
            picker.selectItem(at: picker.numberOfItems - 1)
        }
    }

    static func configure(_ input: AVAudioInputNode, uid: String) throws {
        let error = NSError(domain: "MeetingRecorder", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Couldn’t select the microphone. Choose another input in recording settings."
        ])
        guard let unit = input.audioUnit else { throw error }
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var identifier = uid as CFString
        let status = withUnsafePointer(to: &identifier) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property,
                                       UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        guard status == noErr, device != kAudioObjectUnknown,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &device, size) == noErr else { throw error }
    }
}

// Captions are opt-in and transient. Only the requested track is decoded,
// on this Mac. A failed caption session must never interrupt recording.
final class CaptureCaptions {
    private let lock = NSLock()
    private let captionQueue = DispatchQueue(label: "com.johnhernandez.meeting-notes.captions")
    private let capacity = DispatchSemaphore(value: 12)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    var onText: ((String) -> Void)?

    func start() {
        stop()
        let session = generation
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
              let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            onText?("On-device captions unavailable for the system language.")
            return
        }
        onText?("Preparing on-device captions…")
        SFSpeechRecognizer.requestAuthorization { [weak self] access in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                guard access == .authorized else {
                    self.onText?("Enable Speech Recognition access in System Settings for captions.")
                    return
                }
                self.begin(recognizer, generation: session)
            }
        }
    }

    private func begin(_ recognizer: SFSpeechRecognizer, generation session: Int) {
        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.requiresOnDeviceRecognition = true
        newRequest.shouldReportPartialResults = true
        onText?("Listening for speech…")
        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                if let result { self.onText?(String(result.bestTranscription.formattedString.suffix(320))) }
                if error != nil {
                    self.stop()
                    self.onText?("Captions unavailable. Toggle captions to retry.")
                } else if result?.isFinal == true {
                    self.stop()
                    self.begin(recognizer, generation: self.generation)
                }
            }
        }
        lock.lock()
        request = newRequest
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let target = request
        lock.unlock()
        // ScreenCaptureKit owns the backing audio and can reuse it when the
        // callback returns. Copy only when captions are active and never
        // block recording or Stop if recognition falls behind.
        guard let target, buffer.frameLength > 0, capacity.wait(timeout: .now()) == .success else { return }
        guard let copy = Self.copyForRecognition(buffer) else { capacity.signal(); return }
        captionQueue.async {
            defer { self.capacity.signal() }
            self.lock.lock()
            let current = self.request === target
            self.lock.unlock()
            if current { target.append(copy) }
        }
    }

    static func copyForRecognition(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let output = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard source.count == output.count else { return nil }
        for (src, dst) in zip(source, output) {
            guard let srcData = src.mData, let dstData = dst.mData, src.mDataByteSize >= dst.mDataByteSize else { return nil }
            memcpy(dstData, srcData, Int(dst.mDataByteSize))
        }
        return copy
    }

    func stop() {
        generation += 1
        lock.lock()
        let previous = request
        request = nil
        lock.unlock()
        let previousTask = task
        task = nil
        captionQueue.async {
            previous?.endAudio()
            previousTask?.cancel()
        }
    }
}
