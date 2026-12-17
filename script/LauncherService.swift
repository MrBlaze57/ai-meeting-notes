import AppKit
import Carbon.HIToolbox
import SwiftUI

struct RecorderPreferences: Codable, Equatable {
    var template = "general"
    var review = false
    var customTemplate = ""
    var vocabulary: [String] = []
    var exchange = ""
    var phoneProcess = false
    var phoneReturns = false
    var phoneHistory = false
    var retentionDays = 0
}

struct RecorderAccess: Decodable {
    struct Input: Decodable, Identifiable { let id, name: String }
    let microphone, system, accessibility: Bool
    let input: String?
    let inputs: [Input]
}

struct ControlResponse: Decodable {
    struct Phone: Decodable {
        let synced, waiting, imported: Int
        let errors: [String]
    }
    let preferences: RecorderPreferences?
    let destination, engine, volume, backup, error, updateMessage, availableVersion: String?
    let missing: [String]?
    let available: Int64?
    let phone: Phone?
    let restart: Bool?
}

struct LauncherService {
    let plugin, recorder, cache: URL

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    func call<T: Decodable>(_ binary: URL, _ arguments: [String], input: Data? = nil) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = binary
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            process.environment = env
            let stdout = Pipe(), stdin = Pipe()
            process.standardOutput = stdout
            process.standardInput = stdin
            process.standardError = FileHandle.nullDevice
            try process.run()
            if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }
            try stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw Failure("The recorder helper couldn’t finish. Check the installed app and Python command line tools.")
            }
            return try JSONDecoder().decode(T.self, from: data)
        }.value
    }

    func request(_ operation: String, _ fields: [String: Any] = [:]) async throws -> ControlResponse {
        var payload = fields
        payload["operation"] = operation
        let response: ControlResponse = try await call(URL(fileURLWithPath: "/usr/bin/python3"),
            ["-B", plugin.appendingPathComponent("server/control.py").path, cache.path],
            input: JSONSerialization.data(withJSONObject: payload))
        if let error = response.error { throw Failure(error) }
        return response
    }

    func access(input: String? = nil) async throws -> RecorderAccess {
        try await call(recorder.appendingPathComponent("Contents/MacOS/MeetingRecorder"),
                       input.map { ["--set-input", $0] } ?? ["--access-status"])
    }
}

/// A single registered shortcut. No keystroke monitor or Accessibility permission.
final class RecorderShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let code: OSType = 0x414D4E52

    func enable(_ enabled: Bool) -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
        if !enabled { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == RecorderShortcut.code, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Notification.Name("MeetingSetupRequested"), object: nil)
            }
            return noErr
        }, 1, &spec, nil, &handler)
        guard result == noErr else { return false }
        let id = EventHotKeyID(signature: Self.code, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(cmdKey | optionKey | shiftKey), id,
                                   GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
}

