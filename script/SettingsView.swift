import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: CompanionSettings
    @LibraryState private var page = ""
    @LibraryState private var password = ""
    @LibraryState private var repeatPassword = ""
    @LibraryState private var terms = ""
    @AppStorage("recorder.openDashboard") private var openDashboard = true
    @AppStorage("recorder.autoUpdate") private var autoUpdate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                    Text("AI Meeting Notes").font(.headline)
                }.padding(.bottom, 17)
                ForEach(CompanionSettings.Panel.allCases) { item in
                    Button {
                        model.panel = item
                        model.status = ""
                    } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(item == model.panel ? Color.accentColor.opacity(0.16) : Color.clear))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.locked && item != .storage)
                }
                Spacer()
                Text(model.locked ? "Cache locked" : "Audio stays on Mac until processing")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(width: 203).background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(model.panel.rawValue).font(.title2.bold())
                    Spacer()
                    if model.busy || model.updating { ProgressView().controlSize(.small) }
                }.padding(.horizontal, 24).padding(.top, 18)
                Form {
                    switch model.panel {
                    case .welcome: welcome
                    case .audio: recording
                    case .writing: writing
                    case .phone: phone
                    case .storage: storage
                    case .updates: updates
                    }
                }
                .formStyle(.grouped)
                .disabled(model.busy || model.updating)
                .id(model.panel)
                .transition(.opacity)
                Divider()
                HStack(spacing: 12) {
                    Text(model.status).lineLimit(4).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.prefs != model.saved && !model.locked {
                        Button("Cancel") { model.prefs = model.saved; terms = model.saved.vocabulary.joined(separator: "\n") }
                        Button("Save") { model.save() }.buttonStyle(.borderedProminent)
                    } else {
                        Button(model.panel == .welcome ? "Continue" : "Done") { model.onDone?() }
                            .buttonStyle(.borderedProminent)
                    }
                }.disabled(model.busy || model.updating).padding(.horizontal, 20).frame(minHeight: 64)
            }
        }
        .frame(minWidth: 740, minHeight: 545)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: model.panel)
        .onChange(of: model.saved, initial: true) { _, value in terms = value.vocabulary.joined(separator: "\n") }
        .onChange(of: model.secretRevision) { _, _ in password = ""; repeatPassword = "" }
        .onChange(of: model.locked) { _, locked in
            if locked { page = ""; terms = ""; password = ""; repeatPassword = "" }
        }
        .onChange(of: model.panel) { _, _ in password = ""; repeatPassword = "" }
    }

    private var welcome: some View {
        Group {
            Section {
                step(1, "Check your audio", "Choose a microphone and test both tracks before an online call. Opening the test never starts it.", .audio)
                step(2, "Connect your Meetings page", "After Stop, the recording, notes and full transcript belong together in Spaces.", .writing)
                step(3, "Choose what stays on this Mac", "Configure encrypted storage or a private iPhone folder at any time.", .storage)
            }
            Section("When you open the app") {
                Toggle("Start on the dashboard", isOn: $openDashboard)
                Toggle("Open recording controls with ⌥⇧⌘R", isOn: Binding(get: { model.globalShortcut }, set: model.enableShortcut))
                Text("The shortcut works while AI Meeting Notes is running. Only the Record button starts audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("System check") {
                LabeledContent("Local transcription", value: model.info?.engine == "mlx" ? "MLX Whisper" :
                                (model.info?.engine == "whisper" ? "Whisper" : "Unavailable"))
                if let missing = model.info?.missing, !missing.isEmpty {
                    Text("Missing tools — " + missing.joined(separator: ", ")).foregroundStyle(.orange)
                }
                if let free = model.info?.available {
                    LabeledContent("Available", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String, _ target: CompanionSettings.Panel) -> some View {
        Button { model.panel = target } label: {
            HStack(spacing: 12) {
                Text(String(number)).font(.headline).foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30).background(Color.accentColor.opacity(0.1), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var recording: some View {
        Group {
            Section("Recorder permissions") {
                Text("Check the embedded recorder’s access without requesting new permissions. A sound test confirms the audio signal.")
                    .font(.callout).foregroundStyle(.secondary)
                if let access = model.access {
                    permission("Microphone", access.microphone, "Privacy_Microphone")
                    permission("Screen & System Audio", access.system, "Privacy_ScreenCapture")
                    permission("Meeting detection", access.accessibility, "Privacy_Accessibility")
                    Picker("Microphone", selection: Binding(get: { access.input ?? "default" },
                            set: { model.checkAccess($0) })) {
                        Text("System default").tag("default")
                        ForEach(access.inputs) { input in Text(input.name).tag(input.id) }
                        if let id = access.input, !access.inputs.contains(where: { $0.id == id }) {
                            Text("Disconnected microphone").tag(id)
                        }
                    }
                }
                HStack {
                    Button("Check access") { model.checkAccess() }
                    Button("Show recorder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.service.recorder]) }
                }
            }
            Section("Test before a meeting") {
                Text("Use the mode selected in Recording controls. Online includes audio from all Mac apps. Microphone access is required for both modes.")
                Button("Open sound test…") { model.onCheck?() }
            }
        }
    }

    private func permission(_ label: String, _ allowed: Bool, _ pane: String) -> some View {
        HStack {
            Label(label, systemImage: allowed ? "checkmark.circle.fill" : "circle.dashed")
            Spacer()
            if allowed { Text("Allowed").foregroundStyle(.secondary) }
            else { Button("Check in Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
                    NSWorkspace.shared.open(url)
                }
            }}
        }
    }

    private var writing: some View {
        Group {
            Section("Meetings in Spaces") {
                if let url = model.info?.destination, let target = spacesPageURL(url) {
                    Link("Open configured Meetings page", destination: target)
                }
                HStack {
                    TextField("Parent page link", text: $page).labelsHidden().textFieldStyle(.roundedBorder)
                    Button("Verify & connect") { model.run("destination", ["page": page], message: "Meetings page connected.") }
                        .disabled(page.isEmpty || model.saved != model.prefs)
                }
                Text("Verify uses the connected Pages app in Codex. Only new publications use this destination.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Review notes before publishing", isOn: $model.prefs.review)
                Text("Codex receives the transcript for drafting. Review keeps the draft and attachments out of Spaces until you approve them in Sync Center.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Section("Writing style") {
                Picker("Default template", selection: $model.prefs.template) {
                    Text("General").tag("general")
                    Text("Client meeting").tag("client")
                    Text("Operations").tag("operations")
                    Text("One-on-one").tag("one_on_one")
                    Text("Brainstorm").tag("brainstorm")
                    Text("Custom").tag("custom")
                }
                TextField("Custom instructions for Codex", text: $model.prefs.customTemplate, axis: .vertical)
                    .lineLimit(2...6)
            }
            Section("Personal vocabulary") {
                Text("Add names, acronyms or terms for local Whisper. Use one per line, up to 800 characters in total.")
                    .foregroundStyle(.secondary).font(.callout)
                TextEditor(text: $terms).frame(minHeight: 70).font(.body)
                    .onChange(of: terms) { _, value in
                        model.prefs.vocabulary = value.components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    }
            }
        }
    }

    private var phone: some View {
        Group {
            Section("Private Files exchange") {
                Text("Choose the same private iCloud Drive folder on both devices. The Mac checks for incoming recordings each minute while the app is open. Files can remain in the folder after disconnecting.")
                if !model.prefs.exchange.isEmpty {
                    Text(model.prefs.exchange).textSelection(.enabled).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Choose folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            model.prefs.exchange = url.resolvingSymlinksInPath().path
                            model.prefs.phoneHistory = false
                            model.prefs.phoneReturns = false
                            model.prefs.phoneProcess = false
                        }
                    }
                    if !model.prefs.exchange.isEmpty {
                        Button("Disconnect") {
                            model.prefs.exchange = ""
                            model.prefs.phoneProcess = false
                            model.prefs.phoneReturns = false
                            model.prefs.phoneHistory = false
                        }
                    }
                }
            }
            if !model.prefs.exchange.isEmpty {
                Section("New imports") {
                    Toggle("Automatically process and publish", isOn: $model.prefs.phoneProcess)
                    Text("Either device can require review. If disabled, choose Process in Sync Center.")
                        .foregroundStyle(.secondary).font(.caption)
                    Toggle("Return notes and transcripts to iPhone", isOn: $model.prefs.phoneReturns)
                }
                Section("Meeting history") {
                    Toggle("Share verified titles, dates and links", isOn: $model.prefs.phoneHistory)
                    HStack {
                        Button("Sync now") { model.sync("sync") }.disabled(model.saved != model.prefs)
                        Text(model.syncStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var storage: some View {
        Group {
            Section("Encrypted meeting cache") {
                Text(model.locked ? "Unlock your encrypted cache to access meetings and recording controls." :
                     "A passphrase-protected disk image stores the local cache. Close other meeting windows and turn off detection before changing it.")
                if model.info?.volume == "unlocked" {
                    Button("Lock cache") { model.run("closeVault") }.disabled(model.prefs != model.saved)
                } else {
                    SecureField("Passphrase", text: $password)
                    if !model.locked {
                        SecureField("Repeat passphrase", text: $repeatPassword)
                        Text("Keep your passphrase safe. It can’t be recovered. The original unencrypted cache stays as a backup after migration.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button(model.locked ? "Unlock" : "Create encrypted cache") {
                        model.run(model.locked ? "openVault" : "createVault", ["password": password])
                        password = ""
                        repeatPassword = ""
                    }.disabled(password.isEmpty || (!model.locked && (password != repeatPassword || password.count < 12))
                               || model.info == nil || (!model.locked && model.prefs != model.saved))
                }
            }
            if !model.locked {
                Section("Local audio retention") {
                    Picker("Keep cached audio", selection: $model.prefs.retentionDays) {
                        Text("Until I remove it").tag(0)
                        ForEach([7, 30, 90, 180, 365], id: \.self) { Text("\($0) days").tag($0) }
                    }
                    Text("After the selected period, verify attachments in Sync Center. Only verified recordings are eligible for local removal. Notes, transcripts, recovery files and Spaces stay intact.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Speaker estimates") {
                    Button("Forget all remembered voices…") {
                        let alert = NSAlert()
                        alert.messageText = "Forget all remembered voices?"
                        alert.informativeText = "Remove saved voice profiles on this Mac. Confirmed meeting labels will remain."
                        alert.addButton(withTitle: "Forget voices")
                        alert.addButton(withTitle: "Cancel")
                        if alert.runModal() == .alertFirstButtonReturn { model.run("forget", message: "Voice profiles removed.") }
                    }.disabled(model.prefs != model.saved)
                }
            }
        }
    }

    private var updates: some View {
        Group {
            Section("App updates") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Local")
                Toggle("Automatically install signed updates when idle", isOn: $autoUpdate)
                Text("Checks GitHub daily while this app runs. Automatic installation requires a notarized release from the same team and restarts the app. Local builds can’t receive signed updates.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Check for updates") { model.update("checkUpdate") }
                    if let next = model.version { Button("Install \(next) & restart") { model.update("installUpdate") } }
                }
                if !model.updateMessage.isEmpty { Text(model.updateMessage).font(.callout).textSelection(.enabled) }
            }
            Section("Recovery") {
                Button("Restore previous signed version…") {
                    let alert = NSAlert()
                    alert.messageText = "Restore the last verified version and restart?"
                    alert.informativeText = "Your meeting files will stay in place. Automatic updates will turn off."
                    alert.addButton(withTitle: "Restore")
                    alert.addButton(withTitle: "Cancel")
                    if alert.runModal() == .alertFirstButtonReturn {
                        autoUpdate = false
                        model.update("rollback")
                    }
                }
            }
        }
    }
}
