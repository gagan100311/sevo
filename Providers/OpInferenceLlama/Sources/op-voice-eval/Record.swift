import Foundation
import OpVoice
#if canImport(AVFoundation)
import AVFoundation
#endif

/// `op-voice-eval record --clips evals/voice/clips.v0.json --out <folder> [--from V012]`
///
/// Records a person reading the clips, for the recorded half of the set (macOS only). For each clip
/// it shows the words, records from the default microphone between two presses of Return, and saves
/// <folder>/<id>.wav (16 kHz mono 16-bit). Type `r` then Return to redo the last clip, `q` to stop.
/// The recordings stay on this Mac: they are never uploaded, and evals/voice/recorded/ is ignored by git.
func recordClips() throws {
    #if canImport(AVFoundation) && os(macOS)
    guard let clipsPath = option("--clips"), let outPath = option("--out") else {
        FileHandle.standardError.write(Data("usage: op-voice-eval record --clips F --out DIR [--from ID]\n".utf8))
        exit(2)
    }
    let set = try JSONDecoder().decode(VoiceEval.ClipSet.self, from: Data(contentsOf: URL(fileURLWithPath: clipsPath)))
    var clips = set.clips.filter { $0.say != nil && $0.gain == nil && $0.snrDb == nil }
    if let from = option("--from"), let i = clips.firstIndex(where: { $0.id == from }) { clips = Array(clips[i...]) }
    let out = URL(fileURLWithPath: outPath)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    print("\(clips.count) clips. Speak naturally, as you would to Sevo. Return starts, Return stops; r redoes, q quits.\n")
    var index = 0
    while index < clips.count {
        let clip = clips[index]
        print("[\(index + 1)/\(clips.count)] \(clip.id)  \"\(clip.say!)\"")
        print("  Return to start…", terminator: "")
        guard let start = readLine(), start != "q" else { break }
        let recorder = Recorder()
        try recorder.start()
        print("  ● recording, Return to stop…", terminator: "")
        let stop = readLine()
        let clipAudio = recorder.stop()
        try WAV.encode16(clipAudio.samples).write(to: out.appendingPathComponent("\(clip.id).wav"))
        print("  saved \(clip.id).wav (\(String(format: "%.1f", Double(clipAudio.durationMs) / 1000)) s)")
        if stop == "q" { break }
        if stop == "r" { continue }
        index += 1
    }
    print("Done. Run the eval with --audio \(outPath).")
    #else
    FileHandle.standardError.write(Data("record works on macOS only; record WAV files with any app and pass the folder as --audio\n".utf8))
    exit(2)
    #endif
}

#if canImport(AVFoundation) && os(macOS)
/// The default microphone, in memory, like the app's MicCapture.
final class Recorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 48_000

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        rate = Int(format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let chunk = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            self.lock.withLock { self.samples.append(contentsOf: chunk) }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() -> AudioClip {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return AudioConvert.toSpeechClip(lock.withLock { samples }, rate: rate, channels: 1)
    }
}
#endif
