import AppIntents
import Foundation

// This executable does not link AVFoundation or the recorder. It tests the
// same shortcut and Live Activity actions against an inert, in-memory route.
@MainActor
final class PhoneCapture {
    static let shared = PhoneCapture()
    struct Item: Identifiable { let id = UUID() }
    var active: Item?
    var requests = 0
    var stopped = [UUID]()
    func requestPresentation() { requests += 1 }
    func stop(_ id: UUID) {
        stopped.append(id)
        active = nil
    }
}

@main
struct ShortcutFixture {
    @MainActor
    static func main() async throws {
        let phone = PhoneCapture.shared
        _ = try await PrepareRecordingIntent().perform()
        precondition(phone.requests == 1 && phone.active == nil)
        _ = try await StopRecordingIntent().perform()
        precondition(phone.stopped.isEmpty)
        let item = PhoneCapture.Item()
        phone.active = item
        _ = try await StopRecordingIntent().perform()
        precondition(phone.stopped == [item.id] && phone.active == nil)
        let mark = RecordingActionIntent(id: item.id, command: "mark")
        do {
            _ = try await mark.perform()
            preconditionFailure("An intent without a live recording must fail")
        } catch RecordingActionError.unavailable {}
        var actions = [String]()
        RecordingActionIntent.route = .init(recording: item.id) { command in
            actions.append(command.rawValue)
        }
        do {
            _ = try await RecordingActionIntent(id: UUID(), command: "stop").perform()
            preconditionFailure("A stale Live Activity must not stop the current recording")
        } catch RecordingActionError.unavailable {}
        do {
            _ = try await RecordingActionIntent(id: item.id, command: "start").perform()
            preconditionFailure("The Live Activity must not start capture")
        } catch RecordingActionError.unavailable {}
        _ = try await mark.perform()
        _ = try await RecordingActionIntent(id: item.id, command: "stop").perform()
        RecordingActionIntent.route = nil
        precondition(actions == ["mark", "stop"])
        print("Shortcut preparation, explicit Stop, inactive and stale Live Activity routes passed.")
    }
}
