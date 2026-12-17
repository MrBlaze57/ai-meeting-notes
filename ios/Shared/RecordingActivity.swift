import ActivityKit
import AppIntents
import Foundation

// Deliberately exclude the meeting title, attendees, notes and audio from the Lock Screen.
struct RecordingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let marks: Int
        let finished: Bool
    }
    let recordingID: UUID
    let started: Date
}

enum RecordingActionError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Open AI Meeting Notes to check the active recording." }
}

struct RecordingActionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control meeting recording"
    static let isDiscoverable = false
    @Parameter(title: "Recording") var identifier: String
    @Parameter(title: "Control") var command: String

    init() {}
    init(id: UUID, command: String) {
        self.identifier = id.uuidString
        self.command = command
    }

    // ActivityKit dispatches LiveActivityIntent to the app. Install a route only
    // while this process owns a recording. Old Lock Screen buttons fail closed.
    enum Command: String { case mark, stop }
    struct Route {
        let recording: UUID
        let handle: @MainActor (Command) throws -> Void
    }
    @MainActor static var route: Route?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: identifier), let route = Self.route,
              id == route.recording, let command = Command(rawValue: command) else {
            throw RecordingActionError.unavailable
        }
        try route.handle(command)
        return .result()
    }
}
