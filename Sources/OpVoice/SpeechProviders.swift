import Foundation

/// 16 kHz mono float samples in [-1, 1], the format whisper.cpp takes.
public struct AudioClip: Sendable, Equatable {
    public static let sampleRate = 16_000
    public var samples: [Float]

    public init(samples: [Float]) { self.samples = samples }

    public var durationMs: Int { samples.count * 1000 / Self.sampleRate }
}

public struct Transcript: Sendable, Equatable {
    public var text: String
    /// Time spent decoding, for the eval's latency figures.
    public var decodeMs: Int

    public init(text: String, decodeMs: Int) { self.text = text; self.decodeMs = decodeMs }
}

/// Speech-to-text engine: whisper.cpp (`Providers/OpSpeechWhisper`) on both platforms; Apple's
/// SpeechAnalyzer may be added on the Mac as a challenger (design decision 5).
public protocol SpeechToText: Sendable {
    /// Engine and model, for logs and eval reports ("whisper.cpp large-v3-turbo-q5_0").
    var name: String { get }
    func transcribe(_ clip: AudioClip, language: String) async throws -> Transcript
    /// Free the model (called after 60 s idle, PRD memory budget).
    func unload() async
}

/// Speaks with the system voice: AVSpeechSynthesizer on the Mac, Windows.Media.SpeechSynthesis on Windows.
public protocol SpeechOutput: Sendable {
    func speak(_ text: String) async
    /// Stops at once (barge-in).
    func stop() async
}

/// Converts captured audio to the 16 kHz mono floats speech-to-text takes. Platforms usually
/// capture at 44.1 or 48 kHz, sometimes in stereo.
public enum AudioConvert {
    /// Interleaved samples at `rate` with `channels` channels to 16 kHz mono (channel average,
    /// then linear interpolation; enough for speech, which carries little above 8 kHz).
    public static func toSpeechClip(_ interleaved: [Float], rate: Int, channels: Int) -> AudioClip {
        precondition(rate > 0 && channels > 0)
        let frames = interleaved.count / channels
        var mono = [Float](repeating: 0, count: frames)
        if channels == 1 {
            mono = Array(interleaved.prefix(frames))
        } else {
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += interleaved[f * channels + c] }
                mono[f] = sum / Float(channels)
            }
        }
        if rate == AudioClip.sampleRate { return AudioClip(samples: mono) }
        let outCount = Int((Int64(frames) * Int64(AudioClip.sampleRate)) / Int64(rate))
        var out = [Float](repeating: 0, count: outCount)
        let step = Double(rate) / Double(AudioClip.sampleRate)
        for i in 0..<outCount {
            let pos = Double(i) * step
            let j = Int(pos)
            let frac = Float(pos - Double(j))
            let a = mono[min(j, frames - 1)]
            let b = mono[min(j + 1, frames - 1)]
            out[i] = a + (b - a) * frac
        }
        return AudioClip(samples: out)
    }

    /// Peak level 0...1 of the last samples, for the panel's level meter.
    public static func level(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }
}
