import AVFoundation
import AppKit
import Foundation
import OpAgent
import OpNetwork
import OpSpeechWhisper
import OpVoice
import SwiftUI

/// Voice on the Mac (M14, docs/design/m14-voice-core.md). The behaviour lives in OpVoice's
/// VoiceSession; this class feeds it the shortcut, the mic button, task events and transcripts,
/// and carries out what it returns: open the microphone, transcribe with whisper.cpp, speak with
/// the system voice, answer a Level 2 card. Audio stays in memory and is dropped once transcribed.
@MainActor
final class VoiceCenter: ObservableObject {
    static let shared = VoiceCenter()
    static let replyAloudKey = "voiceReplyAloud"
    static let speechModelKey = "voiceSpeechModel"
    static let speakerKey = "voiceSpeaker"
    static let speedKey = "voiceSpeed"

    @Published var replyAloud: ReplyAloud = .whenSpoken {
        didSet { session.replyAloud = replyAloud; save(Self.replyAloudKey, replyAloud.rawValue) }
    }
    /// The catalogue id of the speech-to-text model in use.
    @Published var speechModelId: String = "" {
        didSet {
            save(Self.speechModelKey, speechModelId)
            if oldValue != speechModelId, let stt { Task { await stt.unload() }; self.stt = nil }
        }
    }
    /// The system voice that reads replies ("" = the best installed English voice, see SystemVoice).
    @Published var speakerId: String = "" {
        didSet { speaker.voiceId = speakerId; save(Self.speakerKey, speakerId) }
    }
    /// Reading speed, as a multiple of the system's normal rate.
    @Published var speed: Double = SystemVoice.defaultSpeed {
        didSet { speaker.speed = speed; save(Self.speedKey, String(speed)) }
    }
    @Published private(set) var listening = false
    @Published private(set) var lastDecodeMs: Int?

    private var session = VoiceSession()
    private let capture = MicCapture()
    private let speaker = SystemVoice()
    private var stt: WhisperSpeechToText?
    private var ticker: Timer?
    private var panelWasVisible = false
    private var pressStoppedSpeech = false

