import AppKit
import Combine
import EventKit
import SwiftUI
import UniformTypeIdentifiers

enum ToolPage: String, CaseIterable {
    case home = "Home", library = "Meetings", calendar = "Upcoming", actions = "Action Items"
    case ask = "Ask AI", sync = "Sync Center"
    var icon: String {
        switch self {
        case .home: "house"
        case .library: "books.vertical"
        case .actions: "checklist"
        case .ask: "sparkles"
        case .calendar: "calendar"
        case .sync: "arrow.triangle.2.circlepath"
        }
    }
}

enum AskScope: String, CaseIterable {
    case selected = "Selected meeting", local = "All local transcripts", spaces = "Meetings in Spaces"
}

/// One state owner for the calendar, assistant and sync tools in the library window.
/// Requests from slow services never hold up the reader or recording controls.
@MainActor
final class ToolModel: ObservableObject {
    let service: LibraryAssistant
    let hasSettings: Bool
    var windowActive = false
    lazy var events = EKEventStore()
    var cache: URL { service.cache }
    var showSource: ((String, Double?, Int?) -> Void)?
    var reloadLibrary: (() -> Void)?
    var reloadLabels: (() -> Void)?
    @Published private(set) var page = ToolPage.home
    @Published private(set) var returnPage = ToolPage.home
    @Published var releaseMessage = ""
    @Published var checkingRelease = false
    @Published private(set) var data: ToolResult?
    @Published private(set) var reply: ToolResult?
    @Published private(set) var insights: ToolResult?
    @Published private(set) var brief: SeriesBrief?
    @Published private(set) var briefTitle: String?
    @Published private(set) var briefPrior: String?
    @Published private(set) var asking = false
    @Published private(set) var loadingBrief = false
    @Published private(set) var loadingInsights = false
    @Published private(set) var loadingData = false
    @Published private(set) var busy = false
    @Published private(set) var workingMessage = ""
    @Published var message = ""
    @Published var includeDone = false
    @Published var askScope = AskScope.selected {
        didSet { if askScope != oldValue { reply = nil } }
    }
    @Published var askMeeting: String? {
        didSet { if askMeeting != oldValue { reply = nil } }
    }
    @Published var question = ""
    @Published var upcoming: [EKEvent]?
    @Published private(set) var selected: String?
    @Published var needsAttention = false
    @Published var overdueOnly = false
    @Published var syncQuery = ""
    @Published var focusMeeting: String?
    private(set) var speakerNames: [Int: String] = [:]
    private var selectionToken = UUID()
    private var briefToken = UUID()
    private var insightToken = UUID()
    private var snapshotToken = UUID()
    private var windowToken = UUID()

    var meetings: [SyncRow] { data?.meetings ?? [] }
    var actions: [TaskRow] { data?.actions ?? [] }
    var openActions: [TaskRow] { actions.filter { !$0.done } }
    var pending: [SyncRow] { meetings.filter(\.needsAttention) }
    var selectedRow: SyncRow? { meetings.first { $0.id == selected } }
    var setupAvailable: Bool {
        !CommandLine.arguments.contains("--capture-dir") && !CommandLine.arguments.contains("--process-dir")
    }

    init(cache: URL, plugin: URL?) {
        service = LibraryAssistant(cache: cache, plugin: plugin)
        hasSettings = Bundle.main.bundleIdentifier == "com.johnhernandez.ai-meeting-notes.launcher"
    }

    func clearForClose() {
        windowActive = false
        windowToken = UUID()
        selectionToken = UUID()
        snapshotToken = UUID()
        loadingData = false
        clearInsights()
        dismissBrief()
        upcoming = nil
        data = nil
        selected = nil
        reply = nil
        question = ""
        askScope = .selected
        askMeeting = nil
        asking = false
        syncQuery = ""
        focusMeeting = nil
        message = ""
        returnPage = .home
        page = .home
    }

