import Foundation

struct WatchClip: Identifiable, Codable, Equatable, Sendable {
    enum State: String, Codable {
        case recording, interrupted, ready, queued, sent, received

        var label: String {
            switch self {
            case .recording: "Recording"
            case .interrupted: "Interrupted"
            case .ready: "On watch"
            case .queued: "Queued"
            case .sent: "Awaiting iPhone"
            case .received: "On iPhone"
            }
        }
    }
    let id: UUID
    let date: Date
    var state: State = .recording
    var transfer: WatchTransfer?
    var interrupted = false
    var wantsDelivery = false

    init(id: UUID = UUID(), date: Date = Date()) {
        self.id = id
        self.date = date
    }

    mutating func ended(success: Bool) {
        guard state == .recording else { return }
        interrupted = !success
        if interrupted { wantsDelivery = false }
        state = success ? .ready : .interrupted
    }

    mutating func enqueued(_ envelope: WatchTransfer) throws {
        guard ![.recording, .received].contains(state),
              id == envelope.id, date == envelope.date,
              interrupted == envelope.interrupted,
              transfer == nil || transfer == envelope else { throw WatchTransferError.changed }
        transfer = envelope
        state = .queued
    }

    mutating func transferred(_ envelope: WatchTransfer, success: Bool) {
        if transfer == envelope, state == .queued {
            state = success ? .sent : (interrupted ? .interrupted : .ready)
        }
    }

    mutating func acknowledge(_ envelope: WatchTransfer) {
        guard transfer == envelope else { return }
        state = .received
        wantsDelivery = false
    }
}

struct WatchArchive: Sendable {
    let folder: URL
    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Clips", isDirectory: true)) {
        self.folder = folder
    }

    private func directory(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func audio(_ id: UUID) -> URL { directory(id).appendingPathComponent("recording.m4a") }

    func save(_ clip: WatchClip) throws {
        let dir = directory(clip.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(clip).write(to: dir.appendingPathComponent("clip.json"), options: .atomic)
    }

    func load() throws -> [WatchClip] {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var result = [WatchClip]()
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            if let data = try? Data(contentsOf: entry.appendingPathComponent("clip.json")),
               var clip = try? JSONDecoder().decode(WatchClip.self, from: data),
               clip.id == id {
                // A receipt left open by a terminated process requires deliberate recovery.
                if clip.state == .recording { clip.ended(success: false) }
                result.append(clip)
            } else if files.fileExists(atPath: audio(id).path) {
                // Keep damaged receipts visible as partial recordings.
                var clip = WatchClip(id: id)
                clip.ended(success: false)
                result.append(clip)
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    func remove(_ id: UUID) throws { try FileManager.default.removeItem(at: directory(id)) }
}
