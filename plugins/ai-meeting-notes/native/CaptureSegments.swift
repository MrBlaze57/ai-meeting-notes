import AVFoundation
import Foundation

private func archiveError(_ description: String) -> NSError {
    NSError(domain: "MeetingRecorder", code: 5, userInfo: [NSLocalizedDescriptionKey: description])
}

// The audio queue is the sole owner of the mutable track objects. No AVAudioFile
// crosses a queue boundary. Progress and completion return value snapshots.
final class CaptureStorage: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.johnhernandez.meeting-notes.audio")
    private var tracks: [String: SegmentedTrack] = [:]
    private var accepting = true
    private var failure: String?

    var receipt: [String: [String: Any]] { queue.sync { tracks.mapValues { $0.receipt } } }
    var reserveBytes: Int64 { queue.sync { tracks.values.reduce(0) { $0 + $1.reserveBytes } } }
    var hasData: Bool { queue.sync { tracks.values.contains { $0.receivedFrames > 0 } } }

    func append(_ buffer: AVAudioPCMBuffer, name: String, directory: URL, baseline: Double, at timestamp: Double) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard accepting else { return }
        if tracks[name] == nil { tracks[name] = SegmentedTrack(name: name, directory: directory, baseline: baseline) }
        do { try tracks[name]?.append(buffer, at: timestamp) }
        catch {
            accepting = false
            failure = error.localizedDescription
            throw error
        }
    }

    func checkpoint(microphoneOnly: Bool, failed: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async {
            guard self.accepting else { return }
            do {
                for (name, track) in self.tracks where !microphoneOnly || name == "microphone" { try track.seal() }
            } catch {
                self.accepting = false
                let message = error.localizedDescription
                self.failure = message
                DispatchQueue.main.async { failed(message) }
            }
        }
    }

    func finish(in directory: URL,
                completion: @escaping @MainActor @Sendable (CaptureArchive?, String?) -> Void) {
        queue.async {
            self.accepting = false
            // A simultaneous Stop must not turn a pending write error into a
            // successful automatic publication of an incomplete recording.
            var issue = self.failure
            for track in self.tracks.values {
                do { try track.seal() }
                catch { issue = issue ?? error.localizedDescription }
            }
            let archive: CaptureArchive?
            do {
                archive = try CaptureArchive.assemble(in: directory)
                for (name, track) in self.tracks where track.receivedFrames > 0 {
                    if archive?.tracks[name]?.segments != track.segmentCount {
                        issue = issue ?? "An audio segment is missing. Review the retained files before publishing."
                    }
                }
            }
            catch {
                archive = nil
                issue = "Couldn’t finish assembling the recording. Saved audio segments were retained. " + error.localizedDescription
            }
            let finalIssue = issue
            DispatchQueue.main.async { completion(archive, finalIssue) }
        }
    }
}

// Each filename carries the sequence number and start offset in the *saved*
// timeline. Recovery doesn't rely on the last heartbeat, an open file header,
// or a separately written manifest to find the previous complete segments.
final class SegmentedTrack {
    private let baseline: Double
    private let name: String
    private let folder: URL
    private var current: AudioTrack?
    private var count = 0
    var segmentCount: Int { count }
    private var first: Double?
    private var end: Double = 0
    private(set) var receivedFrames: Int64 = 0
    private(set) var reserveBytes: Int64 = 0

    init(name: String, directory: URL, baseline: Double) {
        self.name = name
        self.baseline = baseline
        self.folder = directory.appendingPathComponent(name + ".segments", isDirectory: true)
    }

