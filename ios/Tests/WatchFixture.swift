import Foundation

@main
struct WatchFixture {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let watch = WatchArchive(folder: root.appendingPathComponent("watch"))
        let archive = PhoneArchive(directory: root.appendingPathComponent("phone"))
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let shared = root.appendingPathComponent("synced")
        try files.createDirectory(at: shared, withIntermediateDirectories: true)
        var destination = try MacDestination(folder: shared)
        destination.automatic = true
        destination.review = true
        destination.includeWatch = true
        try archive.saveDestination(destination)
        let loaded = try archive.loadDestination()
        precondition(loaded == destination)
        var clip = WatchClip()
        let audio = watch.audio(clip.id)
        try watch.save(clip)
        try Data("synthetic-watch-bytes".utf8).write(to: audio)
        let partial = try watch.load()
        precondition(partial.first?.state == .interrupted)
        clip.ended(success: true)
        let envelope = try WatchTransfer(id: clip.id, date: clip.date, interrupted: false, source: audio)
        let decoded = try WatchTransfer.unpack(envelope.metadata)
        precondition(decoded == envelope)
        try clip.enqueued(decoded)
        try watch.save(clip)
        var restored = try watch.load()[0]
        precondition(restored == clip)
        restored.transferred(decoded, success: false)
        precondition(restored.state == .ready)
        try restored.enqueued(decoded)
        restored.transferred(decoded, success: true)
        precondition(restored.state == .sent)

        let transient = root.appendingPathComponent("temp.m4a")
        try files.copyItem(at: audio, to: transient)
        var item = try archive.acceptWatchFile(transient, transfer: decoded)!
        precondition(!files.fileExists(atPath: transient.path))
        precondition(item.id == clip.id && item.date == clip.date && archive.hasAudio(item))
        precondition(item.delivery?.destination == destination.id && item.delivery?.review == true)
        item.notes = "Personal text"
        try archive.save(item)
        try files.copyItem(at: audio, to: transient)
        let duplicate = try archive.acceptWatchFile(transient, transfer: decoded)
        precondition(duplicate == nil)
        let reloaded = try archive.readAll()
        precondition(reloaded.meetings == [item])
        let receipt = try WatchTransfer.unpack(decoded.receipt, receipt: true)
        restored.acknowledge(receipt)
        restored.transferred(decoded, success: false)
        precondition(restored.state == .received, "A late transfer callback must not downgrade an acknowledgement")
        try watch.save(restored)
        try watch.remove(clip.id)
        precondition(archive.hasAudio(item))

        let interrupted = try WatchTransfer(id: UUID(), date: Date(), interrupted: true, source: transient)
        let partialPhone = try archive.acceptWatchFile(transient, transfer: interrupted)!
        precondition(partialPhone.capture == .interrupted && partialPhone.delivery == nil)
        try Data("bad".utf8).write(to: transient)
        let tampered = try WatchTransfer(id: UUID(), date: Date(), interrupted: false, source: transient)
        try Data("BAD".utf8).write(to: transient)
        do {
            _ = try archive.acceptWatchFile(transient, transfer: tampered)
            preconditionFailure("Tampered attachment accepted")
        } catch WatchTransferError.changed {}
        let remaining = try archive.readAll()
        precondition(remaining.meetings.count == 2)
        destination.includeWatch = false
        try archive.saveDestination(destination)
        try Data("manual".utf8).write(to: transient)
        let manual = try WatchTransfer(id: UUID(), date: Date(), interrupted: false, source: transient)
        let manualPhone = try archive.acceptWatchFile(transient, transfer: manual)!
        precondition(manualPhone.capture == .saved && manualPhone.delivery == nil)
        try archive.saveDestination(nil)
        let disconnected = try archive.loadDestination()
        precondition(disconnected == nil)
        print("Watch recording receipts, transfer retries, checksums, conflict handling and phone arrival policy passed.")
    }
}