    func start(_ page: ToolPage, focus: String? = nil) {
        windowActive = true
        self.page = page
        returnPage = .home
        focusMeeting = focus
        needsAttention = false
        syncQuery = ""
        #if !NAVIGATION_FIXTURE
        refresh()
        refreshCalendarIfConnected()
        if !hasSettings, UserDefaults.standard.bool(forKey: "meetings.automaticReleaseChecks"),
           Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "meetings.lastReleaseCheck") > 86400 {
            Task { await checkRelease() }
        }
        #endif
    }

    func navigate(_ destination: ToolPage, overdue: Bool = false, pending: Bool = false) {
        guard page != destination else { return }
        if destination == .library {
            returnPage = page
        }
        if destination == .actions {
            overdueOnly = overdue
            includeDone = false
        }
        if destination == .sync {
            needsAttention = pending
            syncQuery = ""
            focusMeeting = nil
        }
        if destination == .home || destination == .calendar { refreshCalendarIfConnected() }
        if destination == .sync || destination == .home { refresh() }
        page = destination
        if destination == .library { reloadLibrary?() }
    }

    func prepareRecording(_ title: String? = nil) {
        guard setupAvailable else { return }
        NotificationCenter.default.post(name: Notification.Name("MeetingSetupRequested"), object: title)
    }

    func openSettings() {
        NotificationCenter.default.post(name: Notification.Name("MeetingSettingsRequested"), object: nil)
    }

    func select(_ id: String?) {
        guard selected != id else { return }
        selectionToken = UUID()
        selected = id
        if returnPage != .ask {
            reply = nil
            question = ""
            askScope = .selected
            askMeeting = id
        }
        clearInsights()
    }

    func clearInsights() {
        insightToken = UUID()
        loadingInsights = false
        speakerNames = [:]
        insights = nil
    }

    func refresh() {
        guard !busy, !loadingData else { return }
        loadingData = true
        let token = UUID()
        snapshotToken = token
        Task {
            defer { if token == snapshotToken { loadingData = false } }
            do {
                let result = try await service.request(["operation": "snapshot"])
                guard token == snapshotToken else { return }
                receiveSnapshot(result)
            } catch {
                if token == snapshotToken { message = error.localizedDescription }
            }
        }
    }

    private func receiveSnapshot(_ result: ToolResult) {
        let previous = selectedRow
        data = result
        if askMeeting == nil, askScope == .selected {
            askMeeting = meetings.first(where: \.isReadable)?.id
        }
        // Replace a completed revision only after its worker has finished writing.
        if let updated = selectedRow, let previous, !updated.busy,
           (previous.busy || previous.notesRevision != updated.notesRevision || previous.review != updated.review) {
            if page == .library { reloadLibrary?() }
            else { clearInsights() }
        }
    }

    func refreshInsights() {
        guard let id = selected else { return }
        let token = UUID()
        insightToken = token
        loadingInsights = true
        Task {
            defer { if token == insightToken { loadingInsights = false } }
            do {
                // Arrow-key navigation can step over many meetings quickly.
                // Avoid starting a helper for every transient selection.
                try await Task.sleep(nanoseconds: 120_000_000)
                guard token == insightToken else { return }
                let result = try await service.request(["operation": "insights", "meeting": id])
                if token == insightToken { receiveInsights(result) }
            } catch {
                if token == insightToken { message = error.localizedDescription }
            }
        }
    }

    private func receiveInsights(_ result: ToolResult) {
        speakerNames = result.speakerNames()
        insights = result
    }

    /// Writes are serialized; a slow read that started first cannot undo a
    /// successful update. Discard meeting-specific responses after navigation.
    func perform(_ request: [String: Any], status: String = "Saving changes…", returnsInsights: Bool = false) {
        guard !busy else { return }
        busy = true
        workingMessage = status
        message = ""
        snapshotToken = UUID()
        loadingData = false
        let original = selectionToken
        let session = windowToken
        if returnsInsights {
            insightToken = UUID()
            loadingInsights = false
        }
        Task {
            defer {
                busy = false
                workingMessage = ""
                if session != windowToken && windowActive { refresh() }
            }
            do {
                let result = try await service.request(request)
                guard session == windowToken else { return }
                if returnsInsights {
                    if original == selectionToken {
                        reloadLabels?()
                        receiveInsights(result)
                    }
                } else {
                    receiveSnapshot(result)
                    if request["operation"] as? String == "series", original == selectionToken {
                        refreshInsights()
                    }
                    if request["operation"] as? String == "import" {
                        navigate(.sync)
                        needsAttention = false
                        syncQuery = ""
                        message = "Imported on this Mac. Choose the meeting in Sync Center to process it."
                    }
                }
            } catch { if session == windowToken { message = error.localizedDescription } }
        }
    }

    func update(_ row: TaskRow, done: Bool? = nil, priority: String? = nil) {
        perform(["operation": "update", "meeting": row.meeting, "id": row.id,
                 "done": done ?? row.done, "priority": priority ?? row.priority])
    }

    func show(_ id: String, _ seconds: Double? = nil, segment: Int? = nil) {
        if page != .library { returnPage = page }
        page = .library
        showSource?(id, seconds, segment)
    }

    func show(_ source: Citation) {
        if page == .ask, askScope == .spaces, let url = source.pageURL {
            NSWorkspace.shared.open(url)
        } else if let id = source.meeting, !id.isEmpty, meetings.contains(where: { $0.id == id }) {
            show(id, source.seconds, segment: source.segment)
        } else if let page = source.pageURL {
            NSWorkspace.shared.open(page)
        } else {
            message = "This meeting has no available source."
        }
    }

    func ask() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asking, !trimmed.isEmpty, trimmed.unicodeScalars.count <= 1200 else { return }
        var request: [String: Any] = ["operation": "ask", "question": trimmed]
        switch askScope {
        case .selected:
            guard let askMeeting else { return }
            request["meeting"] = askMeeting
        case .local: break
        case .spaces: request["scope"] = "spaces"
        }
        let token = selectionToken
        let session = windowToken
        let scope = askScope
        asking = true
        reply = nil
        message = ""
        Task {
            defer { if session == windowToken { asking = false } }
            do {
                let result = try await service.request(request)
                if token == selectionToken, scope == askScope { reply = result }
            } catch {
                if token == selectionToken { message = error.localizedDescription }
            }
        }
    }

    func prepareBrief(_ title: String, matching meeting: String? = nil) {
        var request: [String: Any] = ["operation": "brief", "title": title]
        if let meeting { request["meeting"] = meeting }
        briefTitle = title
        briefPrior = meeting
        brief = nil
        message = ""
        loadingBrief = true
        let token = UUID()
        briefToken = token
        Task {
            defer { if token == briefToken { loadingBrief = false } }
            do {
                let response = try await service.request(request)
                if token == briefToken { brief = response.series }
            } catch {
                if token == briefToken { message = error.localizedDescription }
            }
        }
    }

    func dismissBrief() {
        briefToken = UUID()
        briefTitle = nil
        briefPrior = nil
        loadingBrief = false
        brief = nil
    }

    func refreshCalendarIfConnected() {
        guard windowActive else { return }
        guard UserDefaults.standard.bool(forKey: "meetings.calendarConnected"),
              EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            upcoming = nil
            return
        }
        loadConnectedEvents()
    }

    func loadEvents() async {
        let token = windowToken
        do {
            let authorized = try await events.requestFullAccessToEvents()
            guard token == windowToken else { return }
            guard authorized else {
                upcoming = nil
                message = "Allow Calendar access in System Settings to see upcoming meetings."
                return
            }
            message = ""
            UserDefaults.standard.set(true, forKey: "meetings.calendarConnected")
            loadConnectedEvents()
        } catch { if token == windowToken { message = error.localizedDescription } }
    }

    private func loadConnectedEvents() {
        let start = Date()
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86400)
        let filter = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        upcoming = events.events(matching: filter)
            .filter { !$0.isAllDay && $0.status != .canceled && $0.endDate > start }
            .sorted { $0.startDate < $1.startDate }
    }

    func disconnectCalendar() {
        upcoming = nil
        dismissBrief()
        UserDefaults.standard.removeObject(forKey: "meetings.calendarConnected")
    }
}
