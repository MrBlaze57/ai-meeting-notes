import SwiftUI

@main
@MainActor
struct MeetingWatchApp: App {
    @State private var recorder = WatchRecorder.shared

    var body: some Scene {
        WindowGroup { WatchHome(recorder: recorder) }
            .backgroundTask(.watchConnectivity) {
                await WatchRecorder.shared.completeBackgroundDelivery()
            }
    }
}

@MainActor
private struct WatchHome: View {
    let recorder: WatchRecorder
    @Environment(\.scenePhase) private var phase
    @State private var send = true
    @State private var selected: WatchClip?

    var body: some View {
        NavigationStack {
            if let active = recorder.active {
                VStack(spacing: 9) {
                    Label("Recording", systemImage: "record.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Text(timerInterval: active.date...Date.distantFuture, countsDown: false)
                        .font(.title2.monospacedDigit())
                        .multilineTextAlignment(.center)
                    Button("Stop and save", systemImage: "stop.fill") { recorder.stop() }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                }
                .padding(.horizontal, 8)
            } else {
                List {
                    Section {
                        Button(recorder.waiting ? "Requesting…" : "Start recording", systemImage: "record.circle.fill") {
                            Task { await recorder.start(send: send) }
                        }
                        .foregroundStyle(.red)
                        .disabled(recorder.waiting)
                        Toggle("Send to iPhone", isOn: $send)
                            .disabled(recorder.waiting)
                    } header: {
                        Text("Ask everyone first")
                    } footer: {
                        Text(send ? "Records the watch microphone. Stop sends a copy to your paired iPhone. Its Mac transfer settings apply." : "Only the watch microphone is recorded. Audio stays on your watch.")
                    }
                    if !recorder.clips.isEmpty {
                        Section("Saved on watch") {
                            ForEach(recorder.clips) { clip in
                                Button {
                                    selected = clip
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(clip.date, format: .dateTime.month().day().hour().minute())
                                        Text(recorder.sending.contains(clip.id) ? "Preparing…" : clip.state.label)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Meetings")
            }
        }
        .onChange(of: phase, initial: true) { _, state in
            if state == .active { recorder.resume() }
        }
        .sheet(item: $selected) { clip in
            WatchClipDetails(id: clip.id, recorder: recorder)
        }
        .alert("Watch recording", isPresented: Binding(
            get: { recorder.problem != nil && recorder.active == nil },
            set: { if !$0 { recorder.problem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(recorder.problem ?? "") }
    }
}

@MainActor
private struct WatchClipDetails: View {
    let id: UUID
    let recorder: WatchRecorder
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    var body: some View {
        if let clip = recorder.clips.first(where: { $0.id == id }) {
            ScrollView {
                VStack(spacing: 12) {
                    Text(clip.date, format: .dateTime.month().day().hour().minute()).font(.headline)
                    Text(clip.state.label).foregroundStyle(.secondary)
                    if clip.interrupted {
                        Text("The recording may be incomplete. Check playback after sending.").font(.caption)
                    }
                    if clip.state != .received {
                        Button("Send to iPhone", systemImage: "iphone") {
                            recorder.send(id)
                            dismiss()
                        }
                        .disabled(recorder.sending.contains(id))
                    }
                    Button("Delete copy", role: .destructive) { confirm = true }
                        .disabled(recorder.sending.contains(id) || clip.state == .queued)
                }
            }
            .confirmationDialog("Delete from your watch?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    recorder.remove(id)
                    dismiss()
                }
            } message: { Text("Check playback on your iPhone first. This could be your only copy.") }
        }
    }
}