@MainActor
final class CompanionSettings: ObservableObject {
    enum Panel: String, CaseIterable, Identifiable {
        case welcome = "Getting started", audio = "Recording access", writing = "Meeting notes"
        case phone = "iPhone", storage = "Privacy & storage", updates = "Updates"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .welcome: "sparkles"
            case .audio: "waveform"
            case .writing: "doc.text"
            case .phone: "iphone"
            case .storage: "lock.shield"
            case .updates: "arrow.triangle.2.circlepath"
            }
        }
    }
    let service: LauncherService
    let shortcut = RecorderShortcut()
    @Published var prefs = RecorderPreferences()
    @Published var saved = RecorderPreferences()
    @Published var info: ControlResponse?
    @Published var access: RecorderAccess?
    @Published var panel: Panel = .welcome
    @Published var status = ""
    @Published var syncStatus = ""
    @Published var busy = false
    @Published var version: String?
    @Published var updating = false
    @Published var updateMessage = ""
    @Published private(set) var secretRevision = 0
    func clearSecrets() { secretRevision += 1 }
    @Published private(set) var changingVault = false
    var canRestart: (() -> Bool)?
    var autoRestartSafe: Bool {
        !NSApp.isActive && !busy && !syncActive && saved == prefs && canRestart?() == true &&
        !NSApp.windows.contains { $0.isVisible || $0.isMiniaturized }
    }
    @Published var globalShortcut = UserDefaults.standard.bool(forKey: "recorder.globalShortcut")
    var onChange: (() -> Void)?
    var onReady: (() -> Void)?
    var onVaultChange: (() -> Void)?
    var onCheck: (() -> Void)?
    var onDone: (() -> Void)?
    var syncActive = false
    var locked: Bool { info?.volume == "locked" }

    init(_ service: LauncherService) { self.service = service }

    func enableShortcut(_ enabled: Bool) {
        let success = shortcut.enable(enabled)
        globalShortcut = success && enabled
        UserDefaults.standard.set(globalShortcut, forKey: "recorder.globalShortcut")
        if !success { status = "That shortcut is already being used by another app." }
    }

    func run(_ name: String, _ fields: [String: Any] = [:], message: String = "") {
        guard !busy, !updating else { return }
        if name == "closeVault" || name == "createVault" {
            guard canRestart?() == true, !syncActive, prefs == saved else {
                status = "Finish editing, close Meetings, clear any recording setup and wait for sync before changing storage."
                return
            }
            changingVault = true
        }
        busy = true
        status = ""
        Task {
            defer { busy = false; changingVault = false }
            do {
                let result = try await service.request(name, fields)
                info = result
                if let values = result.preferences {
                    saved = values
                    prefs = values
                }
                status = message
                if let backup = result.backup {
                    status = "Cache encrypted. The original unencrypted backup remains at \(backup)."
                }
                if locked {
                    clearSecrets()
                    prefs = RecorderPreferences()
                    saved = prefs
                    access = nil
                    syncStatus = ""
                    panel = .storage
                }
                if ["openVault", "closeVault", "createVault"].contains(name) { onVaultChange?() }
                if name == "save" { onChange?() }
                if name == "inspect" || name == "openVault" { onReady?() }
            } catch { status = error.localizedDescription }
        }
    }

    func save() {
        if prefs.retentionDays != saved.retentionDays && prefs.retentionDays > 0 {
            let alert = NSAlert()
            alert.messageText = "Remove local audio after \(prefs.retentionDays) days?"
            alert.informativeText = "This permanently removes cached recordings and local playback only after a fresh Spaces attachment check. Original imports outside the cache, local notes, transcripts and Spaces files remain."
            alert.addButton(withTitle: "Enable removal")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if !prefs.exchange.isEmpty && (prefs.exchange != saved.exchange || (prefs.phoneHistory && !saved.phoneHistory)
            || (prefs.phoneProcess && !saved.phoneProcess) || (prefs.phoneReturns && !saved.phoneReturns)) {
            let alert = NSAlert()
            alert.messageText = "Connect this private folder?"
            alert.informativeText = "Use a folder only you control. Anyone with access could add audio for import or read shared files. " +
                (prefs.phoneProcess ? "New imports go to Codex for notes and can publish automatically to Spaces. " : "") +
                (prefs.phoneReturns ? "Notes and transcripts for new phone imports return through this folder. " : "") +
                (prefs.phoneHistory ? "Published meeting titles, dates and links will be copied here." : "")
            alert.addButton(withTitle: "Connect folder")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs))
            run("save", ["preferences": fields], message: "Settings saved.")
        } catch { status = error.localizedDescription }
    }

    func checkAccess(_ input: String? = nil) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { access = try await service.access(input: input); status = "" }
            catch { status = error.localizedDescription }
        }
    }

    func sync(_ operation: String) {
        guard !syncActive, !locked, !changingVault, !updating, info != nil else { return }
        syncActive = true
        Task {
            defer { syncActive = false }
            do {
                let result = try await service.request(operation)
                if let value = result.phone {
                    syncStatus = value.errors.first ?? "Synced \(value.synced) · Added \(value.imported) · Waiting \(value.waiting)"
                }
            } catch { syncStatus = error.localizedDescription }
        }
    }

    func update(_ operation: String, automatic: Bool = false) {
        guard !updating, !locked else { return }
        if operation != "checkUpdate" && (canRestart?() != true || prefs != saved || syncActive) {
            updateMessage = "Finish editing, close Meetings and wait for sync before restarting."
            return
        }
        updating = true
        updateMessage = "Checking the signed release…"
        Task {
            defer { updating = false }
            do {
                var result = try await service.request(operation,
                    ["pid": ProcessInfo.processInfo.processIdentifier, "version": version ?? ""])
                if automatic, autoRestartSafe, let next = result.availableVersion,
                   UserDefaults.standard.bool(forKey: "recorder.autoUpdate") {
                    result = try await service.request("installUpdate",
                        ["pid": ProcessInfo.processInfo.processIdentifier, "version": next])
                }
                version = result.availableVersion
                updateMessage = result.updateMessage ?? ""
                if result.restart == true {
                    guard canRestart?() == true, saved == prefs, !busy, !syncActive, !automatic || autoRestartSafe else {
                        updateMessage = "Restart deferred while the app is in use."
                        return
                    }
                    NSApp.terminate(nil)
                }
            } catch { updateMessage = error.localizedDescription }
        }
    }
}
