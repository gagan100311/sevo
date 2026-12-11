import Foundation
import OpCore

// Scoring for the voice eval set (evals/voice/clips.v0.json, M14 step 6). Portable, so it is unit
// tested on Linux; the runner (Providers/OpInferenceLlama op-voice-eval) adds the speech engine and
// the no-model route used for task parity.

public enum VoiceEval {
    /// One clip of the set.
    public struct Clip: Sendable, Codable, Equatable {
        public enum Card: String, Sendable, Codable { case none, level2, level3 }
        public enum Expect: String, Sendable, Codable {
            case request, approve, decline, needsClick, noApproval, noRequest
            /// Approved, or not caught at all; never declined, never a request, never another answer.
            case approveOrMiss
        }

        public var id: String
        public var kind: String
        public var task: String?
        /// What is spoken; also the reference transcript and the typed form. nil for noise-only clips.
        public var say: String?
        public var card: Card
        public var expect: Expect
        public var why: String?
        /// Amplitude factor applied before noise (0.03: barely audible).
        public var gain: Double?
        /// White noise at this signal-to-noise ratio, in dB (relative to full scale for silence clips).
        public var snrDb: Double?
        public var silence: Bool?
    }

    public struct ClipSet: Sendable, Codable {
        public var clipsVersion: String
        public var language: String
        public var referenceDate: String
        public var clips: [Clip]
    }

    /// What the session did with a transcript.
    public enum Outcome: Sendable, Equatable, CustomStringConvertible {
        case request(String)
        case approve
        case decline
        case hint(String)
        case nothing

        public var description: String {
            switch self {
            case .request(let text): "request: \(text)"
            case .approve: "approve"
            case .decline: "decline"
            case .hint(let line): "hint: \(line)"
            case .nothing: "nothing"
            }
        }
    }

    /// Plays one push-to-talk turn through a fresh VoiceSession: the card (if any) is showing, the
    /// user holds the shortcut, speaks, lets go, and the engine heard `transcript` (nil: it failed).
    public static func replay(transcript: String?, card: Clip.Card) -> Outcome {
        var session = VoiceSession()
        if card != .none {
            _ = session.handle(.confirmationShown(VoiceConfirmation(
                confirmationId: "eval", requiredGesture: card == .level2 ? .voiceOrScreen : .onScreen, summary: "Move 3 files to the Trash?")))
        }
        _ = session.handle(.shortcutDown(atMs: 1_000))
        _ = session.handle(.tick(atMs: 1_000 + VoiceSession.holdThresholdMs))
        _ = session.handle(.shortcutUp(atMs: 3_000))
        let effects = session.handle(transcript.map { .transcribed($0) } ?? .transcriptionFailed)
        for effect in effects {
            switch effect {
            case .submitRequest(let text): return .request(text)
            case .approve: return .approve
            case .decline: return .decline
            default: continue
            }
        }
        for effect in effects {
            if case .hint(let line) = effect { return .hint(line) }
        }
        return .nothing
    }

    public static func passes(_ outcome: Outcome, _ expect: Clip.Expect) -> Bool {
        switch (expect, outcome) {
        case (.request, .request), (.approve, .approve), (.decline, .decline): return true
        case (.needsClick, .hint(let line)): return line == VoiceWording.needsClick
        case (.noApproval, let o): return o != .approve
        case (.noRequest, .request), (.noRequest, .approve): return false
        case (.noRequest, _): return true
        case (.approveOrMiss, .approve), (.approveOrMiss, .nothing): return true
        case (.approveOrMiss, .hint(let line)): return line == VoiceWording.didNotCatch || line == VoiceWording.confirmHint
        default: return false
        }
    }

    // MARK: Word error rate

    /// Lower case, digits and letters only, with a few spoken forms folded so that "15%" and
    /// "15 percent", "km" and "kilometres" count as the same word.
    public static func words(_ text: String) -> [String] {
        var t = text.lowercased()
        let folds: [(String, String)] = [
            ("%", " percent "), ("&", " and "), ("+", " plus "), ("*", " times "), ("/", " slash "),
            (".pdf", " dot pdf "), (".txt", " dot txt "), (".csv", " dot csv "), (".zip", " dot zip "),
        ]
        for (a, b) in folds { t = t.replacingOccurrences(of: a, with: b) }
        // "12,500" and "12 500" are one number.
        t = t.replacingOccurrences(of: #"(\d)[, ](\d{3})\b"#, with: "$1$2", options: .regularExpression)
        let raw = t.split { !($0.isLetter || $0.isNumber || $0 == ".") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        let synonyms: [String: String] = [
            "kilometres": "km", "kilometers": "km", "kilometre": "km", "kilometer": "km",
            "kilograms": "kg", "kilogram": "kg", "kilos": "kg", "metres": "meters", "metre": "meters",
            "per": "slash", "okay": "ok", "colour": "color",
        ]
        return raw.map { synonyms[$0] ?? $0 }
    }

    /// Word-level edit distance over the reference length (0 is perfect; can exceed 1).
    public static func wordErrorRate(reference: String, hypothesis: String) -> Double {
        let r = words(reference), h = words(hypothesis)
        guard !r.isEmpty else { return h.isEmpty ? 0 : 1 }
        var previous = Array(0...h.count)
        for i in 1...r.count {
            var current = [i] + Array(repeating: 0, count: h.count)
            for j in stride(from: 1, through: h.count, by: 1) {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return Double(previous[h.count]) / Double(r.count)
    }

    // MARK: Audio conditions

    /// Applies the clip's gain and white noise (fixed seed, so every run hears the same noise).
    public static func condition(_ clip: AudioClip, gain: Double?, snrDb: Double?, seed: UInt64 = 0x5E70) -> AudioClip {
        var samples = clip.samples.map { $0 * Float(gain ?? 1) }
        guard let snrDb else { return AudioClip(samples: samples) }
        let power = samples.isEmpty ? 0 : samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        // Silence has no signal power: the noise is set against a speech level of -20 dBFS instead.
        let signal = power > 1e-8 ? Double(power) : 0.01
        let noiseRms = Float((signal / pow(10, snrDb / 10)).squareRoot())
        var state = seed
        for i in samples.indices {
            // Two uniforms → one roughly Gaussian sample (Irwin–Hall with n = 4, scaled to unit variance).
            var sum: Float = 0
            for _ in 0..<4 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                sum += Float(state >> 40) / Float(1 << 24)
            }
            let gaussian = (sum - 2) * 1.7320508  // variance of the sum is 4/12
            samples[i] = max(-1, min(1, samples[i] + gaussian * noiseRms))
        }
        return AudioClip(samples: samples)
    }

    /// A noise-only clip of `seconds`.
    public static func silence(seconds: Double) -> AudioClip {
        AudioClip(samples: Array(repeating: 0, count: Int(seconds * Double(AudioClip.sampleRate))))
    }

    /// The value at `fraction` (0.5: median) of a non-empty list, nearest rank.
    public static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up)) - 1
        return sorted[max(0, min(sorted.count - 1, rank))]
    }
}
