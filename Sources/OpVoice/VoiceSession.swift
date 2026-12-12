import Foundation
import OpCore

/// When Sevo speaks replies (Settings, "Reply aloud").
public enum ReplyAloud: String, Sendable, Codable, CaseIterable {
    /// Only for requests made by voice (the default).
    case whenSpoken
    case always
    case never
}

/// A confirmation card on screen, as voice sees it. The engine still decides: voice only passes
/// the user's answer to `ConfirmationManager.approve(_:by: .voice)`, which refuses it at Level 3+.
public struct VoiceConfirmation: Sendable, Equatable {
    public var confirmationId: String
    public var requiredGesture: ConfirmationGesture
    /// The card's one-line summary ("Move 14 screenshots to the Trash?").
    public var summary: String

    public init(confirmationId: String, requiredGesture: ConfirmationGesture, summary: String) {
        self.confirmationId = confirmationId; self.requiredGesture = requiredGesture; self.summary = summary
    }

    public var acceptsVoice: Bool { requiredGesture == .voiceOrScreen }
}

/// The push-to-talk state machine shared by the Mac app and the Windows shell
/// (docs/design/m14-voice-core.md, items 1, 4, 5). It is a pure reducer: the platform feeds it
/// events and carries out the effects it returns (open the mic, transcribe, speak, submit), so the
/// behaviour is the same on both platforms and is tested on Linux.
public struct VoiceSession: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        /// Shortcut held, microphone still closed. Becomes listening after `holdThresholdMs`
        /// (ticks), or a tap if released before: the panel opens for typing (or closes).
        case pressed(atMs: Int)
        /// Capturing. `byClick`: started with the mic button, stopped with another click.
        case listening(sinceMs: Int, byClick: Bool)
        case transcribing
        /// A request is running (planner, tools).
        case working
        case speaking
    }

    public enum Event: Sendable, Equatable {
        case shortcutDown(atMs: Int)
        case shortcutUp(atMs: Int)
        case micClicked(atMs: Int)
        case escape
        /// A clock tick while capturing, for the hold threshold, the clip cap and end of speech.
        case tick(atMs: Int)
        /// The microphone's peak level (0...1) for a chunk of audio just captured.
        case level(Float)
        case micUnavailable
        /// Listening can't start for another reason (no speech model yet, permission being asked);
        /// the line says what to do.
        case captureRefused(String)
        case transcribed(String)
        case transcriptionFailed
        /// The request finished; `answer` is what the panel shows (nil: nothing to say).
        case taskFinished(answer: String?)
        case confirmationShown(VoiceConfirmation)
        /// The card was answered on screen, expired or was invalidated.
        case confirmationClosed
        case speechFinished
    }

    public enum Effect: Sendable, Equatable {
        case openPanel(listening: Bool)
        case startCapture
        /// Stop the microphone; `send` passes the clip to speech-to-text, otherwise it is dropped.
        case stopCapture(send: Bool)
        case submitRequest(String)
        case speak(String)
        case stopSpeaking
        case approve(confirmationId: String)
        case decline(confirmationId: String)
        /// A line under the panel's field (also spoken when the request was spoken).
        case hint(String)
        /// The shortcut was tapped, not held: the platform toggles the panel as before voice.
        case tap
    }

    public static let holdThresholdMs = 300
    /// Click to talk has no release, so it ends by itself: this long after the last speech...
    public static let endOfSpeechMs = 1_500
    /// ...or this long after the click when nothing was said ("I didn't hear anything").
    public static let noSpeechMs = 8_000
    /// A chunk peaking at or above this counts as speech (room noise peaks well below it).
    public static let speechLevel: Float = 0.08
    public static let maxClipMs = 30_000
    /// Shorter transcripts are treated as noise ("I didn't catch that").
    public static let minRequestCharacters = 2

    public private(set) var state: State = .idle {
        didSet { if case .listening = state {} else { lastSpeechMs = nil } }
    }
    /// The latest tick time, and the tick time at which speech was last heard while listening.
    var lastTickMs = 0
    var lastSpeechMs: Int?
    /// Where a tap returns to (a running request stays running).
    var beforePress: State = .idle
    public private(set) var pendingConfirmation: VoiceConfirmation?
    /// The current request was spoken, so replies may be spoken (`ReplyAloud.whenSpoken`).
    public private(set) var lastRequestWasSpoken = false
    public var replyAloud: ReplyAloud

    public init(replyAloud: ReplyAloud = .whenSpoken) {
        self.replyAloud = replyAloud
    }

    var shouldSpeak: Bool {
        switch replyAloud {
        case .always: return true
        case .never: return false
        case .whenSpoken: return lastRequestWasSpoken
        }
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        if case .tick(let t) = event { lastTickMs = t }
        switch (event, state) {
        // Barge-in: the shortcut or the mic stops speech at once; holding goes on to listen.
        case (.shortcutDown(let t), .speaking):
            beforePress = .idle
            state = .pressed(atMs: t)
            return [.stopSpeaking]
        case (.micClicked(let t), .speaking):
            state = .listening(sinceMs: t, byClick: true)
            return [.stopSpeaking, .openPanel(listening: true), .startCapture]
        case (.escape, .speaking):
            state = .idle
            return [.stopSpeaking]
        case (.speechFinished, .speaking):
            state = .idle
            return []

        case (.shortcutDown(let t), .idle):
            beforePress = .idle
            state = .pressed(atMs: t)
            return [.openPanel(listening: false)]
        case (.micClicked(let t), .idle):
            state = .listening(sinceMs: t, byClick: true)
            return [.openPanel(listening: true), .startCapture]
        // While a request runs, talking is allowed: to answer a card, or to start the next request.
        case (.shortcutDown(let t), .working):
            beforePress = .working
            state = .pressed(atMs: t)
            return []
        case (.micClicked(let t), .working):
            // openPanel turns the mic coral: without it the panel showed a plain mic while listening.
            state = .listening(sinceMs: t, byClick: true)
            return [.openPanel(listening: true), .startCapture]

        // The microphone opens only once the hold is recognised, so a tap never turns it on.
        case (.tick(let t), .pressed(let start)) where t - start >= Self.holdThresholdMs:
            state = .listening(sinceMs: t, byClick: false)
            return [.openPanel(listening: true), .startCapture]
        case (.shortcutUp, .pressed):
            state = beforePress
            return [.tap]

        case (.shortcutUp, .listening(_, byClick: false)),
             (.micClicked, .listening(_, byClick: true)):
            state = .transcribing
            return [.stopCapture(send: true)]
        // Click to talk: stop once the speaker has paused, or give up if nothing was said.
        case (.level(let peak), .listening(let start, byClick: true)):
            if peak >= Self.speechLevel { lastSpeechMs = max(lastTickMs, start) }
            return []
        case (.tick(let t), .listening(_, byClick: true)) where lastSpeechMs.map { t - $0 >= Self.endOfSpeechMs } ?? false:
            state = .transcribing
            return [.stopCapture(send: true)]
        case (.tick(let t), .listening(let start, byClick: true)) where lastSpeechMs == nil && t - start >= Self.noSpeechMs:
            state = .idle
            return [.stopCapture(send: false), .hint(VoiceWording.heardNothing)]
        case (.tick(let t), .listening(let start, _)) where t - start >= Self.maxClipMs:
            state = .transcribing
            return [.stopCapture(send: true)]
        case (.escape, .pressed), (.escape, .listening):
            state = .idle
            return [.stopCapture(send: false)]
        case (.micUnavailable, .pressed), (.micUnavailable, .listening):
            state = .idle
            return [.stopCapture(send: false), .hint(VoiceWording.micUnavailable)]
        case (.captureRefused(let line), .pressed), (.captureRefused(let line), .listening):
            state = .idle
            return [.stopCapture(send: false), .hint(line)]

        case (.transcribed(let text), .transcribing):
            return heard(text)
        case (.transcriptionFailed, .transcribing):
            state = .idle
            return reply(VoiceWording.didNotCatch, spokenRequest: true)

        case (.confirmationShown(let card), _):
            pendingConfirmation = card
            let line = card.acceptsVoice ? card.summary : VoiceWording.needsClick
            if case .working = state, shouldSpeak {
                state = .speaking
                return [.speak(line)]
            }
            return []
        case (.confirmationClosed, _):
            pendingConfirmation = nil
            return []

        case (.taskFinished(let answer), .working), (.taskFinished(let answer), .idle):
            // Idle: the card was answered on screen after Sevo finished reading it.
            pendingConfirmation = nil
            state = .idle
            guard shouldSpeak, let answer, let spoken = SpokenReply.make(from: answer) else { return [] }
            state = .speaking
            return [.speak(spoken)]
        case (.taskFinished(let answer), .speaking):
            // A card was being read when the task ended (declined on screen, say).
            pendingConfirmation = nil
            guard shouldSpeak, let answer, let spoken = SpokenReply.make(from: answer) else {
                state = .idle
                return [.stopSpeaking]
            }
            return [.stopSpeaking, .speak(spoken)]
        case (.taskFinished, _):
            // The user is already talking again: say nothing over them.
            pendingConfirmation = nil
            beforePress = .idle
            return []

        default:
            return []
        }
    }

    /// A finished transcript: an answer to the waiting card, or a new request.
    mutating func heard(_ text: String) -> [Effect] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let card = pendingConfirmation {
            // Never a new request while a card waits: "yes" must not start a task either.
            state = .working
            guard card.acceptsVoice else {
                return reply(VoiceWording.needsClick, spokenRequest: true, nextState: .working)
            }
            switch ConfirmationPhrases.match(trimmed) {
            case .approve:
                pendingConfirmation = nil
                return [.approve(confirmationId: card.confirmationId)]
            case .decline:
                pendingConfirmation = nil
                return [.decline(confirmationId: card.confirmationId)]
            case .none:
                return reply(VoiceWording.confirmHint, spokenRequest: true, nextState: .working)
            }
        }
        guard trimmed.filter({ $0.isLetter || $0.isNumber }).count >= Self.minRequestCharacters else {
            state = .idle
            return reply(VoiceWording.didNotCatch, spokenRequest: true)
        }
        lastRequestWasSpoken = true
        state = .working
        return [.submitRequest(Self.requestText(trimmed))]
    }

    /// The transcript as a person would have typed it. Speech-to-text ends sentences with a full stop,
    /// which nobody types ("...clockwise." reached skill patterns with "clockwise." as a word), writes
    /// small numbers as words, splits thousands with a space and may spell file names out. The voice
    /// eval found each of these. A question mark stays.
    public static func requestText(_ transcript: String) -> String {
        var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, last == "." || last == "!" || last == "…" {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        // "scan dot PDF" → "scan.pdf"; whisper's "notes.text" → "notes.txt".
        text = text.replacingOccurrences(of: #"\s+dot\s+(pdf|txt|csv|zip|docx?|xlsx?|pptx?|png|jpe?g|md|json)\b"#, with: ".$1",
                                         options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\.(PDF|TXT|CSV|ZIP)\b"#, with: ".$1", options: .regularExpression)
        for ext in ["pdf", "txt", "csv", "zip"] {
            text = text.replacingOccurrences(of: "." + ext.uppercased(), with: "." + ext)
        }
        text = text.replacingOccurrences(of: #"\.text\b"#, with: ".txt", options: .regularExpression)
        // "300 000" → "300000".
        while let range = text.range(of: #"\b(\d{1,3}) (\d{3})\b"#, options: .regularExpression) {
            text.replaceSubrange(range, with: text[range].replacingOccurrences(of: " ", with: ""))
        }
        // "1250 x 12" → "1250 times 12", as said.
        text = text.replacingOccurrences(of: #"(\d)\s*[x×]\s*(\d)"#, with: "$1 times $2", options: .regularExpression)
        // "10-lock loan", "2Lock": Whisper's usual spelling of lakh after a number.
        text = text.replacingOccurrences(of: #"(\d)[\s,-]*lock(s)?\b"#, with: "$1 lakh", options: [.regularExpression, .caseInsensitive])
        // "two weeks" → "2 weeks": a number word directly before a unit of time or quantity only, so
        // "one file per page" stays as said.
        let numbers = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
                       "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "twenty": "20",
                       "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "ninety": "90", "hundred": "100"]
        let units: Set<String> = ["second", "seconds", "minute", "minutes", "hour", "hours", "day", "days", "week", "weeks",
                                  "month", "months", "year", "years", "percent", "lakh", "crore", "thousand", "million",
                                  "miles", "km", "kg", "pounds", "feet", "metres", "meters", "degrees"]
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for i in words.indices {
            let lower = words[i].lowercased()
            let next = i + 1 < words.count ? words[i + 1].lowercased().trimmingCharacters(in: .punctuationCharacters) : ""
            let previous = i > 0 ? words[i - 1].lowercased() : ""
            // "Volume zero", "set the volume to five": a number word after "volume" or "to" is a value.
            guard let digits = numbers[lower.trimmingCharacters(in: .punctuationCharacters)],
                  units.contains(next) || previous == "volume" || (previous == "to" && i >= 2 && words[i - 2].lowercased() == "volume")
            else { continue }
            words[i] = digits
        }
        return words.joined(separator: " ")
    }

    /// A typed request started; replies follow `replyAloud` for typed input. Typing wins over a
    /// microphone that is still open (the panel opened listening, then the user typed instead):
    /// the returned effects close it and drop what it heard.
    @discardableResult
    public mutating func typedRequestStarted() -> [Effect] {
        var effects: [Effect] = []
        switch state {
        case .pressed, .listening: effects = [.stopCapture(send: false)]
        case .speaking: effects = [.stopSpeaking]
        default: break
        }
        lastRequestWasSpoken = false
        pendingConfirmation = nil
        state = .working
        return effects
    }

    /// A fixed line as a hint, also spoken if the request was spoken and speech is allowed.
    mutating func reply(_ line: String, spokenRequest: Bool, nextState: State = .idle) -> [Effect] {
        let speaks = replyAloud != .never && spokenRequest
        state = speaks ? .speaking : nextState
        return speaks ? [.hint(line), .speak(line)] : [.hint(line)]
    }
}

extension VoiceConfirmation {
    /// From the engine's record. The summary is the card's first consequence line, which the
    /// engine writes from the preview; for irreversible steps voice never reads it (Level 3+).
    public init(record: ConfirmationRecord) {
        self.init(confirmationId: record.confirmationId, requiredGesture: record.requiredGesture,
                  summary: record.consequences.first ?? "Confirm this step?")
    }
}
