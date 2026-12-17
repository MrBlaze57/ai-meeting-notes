import Foundation

@main
struct ExchangeFixture {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files = FileManager.default
        let library = PhoneArchive(directory: root.appendingPathComponent("local"))
        let folder = root.appendingPathComponent("bridge")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let exchange = MacExchange(folder: folder)
        let destination = try MacDestination(folder: folder)
        let resolved = try destination.access { $0.lastPathComponent }
        precondition(resolved == "bridge" && !destination.automatic)
        let date = ISO8601DateFormatter().date(from: "2026-11-29T12:34:56Z")!
        var item = PhoneMeeting(title: "Planning", date: date, audioExtension: "caf")
        item.capture = .saved
        item.notes = "Keep private"
        item.transcript = "Phone text"
        try library.save(item)
        let sample = library.audio(item)!
        try Data("abc".utf8).write(to: sample)
        let pending = try PhoneDelivery(item: item, destination: destination.id, review: true)
        item.delivery = pending
        try library.save(item)
        item.title = "An edit made after queueing"
        let restoredQueue = try library.readAll().meetings[0].delivery!
        precondition(restoredQueue.notes.isEmpty && restoredQueue.title == "Planning")
        let sent = try exchange.send(item: item, source: sample, delivery: restoredQueue)
        let expectedHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        precondition(sent.sha256 == expectedHash && sent.response == nil)
        let id = item.id.uuidString.lowercased()
        let incoming = folder.appendingPathComponent("incoming/\(id)")
        let request = try Data(contentsOf: incoming.appendingPathComponent("request.json"))
        let json = try JSONSerialization.jsonObject(with: request) as! [String: Any]
        precondition(json["id"] as? String == id && json["title"] as? String == "Planning")
        precondition(json["version"] as? Int == 1 && json["date"] as? String == "2026-11-29T12:34:56Z")
        precondition(json["bytes"] as? Int == 3 && json["audio"] as? String == "audio.caf")
        precondition(json["sha256"] as? String == expectedHash && json["review"] as? Bool == true)
        precondition(json["notes"] as? String == "" && json["transcript"] == nil)
        let sentAgain = try exchange.send(item: item, source: sample, delivery: restoredQueue)
        precondition(sentAgain == sent, "An interrupted acknowledgement is safe to retry")
        let waiting = try exchange.receive(id: item.id, delivery: sent)
        precondition(waiting == sent)
        let different = try PhoneDelivery(item: item, destination: destination.id, includeNotes: true, review: true)
        precondition(different.notes == item.notes)
        try expect(.conflict) { _ = try exchange.send(item: item, source: sample, delivery: different) }
        let results = folder.appendingPathComponent("results")
        try files.createDirectory(at: results, withIntermediateDirectories: true)
        let response = results.appendingPathComponent("\(id).json")
        func write(_ status: String, digest: String = expectedHash, requestID: String = id,
                   page: String = "https://chatgpt.com/space/page_synthetic", version: Int = 1) throws {
            let contents: [String: Any] = [
                "version": version, "id": requestID, "status": status, "sha256": digest, "url": page,
                "notes": "- [ ] From Mac", "transcript": "Returned transcript"
            ]
            try JSONSerialization.data(withJSONObject: contents).write(to: response, options: .atomic)
        }
        func receive() throws -> PhoneDelivery { try exchange.receive(id: item.id, delivery: sent) }
        for state in ["imported", "processing", "review", "error"] {
            try write(state)
            let current = try receive()
            precondition(current.response?.status.rawValue == state && current.response?.page == nil)
        }
        try write("published", digest: "wrong")
        try expect(.invalidResult) { _ = try receive() }
        try write("published", requestID: UUID().uuidString)
        try expect(.invalidResult) { _ = try receive() }
        try write("published", page: "https://example.com/space/page_unknown")
        try expect(.invalidResult) { _ = try receive() }
        try write("published", version: 9)
        try expect(.invalidResult) { _ = try receive() }
        try write("published")
        item.delivery = try receive()
        try library.save(item)
        let loaded = try library.readAll().meetings[0]
        precondition(loaded.displayNotes == "Keep private" && loaded.displayTranscript == "Phone text")
        precondition(loaded.returnedTranscript == "Returned transcript" && loaded.matches("From Mac"))
        precondition(loaded.delivery?.response?.page?.absoluteString == "https://chatgpt.com/space/page_synthetic")
        try write("error")
        let changed = try exchange.receive(id: item.id, delivery: loaded.delivery!)
        precondition(changed.response?.page == nil && !changed.isPublished)
        precondition(changed.content?.transcript == "Returned transcript")
        try JSONSerialization.data(withJSONObject: [
            "version": 1, "id": id, "status": "published", "sha256": expectedHash,
            "url": "https://chatgpt.com/space/page_synthetic"
        ]).write(to: response, options: .atomic)
        let linkOnly = try receive()
        precondition(linkOnly.isPublished && linkOnly.content?.notes == nil && linkOnly.content?.transcript == nil)

