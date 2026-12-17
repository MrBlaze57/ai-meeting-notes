import AVFoundation
import Foundation

// Use the same host clock for both tracks and markers. Paused buffers are
// discarded, including delayed deliveries that straddle a resume boundary.
struct CaptureTimeline {
    let baseline: Double
    private(set) var pausedAt: Double?
    private var resumedAt: Double?
    private var skipped: Double = 0
    var paused: Bool { pausedAt != nil }

    init(baseline: Double) { self.baseline = baseline }

    mutating func toggle(at now: Double) {
        if let start = pausedAt {
            skipped += max(0, now - start)
            resumedAt = now
            pausedAt = nil
        } else {
            pausedAt = now
        }
    }

    func elapsed(at now: Double) -> Double {
        max(0, (pausedAt ?? now) - baseline - skipped)
    }

    func adjusted(_ timestamp: Double) -> Double? {
        guard !paused, timestamp.isFinite else { return nil }
        if let boundary = resumedAt, timestamp < boundary { return nil }
        return timestamp - skipped
    }
}

struct CaptureBookmark: Codable {
    let seconds: Double
    let title: String
}

// A single independently playable CAF. SegmentedTrack rolls to another file
// on gaps and format changes. Padding between files happens at assembly time.
final class AudioTrack {
    let url: URL
    private(set) var file: AVAudioFile?
    private(set) var firstTime: Double?
    private(set) var receivedFrames: Int64 = 0
    private let baseline: Double

    init(name: String, directory: URL, baseline: Double) {
        self.url = directory.appendingPathComponent(name + ".caf")
        self.baseline = baseline
    }

    func append(_ buffer: AVAudioPCMBuffer, at timestamp: Double) throws {
        guard buffer.frameLength > 0 else { return }
        if file == nil {
            var settings = buffer.format.settings
            // CAF stores interleaved audio. Keep the input processing format
            // unchanged while AVAudioFile packs planar buffers for storage.
            settings[AVLinearPCMIsNonInterleaved] = false
            file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
            firstTime = timestamp.isFinite ? timestamp : baseline
        }
        guard let file else { return }
        guard file.processingFormat == buffer.format else {
            throw NSError(domain: "MeetingRecorder", code: 4, userInfo: [NSLocalizedDescriptionKey: "The audio device format changed. Saved audio is retained; restart capture with the new device."])
        }
        try file.write(from: buffer)
        receivedFrames += Int64(buffer.frameLength)
    }

    func close() {
        file?.close()
        file = nil
    }
}
