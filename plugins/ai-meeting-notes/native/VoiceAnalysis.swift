import Accelerate
import AVFoundation
import Foundation

/// Offline estimates for already transcribed audio. This code has no microphone or network path.
/// Samples the voiced portions of each utterance, keeping pitch and spectral envelope, never samples.
enum VoiceAnalysis {
    struct Transcript: Decodable {
        struct Segment: Decodable {
            let id: Int
            let start, end: Double?
        }
        let revision: String
        let segments: [Segment]
    }

    struct Row: Codable {
        let segment: Int
        let pitch: Double
        let envelope: [Double]
        let support: Int
    }

    struct Result: Codable {
        let revision: String
        let rows: [Row]
    }

    static func run(directory: URL) {
        do {
            let result = try analyze(directory: directory)
            FileHandle.standardOutput.write(try JSONEncoder().encode(result))
        } catch {
            FileHandle.standardError.write(Data("Could not analyze the selected local meeting.\n".utf8))
            exit(1)
        }
    }

    static func analyze(directory: URL) throws -> Result {
        let url = directory.appendingPathComponent("audio.wav")
        let metadata = directory.appendingPathComponent("transcript.json")
        for item in [url, metadata] {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false else { throw CocoaError(.fileReadCorruptFile) }
        }
        let transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: metadata))
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.channelCount == 1, format.sampleRate == 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 640),
              let fft = vDSP_DFT_zop_CreateSetup(nil, 1024, .FORWARD) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { vDSP_DFT_DestroySetup(fft) }

        let window = (0..<640).map { Float(0.54 - 0.46 * cos(2 * Double.pi * Double($0) / 639)) }
        let melMax = log10(1 + 7600.0 / 700)
        let edges = (0...25).map { i in
            Int((700.0 * (pow(10.0, melMax * Double(i) / 25) - 1) * 1024 / 16000).rounded())
        }
        let basis = (1...12).map { j in
            (0..<24).map { i in cos(Double.pi * Double(j) * (Double(i) + 0.5) / 24.0) }
        }
        var rows: [Row] = []
        let zeros = [Float](repeating: 0, count: 1024)
        var input = zeros, real = zeros, imag = zeros
        var powers = [Float](repeating: 0, count: 513)

        for (index, item) in transcript.segments.enumerated() {
            guard item.id == index, let start = item.start, let end = item.end,
                  start.isFinite, start >= 0, start < Double(file.length) / 16000,
                  end.isFinite, end - start >= 0.24 else { continue }
            let lower = Int64(start * 16000)
            let upper = Int64(min(Double(file.length), end * 16000)) - 640
            guard upper > lower else { continue }
            var frames: [[Double]] = [], pitches: [Double] = []
            let count = min(50, max(4, Int((upper - lower) / 1280)))
            for i in 0..<count {
                file.framePosition = lower + (upper - lower) * Int64(2 * i + 1) / Int64(2 * count)
                try file.read(into: buffer, frameCount: 640)
                guard buffer.frameLength == 640, let samples = buffer.floatChannelData?[0] else { continue }
                var rms: Float = 0
                vDSP_rmsqv(samples, 1, &rms, 640)
                guard rms.isFinite, rms > 0.0015, let pitch = fundamental(samples) else { continue }
                vDSP_vmul(samples, 1, window, 1, &input, 1, 640)
                vDSP_DFT_Execute(fft, input, zeros, &real, &imag)
                for k in 0..<513 { powers[k] = real[k] * real[k] + imag[k] * imag[k] }
                var mel: [Double] = []
                for band in 0..<24 {
                    let a = edges[band], b = edges[band + 1], c = edges[band + 2]
                    var energy = 0.0
                    for k in a..<b { energy += Double(powers[k]) * Double(k - a) / Double(b - a) }
                    for k in b..<c { energy += Double(powers[k]) * Double(c - k) / Double(c - b) }
                    mel.append(log(max(energy, 1e-10)))
                }
                let cepstrum = basis.map { weights in zip(weights, mel).reduce(0.0) { $0 + $1.0 * $1.1 } / 12.0 }
                guard cepstrum.allSatisfy(\.isFinite) else { continue }
                frames.append(cepstrum)
                pitches.append(pitch)
            }
            guard frames.count >= 3 else { continue }
            let envelope = (0..<12).map { k in frames.reduce(0.0) { $0 + $1[k] } / Double(frames.count) }
            rows.append(Row(segment: index, pitch: pitches.sorted()[pitches.count / 2],
                            envelope: envelope, support: frames.count))
        }
        return Result(revision: transcript.revision, rows: rows)
    }

    private static func fundamental(_ samples: UnsafePointer<Float>) -> Double? {
        // Take the first strong local peak to reduce pitch-halving errors on periodic vowels.
        var scores = [Float](repeating: 0, count: 231)
        var base: Float = 0
        vDSP_svesq(samples, 1, &base, 400)
        guard base > 0 else { return nil }
        for lag in 42...230 {
            var dot: Float = 0, power: Float = 0
            vDSP_dotpr(samples, 1, samples + lag, 1, &dot, 400)
            vDSP_svesq(samples + lag, 1, &power, 400)
            if power > 0 { scores[lag] = dot / sqrt(base * power) }
        }
        guard let peak = scores.max(), peak >= 0.5 else { return nil }
        for i in 43..<230 where scores[i] >= peak * 0.92 && scores[i] >= scores[i-1] && scores[i] > scores[i+1] {
            return 16000 / Double(i)
        }
        return nil
    }
}
