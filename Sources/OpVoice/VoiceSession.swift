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
        /// Shortcut held; capture already runs so the first word isn't lost. Becomes listening
        /// after `holdThresholdMs`, or a tap (panel opens for typing) if released before.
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
        /// A clock tick while capturing, for the hold threshold and the clip cap.
        case tick(atMs: Int)
        case micUnavailable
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
    }

    public static let holdThresholdMs = 300
    public static let maxClipMs = 30_000
    /// Shorter transcripts are treated as noise ("I didn't catch that").
    public static let minRequestCharacters = 2

    public private(set) var state: State = .idle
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
        switch (event, state) {
        // Barge-in: the shortcut or the mic stops speech at once and starts listening.
        case (.shortcutDown(let t), .speaking):
            state = .pressed(atMs: t)
            return [.stopSpeaking, .openPanel(listening: true), .startCapture]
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
            state = .pressed(atMs: t)
            return [.openPanel(listening: false), .startCapture]
        case (.micClicked(let t), .idle):
            state = .listening(sinceMs: t, byClick: true)
            return [.openPanel(listening: true), .startCapture]
        // While a request runs, talking is allowed: to answer a card, or to start the next request.
        case (.shortcutDown(let t), .working):
            state = .pressed(atMs: t)
            return [.startCapture]
        case (.micClicked(let t), .working):
            state = .listening(sinceMs: t, byClick: true)
            return [.startCapture]

        case (.tick(let t), .pressed(let start)) where t - start >= Self.holdThresholdMs:
            state = .listening(sinceMs: start, byClick: false)
            return [.openPanel(listening: true)]
        case (.shortcutUp(let t), .pressed(let start)):
            if t - start >= Self.holdThresholdMs {
                state = .transcribing
                return [.stopCapture(send: true)]
            }
            // A tap: the panel stays open for typing; the short clip is dropped.
            state = .idle
            return [.stopCapture(send: false)]

        case (.shortcutUp, .listening(_, byClick: false)),
             (.micClicked, .listening(_, byClick: true)):
            state = .transcribing
            return [.stopCapture(send: true)]
        case (.tick(let t), .listening(let start, _)) where t - start >= Self.maxClipMs:
            state = .transcribing
            return [.stopCapture(send: true)]
        case (.escape, .pressed), (.escape, .listening):
            state = .idle
            return [.stopCapture(send: false)]
        case (.micUnavailable, .pressed), (.micUnavailable, .listening):
            state = .idle
            return [.stopCapture(send: false), .hint(VoiceWording.micUnavailable)]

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
        return [.submitRequest(trimmed)]
    }

    /// A typed request started; replies follow `replyAloud` for typed input.
    public mutating func typedRequestStarted() {
        lastRequestWasSpoken = false
        pendingConfirmation = nil
        state = .working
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
