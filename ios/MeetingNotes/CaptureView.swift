import AVFoundation
import SwiftUI
import UIKit

@MainActor
struct CaptureView: View {
    let capture: PhoneCapture
    let destination: MacDestination?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var title = ""
    @State private var elapsed = 0.0
    @State private var levels = Array(repeating: 0.0, count: 32)
    @State private var markProblem: String?
    @State private var startTask: Task<Void, Never>?
    @State private var send: Bool
    @State private var review: Bool
    @FocusState private var editing: Bool

    init(capture: PhoneCapture, destination: MacDestination?) {
        self.capture = capture
        self.destination = destination
        _send = State(initialValue: destination?.automatic ?? false)
        _review = State(initialValue: destination?.review ?? false)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if let item = capture.active {
                        recording(item)
                    } else {
                        setup
                    }
                    if let message = capture.problem ?? markProblem {
                        Text(message).foregroundStyle(.red)
                        if AVAudioApplication.shared.recordPermission == .denied,
                           let settings = URL(string: UIApplication.openSettingsURLString) {
                            Button("Open Settings") { openURL(settings) }
                        }
                    }
                    if let warning = capture.liveWarning {
                        Text(warning).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(24)
            }
            .navigationTitle(capture.active == nil ? "In person" : "Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if capture.active == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            startTask?.cancel()
                            capture.cancelRequest()
                            dismiss()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    if let item = capture.active {
                        capture.stop(item.id)
                    } else {
                        editing = false
                        startTask = Task { await capture.start(title: title, sendTo: send ? destination?.id : nil, review: review) }
                    }
                } label: {
                    Label(capture.active == nil ? (capture.waiting ? "Requesting access…" : "Start recording") : "Stop and save",
                          systemImage: capture.active == nil ? "record.circle" : "stop.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(.red)
                .disabled(capture.waiting)
                .padding()
                .background(.bar)
            }
        }
        .interactiveDismissDisabled()
        .onDisappear {
            startTask?.cancel()
            capture.cancelRequest()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { capture.cancelRequest() }
        }
        .task(id: scenePhase == .active ? capture.active?.id : nil) {
            guard let id = capture.active?.id, scenePhase == .active else { return }
            while !Task.isCancelled && capture.active?.id == id {
                elapsed = capture.microphone.elapsed
                levels.removeFirst()
                levels.append(capture.microphone.level)
                do { try await Task.sleep(for: .milliseconds(reduceMotion ? 500 : 100)) } catch { return }
            }
        }
    }

    private var setup: some View {
        VStack(spacing: 20) {
            Image(systemName: "mic.circle.fill")
                .font(.system(size: 70))
                .foregroundStyle(.indigo.gradient)
                .accessibilityHidden(true)
            TextField("Meeting title (optional)", text: $title)
                .focused($editing)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
            Text("Ask everyone for permission before you start. The iPhone microphone keeps recording when you lock the screen or leave this app.")
                .foregroundStyle(.secondary)
            if let destination {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Send to Mac after Stop", isOn: $send)
                    if send {
                        Toggle("Review before publishing", isOn: $review)
                        Text("Audio, title and date go to \(destination.name). Anyone with folder access can read them. Your Mac may process and publish automatically if review is off.")
                            .font(.footnote)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .disabled(capture.waiting)
    }

    private func recording(_ item: PhoneMeeting) -> some View {
        VStack(spacing: 20) {
            Text(item.title).font(.headline)
            Text(Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                .font(.system(size: 48, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.65)
                .lineLimit(1)
                .contentTransition(reduceMotion ? .identity : .numericText())
            HStack(spacing: 3) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule().fill(.red.gradient).frame(maxWidth: 6).frame(height: 4 + 60 * levels[index])
                }
            }
            .frame(height: 68)
            .accessibilityElement()
            .accessibilityLabel("Microphone level")
            .accessibilityValue("\(Int((levels.last ?? 0) * 100)) percent")
            Label("Recording microphone", systemImage: "record.circle.fill")
                .font(.headline).foregroundStyle(.red)
            Button {
                do { try capture.mark(item.id) }
                catch { markProblem = error.localizedDescription }
            } label: {
                Label("Bookmark · \(item.bookmarks?.count ?? 0)", systemImage: "bookmark.fill")
            }
            .buttonStyle(.bordered)
            Text("Keep recording with the screen locked. Use Stop here, on the Live Activity, or ask Siri to stop recording in AI Meeting Notes.")
                .foregroundStyle(.secondary)
            if send { Label(review ? "Review on Mac" : "Send after Stop", systemImage: "laptopcomputer") }
        }
    }
}