        let history = results.appendingPathComponent("history.json")
        func writeHistory(_ entries: [PublishedMeeting], version: Int = 1) throws {
            let index = MacExchange.History(version: version, meetings: entries)
            try JSONEncoder().encode(index).write(to: history, options: .atomic)
        }
        let first = PublishedMeeting(title: "Budget", date: "2026-10-30", url: "https://chatgpt.com/space/page_a")
        let second = PublishedMeeting(title: "Ops", date: "2026-11-30", url: "https://chatgpt.com/space/page_b")
        try writeHistory([first, second, first])
        let snapshot = try exchange.published()
        precondition(snapshot == [second, first])
        try writeHistory([first], version: 2)
        try expect(.invalidResult) { _ = try exchange.published() }
        try writeHistory([PublishedMeeting(title: "Unsafe", date: "2026-10-30", url: "https://example.org")])
        try expect(.invalidResult) { _ = try exchange.published() }
        try writeHistory([PublishedMeeting(title: "Bad date", date: "2026-02-30", url: first.url)])
        try expect(.invalidResult) { _ = try exchange.published() }
        try writeHistory(Array(repeating: first, count: 1001))
        try expect(.invalidResult) { _ = try exchange.published() }
        try Data(repeating: 65, count: 2 * 1024 * 1024 + 1).write(to: history)
        try expect(.tooLarge) { _ = try exchange.published() }
        item.notes = ""
        item.transcript = ""
        precondition(item.actions.count == 1 && item.displayTranscript == "Returned transcript")
        item.toggle(item.actions[0])
        precondition(item.actions[0].complete && item.returnedNotes == "- [ ] From Mac")
        var invalid = item
        invalid.capture = .interrupted
        try expect(.incomplete) { _ = try exchange.send(item: invalid, source: sample, delivery: pending) }
        invalid.capture = .pending
        try library.save(invalid)
        let incomplete = try library.readAll().meetings[0]
        precondition(incomplete.capture == .interrupted && incomplete.delivery == nil)
        invalid.capture = .saved
        invalid.title = String(repeating: "x", count: 201)
        try expect(.invalidTitle) { _ = try PhoneDelivery(item: invalid, destination: destination.id, review: true) }
        invalid.title = "Valid"
        invalid.notes = String(repeating: "😀", count: 32769)
        try expect(.largeNotes) {
            _ = try PhoneDelivery(item: invalid, destination: destination.id, includeNotes: true, review: true)
        }
        try files.removeItem(at: response)
        try files.createSymbolicLink(at: response, withDestinationURL: sample)
        try expect(.unsafePath) { _ = try receive() }
        let other = root.appendingPathComponent("linked")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: other.appendingPathComponent("incoming"), withDestinationURL: results)
        try expect(.unsafePath) { _ = try MacExchange(folder: other).send(item: item, source: sample, delivery: pending) }
        let oversize = root.appendingPathComponent("large.caf")
        try Data().write(to: oversize)
        let file = try FileHandle(forWritingTo: oversize)
        try file.truncate(atOffset: UInt64(MacExchange.maxAudio + 1))
        try file.close()
        try expect(.invalidAudio) { _ = try exchange.send(item: item, source: oversize, delivery: pending) }
        print("Mac exchange, durable queue, offline retry, SHA-256, review, conflict and privacy checks passed.")
    }

    private static func expect(_ expected: ExchangeError, operation: () throws -> Void) throws {
        do {
            try operation()
            preconditionFailure("Expected \(expected)")
        } catch let actual as ExchangeError {
            precondition(actual == expected, "Expected \(expected), got \(actual)")
        }
    }
}
