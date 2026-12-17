import AVFoundation
import Observation
import WatchConnectivity
import WatchKit

@MainActor
@Observable
final class WatchRecorder: NSObject, WCSessionDelegate {
    static let shared = WatchRecorder()
    private let archive = WatchArchive()
    private let microphone = InPersonMicrophone()
    private(set) var clips = [WatchClip]()
    private(set) var active: WatchClip?
    private(set) var sending = Set<UUID>()
    private(set) var waiting = false
    var problem: String?

    private override init() {
        super.init()
        do { clips = try archive.load() } catch { problem = error.localizedDescription }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func start(send: Bool) async {
        guard active == nil, !waiting else { return }
        problem = nil
        waiting = true
        defer { waiting = false }
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = "Allow microphone access for AI Meeting Notes in Settings."
            return
        }
        guard !Task.isCancelled, WKApplication.shared().applicationState == .active else {
            problem = "Return to the recorder and tap Start."
            return
        }
        var clip = WatchClip()
        clip.wantsDelivery = send
        do {
            try archive.save(clip)
            try microphone.start(url: archive.audio(clip.id)) { [weak self] in self?.stop(interrupted: true) }
            active = clip
        } catch {
            try? archive.remove(clip.id)
            problem = error.localizedDescription
        }
    }

    func stop(interrupted: Bool = false) {
        guard var clip = active else { return }
        let playable = microphone.stop()
        active = nil
        clip.ended(success: !interrupted && playable)
        do {
            try update(clip)
            if clip.wantsDelivery { send(clip.id) }
        } catch {
            clip.state = .interrupted
            clip.interrupted = true
            clip.wantsDelivery = false
            clips.insert(clip, at: 0)
            problem = "Check the saved audio. \(error.localizedDescription)"
        }
    }

    func remove(_ id: UUID) {
        guard !sending.contains(id), !outstanding(id) else { return }
        do {
            try archive.remove(id)
            clips.removeAll { $0.id == id }
        } catch { problem = error.localizedDescription }
    }

    private func update(_ clip: WatchClip) throws {
        try archive.save(clip)
        if let index = clips.firstIndex(where: { $0.id == clip.id }) {
            clips[index] = clip
        } else {
            clips.insert(clip, at: 0)
        }
    }

    private func outstanding(_ id: UUID) -> Bool {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return false }
        return WCSession.default.outstandingFileTransfers.contains {
            (try? WatchTransfer.unpack($0.file.metadata))?.id == id
        }
    }

    func send(_ id: UUID) {
        guard var clip = clips.first(where: { $0.id == id }), clip.state != .received,
              !sending.contains(id) else { return }
        guard !outstanding(id) else {
            problem = "Transfer already queued. Keep the watch near your iPhone."
            return
        }
        clip.wantsDelivery = true
        do { try update(clip) }
        catch { problem = error.localizedDescription; return }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isCompanionAppInstalled else {
            problem = "Saved on watch. Open AI Meeting Notes on your paired iPhone and retry."
            return
        }
        sending.insert(id)
        let url = archive.audio(id)
        let snapshot = clip
        Task {
            defer { sending.remove(id) }
            do {
                let transfer = try await Task.detached(priority: .utility) {
                    try WatchTransfer(id: id, date: snapshot.date, interrupted: snapshot.interrupted, source: url)
                }.value
                guard var current = clips.first(where: { $0.id == id }), current.state != .received else { return }
                guard WCSession.default.activationState == .activated else {
                    problem = "Transfer paused. Retry when the iPhone is connected."
                    return
                }
                let metadata = try transfer.metadata
                try current.enqueued(transfer)
                try update(current)
                WCSession.default.transferFile(url, metadata: metadata)
            } catch { problem = error.localizedDescription }
        }
    }

    func resume() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isCompanionAppInstalled else { return }
        for clip in clips where clip.wantsDelivery && [.ready, .queued].contains(clip.state) && !outstanding(clip.id) {
            send(clip.id)
        }
    }

    func completeBackgroundDelivery() async {
        guard WCSession.isSupported() else { return }
        // SwiftUI completes the Watch Connectivity task when this handler returns.
        for _ in 0..<40 {
            if Task.isCancelled { return }
            if WCSession.default.activationState == .activated && !WCSession.default.hasContentPending {
                await Task.yield()
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.resume() }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let transfer = try? WatchTransfer.unpack(fileTransfer.file.metadata) else { return }
        let success = error == nil
        Task { @MainActor in
            guard var clip = clips.first(where: { $0.id == transfer.id }) else { return }
            clip.transferred(transfer, success: success)
            do { try update(clip) } catch { problem = error.localizedDescription }
            if !success && clip.state != .received { problem = "Transfer failed. The original is on your watch." }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let receipt = try? WatchTransfer.unpack(userInfo, receipt: true) else { return }
        Task { @MainActor in
            guard var clip = clips.first(where: { $0.id == receipt.id }) else { return }
            clip.acknowledge(receipt)
            do { try update(clip) } catch { problem = error.localizedDescription }
        }
    }
}
