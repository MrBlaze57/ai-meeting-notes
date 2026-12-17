import AVFoundation
import SwiftUI

@MainActor
struct RecordingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback = RecordingPlayback()
    let name: String
    let url: URL
    var bookmarks: [TimeInterval] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "waveform")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(name)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if playback.duration > 0 {
                        controls
                        if !bookmarks.isEmpty {
                            Divider()
                            ForEach(Array(bookmarks.enumerated()), id: \.offset) { index, position in
                                Button {
                                    playback.seek(min(position, playback.duration))
                                    if !playback.isPlaying { playback.play() }
                                } label: {
                                    HStack {
                                        Label("Bookmark \(index + 1)", systemImage: "bookmark")
                                        Spacer()
                                        timeLabel(position, prefix: "Jump to")
                                    }
                                    .padding(.vertical, 6)
                                }
                                .disabled(position >= playback.duration)
                            }
                        }
                    }
                    if let problem = playback.problem {
                        Text(problem)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 460)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            playback.load(url)
        }
        .task(id: playback.isPlaying) {
            guard playback.isPlaying else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(200))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                playback.refreshPosition()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { playback.pause() }
        }
        .onDisappear { playback.close() }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Slider(
                value: Binding(get: { playback.position }, set: { playback.seek($0) }),
                in: 0...playback.duration
            )
            .accessibilityLabel("Playback position")
            .accessibilityValue(Duration.seconds(playback.position).formatted(.time(pattern: .hourMinuteSecond)))

            HStack {
                timeLabel(playback.position, prefix: "Elapsed")
                Spacer()
                timeLabel(playback.duration, prefix: "Duration")
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)

            Button {
                if playback.isPlaying { playback.pause() } else { playback.play() }
            } label: {
                Label(
                    playback.isPlaying ? "Pause" : "Play",
                    systemImage: playback.isPlaying ? "pause.fill" : "play.fill"
                )
                .frame(minWidth: 112, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func timeLabel(_ seconds: TimeInterval, prefix: String) -> some View {
        let formatted = Duration.seconds(seconds).formatted(
            .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)
        )
        return Text(formatted).accessibilityLabel("\(prefix): \(formatted)")
    }
}

@MainActor
@Observable
private final class RecordingPlayback: NSObject, AVAudioPlayerDelegate {
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var problem: String?
    private var player: AVAudioPlayer?
    private var sessionActive = false

    func load(_ url: URL) {
        guard player == nil else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            guard audio.duration.isFinite, audio.duration > 0 else {
                problem = "This recording has no playable audio."
                return
            }
            audio.delegate = self
            duration = audio.duration
            player = audio
        } catch {
            problem = "This recording couldn’t be played."
        }
    }

    func play() {
        guard let player else { return }
        if position >= duration {
            seek(0)
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            sessionActive = true
            guard player.play() else {
                deactivateSession()
                problem = "Playback couldn’t start. Try again."
                return
            }
            problem = nil
            isPlaying = true
        } catch {
            problem = "Playback couldn’t start. Try again."
        }
    }

    func pause() {
        guard isPlaying, let player else { return }
        player.pause()
        position = player.currentTime
        isPlaying = false
        deactivateSession()
    }

    func seek(_ time: TimeInterval) {
        player?.currentTime = time
        position = time
    }

    func refreshPosition() {
        guard isPlaying, let player else { return }
        if player.isPlaying {
            position = player.currentTime
        } else {
            pause()
        }
    }

    func close() {
        player?.stop()
        player = nil
        position = 0
        duration = 0
        isPlaying = false
        deactivateSession()
    }

    private func deactivateSession() {
        guard sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let source = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let activePlayer = self.player,
                  ObjectIdentifier(activePlayer) == source else { return }
            position = flag ? duration : 0
            isPlaying = false
            if !flag { problem = "Playback stopped because the recording couldn’t be read." }
            deactivateSession()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}
