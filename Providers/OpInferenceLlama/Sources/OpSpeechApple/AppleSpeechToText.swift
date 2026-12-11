// Apple's on-device speech-to-text (Speech framework, SpeechAnalyzer + SpeechTranscriber, macOS 26)
// behind the same SpeechToText interface as whisper.cpp: the Mac challenger of design decision 5.
// It is measured with the voice eval (op-voice-eval --engine apple) and is not used by the app yet;
// whether it ships, and how, is the owner's call after the eval.
//
// Network: SpeechTranscriber's language model is a system asset that macOS downloads from Apple
// (AssetInventory). That download is outside Sevo's NetworkGate, so this provider never starts it on
// its own: it transcribes only when the asset is already installed, unless the caller passes
// allowAssetDownload (the eval runner does, only when asked to with --allow-asset-download).
#if canImport(Speech) && os(macOS)
import AVFoundation
import Foundation
import OpVoice
import Speech

public enum AppleSpeechError: Error, Equatable, CustomStringConvertible {
    case unsupportedLanguage(String)
    case assetNotInstalled(String)
    case noAudioFormat
    case conversionFailed

    public var description: String {
        switch self {
        case .unsupportedLanguage(let l): "SpeechTranscriber does not support \(l) on this Mac."
        case .assetNotInstalled(let l): "The speech model for \(l) is not installed (macOS downloads it from Apple; Sevo does not start that)."
        case .noAudioFormat: "SpeechAnalyzer offered no audio format."
        case .conversionFailed: "Could not convert the clip to SpeechAnalyzer's audio format."
        }
    }
}

public actor AppleSpeechToText: SpeechToText {
    public nonisolated let name = "SpeechAnalyzer (Apple, on-device)"
    private let allowAssetDownload: Bool

    public init(allowAssetDownload: Bool = false) {
        self.allowAssetDownload = allowAssetDownload
    }

    /// installed, supported (not downloaded), downloading, unsupported, or unsupported-language.
    public static func assetStatus(language: String) async -> String {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            return "unsupported-language"
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        return "\(await AssetInventory.status(forModules: [transcriber]))"
    }

    public func transcribe(_ clip: AudioClip, language: String) async throws -> Transcript {
        let started = Date()
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw AppleSpeechError.unsupportedLanguage(language)
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            guard allowAssetDownload else { throw AppleSpeechError.assetNotInstalled(locale.identifier) }
            // A process must reserve a locale before it may ask for its asset ("not subscribed to
            // transcription.en" otherwise, seen in CI).
            _ = try await AssetInventory.reserve(locale: locale)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw AppleSpeechError.noAudioFormat
        }
        let buffer = try Self.buffer(clip, as: format)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collected = Task { () throws -> String in
            var text = ""
            for try await result in transcriber.results { text += String(result.text.characters) }
            return text
        }
        let (inputs, builder) = AsyncStream.makeStream(of: AnalyzerInput.self)
        builder.yield(AnalyzerInput(buffer: buffer))
        builder.finish()
        if let last = try await analyzer.analyzeSequence(inputs) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let text = try await collected.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return Transcript(text: text, decodeMs: Int(Date().timeIntervalSince(started) * 1000))
    }

    /// Nothing is held between clips: the system service keeps (or drops) its own model.
    public func unload() async {}

    /// The 16 kHz mono clip as one PCM buffer in `format`.
    static func buffer(_ clip: AudioClip, as format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioClip.sampleRate), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(max(1, clip.samples.count))) else {
            throw AppleSpeechError.conversionFailed
        }
        input.frameLength = AVAudioFrameCount(clip.samples.count)
        clip.samples.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress { input.floatChannelData![0].update(from: base, count: samples.count) }
        }
        if format == source { return input }
        guard let converter = AVAudioConverter(from: source, to: format) else { throw AppleSpeechError.conversionFailed }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * format.sampleRate / source.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw AppleSpeechError.conversionFailed }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { throw AppleSpeechError.conversionFailed }
        return output
    }
}
#endif
