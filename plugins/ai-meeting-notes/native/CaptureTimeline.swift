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

// All file writes happen on one serial audio queue. Timestamp gaps are padded
// with silence so the two sources remain aligned after interruptions/silence.
final class AudioTrack {
    let name: String
    let url: URL
    var file: AVAudioFile?
    var firstTime: Double?
    var receivedFrames: Int64 = 0
    let baseline: Double

    init(name: String, directory: URL, baseline: Double) {
        self.name = name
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
        guard let file = file, let firstTime = firstTime else { return }
        guard file.processingFormat == buffer.format else {
            throw NSError(domain: "MeetingRecorder", code: 4, userInfo: [NSLocalizedDescriptionKey: "The audio device format changed. Saved audio is retained; restart capture with the new device."])
        }
        let expected = Int64(max(0, (timestamp - firstTime) * buffer.format.sampleRate))
        var missing = expected - file.length
        // Ignore sub-buffer clock jitter; preserve meaningful pauses/gaps.
        if missing > Int64(buffer.format.sampleRate * 0.02) {
            while missing > 0 {
                let frames = AVAudioFrameCount(min(missing, 4096))
                guard let silence = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: frames) else { break }
                silence.frameLength = frames
                for region in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                    if let data = region.mData { memset(data, 0, Int(region.mDataByteSize)) }
                }
                try file.write(from: silence)
                missing -= Int64(frames)
            }
        }
        try file.write(from: buffer)
        receivedFrames += Int64(buffer.frameLength)
    }

    var receipt: [String: Any] {
        ["file": url.lastPathComponent, "frames": receivedFrames,
         "start_seconds": max(0, (firstTime ?? baseline) - baseline),
         "duration_seconds": file.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0]
    }

    func close() { file = nil }
}
