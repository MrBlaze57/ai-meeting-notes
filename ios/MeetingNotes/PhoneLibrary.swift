import Foundation
import Observation

@MainActor
@Observable
final class PhoneLibrary {
    static let shared = PhoneLibrary()

    let archive: PhoneArchive
    private(set) var meetings = [PhoneMeeting]()
    private(set) var busy = false
    private(set) var loaded = false
    private(set) var destination: MacDestination?
    private(set) var syncing: UUID?
    private(set) var issues = [UUID: String]()
    private(set) var lastCheck: Date?
    var error: String?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var recheckPublished = false

    init(archive: PhoneArchive = PhoneArchive()) {
        self.archive = archive
        do { destination = try archive.loadDestination() }
        catch { self.error = "Reconnect your private Mac folder to resume sending." }
    }

    func load() async {
        guard !loaded, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let archive = archive
            let result = try await Task.detached { try archive.readAll() }.value
            // WatchConnectivity can finish importing a new item during the scan.
            let existing = Set(meetings.map(\.id))
            meetings.append(contentsOf: result.meetings.filter { !existing.contains($0.id) })
            meetings.sort { $0.date > $1.date }
            loaded = true
            if result.failures > 0 {
                error = "Couldn’t load \(result.failures) saved meeting(s). Their files are still on this iPhone."
            }
        } catch { self.error = error.localizedDescription }
    }

    func show(_ item: PhoneMeeting) {
        if let index = meetings.firstIndex(where: { $0.id == item.id }) {
            meetings[index] = item
        } else {
            meetings.insert(item, at: 0)
        }
        meetings.sort { $0.date > $1.date }
    }

    func save(_ item: PhoneMeeting) throws {
        try archive.save(item)
        show(item)
    }

    func saveEdits(_ draft: PhoneMeeting) throws {
        guard var current = meetings.first(where: { $0.id == draft.id }) else { throw PhoneArchiveError.invalidEntry }
        current.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        current.date = draft.date
        current.notes = draft.notes
        try save(current)
    }

    func remove(_ id: UUID) throws {
        guard syncing != id else { throw ExchangeError.busy }
        try archive.remove(id)
        meetings.removeAll { $0.id == id }
        issues[id] = nil
    }

    func importFile(_ source: URL, kind: PhoneImport, into item: PhoneMeeting?) async -> UUID? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        do {
            let archive = archive
            var saved = try await Task.detached(priority: .userInitiated) {
                try archive.importing(kind, source: source, attachingTo: item, persistText: false)
            }.value
            if let item {
                guard let latest = meetings.first(where: { $0.id == item.id }) else { throw PhoneArchiveError.invalidEntry }
                saved.delivery = latest.delivery
            }
            if kind == .audio { show(saved) } else { try save(saved) }
            return saved.id
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func select(_ folder: URL) async throws {
        let new = try await Task.detached(priority: .userInitiated) { try MacDestination(folder: folder) }.value
        try configure(new)
    }

    func configure(_ settings: MacDestination?) throws {
        guard syncing == nil else { throw ExchangeError.busy }
        try archive.saveDestination(settings)
        destination = settings
        lastCheck = nil
        issues.removeAll()
    }

    func queue(_ id: UUID, includeNotes: Bool, review: Bool) throws {
        guard let destination, var item = meetings.first(where: { $0.id == id }) else { throw ExchangeError.reconnect }
        guard item.delivery?.destination != destination.id, item.delivery?.isPublished != true else {
            throw ExchangeError.conflict
        }
        guard archive.hasAudio(item) else { throw ExchangeError.invalidAudio }
        item.delivery = try PhoneDelivery(item: item, destination: destination.id, includeNotes: includeNotes, review: review)
        try save(item)
        synchronize()
    }

    func cancelUnsent(_ id: UUID) throws {
        guard syncing != id, var item = meetings.first(where: { $0.id == id }),
              item.delivery?.sha256 == nil else { throw ExchangeError.busy }
        item.delivery = nil
        try save(item)
        issues[id] = nil
    }

    /// Requests made during an active pass coalesce into one extra pass. Processing
    /// never holds the UI actor while a file provider coordinates or hashes audio.
    func synchronize(includePublished: Bool = false) {
        Task { await syncNow(includePublished: includePublished) }
    }

    func syncNow(includePublished: Bool = false) async {
        guard let destination else { return }
        recheckPublished = recheckPublished || includePublished
        guard syncing == nil else {
            refreshAgain = true
            return
        }
        defer { syncing = nil }
        repeat {
            refreshAgain = false
            let includeAll = recheckPublished
            recheckPublished = false
            let ids = meetings.filter {
                $0.delivery?.destination == destination.id && (includeAll || $0.delivery?.isPublished != true)
            }.map(\.id)
            for id in ids {
                guard !Task.isCancelled, self.destination?.id == destination.id else { return }
                guard let item = meetings.first(where: { $0.id == id }),
                      var delivery = item.delivery, delivery.destination == destination.id else { continue }
                syncing = id
                do {
                    if delivery.sha256 == nil {
                        guard let source = archive.audio(item) else { throw ExchangeError.invalidAudio }
                        let queued = delivery
                        delivery = try await Task.detached(priority: .utility) {
                            try destination.access { try MacExchange(folder: $0).send(item: item, source: source, delivery: queued) }
                        }.value
                        try record(delivery, for: id)
                    }
                    let sent = delivery
                    let checked = try await Task.detached(priority: .utility) {
                        try destination.access { try MacExchange(folder: $0).receive(id: id, delivery: sent) }
                    }.value
                    if checked != delivery { try record(checked, for: id) }
                    issues[id] = nil
                } catch {
                    issues[id] = error.localizedDescription
                }
            }
            lastCheck = Date()
        } while refreshAgain && !Task.isCancelled
    }

    private func record(_ delivery: PhoneDelivery, for id: UUID) throws {
        guard var current = meetings.first(where: { $0.id == id }),
              current.delivery?.destination == delivery.destination else { throw ExchangeError.reconnect }
        current.delivery = delivery
        try save(current)
    }
}
