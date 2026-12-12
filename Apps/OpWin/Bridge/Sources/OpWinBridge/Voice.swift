import Foundation
import OpCore
import OpNetwork
import OpVoice
#if canImport(OpSpeechWhisper)
import OpSpeechWhisper
#endif

// Voice for the Windows shell (bridge 0.6.0), the same way the Mac's VoiceCenter works: the
// portable OpVoice.VoiceSession decides what happens on each key, click, transcript and card, and
// the shell only performs the effects (open the microphone, speak, show a hint).
//
//   op_voice_event(json)   an event in, the effects out: {"ok":true,"effects":[...],"state":"..."}
//   op_voice_audio(...)    captured samples (16 kHz mono floats preferred); returns the chunk's level.
//                          After stopCapture the shell flushes its last buffers here, then transcribes.
//   op_voice_transcribe()  turns the finished clip into text (blocking: call it off the UI thread),
//                          then feeds the transcript to the session and returns its effects
//   op_voice_models()      the catalogue's speech models and which is installed or downloading
//
// Audio stays in memory and is dropped after transcription. A spoken answer to a card goes to the
// task as gesture "voice": the run refuses it unless the card is Level 2 (voiceOrScreen), and the
// session never produces one for a Level 3 card in the first place.

/// Makes the speech-to-text engine for an installed model. Tests install a fake.
typealias SpeechFactory = @Sendable (_ model: URL, _ vad: URL?, _ name: String) -> (any SpeechToText)?

final class VoiceHost: @unchecked Sendable {
    static let shared = VoiceHost()
    static let replyAloudKey = "voiceReplyAloud"
    static let speechModelKey = "voiceSpeechModel"
    /// Slightly over the session's 30 s cap, so the cap (not the buffer) ends a clip.
    static let maxSamples = AudioClip.sampleRate * 31

    private let lock = NSLock()
    private var session = VoiceSession()
    private var capturing = false
    /// The hold ended and the clip will be sent: the shell may still flush the microphone's last
    /// buffers (op_voice_audio) until op_voice_transcribe takes the clip.
    private var draining = false
    private var heard: [Float] = []
    private var speechModelId: String?
    private var stt: (any SpeechToText)?
    private var sttModelId: String?

    var speechFactory: SpeechFactory = { model, vad, name in
        #if canImport(OpSpeechWhisper)
        return WhisperSpeechToText(modelPath: model, vadModelPath: vad, name: name)
        #else
        return nil
        #endif
    }

    /// Passes a spoken yes or no to the waiting card. Tests replace it.
    var answerTask: @Sendable (_ taskId: String, _ approve: Bool) throws -> Void = { id, approve in
        _ = try TaskRuns.shared.answer(id, approve: approve, by: .voice)
    }

    // MARK: Settings

