import AppIntents
import Foundation

struct PrepareRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare an in-person recording"
    static let description = IntentDescription("Open the recorder. Tap Start recording after asking for consent.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        PhoneCapture.shared.requestPresentation()
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop meeting recording"
    static let description = IntentDescription("Stop the active iPhone recording and save it on this device.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let capture = PhoneCapture.shared
        guard let id = capture.active?.id else {
            return .result(dialog: "No meeting recording is active on this iPhone.")
        }
        capture.stop(id)
        return .result(dialog: "Recording stopped. Check the meeting in AI Meeting Notes.")
    }
}

struct MeetingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PrepareRecordingIntent(),
            phrases: ["Prepare a recording in \(.applicationName)", "Open the recorder in \(.applicationName)"],
            shortTitle: "Prepare recording",
            systemImageName: "mic.circle"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: ["Stop recording in \(.applicationName)", "End my recording in \(.applicationName)"],
            shortTitle: "Stop recording",
            systemImageName: "stop.circle"
        )
    }
}
