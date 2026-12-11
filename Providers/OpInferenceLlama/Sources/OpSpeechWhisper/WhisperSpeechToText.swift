import CWhisper
import Foundation
import OpInferenceLlama
import OpVoice

public enum WhisperError: Error, Equatable, CustomStringConvertible {
    case modelNotLoaded(String)
    case transcriptionFailed

    public var description: String {
        switch self {
        case .modelNotLoaded(let path): "Could not load the speech model at \(path)."
        case .transcriptionFailed: "Speech to text failed."
        }
    }
}

/// Speech to text with whisper.cpp (docs/design/m14-voice-core.md, item 2), on the same ggml as the
/// planner's llama.cpp. The model loads on the first request and unloads after `idleSeconds`
/// without one (PRD memory budget: 60 s). Silero VAD trims silence when its model is given.
public actor WhisperSpeechToText: SpeechToText {
    public nonisolated let name: String
    let modelPath: String
    let vadModelPath: String?
    let useGPU: Bool
    let idleSeconds: Double
    /// Words the decoder should expect (whisper's initial prompt). It steers spelling only.
    let vocabulary: String
    private var handle: OpaquePointer?
    private var unloadTask: Task<Void, Never>?
    private var generation = 0

    /// Terms Sevo's requests use that Whisper otherwise mishears: the voice eval heard "Emmy" for EMI
    /// and "lock" for lakh, and spelled file names out ("scan dot PDF").
    public static let defaultVocabulary =
        "Sevo requests: EMI, GST, lakh, crore, merge report.pdf, rotate scan.pdf, read pages 2 to 4, notes.txt, data.csv, bundle.zip, Downloads, Documents."
    // Never put confirm or cancel words here: a prompt can make Whisper hear them in noise.

    /// Clips shorter than this skip voice-activity trimming.
    public static let minVADMs = 2_000

    public init(modelPath: URL, vadModelPath: URL?, name: String, useGPU: Bool = true, idleSeconds: Double = 60,
                vocabulary: String = WhisperSpeechToText.defaultVocabulary) {
        self.vocabulary = vocabulary
        self.modelPath = modelPath.path
        self.vadModelPath = vadModelPath?.path
        self.name = name
        self.useGPU = useGPU
        self.idleSeconds = idleSeconds
    }

    public var isLoaded: Bool { handle != nil }

    public func transcribe(_ clip: AudioClip, language: String) async throws -> Transcript {
        let h = try loaded()
        defer { scheduleUnload() }
        let start = DispatchTime.now()
        var out = [CChar](repeating: 0, count: 8192)
        let capacity = Int32(out.count)
        let n: Int32 = clip.samples.withUnsafeBufferPointer { samples in
            let count = Int32(samples.count)
            // VAD trims short clips too eagerly: in the recorded eval a one-word "cancel" or "stop"
            // came back cut or empty. Under 2 s there is little silence to remove anyway.
            if let vad = vadModelPath, clip.durationMs >= Self.minVADMs {
                return vad.withCString { vadPath in
                    sevo_whisper_transcribe(h, samples.baseAddress, count, language, vadPath, vocabulary, 0, &out, capacity)
                }
            }
            return sevo_whisper_transcribe(h, samples.baseAddress, count, language, nil, vocabulary, 0, &out, capacity)
        }
        guard n >= 0 else { throw WhisperError.transcriptionFailed }
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
        let text = out.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return Transcript(text: text, decodeMs: ms)
    }

    public func unload() async {
        unloadTask?.cancel()
        unloadTask = nil
        free()
    }

    /// whisper.cpp's build and CPU features, for diagnostics.
    public static var systemInfo: String { String(cString: sevo_whisper_system_info()) }

    private func loaded() throws -> OpaquePointer {
        if let handle { return handle }
        // On Windows ggml's backends are separate DLLs and must be registered first (the
        // planner does the same); a no-op on the Mac.
        LlamaBackends.load()
        guard let h = sevo_whisper_load(modelPath, useGPU) else { throw WhisperError.modelNotLoaded(modelPath) }
        handle = h
        return h
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        generation += 1
        let mine = generation
        let seconds = idleSeconds
        unloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle(mine)
        }
    }

    private func unloadIfIdle(_ expected: Int) {
        guard generation == expected else { return }
        free()
    }

    private func free() {
        if let handle { sevo_whisper_free(handle) }
        handle = nil
    }

    deinit {
        if let handle { sevo_whisper_free(handle) }
    }
}