    private var nowMs: Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }
    private var panel: QuickPanelController { .shared }

    func start() {
        speaker.onFinish = { [weak self] in
            guard let self else { return }
            self.send(.speechFinished)
            // A spoken request whose card was just read out: listen for "yes" or "no" straight
            // away (it stops after a pause), instead of waiting for another press.
            if let card = self.session.pendingConfirmation, card.acceptsVoice, self.session.lastRequestWasSpoken,
               TaskCenter.shared.current?.card != nil {
                self.micClicked()
            }
        }
        capture.onLevel = { [weak self] level in
            self?.panel.setVoiceLevel(level)
            self?.send(.level(level))  // click to talk ends by itself after a pause
        }
        guard let store = AppModel.shared.store else { return }
        Task {
            if let raw = try? await store.setting(Self.replyAloudKey), let value = ReplyAloud(rawValue: raw) { replyAloud = value }
            if let id = try? await store.setting(Self.speechModelKey), !id.isEmpty { speechModelId = id }
            if let id = try? await store.setting(Self.speakerKey) { speakerId = id }
            if let raw = try? await store.setting(Self.speedKey), let value = Double(raw) { speed = value }
            if speechModelId.isEmpty, let id = NetworkCenter.shared.catalogue?.defaultSpeechModel?.id { speechModelId = id }
        }
    }

    // MARK: Inputs

    func shortcutDown() {
        panelWasVisible = panel.isVisible
        pressStoppedSpeech = session.state == .speaking
        send(.shortcutDown(atMs: nowMs))
        startTicker()
    }

    func shortcutUp() { send(.shortcutUp(atMs: nowMs)) }

    /// Settings > Voice: reads a sample line with the chosen voice and speed.
    func preview() { speaker.speak("Done. I merged 3 PDFs into combined.pdf in Documents.") }

    func micClicked() {
        send(.micClicked(atMs: nowMs))
        startTicker()
    }

    /// Escape in the panel. True when voice used it (stopped listening or speaking).
    func escape() -> Bool {
        switch session.state {
        case .pressed, .listening, .speaking:
            send(.escape)
            return true
        default:
            return false
        }
    }

    /// A request was queued behind a running task. Said aloud when it was spoken.
    func queued(spoken: Bool) {
        if spoken, replyAloud != .never { speaker.speak(VoiceWording.queued) }
    }

    func typedRequestStarted() {
        for effect in session.typedRequestStarted() { perform(effect) }
        listening = false
        stopTicker()
    }

    func cardShown(_ card: ConfirmationCard) {
        let first = card.record.consequences.first.map { " \($0)" } ?? ""
        send(.confirmationShown(VoiceConfirmation(
            confirmationId: card.record.confirmationId, requiredGesture: card.record.requiredGesture,
            summary: "\(card.toolTitle)?\(first)")))
    }

    func cardClosed() { send(.confirmationClosed) }

    /// A request finished. `answer` is what the panel or task window shows.
    func finished(answer: String?, failed: Bool = false) {
        send(.taskFinished(answer: answer ?? (failed ? VoiceWording.failed : VoiceWording.done)))
    }

    // MARK: Session

    private func send(_ event: VoiceSession.Event) {
        for effect in session.handle(event) { perform(effect) }
        listening = { if case .listening = session.state { return true }; return false }()
        if !isCapturingOrPressed { stopTicker() }
    }

    private var isCapturingOrPressed: Bool {
        switch session.state {
        case .pressed, .listening: true
        default: false
        }
    }

    private func perform(_ effect: VoiceSession.Effect) {
        switch effect {
        case .openPanel(let listening):
            if !panel.isVisible { panel.show(trigger: .hotKey) }
            panel.setListening(listening)
        case .startCapture:
            startCapture()
        case .stopCapture(let send):
            let clip = capture.stop()
            panel.setListening(false)
            if send { transcribe(clip) }
        case .submitRequest(let text):
            panel.submitSpoken(text)
        case .speak(let text):
            speaker.speak(text)
        case .stopSpeaking:
            speaker.stop()
        case .approve(let id):
            TaskCenter.shared.answerByVoice(confirmationId: id, approve: true)
        case .decline(let id):
            TaskCenter.shared.answerByVoice(confirmationId: id, approve: false)
        case .hint(let line):
            if !panel.waitingForTask { panel.setWorking(false) }
            panel.showVoiceHint(line)
        case .tap:
            // As before voice: a tap toggles the panel. A tap that only stopped speech leaves it.
            if panelWasVisible && !pressStoppedSpeech {
                panel.hide()
            } else if !panelWasVisible && AppModel.shared.defaultInputMode == "voice" {
                micClicked()  // Settings > Default input: Voice. The panel opens listening.
            }
        }
    }

    private func startCapture() {
        guard installedSpeechModel() != nil else {
            send(.captureRefused(VoiceWording.needsModel))
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            do { try capture.start() } catch { send(.micUnavailable) }
        case .notDetermined:
            send(.captureRefused(VoiceWording.allowMic))
            // The macOS prompt takes focus; keep the panel up so the hint and mic stay there.
            panel.holdOpen = true
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    QuickPanelController.shared.holdOpen = false
                    QuickPanelController.shared.refocus()
                    // Allowed: start listening now rather than asking for another click.
                    if granted, QuickPanelController.shared.isVisible { VoiceCenter.shared.micClicked() }
                }
            }
        default:
            send(.micUnavailable)
        }
    }

    private func transcribe(_ clip: AudioClip) {
        guard let provider = provider() else { send(.transcriptionFailed); return }
        // Speech ended: show that Sevo is working while it transcribes (the task or answer that
        // follows keeps or clears it).
        panel.setWorking(true)
        Task {
            do {
                let transcript = try await provider.transcribe(clip, language: "en")
                lastDecodeMs = transcript.decodeMs
                send(.transcribed(transcript.text))
            } catch {
                panel.setWorking(false)
                send(.transcriptionFailed)
            }
        }
    }

    // MARK: Models

    func installedSpeechModel() -> ModelCatalogue.Model? {
        let center = NetworkCenter.shared
        let speech = center.catalogue?.speechModels ?? []
        if let chosen = speech.first(where: { $0.id == speechModelId }), center.isInstalled(chosen) { return chosen }
        return speech.first { $0.role == "speechToText" && center.isInstalled($0) }
    }

    private func provider() -> WhisperSpeechToText? {
        if let stt { return stt }
        guard let model = installedSpeechModel(), let file = model.files.first else { return nil }
        let center = NetworkCenter.shared
        let dir = NetworkCenter.modelsDirectory
        var vad: URL?
        if let v = center.catalogue?.voiceActivityModel, center.isInstalled(v), let f = v.files.first {
            vad = dir.appendingPathComponent(v.id).appendingPathComponent(f.path)
        }
        let made = WhisperSpeechToText(modelPath: dir.appendingPathComponent(model.id).appendingPathComponent(file.path),
                                       vadModelPath: vad, name: "whisper.cpp \(model.id)")
        stt = made
        return made
    }

    /// Downloads the chosen speech model and the VAD model (after the licence was accepted).
    func download(_ model: ModelCatalogue.Model) {
        let center = NetworkCenter.shared
        center.download(model)
        if let vad = center.catalogue?.voiceActivityModel, !center.isInstalled(vad) { center.download(vad) }
        speechModelId = model.id
    }

    // MARK: Plumbing

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.send(.tick(atMs: self.nowMs))
            }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func save(_ key: String, _ value: String) {
        guard let store = AppModel.shared.store else { return }
        Task { try? await store.setSetting(key, value) }
    }
}

