import AVFoundation
import Foundation

// Only generated PCM and fake receipts. This fixture never creates an app,
// accesses a device, or starts a transcription/publication workflow.
enum CaptureSegmentFixtures {
    private static func pcm(_ value: Float, rate: Double = 16_000, channels: AVAudioChannelCount = 2) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10))!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(channels) {
            buffer.floatChannelData![channel].update(repeating: value, count: Int(buffer.frameLength))
        }
        return buffer
    }

    private static func near(_ actual: Double, _ expected: Double, tolerance: Double = 0.0002) {
        precondition(abs(actual - expected) < tolerance, "\(actual) != \(expected)")
    }

    private static func sample(_ source: AVAudioFile, at seconds: Double) throws -> Double {
        source.framePosition = AVAudioFramePosition(seconds * source.processingFormat.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 16)!
        try source.read(into: buffer)
        precondition(buffer.frameLength == 16)
        return Double(buffer.floatChannelData![0][0])
    }

    static func run(_ command: String, directory: URL) async throws {
        switch command {
        case "checkpoint":
            let storage = CaptureStorage()
            let samples = pcm(0.1, rate: 44_100, channels: 1)
            var timeline = CaptureTimeline(baseline: 100)
            try storage.queue.sync {
                try storage.append(samples, name: "microphone", directory: directory, baseline: 100,
                                   at: timeline.adjusted(100)!)
                timeline.toggle(at: 100.1)
            }
            storage.checkpoint(microphoneOnly: false) { _ in preconditionFailure("Checkpoint failed") }
            try storage.queue.sync {
                timeline.toggle(at: 160.1)
                for index in 0..<10 {
                    try storage.append(pcm(0.25, rate: 48_000), name: "microphone", directory: directory,
                                       baseline: 100, at: timeline.adjusted(160.1 + Double(index) / 10)!)
                }
            }
            precondition((storage.receipt["microphone"]?["segments"] as? Int) == 2)
            precondition(storage.reserveBytes > 0 && storage.hasData)
            let (archive, error) = await finish(storage, directory)
            precondition(error == nil, error ?? "")
            let track = archive!.tracks["microphone"]!
            precondition(track.gaps.isEmpty)
            near(track.duration_seconds, 1.1)
            let file = try AVAudioFile(forReading: directory.appendingPathComponent(track.file))
            near(try sample(file, at: 0.05), 0.1)
            near(try sample(file, at: 0.8), 0.25, tolerance: 0.005)
        case "write-error":
            let storage = CaptureStorage()
            let samples = pcm(0.5, channels: 1)
            try storage.queue.sync {
                try storage.append(samples, name: "microphone", directory: directory, baseline: 0, at: 0)
                do {
                    try storage.append(samples, name: "microphone", directory: directory, baseline: 0, at: .infinity)
                    preconditionFailure("Expected invalid timestamp to fail")
                } catch {}
                try storage.append(samples, name: "microphone", directory: directory, baseline: 0, at: 0.1)
            }
            // A Stop overlapping the failed write must retain the warning.
            let (archive, error) = await finish(storage, directory)
            precondition(error != nil)
            precondition(archive?.tracks["microphone"]?.frames == 1_600)
        case "complete":
            let mic = SegmentedTrack(name: "microphone", directory: directory, baseline: 50)
            let system = SegmentedTrack(name: "system", directory: directory, baseline: 50)
            let voice = pcm(0.4)
            let speaker = pcm(0.25, rate: 48_000)
            for index in 0..<144 {
                try mic.append(voice, at: 50.2 + Double(index)/10)
                try system.append(speaker, at: 50 + Double(index)/10)
            }
            // A device vanishes. System audio continues while the user
            // selects a different microphone, with a different native format.
            let headset = pcm(0.7, rate: 48_000, channels: 1)
            for index in 0..<5 { try mic.append(headset, at: 50.2 + 14.4 + 1.25 + Double(index)/10) }
            for index in 144..<164 { try system.append(speaker, at: 50 + Double(index)/10) }
            try mic.seal()
            try system.seal()
            precondition((mic.receipt["segments"] as? Int) == 4)
            let result = try CaptureArchive.assemble(in: directory)
            near(result.duration_seconds, 16.4)
            let summary = result.tracks["microphone"]!
            near(summary.start_seconds, 0.2)
            near(summary.duration_seconds, 16.15)
            near(summary.gaps.first!.start_seconds, 14.6)
            near(summary.gaps.first!.duration_seconds, 1.25)
            precondition(summary.dropped_segments == 0 && summary.segments == 4)
            precondition(summary.frames == 238_400)
            precondition(!result.hasDroppedSegments)
            let saved = try AVAudioFile(forReading: directory.appendingPathComponent("microphone.caf"))
            near(try sample(saved, at: 0.5), 0.4)
            near(try sample(saved, at: 14.8), 0)
            near(try sample(saved, at: 15.8), 0.7, tolerance: 0.005)
            let mac = try AVAudioFile(forReading: directory.appendingPathComponent("system.caf"))
            near(try sample(mac, at: 15.8), 0.25)
            // A crash after assembly but before the final status receipt
            // must not concatenate the audio twice.
            let retry = try CaptureArchive.assemble(in: directory)
            near(retry.duration_seconds, result.duration_seconds)
            try JSONEncoder().encode(retry).write(to: directory.appendingPathComponent("fixture-receipt.json"))
            retry.discardCompletedSegments(in: directory)
            precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("microphone.segments").path))
            precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("system.segments").path))
            precondition(FileManager.default.fileExists(atPath: directory.appendingPathComponent("system.caf").path))
        case "interrupted":
            let mic = SegmentedTrack(name: "microphone", directory: directory, baseline: 80)
            let sound = pcm(0.25, channels: 1)
            for index in 0..<45 { try mic.append(sound, at: 80.25 + Double(index) / 10) }
            // Abrupt termination leaves no opportunity to repair the current header.
            withExtendedLifetime(mic) { _exit(0) }
        case "recover":
            do {
                let data = try CaptureArchive.recover(in: directory)
                FileHandle.standardOutput.write(data)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(2)
            }
        case "damaged":
            let track = SegmentedTrack(name: "microphone", directory: directory, baseline: 0)
            let buffer = pcm(0.4)
            for index in 0..<3 {
                try track.append(buffer, at: Double(index) / 10)
                try track.seal()
            }
            let folder = directory.appendingPathComponent("microphone.segments")
            let paths = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            try Data("broken".utf8).write(to: paths[1])
            let result = try CaptureArchive.assemble(in: directory)
            let summary = result.tracks["microphone"]!
            near(summary.duration_seconds, 0.3)
            near(summary.gaps[0].start_seconds, 0.1)
            near(summary.gaps[0].duration_seconds, 0.1)
            precondition(summary.dropped_segments == 1 && result.hasDroppedSegments)
            precondition(summary.frames == 3200)
            let file = try AVAudioFile(forReading: directory.appendingPathComponent("microphone.caf"))
            near(try sample(file, at: 0.05), 0.4)
            near(try sample(file, at: 0.15), 0)
            near(try sample(file, at: 0.25), 0.4)
            result.discardCompletedSegments(in: directory)
            precondition(FileManager.default.fileExists(atPath: paths[0].path))
        default: preconditionFailure("Unknown fixture")
        }
    }

    private static func finish(_ storage: CaptureStorage, _ directory: URL) async -> (CaptureArchive?, String?) {
        await withCheckedContinuation { continuation in
            storage.finish(in: directory) { archive, problem in
                continuation.resume(returning: (archive, problem))
            }
        }
    }
}
