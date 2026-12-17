import ActivityKit
import AVFoundation
import Observation
import UIKit

@MainActor
@Observable
final class PhoneCapture {
    static let shared = PhoneCapture()
    private(set) var active: PhoneMeeting?
    private var requestID: UUID?
    var waiting: Bool { requestID != nil }
    private(set) var problem: String?
    private(set) var liveWarning: String?
    var requested = false
    var completed: UUID?
    let microphone = InPersonMicrophone()
    @ObservationIgnored private var activity: Activity<RecordingActivity>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var pendingTransfer: PhoneDelivery?

    func requestPresentation() {
        guard active == nil else { return }
        problem = nil
        liveWarning = nil
        requested = true
    }

    func cancelRequest() { requestID = nil }

    func start(title: String, sendTo: UUID?, review: Bool) async {
        guard active == nil, !waiting, !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        defer { if requestID == request { requestID = nil } }
        problem = nil
        liveWarning = nil
        let granted = await AVAudioApplication.requestRecordPermission()
        guard requestID == request else { return }
        guard granted else {
            problem = "To record, allow microphone access for AI Meeting Notes in Settings."
            return
        }
        guard waiting, !Task.isCancelled, UIApplication.shared.applicationState == .active else {
            problem = "Return to the app and tap Start recording."
            return
        }
        let library = PhoneLibrary.shared
        var item = PhoneMeeting(title: title, audioExtension: "caf")
        let id = item.id
        do {
            if let destination = sendTo {
                guard destination == library.destination?.id else { throw ExchangeError.reconnect }
                pendingTransfer = try PhoneDelivery(item: item, destination: destination, review: review)
            } else { pendingTransfer = nil }
            item.capture = .pending
            try library.archive.save(item)
            guard let target = library.archive.audio(item) else { throw PhoneArchiveError.invalidEntry }
            try microphone.start(url: target) { [weak self] in self?.stop(id, interrupted: true) }
            active = item
            RecordingActionIntent.route = .init(recording: id) { [weak self] action in
                guard let self, active?.id == id else { throw RecordingActionError.unavailable }
                switch action {
                case .stop: stop(id)
                case .mark: try mark(id)
                }
            }
            startActivity(for: item)
        } catch {
            pendingTransfer = nil
            // start() throws only before recording has succeeded.
            try? library.archive.remove(id)
            problem = "Recording couldn’t start. \(error.localizedDescription)"
        }
    }

    func mark(_ id: UUID) throws {
        guard var item = active, item.id == id else { throw RecordingActionError.unavailable }
        let seconds = microphone.elapsed
        guard seconds.isFinite, seconds >= 0 else { return }
        if let previous = item.bookmarks?.last, seconds - previous < 1 { return }
        item.bookmarks = (item.bookmarks ?? []) + [seconds]
        try PhoneLibrary.shared.archive.save(item)
        active = item
        updateActivity()
    }

    func stop(_ id: UUID, interrupted: Bool = false) {
        guard var item = active, item.id == id else { return }
        let finish = FinishWindow()
        // Stop locally first. The phone must never wait on Files, Siri, or a network.
        let playable = microphone.stop()
        active = nil
        RecordingActionIntent.route = nil
        refresh?.cancel()
        refresh = nil
        let live = activity
        activity = nil
        item.capture = !interrupted && playable ? .saved : .interrupted
        if item.capture == .saved { item.delivery = pendingTransfer }
        pendingTransfer = nil
        let library = PhoneLibrary.shared
        do { try library.save(item) }
        catch {
            item.capture = .interrupted
            item.delivery = nil
            library.show(item)
            library.error = "Recording stopped. Check the saved audio before sharing. \(error.localizedDescription)"
        }
        completed = id
        let marks = item.bookmarks?.count ?? 0
        let deliver = item.delivery != nil
        Task {
            defer { finish.close() }
            await live?.end(ActivityContent(state: .init(marks: marks, finished: true), staleDate: nil),
                            dismissalPolicy: .immediate)
            // Use remaining background time for the queue. iOS may still suspend
            // the process and the durable request will resume in the foreground.
            if deliver { await library.syncNow() }
        }
    }

    func clearOrphanedActivities() async {
        for live in Activity<RecordingActivity>.activities where live.attributes.recordingID != active?.id {
            await live.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func startActivity(for item: PhoneMeeting) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            liveWarning = "Live Activities are off. Return here or ask Siri to stop."
            return
        }
        do {
            activity = try Activity.request(
                attributes: RecordingActivity(recordingID: item.id, started: Date()),
                content: ActivityContent(state: .init(marks: 0, finished: false), staleDate: Date().addingTimeInterval(180)),
                pushType: nil
            )
            refresh = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(90)) } catch { return }
                    guard let self, self.active?.id == item.id else { return }
                    self.updateActivity()
                }
            }
        } catch { liveWarning = "Lock Screen controls are unavailable. Return here or ask Siri to stop." }
    }

    private func updateActivity() {
        guard let activity else { return }
        let marks = active?.bookmarks?.count ?? 0
        Task {
            await activity.update(ActivityContent(state: .init(marks: marks, finished: false),
                                                  staleDate: Date().addingTimeInterval(180)))
        }
    }
}

@MainActor
private final class FinishWindow {
    private var token = UIBackgroundTaskIdentifier.invalid
    init() {
        token = UIApplication.shared.beginBackgroundTask(withName: "Finish meeting") { [weak self] in self?.close() }
    }
    func close() {
        guard token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
        token = .invalid
    }
}