    func append(_ buffer: AVAudioPCMBuffer, at timestamp: Double) throws {
        guard buffer.frameLength > 0 else { return }
        let format = buffer.format
        let offset = max(0, timestamp - baseline)
        guard timestamp.isFinite, offset <= CaptureArchive.durationLimit, CaptureArchive.supported(format) else {
            throw archiveError("The audio source returned an invalid time or unsupported format. Earlier audio was retained.")
        }
        // Keep pre-gap files small and independently readable. Don't spend
        // capture time writing minutes of silence after a device disconnect.
        let gap = offset - end > 0.02
        if let active = current {
            let limit = count == 1 ? 3.0 : 10.0
            if gap || active.file?.processingFormat != format ||
                Double(active.receivedFrames) >= limit * format.sampleRate {
                try seal()
            }
        }
        if current == nil {
            if count == 0 {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
            guard count < CaptureArchive.segmentLimit else { throw archiveError("Too many audio interruptions.") }
            let position = first == nil || gap ? offset : end
            let id = String(format: "%06d-%012lld", count, Int64((position * 1_000_000).rounded()))
            current = AudioTrack(name: id, directory: folder, baseline: baseline)
            first = first ?? position
            count += 1
            end = position
        }
        try current?.append(buffer, at: timestamp)
        end += Double(buffer.frameLength) / format.sampleRate
        receivedFrames += Int64(buffer.frameLength)
        // Account for space used briefly by the final, continuous Float32 CAF.
        // The output format is chosen using the first usable segment.
        if reserveRate == 0 { reserveRate = format.sampleRate * Double(format.channelCount) * 4 }
        reserveBytes = Int64((end - (first ?? 0)) * reserveRate)
    }

    private var reserveRate: Double = 0

    func seal() throws {
        guard let active = current else { return }
        current = nil
        active.close()
        guard active.receivedFrames > 0 else { return }
        let handle = try FileHandle(forWritingTo: active.url)
        defer { try? handle.close() }
        try handle.synchronize()
        let check = try AVAudioFile(forReading: active.url)
        guard check.length == active.receivedFrames else {
            throw archiveError("A saved audio segment is incomplete. Earlier audio was retained.")
        }
    }

    var receipt: [String: Any] {
        ["file": name + ".caf", "frames": receivedFrames, "start_seconds": first ?? 0,
         "duration_seconds": max(0, end - (first ?? 0)), "segments": count]
    }
}

struct CaptureTrackSummary: Codable {
    struct Gap: Codable {
        let start_seconds: Double
        let duration_seconds: Double
    }
    let file: String
    let frames: Int64
    let start_seconds: Double
    let duration_seconds: Double
    let segments: Int
    let dropped_segments: Int
    let gaps: [Gap]
    var end: Double { start_seconds + duration_seconds }
}

struct CaptureArchive: Codable {
    let tracks: [String: CaptureTrackSummary]
    let duration_seconds: Double
    static let durationLimit: Double = 9 * 60 * 60
    static let segmentLimit = 50_000
    private static let sources = ["microphone", "system"]

    static func supported(_ format: AVAudioFormat) -> Bool {
        (8_000...192_000).contains(format.sampleRate) && (1...16).contains(format.channelCount)
    }

    var hasDroppedSegments: Bool { tracks.values.contains { $0.dropped_segments > 0 } }

    private struct Part {
        let url: URL
        let sequence: Int
        let start: Double

        init?(_ url: URL) {
            let stem = url.deletingPathExtension().lastPathComponent
            let tokens = stem.split(separator: "-")
            guard url.pathExtension == "caf", tokens.count == 2, tokens[0].count == 6,
                  tokens[1].count == 12, let id = Int(tokens[0]), let microseconds = Int64(tokens[1]),
                  stem == String(format: "%06d-%012lld", id, microseconds),
                  id >= 0, id < segmentLimit, microseconds >= 0, Double(microseconds) <= durationLimit * 1e6
            else { return nil }
            self.url = url
            sequence = id
            start = Double(microseconds) / 1e6
        }
    }

    private static func regular(_ url: URL, directory: Bool = false) -> Bool {
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
              attrs.isSymbolicLink == false else { return false }
        return directory ? attrs.isDirectory == true : attrs.isRegularFile == true
    }

    private static func parts(in folder: URL) throws -> [Part] {
        guard regular(folder, directory: true) else { throw archiveError("Invalid audio segment folder.") }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [
            .isRegularFileKey, .isSymbolicLinkKey
        ])
        guard files.count <= segmentLimit + 1 else { throw archiveError("Too many audio segments.") }
        let result = try files.compactMap { url -> Part? in
            guard regular(url) else { throw archiveError("Unsafe audio segment path.") }
            if url.lastPathComponent == "assembled.json" { return nil }
            guard let part = Part(url) else { throw archiveError("Unexpected file in the audio segment folder.") }
            return part
        }.sorted { $0.sequence < $1.sequence }
        for (a, b) in zip(result, result.dropFirst()) where a.sequence == b.sequence || b.start < a.start {
            throw archiveError("The saved audio sequence is inconsistent.")
        }
        return result
    }