/// Microphone capture with AVAudioEngine, kept in memory only. Converts to 16 kHz mono on stop.
final class MicCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 48_000
    private var running = false
    var onLevel: (@MainActor (Float) -> Void)?

    enum CaptureError: Error { case noInput }

    func start() throws {
        // A second start while running would install a second tap, which AVAudioEngine refuses
        // with an exception: drop the old capture first.
        if running { _ = stop() }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw CaptureError.noInput }
        rate = Int(format.sampleRate)
        lock.withLock { samples.removeAll(keepingCapacity: true) }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            let chunk = Array(UnsafeBufferPointer(start: data[0], count: frames))
            self.lock.withLock { self.samples.append(contentsOf: chunk) }
            let level = AudioConvert.level(chunk[...])
            if let onLevel = self.onLevel { Task { @MainActor in onLevel(level) } }
        }
        engine.prepare()
        try engine.start()
        running = true
    }

    /// Stops the microphone and returns what was heard (empty if it never started).
    func stop() -> AudioClip {
        guard running else { return AudioClip(samples: []) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        let heard = lock.withLock { () -> [Float] in
            let s = samples
            samples.removeAll()
            return s
        }
        return AudioConvert.toSpeechClip(heard, rate: rate, channels: 1)
    }
}

/// The system voice (AVSpeechSynthesizer). Runs on the device; no voice files ship with Sevo.
/// Unless the user picks one in Settings, it reads with the best English voice installed:
/// Premium, then Enhanced, then the basic ones, a female voice first (Gagan's choice, 2026-12-12),
/// then one for the user's own region. Premium and Enhanced voices are free downloads in System
/// Settings > Accessibility > Spoken Content > System voice > Manage Voices.
@MainActor
final class SystemVoice: NSObject, AVSpeechSynthesizerDelegate {
    static let defaultSpeed = 1.1
    private let synthesizer = AVSpeechSynthesizer()
    var onFinish: (() -> Void)?
    /// An AVSpeechSynthesisVoice identifier, or "" for the automatic choice.
    var voiceId = ""
    var speed = SystemVoice.defaultSpeed

