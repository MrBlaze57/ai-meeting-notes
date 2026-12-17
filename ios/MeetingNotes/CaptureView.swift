import AVFoundation
import SwiftUI
import UIKit

@MainActor
struct CaptureView: View {
    let archive: PhoneArchive
    let onSave: (PhoneMeeting) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var title = ""
    @State private var waiting = false
    @State private var active: PhoneMeeting?
    @State private var recorder: AVAudioRecorder?
    @State private var elapsed = 0.0
    @State private var levels: [Double] = Array(repeating: 0, count: 24)
    @State private var problem: String?
    @State private var previousIdleTimer = false
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if let active {
                        Text(active.title).font(.headline)
                        Text(Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                        HStack(spacing: 4) {
                            ForEach(levels.indices, id: \.self) { i in
                                Capsule().fill(.red).frame(width: 5, height: 4 + 60 * levels[i])
                            }
                        }
                        .frame(height: 66)
                        .accessibilityHidden(true)
                        Label("Recording microphone", systemImage: "record.circle.fill")
                            .font(.headline).foregroundStyle(.red)
                    } else {
                        Image(systemName: "mic.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.indigo)
                            .accessibilityHidden(true)
                        TextField("Meeting title (optional)", text: $title)
                            .focused($editing)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.done)
                            .disabled(waiting)
                        Text("Ask everyone for permission before you start. This records only the iPhone microphone.")
                    }
                    Text("Keep this screen open. Locking your phone or leaving the app stops recording and keeps any available audio.")
                        .foregroundStyle(.secondary)
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                .multilineTextAlignment(.center)
                .padding(24)
            }
            .navigationTitle(active == nil ? "In person" : "Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if active == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            waiting = false
                            dismiss()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    if active != nil {
                        finish(interrupted: false)
                    } else {
                        editing = false
                        waiting = true
                        Task { await start() }
                    }
                } label: {
                    Label(active == nil ? (waiting ? "Requesting access…" : "Start recording") : "Stop and save",
                          systemImage: active == nil ? "record.circle" : "stop.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(waiting)
                .padding()
                .background(.bar)
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: scenePhase) { _, state in
            if state == .background {
                waiting = false
                finish(interrupted: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if let raw = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began {
                finish(interrupted: true)
            }
        }
        .onDisappear {
            waiting = false
            finish(interrupted: true)
        }
        .task(id: active?.id) {
            guard active != nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard active != nil else { return }
                guard let recorder, recorder.isRecording else {
                    finish(interrupted: true)
                    return
                }
                elapsed = recorder.currentTime
                recorder.updateMeters()
                let level = Double(recorder.averagePower(forChannel: 0))
                levels.removeFirst()
                levels.append(min(1, max(0, (level + 55) / 55)))
            }
        }
    }

    private func start() async {
        guard waiting, active == nil else { return }
        defer { waiting = false }
        problem = nil
        let granted = await AVAudioApplication.requestRecordPermission()
        guard waiting, !Task.isCancelled else { return }
        guard granted else {
            problem = "To record, allow microphone access for AI Meeting Notes in Settings."
            return
        }
        guard UIApplication.shared.applicationState == .active else {
            problem = "Return to the app and tap Start recording."
            return
        }

        let session = AVAudioSession.sharedInstance()
        var item = PhoneMeeting(title: title, audioExtension: "m4a")
        item.capture = .pending
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            try archive.save(item)
            guard let target = archive.audio(item) else { throw PhoneArchiveError.invalidEntry }
            let input = try AVAudioRecorder(url: target, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000
            ])
            input.isMeteringEnabled = true
            guard input.prepareToRecord(), input.record() else {
                throw PhoneArchiveError.missingAudio
            }
            recorder = input
            active = item
            previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            // record() has not succeeded yet, so this can only be our empty setup file.
            try? archive.remove(item.id)
            problem = "Recording couldn’t start. \(error.localizedDescription)"
        }
    }

    private func finish(interrupted: Bool) {
        guard var item = active else { return }
        active = nil
        recorder?.stop()
        recorder = nil
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        // The pending receipt already exists on disk. If saving its final state fails,
        // the next launch will still surface the interrupted meeting for recovery.
        let duration = archive.audio(item).flatMap { try? AVAudioPlayer(contentsOf: $0).duration } ?? 0
        item.capture = !interrupted && duration.isFinite && duration > 0 ? .saved : .interrupted
        do { try archive.save(item) } catch { item.capture = .interrupted }
        onSave(item)
        dismiss()
    }
}
