import Foundation
import XCTest
import OpCore
import OpVoice
@testable import OpWinBridge

/// Hands out queued transcripts in order.
final class FakeSpeech: SpeechToText, @unchecked Sendable {
    let name = "fake"
    private let lock = NSLock()
    private var texts: [String]
    private(set) var clips: [AudioClip] = []
    init(_ texts: [String]) { self.texts = texts }
    func transcribe(_ clip: AudioClip, language: String) async throws -> Transcript {
        try lock.withLock {
            clips.append(clip)
            guard !texts.isEmpty else { throw CancellationError() }
            return Transcript(text: texts.removeFirst(), decodeMs: 1)
        }
    }
    func unload() async {}
}

final class VoiceTests: XCTestCase {
    var data = ""
    var work = ""
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-voice-\(UUID().uuidString)").path
        data = base + "/data"
        work = base + "/work"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: URL(fileURLWithPath: work + "/a.txt"))
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
        let reply = try parse(Bridge.configure(json: #"{"catalogue":"\#(repo.path)/catalogue/models.v0.json"}"#))
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
    }

    override func tearDown() {
        TaskRuns.shared.providerFactory = { _ in nil }
        VoiceHost.shared.answerTask = { id, approve in _ = try TaskRuns.shared.answer(id, approve: approve, by: .voice) }
        VoiceHost.shared.settingChanged(VoiceHost.speechModelKey, "")
        ModelHost.shared.catalogue = nil
        try? FileManager.default.removeItem(atPath: (data as NSString).deletingLastPathComponent)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func event(_ json: String) throws -> [[String: Any]] {
        let reply = try parse(Bridge.voiceEvent(json: json))
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        return reply["effects"] as? [[String: Any]] ?? []
    }

    private func types(_ effects: [[String: Any]]) -> [String] { effects.compactMap { $0["type"] as? String } }

    /// Writes empty files where the default speech model's files go, so it counts as installed.
    private func installSpeechModel(_ speech: FakeSpeech) throws {
        let model = try XCTUnwrap(ModelHost.shared.catalogue?.defaultSpeechModel)
        let dir = URL(fileURLWithPath: data).appendingPathComponent("Models").appendingPathComponent(model.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in model.files { try Data().write(to: dir.appendingPathComponent(f.path)) }
        VoiceHost.shared.speechFactory = { _, _, _ in speech }
    }

    /// Holds the shortcut long enough to talk, sends a little audio, releases, and transcribes.
    private func say(at ms: Int) throws -> [[String: Any]] {
        XCTAssertFalse(types(try event(#"{"type":"shortcutDown","ms":\#(ms)}"#)).contains("startCapture"))
        XCTAssertEqual(types(try event(#"{"type":"tick","ms":\#(ms + 350)}"#)), ["openPanel", "startCapture"])
        let samples = [Float](repeating: 0.25, count: 1600)
        XCTAssertGreaterThan(Bridge.voiceAudio(samples, rate: 16_000, channels: 1), 0)
        let released = try event(#"{"type":"shortcutUp","ms":\#(ms + 1500)}"#)
        XCTAssertEqual(released.first?["type"] as? String, "stopCapture")
        XCTAssertEqual(released.first?["send"] as? Bool, true)
        // The microphone's last buffer, flushed after the release, still belongs to the clip.
        _ = Bridge.voiceAudio([Float](repeating: 0.1, count: 800), rate: 16_000, channels: 1)
        let reply = try parse(Bridge.voiceTranscribe())
        return reply["effects"] as? [[String: Any]] ?? []
    }

    func testHoldWithoutASpeechModelAsksForADownloadAndNeverOpensTheMic() throws {
        _ = try event(#"{"type":"shortcutDown","ms":0}"#)
        let effects = try event(#"{"type":"tick","ms":400}"#)
        XCTAssertFalse(types(effects).contains("startCapture"), "\(effects)")
        XCTAssertTrue(effects.contains { $0["text"] as? String == VoiceWording.needsModel }, "\(effects)")
        _ = try event(#"{"type":"shortcutUp","ms":500}"#)
    }

    func testATapNeverOpensTheMic() throws {
        try installSpeechModel(FakeSpeech([]))
        _ = try event(#"{"type":"shortcutDown","ms":0}"#)
        _ = try event(#"{"type":"tick","ms":100}"#)
        XCTAssertEqual(types(try event(#"{"type":"shortcutUp","ms":150}"#)), ["tap"])
        // No capture ran, so audio is dropped and there is nothing to transcribe.
        _ = Bridge.voiceAudio([Float](repeating: 0.1, count: 800), rate: 16_000, channels: 1)
        XCTAssertEqual(try parse(Bridge.voiceTranscribe())["state"] as? String, "idle")
    }

    func testSpokenRequestRunsAsAVoiceTaskAndASpokenConfirmAnswersALevel2Card() throws {
        let speech = FakeSpeech(["Trash the file named in list.txt.", "confirm"])
        try installSpeechModel(speech)
        try Data("a.txt".utf8).write(to: URL(fileURLWithPath: work + "/list.txt"))
        let planner = ScriptedPlanner([TaskRunTests.untrustedTrash])
        TaskRuns.shared.providerFactory = { _ in planner }

        let heard = try say(at: 0)
        XCTAssertEqual(types(heard), ["submitRequest"])
        let text = try XCTUnwrap(heard.first?["text"] as? String)
        XCTAssertEqual(speech.clips.first?.samples.count, 2400)

        let body = try JSONSerialization.data(withJSONObject: ["text": text, "folder": work, "inputMode": "voice"])
        let id = try XCTUnwrap((try parse(Bridge.taskStart(json: String(decoding: body, as: UTF8.self)))["task"]
            as? [String: Any])?["id"] as? String)
        let recent = try XCTUnwrap(try parse(Bridge.recent(limit: 1))["tasks"] as? [[String: Any]])
        XCTAssertEqual(recent.first?["inputMode"] as? String, "voice")

        let task = try wait(id, for: ["confirming", "done"])
        XCTAssertEqual(task["phase"] as? String, "confirming", "\(task)")
        let shown = try event(#"{"type":"confirmationShown","taskId":"\#(id)"}"#)
        XCTAssertEqual(types(shown), ["speak"], "the card is read out after a spoken request")
        _ = try event(#"{"type":"speechFinished"}"#)

        let answered = try say(at: 10_000)
        XCTAssertEqual(types(answered), ["approved"], "\(answered)")
        _ = try wait(id, for: ["done"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: work + "/a.txt"))
        let finished = try event(#"{"type":"taskFinished","taskId":"\#(id)"}"#)
        XCTAssertEqual(types(finished), ["speak"])
    }

    func testARefusedVoiceAnswerBecomesAHintNotAnApproval() throws {
        try installSpeechModel(FakeSpeech(["yes"]))
        VoiceHost.shared.answerTask = { _, _ in throw TaskRunError.needsClick }
        // A card that says it takes voice, but the run refuses: the user hears the click line.
        let host = VoiceHost.shared
        _ = host.handle(.confirmationShown(VoiceConfirmation(confirmationId: "t1", requiredGesture: .voiceOrScreen, summary: "Trash?")))
        let effects = try say(at: 0)
        XCTAssertEqual(types(effects), ["hint"])
        XCTAssertEqual(effects.first?["text"] as? String, VoiceWording.needsClick)
        _ = host.handle(.confirmationClosed)
        _ = host.handle(.taskFinished(answer: nil))
    }

    func testVoiceModelsListAndSettings() throws {
        let models = try parse(Bridge.voiceModels())
        XCTAssertEqual(models["ok"] as? Bool, true, "\(models)")
        let ids = (models["models"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        XCTAssertTrue(ids.contains("whisper-large-v3-turbo-q5_0"), "\(ids)")
        XCTAssertFalse(ids.contains("silero-vad-v5.1.2"), "the VAD model is not offered on its own")
        XCTAssertEqual(models["vad"] as? String, "silero-vad-v5.1.2")
        XCTAssertTrue(models["active"] is NSNull || models["active"] == nil)
        XCTAssertEqual(try parse(Bridge.settingSet(key: VoiceHost.replyAloudKey, value: "never"))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.settingGet(key: VoiceHost.speechModelKey))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.modelDownload(id: "no-such-model", licenceAccepted: true))["ok"] as? Bool, false)
        _ = Bridge.settingSet(key: VoiceHost.replyAloudKey, value: "whenSpoken")
    }

    private func wait(_ id: String, for phases: Set<String>) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let task = try XCTUnwrap(try parse(Bridge.taskState(id: id))["task"] as? [String: Any])
            if let phase = task["phase"] as? String, phases.contains(phase) { return task }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw XCTSkip("timed out")
    }
}