    /// The English voices installed on this Mac, best first.
    static func englishVoices() -> [AVSpeechSynthesisVoice] {
        let region = Locale.current.region?.identifier ?? ""
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            let quality = switch v.quality { case .premium: 300; case .enhanced: 200; default: 100 }
            // Novelty voices (Bells, Bubbles, Zarvox and the like) sound like effects, not a reader.
            let novelty = v.voiceTraits.contains(.isNoveltyVoice) ? -1_000 : 0
            return quality + novelty + (v.gender == .female ? 20 : 0) + (v.language.hasSuffix("-" + region) ? 5 : 0)
                + (v.language == "en-US" || v.language == "en-GB" ? 1 : 0)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isPersonalVoice) }
            .sorted { (score($0), $1.name) > (score($1), $0.name) }
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let quality = switch v.quality { case .premium: " (Premium)"; case .enhanced: " (Enhanced)"; default: "" }
        return "\(v.name)\(quality), \(v.language)"
    }

    private func chosenVoice() -> AVSpeechSynthesisVoice? {
        if !voiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voiceId) { return v }
        return Self.englishVoices().first
    }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = chosenVoice() ?? AVSpeechSynthesisVoice(language: "en")
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed))
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onFinish?() }
    }
}

struct VoiceSection: View {
    @ObservedObject var voice: VoiceCenter
    @ObservedObject var center: NetworkCenter
    @State private var pending: ModelCatalogue.Model?

    var body: some View {
        Section("Voice") {
            LabeledContent("Talk", value: "Hold Option+Space, or click the mic in the Quick Panel")
            Picker("Reply aloud", selection: $voice.replyAloud) {
                Text("When I spoke").tag(ReplyAloud.whenSpoken)
                Text("Always").tag(ReplyAloud.always)
                Text("Never").tag(ReplyAloud.never)
            }
            ForEach((center.catalogue?.speechModels ?? []).filter { $0.role == "speechToText" }) { model in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.name + (model.isDefault == true ? " (default)" : ""))
                        Spacer()
                        Text(String(format: "%.0f MB", Double(model.totalBytes) / 1e6)).foregroundStyle(.secondary)
                        if center.isInstalled(model) && center.downloads[model.id]?.running != true {
                            if voice.speechModelId == model.id {
                                Text("In use").foregroundStyle(.secondary)
                            } else {
                                Button("Use") { voice.speechModelId = model.id }
                            }
                        } else {
                            Button("Download…") { pending = model }
                                .disabled(center.downloads[model.id]?.running == true || center.offline)
                        }
                    }
                    if let state = center.downloads[model.id] {
                        ProgressView(value: state.fraction)
                        Text(state.text).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("Reading voice", selection: $voice.speakerId) {
                Text("Automatic (best installed)").tag("")
                ForEach(SystemVoice.englishVoices(), id: \.identifier) { v in
                    Text(SystemVoice.label(v)).tag(v.identifier)
                }
            }
            HStack {
                Text("Reading speed")
                Slider(value: $voice.speed, in: 0.8...1.5, step: 0.05)
                Text(String(format: "%.2f×", voice.speed)).monospacedDigit().foregroundStyle(.secondary)
                Button("Preview") { voice.preview() }
            }
            Text("More natural voices are free in System Settings > Accessibility > Spoken Content > System voice > Manage Voices. Pick one marked Premium or Enhanced.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Privacy", value: "Speech is turned into text on this Mac. Audio is never saved or sent.")
            LabeledContent("Confirmations", value: "A spoken yes works only for steps you can undo. Others need a click.")
            if let ms = voice.lastDecodeMs { LabeledContent("Last transcription", value: "\(ms) ms") }
        }
        .alert(item: $pending) { model in
            Alert(
                title: Text("Download \(model.name)?"),
                message: Text("Licence: \(model.licence) (\(model.licenceURL))\nSource: huggingface.co/\(model.repo) at \(model.revision.prefix(12))\nSize: \(String(format: "%.0f MB", Double(model.totalBytes) / 1e6)), plus a 1 MB model that skips silence (Silero VAD, MIT). Every file is checked against its SHA-256 before use, and each request appears in Network Activity."),
                primaryButton: .default(Text("Accept licence and download")) { voice.download(model) },
                secondaryButton: .cancel())
        }
    }
}