    // Read only one short segment at a time. A process may have died with the
    // last CAF open. Never discard the preceding complete files because of it.
    private static func read(_ part: Part) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: part.url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
              supported(file.processingFormat), file.length > 0,
              file.length <= Int64(file.processingFormat.sampleRate * 15),
              file.length * Int64(file.processingFormat.channelCount) <= 32_000_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do {
            try file.read(into: buffer)
            // AVAudioFile can return a short read even for an intact PCM CAF
            // (for example, a mono recording ending between packet blocks).
            if Int64(buffer.frameLength) < file.length {
                guard let tail = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384),
                      let source = tail.floatChannelData, let destination = buffer.floatChannelData else { return nil }
                while buffer.frameLength < buffer.frameCapacity {
                    try file.read(into: tail, frameCount: min(tail.frameCapacity, buffer.frameCapacity - buffer.frameLength))
                    guard tail.frameLength > 0 else { return nil }
                    for channel in 0..<Int(file.processingFormat.channelCount) {
                        destination[channel].advanced(by: Int(buffer.frameLength))
                            .update(from: source[channel], count: Int(tail.frameLength))
                    }
                    buffer.frameLength += tail.frameLength
                }
            }
            guard Int64(buffer.frameLength) == file.length else { return nil }
            return buffer
        } catch { return nil }
    }

    // A replacement microphone may have a different native sample rate or
    // channel count. Convert only changed segments and keep both tracks aligned.
    private static func converted(_ input: AVAudioPCMBuffer, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if input.format == target { return input }
        let frames = (Double(input.frameLength) * target.sampleRate / input.format.sampleRate).rounded()
        guard frames > 0, frames * Double(target.channelCount) <= 32_000_000,
              let converter = AVAudioConverter(from: input.format, to: target),
              let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames)) else {
            throw archiveError("Couldn’t convert a replacement microphone’s audio. The original segments are safe.")
        }
        converter.downmix = true
        var supplied = false
        var problem: NSError?
        let status = converter.convert(to: buffer, error: &problem) { _, state in
            if supplied {
                state.pointee = .endOfStream
                return nil
            }
            state.pointee = .haveData
            supplied = true
            return input
        }
        if let problem { throw problem }
        guard status != .error, buffer.frameLength > 0, abs(Double(buffer.frameLength) - frames) <= 1 else {
            throw archiveError("Couldn’t read the entire replacement microphone segment.")
        }
        return buffer
    }

    private static func pad(_ output: AVAudioFile, frames: Int64) throws {
        let format = output.processingFormat
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
            throw archiveError("Insufficient memory to align the audio tracks.")
        }
        silence.frameLength = silence.frameCapacity
        for region in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let data = region.mData { memset(data, 0, Int(region.mDataByteSize)) }
        }
        var remaining = frames
        while remaining > 0 {
            silence.frameLength = AVAudioFrameCount(min(remaining, Int64(silence.frameCapacity)))
            try output.write(from: silence)
            remaining -= Int64(silence.frameLength)
        }
    }

    private static func assemble(_ folder: URL, name: String) throws -> CaptureTrackSummary? {
        let directory = folder.appendingPathComponent(name + ".segments", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let files = try parts(in: directory)
        let destination = folder.appendingPathComponent(name + ".caf")
        let receipt = directory.appendingPathComponent("assembled.json")
        // A prior stop or recovery can be interrupted between the two tracks
        // or before recorder.json is committed. Never overwrite existing audio.
        if FileManager.default.fileExists(atPath: destination.path) {
            guard regular(destination), regular(receipt),
                  let saved = try? JSONDecoder().decode(CaptureTrackSummary.self, from: Data(contentsOf: receipt)),
                  saved.file == destination.lastPathComponent, saved.frames > 0, saved.start_seconds >= 0,
                  saved.end <= durationLimit, saved.segments == files.count,
                  let complete = try? AVAudioFile(forReading: destination),
                  abs(Double(complete.length) / complete.processingFormat.sampleRate - saved.duration_seconds) < 1e-5
            else { throw archiveError("An existing audio file needs review. No audio was replaced.") }
            return saved
        }

        let temporary = folder.appendingPathComponent(".assembling-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var output: AVAudioFile?
        var first: Double = 0
        var received: Int64 = 0
        var written: Int64 = 0
        var missing = (files.last.map { $0.sequence + 1 } ?? 0) - files.count
        var gaps: [CaptureTrackSummary.Gap] = []
        for part in files {
            try autoreleasepool {
                guard let input = read(part) else { missing += 1; return }
                if output == nil {
                    first = part.start
                    var settings = input.format.settings
                    settings[AVLinearPCMIsNonInterleaved] = false
                    output = try AVAudioFile(forWriting: temporary, settings: settings)
                }
                guard let output else { throw archiveError("Unable to start audio assembly.") }
                let rate = output.processingFormat.sampleRate
                // AVAudioFile.length can trail the actual writes until close.
                let gapFrames = Int64(((part.start - first) * rate).rounded()) - written
                if gapFrames > Int64(0.02 * rate) {
                    let bytes = gapFrames * Int64(output.processingFormat.channelCount) * 4
                    if bytes > 1024 * 1024, let free = CapturePreflight.freeSpace(at: folder),
                       free - bytes < 64 * 1024 * 1024 {
                        throw archiveError("Free more disk space before reassembling the audio.")
                    }
                    gaps.append(.init(start_seconds: first + Double(written) / rate, duration_seconds: Double(gapFrames) / rate))
                    try pad(output, frames: gapFrames)
                    written += gapFrames
                }
                let normalized = try converted(input, to: output.processingFormat)
                guard first + Double(written + Int64(normalized.frameLength)) / rate <= durationLimit else {
                    throw archiveError("The recording is longer than the supported recovery limit.")
                }
                try output.write(from: normalized)
                received += Int64(normalized.frameLength)
                written += Int64(normalized.frameLength)
            }
        }
        guard let output, received > 0 else { return nil }
        let rate = output.processingFormat.sampleRate
        output.close()
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        let check = try AVAudioFile(forReading: temporary)
        guard check.length == written, check.processingFormat.sampleRate == rate else {
            throw archiveError("The audio could not be verified. The original segments are safe.")
        }
        let result = CaptureTrackSummary(file: destination.lastPathComponent, frames: received,
                                         start_seconds: first, duration_seconds: Double(written) / rate,
                                         segments: files.count, dropped_segments: missing, gaps: gaps)
        try JSONEncoder().encode(result).write(to: receipt, options: .atomic)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return result
    }

    static func assemble(in folder: URL) throws -> CaptureArchive {
        guard regular(folder, directory: true) else { throw archiveError("Invalid meeting directory.") }
        var tracks: [String: CaptureTrackSummary] = [:]
        for name in sources {
            if let summary = try assemble(folder, name: name) { tracks[name] = summary }
        }
        return CaptureArchive(tracks: tracks, duration_seconds: tracks.values.map(\.end).max() ?? 0)
    }

    // The command-line entry never creates an application or accesses inputs.
    // Store owns the meeting lock, preserves the original receipt and decides
    // whether the recovered tracks meet the mode's publication requirements.
    static func recover(in folder: URL) throws -> Data {
        let status = folder.appendingPathComponent("recorder.json")
        guard regular(folder, directory: true), regular(status), regular(folder.appendingPathComponent("meeting.json")),
              let info = try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any],
              let state = info["state"] as? String, ["starting", "recording", "stopping", "interrupted", "error"].contains(state)
        else { throw archiveError("Recovery requires an interrupted recording.") }
        if state != "error" && state != "interrupted" {
            guard let pid = info["pid"] as? Int32, pid > 0, kill(pid, 0) != 0, errno == ESRCH else {
                throw archiveError("The recorder may still be active.")
            }
        }
        let result = try assemble(in: folder)
        guard !result.tracks.isEmpty else { throw archiveError("No readable audio segments were found.") }
        return try JSONEncoder().encode(result)
    }

    // Remove only files generated by this recorder, and only once both the
    // final track and its recorder receipt are safely in place. Leave anything
    // ambiguous, partially corrupted, or interrupted available for inspection.
    func discardCompletedSegments(in folder: URL) {
        for (name, summary) in tracks where summary.dropped_segments == 0 && Self.sources.contains(name) {
            let directory = folder.appendingPathComponent(name + ".segments", isDirectory: true)
            guard let parts = try? Self.parts(in: directory), parts.count == summary.segments,
                  Self.regular(folder.appendingPathComponent(summary.file)) else { continue }
            for part in parts { try? FileManager.default.removeItem(at: part.url) }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("assembled.json"))
            // rmdir won't remove a folder containing unexpected new files.
            _ = rmdir(directory.path)
        }
    }
}
