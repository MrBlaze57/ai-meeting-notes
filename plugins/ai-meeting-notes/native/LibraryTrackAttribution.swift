import Accelerate
import AVFoundation
import Foundation

/// Identify an isolated audio source, never a person. Require both original tracks and
/// their start delays, since the transcript is timed against the worker's delayed mix.
enum LibraryTrackAttribution {
    private struct Receipt: Decodable {
        struct Track: Decodable {
            let file: String
            let start_seconds: Double
        }
        let tracks: [String: Track]
    }

    private struct Reader {
        let file: AVAudioFile
        let delay: Double
        let buffer: AVAudioPCMBuffer
        let sampleRate: Double

        init?(directory: URL, receipt: Receipt.Track?, name: String) {
            guard let receipt, receipt.file == name, receipt.start_seconds.isFinite, receipt.start_seconds >= 0 else {
                return nil
            }
            let url = directory.appendingPathComponent(name)
            guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  attrs.isRegularFile == true, attrs.isSymbolicLink == false,
                  let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            else { return nil }
            let format = file.processingFormat
            guard (8_000...192_000).contains(format.sampleRate), (1...16).contains(format.channelCount),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ceil(format.sampleRate / 10)))
            else { return nil }
            self.file = file
            self.buffer = buffer
            self.sampleRate = format.sampleRate
            self.delay = (receipt.start_seconds * 1000).rounded() / 1000
        }

        func level(at seconds: Double) -> Float? {
            let relative = seconds - delay
            guard relative >= 0, relative + 0.1 <= Double(file.length) / sampleRate else { return nil }
            let frame = AVAudioFramePosition((relative * sampleRate).rounded())
            if file.framePosition != frame { file.framePosition = frame }
            let frames = AVAudioFrameCount((sampleRate / 10).rounded())
            do { try file.read(into: buffer, frameCount: frames) } catch { return nil }
            guard buffer.frameLength == frames, let channels = buffer.floatChannelData else { return nil }
            var level: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                var rms: Float = 0
                vDSP_rmsqv(channels[channel], 1, &rms, vDSP_Length(frames))
                guard rms.isFinite else { return nil }
                level = max(level, rms)
            }
            return level
        }
    }

    static func labels(directory: URL, segments: [LibraryTranscript.Segment]) -> [Int: String] {
        let url = directory.appendingPathComponent("recorder.json")
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink == false,
              let data = try? Data(contentsOf: url),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              let mic = Reader(directory: directory, receipt: receipt.tracks["microphone"], name: "microphone.caf"),
              let mac = Reader(directory: directory, receipt: receipt.tracks["system"], name: "system.caf")
        else { return [:] }
        var results: [Int: String] = [:]
        for (index, segment) in segments.enumerated() {
            if Task.isCancelled { return [:] }
            guard segment.speaker == nil, let start = segment.start, let end = segment.end,
                  start >= 0, (0.3...60).contains(end - start) else { continue }
            var source: String?
            var active = 0
            let windows = Int(((end - start) * 10).rounded(.down))
            for i in 0..<windows {
                let t = start + Double(i) / 10
                guard !Task.isCancelled, let a = mic.level(at: t), let b = mac.level(at: t) else {
                    source = nil
                    break
                }
                // Ignore quiet windows. Reject the entire segment for ambiguous or alternating speech.
                if max(a, b) < 0.01 { continue }
                let candidate = a > b ? "Microphone" : "Mac audio"
                guard min(a, b) < 0.003, max(a, b) >= 10 * min(a, b), source == nil || source == candidate else {
                    source = nil
                    break
                }
                source = candidate
                active += 1
            }
            if active >= 3 && active * 4 >= windows { results[index] = source }
        }
        return results
    }
}
