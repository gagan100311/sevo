// op-speech-smoke <model.bin> <clip.wav> "<expected phrase, lower case>" [vad.bin]
// Loads llama.cpp's backends and whisper.cpp in one process (as the app does), transcribes the
// clip, prints the transcript and timings as JSON, and exits 1 if the phrase is missing.
import Foundation
import OpSpeechWhisper
import OpVoice

let args = CommandLine.arguments
guard args.count >= 4 else {
    FileHandle.standardError.write(Data("usage: op-speech-smoke model.bin clip.wav expected [vad.bin]\n".utf8))
    exit(2)
}
let vad = args.count > 4 ? URL(fileURLWithPath: args[4]) : nil
let stt = WhisperSpeechToText(modelPath: URL(fileURLWithPath: args[1]), vadModelPath: vad, name: "smoke", idleSeconds: 1)
let clip = try WAV.read(URL(fileURLWithPath: args[2]))
let first = try await stt.transcribe(clip, language: "en")
let second = try await stt.transcribe(clip, language: "en") // warm
try await Task.sleep(nanoseconds: 1_500_000_000)
let stillLoaded = await stt.isLoaded
let unloaded = !stillLoaded
let report: [String: Any] = [
    "transcript": first.text, "coldDecodeMs": first.decodeMs, "warmDecodeMs": second.decodeMs,
    "audioMs": clip.durationMs, "unloadedAfterIdle": unloaded, "vad": vad != nil,
    "system": WhisperSpeechToText.systemInfo,
]
let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
print(String(decoding: json, as: UTF8.self))
let ok = first.text.lowercased().contains(args[3]) && unloaded
exit(ok ? 0 : 1)
