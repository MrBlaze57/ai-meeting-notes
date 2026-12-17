import Foundation

extension PhoneArchive {
    /// Moves the temporary WCSession file before the delegate returns. Only a
    /// complete verified directory becomes visible to readAll(). Never replace
    /// local edits or a previous file with the same identifier.
    func acceptWatchFile(_ source: URL, transfer: WatchTransfer) throws -> PhoneMeeting? {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = folder(transfer.id)
        if files.fileExists(atPath: destination.path) {
            let existing = try JSONDecoder().decode(PhoneMeeting.self,
                from: Data(contentsOf: destination.appendingPathComponent("meeting.json")))
            guard existing.id == transfer.id, existing.watchDigest == transfer.sha256, let audio = audio(existing) else {
                throw WatchTransferError.changed
            }
            try transfer.verify(audio)
            return nil
        }

        let stage = directory.appendingPathComponent(".watch-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        var item = PhoneMeeting(id: transfer.id, title: "Apple Watch meeting", date: transfer.date, audioExtension: "m4a")
        item.watchDigest = transfer.sha256
        item.capture = transfer.interrupted ? .interrupted : .saved
        guard let audio = audio(item) else { throw PhoneArchiveError.invalidEntry }
        let staged = stage.appendingPathComponent(audio.lastPathComponent)
        try files.moveItem(at: source, to: staged)
        try transfer.verify(staged)
        if !transfer.interrupted, let settings = try? loadDestination(), settings.automatic, settings.includeWatch {
            item.delivery = try PhoneDelivery(item: item, destination: settings.id, review: settings.review)
        }
        try JSONEncoder().encode(item).write(to: stage.appendingPathComponent("meeting.json"), options: .atomic)
        try files.moveItem(at: stage, to: destination)
        return item
    }
}
