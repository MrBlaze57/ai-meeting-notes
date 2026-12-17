import AVFoundation
import Foundation
import ScreenCaptureKit

// No NSApplication, permission checks or devices. Only synthetic PCM is used.
@main
struct CaptureControlsFixture {
    static func main() async throws {
        if CommandLine.arguments.count == 3 {
            try await CaptureSegmentFixtures.run(CommandLine.arguments[1],
                directory: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        // Only a ScreenCaptureKit access denial should suggest changing privacy settings.
        let denied = SCStreamError.Code.userDeclined.rawValue
        precondition(CapturePreflight.macAudioDenied(NSError(domain: SCStreamError.errorDomain, code: denied)))
        precondition(!CapturePreflight.macAudioDenied(NSError(domain: "Unrelated", code: denied)))
        precondition(!CapturePreflight.macAudioDenied(NSError(domain: SCStreamError.errorDomain, code: -3802)))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        samples.frameLength = samples.frameCapacity
        func fill(_ value: Float) {
            for channel in 0..<2 {
                samples.floatChannelData![channel].update(repeating: value, count: Int(samples.frameLength))
            }
        }

        var timeline = CaptureTimeline(baseline: 100)
        let track = AudioTrack(name: "fixture", directory: directory, baseline: timeline.baseline)
        fill(0.5)
        try track.append(samples, at: timeline.adjusted(100)!)
        let copy = CaptureCaptions.copyForRecognition(samples)!
        timeline.toggle(at: 100.1)
        fill(1)
        precondition(copy.floatChannelData![1][800] == 0.5)
        precondition(timeline.adjusted(101) == nil)
        precondition(abs(timeline.elapsed(at: 160) - 0.1) < 1e-6)
        timeline.toggle(at: 160.1)
        precondition(timeline.adjusted(159.99) == nil)
        precondition(timeline.adjusted(.nan) == nil)
        fill(0.25)
        try track.append(samples, at: timeline.adjusted(160.1)!)
        timeline.toggle(at: 160.2)
        timeline.toggle(at: 185.2)
        try track.append(samples, at: timeline.adjusted(185.2)!)
        track.close()
        let file = try AVAudioFile(forReading: track.url)
        precondition(file.length == 4800)
        try file.read(into: samples)
        precondition(samples.floatChannelData![0][0] == 0.5)
        try file.read(into: samples)
        precondition(samples.floatChannelData![0][0] == 0.25)
        let marker = CaptureBookmark(seconds: timeline.elapsed(at: 185.3), title: "Bookmark 1")
        let data = try JSONEncoder().encode([marker])
        let read = try JSONDecoder().decode([CaptureBookmark].self, from: data)
        precondition(abs(read[0].seconds - 0.3) < 1e-6)

        let mic = MicrophoneMeter()
        let system = MicrophoneMeter()
        precondition(mic.testResult == .noSignal)
        precondition(!mic.missing(since: 0, at: 4.99))
        precondition(mic.missing(since: 0, at: 5))
        mic.update(samples, at: 21)
        precondition(mic.testResult == .audible)
        precondition(!mic.missing(since: 0, at: 22))
        precondition(!mic.quiet(since: 0, at: 22))
        precondition(system.quiet(since: 0, at: 22))
        fill(0)
        mic.update(samples, at: 39)
        precondition(mic.quiet(since: 0, at: 41))
        precondition(mic.missing(since: 0, at: 44))
        mic.reset()
        mic.update(samples, at: 45)
        precondition(mic.testResult == .quiet)
        precondition(!mic.missing(since: 42, at: 48))
        mic.reset()
        precondition(!mic.quiet(since: 42, at: 43))

        var gate = CallEndGate()
        precondition(!gate.observe(visible: true, now: 0))
        precondition(!gate.observe(visible: false, now: 45))
        precondition(!gate.observe(visible: true, now: 50))
        precondition(!gate.observe(visible: true, now: 55))
        precondition(!gate.observe(visible: false, now: 60))
        precondition(!gate.observe(visible: false, now: 89))
        precondition(!gate.observe(visible: true, now: 90))
        precondition(!gate.observe(visible: false, now: 95))
        precondition(!gate.observe(visible: false, now: 125))
        precondition(gate.observe(visible: false, now: 130))
        precondition(!gate.observe(visible: true, now: 135))
        precondition(!gate.observe(visible: true, now: 140))
        precondition(!gate.observe(visible: false, now: 145))
        precondition(!gate.observe(visible: false, now: 155))
        precondition(!gate.observe(visible: false, now: 180))
    }
}