    func load(replyAloud: String?, speechModel: String?) {
        lock.withLock {
            session = VoiceSession(replyAloud: replyAloud.flatMap(ReplyAloud.init(rawValue:)) ?? .whenSpoken)
            capturing = false
            draining = false
            heard = []
            speechModelId = speechModel.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    func settingChanged(_ key: String, _ value: String) {
        let old: (any SpeechToText)? = lock.withLock {
            switch key {
            case Self.replyAloudKey:
                session.replyAloud = ReplyAloud(rawValue: value) ?? .whenSpoken
                return nil
            case Self.speechModelKey:
                speechModelId = value.isEmpty ? nil : value
                guard sttModelId != speechModelId else { return nil }
                let previous = stt
                stt = nil
                sttModelId = nil
                return previous
            default:
                return nil
            }
        }
        if let old { Task.detached { await old.unload() } }
    }

    // MARK: Models

    static var speechModels: [ModelCatalogue.Model] {
        (ModelHost.shared.catalogue?.speechModels ?? []).filter { $0.role == "speechToText" }
    }

    /// The chosen speech model when installed, else the default, else any installed one.
    func installedSpeechModel(data: URL?) -> ModelCatalogue.Model? {
        guard let data else { return nil }
        let root = ModelHost.modelsFolder(data)
        let models = Self.speechModels
        let chosen = lock.withLock { speechModelId }
        if let m = models.first(where: { $0.id == chosen }), ModelCatalogue.isInstalled(m, in: root) { return m }
        if let d = ModelHost.shared.catalogue?.defaultSpeechModel, ModelCatalogue.isInstalled(d, in: root) { return d }
        return models.first { ModelCatalogue.isInstalled($0, in: root) }
    }

    var activeSpeechModelId: String? { lock.withLock { speechModelId } }

    // MARK: Events

    struct EffectOut: Encodable, Equatable {
        var type: String
        var listening: Bool?
        var send: Bool?
        var text: String?
        var taskId: String?
    }

    struct Handled: Encodable {
        let ok = true
        let effects: [EffectOut]
        /// idle, pressed, listening, transcribing, working or speaking
        let state: String
    }

    func handle(_ event: VoiceSession.Event) -> Handled {
        handle { $0.handle(event) }
    }

    /// Runs `first` on the session, then carries out its effects (and the events they lead to).
    func handle(_ first: (inout VoiceSession) -> [VoiceSession.Effect]) -> Handled {
        let model = installedSpeechModel(data: BridgeState.shared.dataFolder)
        return lock.withLock {
            var out: [EffectOut] = []
            var queue: [VoiceSession.Event] = []
            var pending = first(&session)
            while true {
                for effect in pending {
                    switch effect {
                    case .openPanel(let listening):
                        out.append(.init(type: "openPanel", listening: listening))
                    case .startCapture:
                        guard model != nil else {
                            queue.append(.captureRefused(VoiceWording.needsModel))
                            continue
                        }
                        capturing = true
                        draining = false
                        heard = []
                        out.append(.init(type: "startCapture"))
                    case .stopCapture(let send):
                        capturing = false
                        draining = send
                        if !send { heard = [] }
                        out.append(.init(type: "stopCapture", send: send))
                    case .submitRequest(let text):
                        out.append(.init(type: "submitRequest", text: text))
                    case .speak(let text):
                        out.append(.init(type: "speak", text: text))
                    case .stopSpeaking:
                        out.append(.init(type: "stopSpeaking"))
                    case .approve(let id):
                        out += answer(id, approve: true)
                    case .decline(let id):
                        out += answer(id, approve: false)
                    case .hint(let text):
                        out.append(.init(type: "hint", text: text))
                    case .tap:
                        out.append(.init(type: "tap"))
                    }
                }
                guard !queue.isEmpty else { break }
                pending = session.handle(queue.removeFirst())
            }
            return Handled(effects: out, state: Self.name(session.state))
        }
    }

    /// Called with the lock held: TaskRun.answer only resumes the run, it never calls back here.
    private func answer(_ id: String, approve: Bool) -> [EffectOut] {
        do {
            try answerTask(id, approve)
            return [.init(type: approve ? "approved" : "declined", taskId: id)]
        } catch TaskRunError.needsClick {
            return [.init(type: "hint", text: VoiceWording.needsClick)]
        } catch {
            return []  // answered on screen in the meantime
        }
    }

    static func name(_ state: VoiceSession.State) -> String {
        switch state {
        case .idle: "idle"
        case .pressed: "pressed"
        case .listening: "listening"
        case .transcribing: "transcribing"
        case .working: "working"
        case .speaking: "speaking"
        }
    }

    /// Keeps samples only while capturing. Returns the chunk's level (0...1) for the panel's meter.
    func append(_ samples: [Float], rate: Int, channels: Int) -> Float {
        let clip = AudioConvert.toSpeechClip(samples, rate: rate, channels: channels)
        let level = AudioConvert.level(clip.samples[...])
        lock.withLock {
            guard capturing || draining else { return }
            let room = Self.maxSamples - heard.count
            if room > 0 { heard.append(contentsOf: clip.samples.prefix(room)) }
            // Click to talk ends by itself after a pause; the shell's next tick carries out the stop.
            if capturing { _ = session.handle(.level(level)) }
        }
        return level
    }

    /// Transcribes the finished clip and feeds the result to the session.
    func transcribe(language: String = "en") -> Handled {
        let data = BridgeState.shared.dataFolder
        let taken: AudioClip? = lock.withLock {
            defer { draining = false; heard = [] }
            return draining ? AudioClip(samples: heard) : nil
        }
        guard let taken else { return handle(.transcriptionFailed) }
        guard let engine = provider(data: data) else { return handle(.captureRefused(VoiceWording.needsModel)) }
        do {
            let transcript = try blocking { try await engine.transcribe(taken, language: language) }
            return handle(.transcribed(transcript.text))
        } catch {
            return handle(.transcriptionFailed)
        }
    }

    private func provider(data: URL?) -> (any SpeechToText)? {
        guard let data, let model = installedSpeechModel(data: data), let file = model.files.first else { return nil }
        if let ready = lock.withLock({ sttModelId == model.id ? stt : nil }) { return ready }
        let root = ModelHost.modelsFolder(data)
        var vad: URL?
        if let v = ModelHost.shared.catalogue?.voiceActivityModel, let f = v.files.first, ModelCatalogue.isInstalled(v, in: root) {
            vad = root.appendingPathComponent(v.id).appendingPathComponent(f.path)
        }
        guard let made = speechFactory(root.appendingPathComponent(model.id).appendingPathComponent(file.path), vad,
                                       "whisper.cpp \(model.id)") else { return nil }
        lock.withLock {
            stt = made
            sttModelId = model.id
        }
        return made
    }

    // MARK: Shell JSON

    struct EventIn: Decodable {
        var type: String
        var ms: Int?
        /// confirmationShown, taskFinished: the run whose card or outcome this is.
        var taskId: String?
        /// taskFinished without a run (answers the panel worked out itself).
        var answer: String?
        var failed: Bool?
    }

    func handle(json: String) throws -> Handled {
        let e: EventIn
        do { e = try JSONDecoder().decode(EventIn.self, from: Data(json.utf8)) } catch {
            throw BridgeError.badInput("\(error)")
        }
        let ms = e.ms ?? 0
        switch e.type {
        case "shortcutDown": return handle(.shortcutDown(atMs: ms))
        case "shortcutUp": return handle(.shortcutUp(atMs: ms))
        case "micClicked": return handle(.micClicked(atMs: ms))
        case "tick": return handle(.tick(atMs: ms))
        case "escape": return handle(.escape)
        case "micUnavailable": return handle(.micUnavailable)
        case "speechFinished": return handle(.speechFinished)
        case "confirmationClosed": return handle(.confirmationClosed)
        case "typedRequestStarted":
            return handle { $0.typedRequestStarted() }
        case "confirmationShown":
            guard let id = e.taskId, let card = try TaskRuns.shared.run(id).waitingCard else {
                throw BridgeError.badInput("no card is waiting")
            }
            let first = card.record.consequences.first.map { " \($0)" } ?? ""
            return handle(.confirmationShown(VoiceConfirmation(
                confirmationId: id, requiredGesture: card.record.requiredGesture, summary: "\(card.toolTitle)?\(first)")))
        case "taskFinished":
            var answer = e.answer
            var failed = e.failed ?? false
            if let id = e.taskId, let outcome = try TaskRuns.shared.run(id).state.outcome {
                answer = outcome.answer ?? answer
                failed = failed || outcome.error != nil || outcome.steps.contains { $0.status == "failed" }
            }
            return handle(.taskFinished(answer: answer ?? (failed ? VoiceWording.failed : VoiceWording.done)))
        default:
            throw BridgeError.badInput("unknown voice event \(e.type)")
        }
    }
}

extension Bridge {
    public static func voiceEvent(json: String) -> String {
        do { return try Reply.json(VoiceHost.shared.handle(json: json)) } catch { return Reply.error("\(error)") }
    }

    public static func voiceAudio(_ samples: [Float], rate: Int, channels: Int) -> Float {
        guard rate > 0, channels > 0 else { return 0 }
        return VoiceHost.shared.append(samples, rate: rate, channels: channels)
    }

    public static func voiceTranscribe() -> String {
        (try? Reply.json(VoiceHost.shared.transcribe())) ?? Reply.error("encode")
    }

    struct VoiceModels: Encodable {
        let ok = true
        let models: [ModelEntry]
        /// The model speech would use now (nil: none installed, voice asks for a download).
        let active: String?
        /// The voice-activity model (downloaded with any speech model) and whether it is in place.
        let vad: String?
        let vadInstalled: Bool
        /// whisper.cpp in this build (only the Windows app links it).
        let engine: Bool
    }

    public static func voiceModels() -> String {
        BridgeState.shared.run { _ in
            let data = BridgeState.shared.dataFolder
            let root = data.map(ModelHost.modelsFolder)
            let catalogue = ModelHost.shared.catalogue
            let entries = VoiceHost.speechModels.map { m in
                ModelEntry(id: m.id, name: m.name, licence: m.licence, licenceURL: m.licenceURL,
                           source: "huggingface.co/\(m.repo) at \(m.revision.prefix(12))", bytes: m.totalBytes,
                           isDefault: m.id == catalogue?.defaultSpeechModel?.id,
                           installed: root.map { ModelCatalogue.isInstalled(m, in: $0) } ?? false,
                           bundled: false,
                           download: NetworkHost.shared.downloadStates[m.id])
            }
            let vad = catalogue?.voiceActivityModel
            #if canImport(OpSpeechWhisper)
            let engine = true
            #else
            let engine = false
            #endif
            return try Reply.json(VoiceModels(
                models: entries, active: VoiceHost.shared.installedSpeechModel(data: data)?.id, vad: vad?.id,
                vadInstalled: vad.flatMap { v in root.map { ModelCatalogue.isInstalled(v, in: $0) } } ?? false,
                engine: engine))
        }
    }
}

@_cdecl("op_voice_event")
public func op_voice_event(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.voiceEvent(json: string(json) ?? ""))
}

/// `samples`: `frames * channels` interleaved floats in -1...1.
@_cdecl("op_voice_audio")
public func op_voice_audio(_ samples: UnsafePointer<Float>?, _ frames: Int32, _ rate: Int32, _ channels: Int32) -> Float {
    guard let samples, frames > 0, channels > 0 else { return 0 }
    let buffer = Array(UnsafeBufferPointer(start: samples, count: Int(frames) * Int(channels)))
    return Bridge.voiceAudio(buffer, rate: Int(rate), channels: Int(channels))
}

@_cdecl("op_voice_transcribe")
public func op_voice_transcribe() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.voiceTranscribe())
}

@_cdecl("op_voice_models")
public func op_voice_models() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.voiceModels())
}
