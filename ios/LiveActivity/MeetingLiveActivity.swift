import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct MeetingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivity.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.state.finished ? "Recording stopped" : "Recording")
                        .font(.headline)
                    ActivityTimer(context: context)
                }
                Spacer(minLength: 0)
                ActivityControls(context: context)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .activityBackgroundTint(.black.opacity(0.88))
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Recording", systemImage: "record.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ActivityTimer(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label("\(context.state.marks)", systemImage: "bookmark")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(context.state.marks) bookmarks")
                        Spacer()
                        ActivityControls(context: context)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(.red)
                    .accessibilityLabel("Recording")
            } compactTrailing: {
                ActivityTimer(context: context, compact: true)
            } minimal: {
                Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    .accessibilityLabel("Recording")
            }
            .keylineTint(.red)
        }
    }
}

private struct ActivityTimer: View {
    let context: ActivityViewContext<RecordingActivity>
    var compact = false

    var body: some View {
        if context.isStale {
            Text(compact ? "?" : "Check recorder").foregroundStyle(.orange)
        } else if context.state.finished {
            Text("Stopped")
        } else {
            Text(timerInterval: context.attributes.started...Date.distantFuture, countsDown: false)
                .font(compact ? .caption2 : .body)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: compact ? 51 : 86, alignment: .leading)
                .accessibilityLabel("Elapsed time")
        }
    }
}

private struct ActivityControls: View {
    let context: ActivityViewContext<RecordingActivity>

    var body: some View {
        if !context.state.finished {
            HStack(spacing: 10) {
                Button(intent: RecordingActionIntent(id: context.attributes.recordingID, command: "mark")) {
                    Image(systemName: "bookmark.fill").frame(minWidth: 24, minHeight: 32)
                }
                .tint(.indigo)
                .accessibilityLabel("Add bookmark")
                Button(intent: RecordingActionIntent(id: context.attributes.recordingID, command: "stop")) {
                    Label("Stop", systemImage: "stop.fill").font(.headline).frame(minHeight: 32)
                }
                .tint(.red)
                .accessibilityLabel("Stop and save meeting")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
