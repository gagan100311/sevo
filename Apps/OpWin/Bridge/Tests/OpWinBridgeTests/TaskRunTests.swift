import Foundation
import XCTest
import OpCore
import OpInference
@testable import OpWinBridge

/// Replays planner outputs in order.
actor ScriptedPlanner: InferenceProvider {
    nonisolated let id = "scripted"
    nonisolated let capabilities = ProviderCapabilities(constrainedOutput: true, maxContextTokens: 8192, residentMemoryBytes: 0)
    var replies: [String]
    init(_ replies: [String]) { self.replies = replies }
    func generate(_ request: GenerationRequest) async throws -> JSONValue {
        guard !replies.isEmpty else { throw CancellationError() }
        return try JSONDecoder().decode(JSONValue.self, from: Data(replies.removeFirst().utf8))
    }
}

final class TaskRunTests: XCTestCase {
    var data = ""
    var work = ""

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-run-\(UUID().uuidString)").path
        data = base + "/data"
        work = base + "/work"
        try FileManager.default.createDirectory(atPath: work + "/Archive", withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: URL(fileURLWithPath: work + "/a.txt"))
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
    }

    override func tearDown() {
        TaskRuns.shared.providerFactory = { _ in nil }
        try? FileManager.default.removeItem(atPath: (data as NSString).deletingLastPathComponent)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func plan(_ replies: String...) {
        let planner = ScriptedPlanner(replies)
        TaskRuns.shared.providerFactory = { _ in planner }
    }

    private func start(_ text: String) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["text": text, "folder": work])
        let reply = try parse(Bridge.taskStart(json: String(decoding: body, as: UTF8.self)))
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        return try XCTUnwrap((reply["task"] as? [String: Any])?["id"] as? String)
    }

    /// Polls like the shell until the phase is one of `phases`.
    private func wait(_ id: String, for phases: Set<String>) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let task = try XCTUnwrap(try parse(Bridge.taskState(id: id))["task"] as? [String: Any])
            if let phase = task["phase"] as? String, phases.contains(phase) { return task }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("task \(id) never reached \(phases)")
        return [:]
    }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: work + "/" + name) }

    func testComputeRunsWithoutAModel() throws {
        let task = try wait(try start("2 + 2"), for: ["done"])
        let outcome = try XCTUnwrap(task["outcome"] as? [String: Any])
        XCTAssertEqual(outcome["answer"] as? String, "2 + 2 = 4")
        XCTAssertEqual(outcome["deterministic"] as? String, "compute")
    }

    func testNoModelSaysSo() throws {
        let task = try wait(try start("tidy this folder"), for: ["done"])
        let error = (task["outcome"] as? [String: Any])?["error"] as? String
        XCTAssertTrue(error?.contains("No model is installed") == true, "\(task)")
        let recent = try XCTUnwrap(try parse(Bridge.recent(limit: 1))["tasks"] as? [[String: Any]])
        XCTAssertEqual(recent.first?["status"] as? String, "failed")
    }

    func testRestorableStepRunsAndUndoPutsItBack() throws {
        plan(#"{"calls":[{"tool":"file.createText","arguments":{"path":"todo.txt","text":"buy milk"}}]}"#)
        let id = try start("create todo.txt with buy milk")
        let task = try wait(id, for: ["done"])
        let outcome = try XCTUnwrap(task["outcome"] as? [String: Any])
        XCTAssertEqual((outcome["steps"] as? [[String: Any]])?.map { $0["status"] as? String }, ["ran"])
        XCTAssertEqual(outcome["canUndo"] as? Bool, true)
        XCTAssertTrue(exists("todo.txt"))

        let undone = try XCTUnwrap(try parse(Bridge.taskUndo(id: id, force: false))["task"] as? [String: Any])
        XCTAssertEqual(undone["phase"] as? String, "undone")
        XCTAssertEqual(undone["undoText"] as? String, "Put back 1 change.")
        XCTAssertFalse(exists("todo.txt"))
        // Undo twice is refused.
        XCTAssertEqual(try parse(Bridge.taskUndo(id: id, force: false))["ok"] as? Bool, false)
    }

    /// A target read from a file is untrusted, so the engine asks before trashing it (Level 2).
    static let untrustedTrash = #"{"calls":[{"tool":"file.readText","arguments":{"path":"list.txt"}},{"tool":"file.trash","arguments":{"targets":{"fromStep":"s1","path":"text"}}}]}"#

    func testUntrustedTargetWaitsForConfirmationAndCancelKeepsTheFile() throws {
        try Data("a.txt".utf8).write(to: URL(fileURLWithPath: work + "/list.txt"))
        plan(Self.untrustedTrash)
        let id = try start("trash the file named in list.txt")
        let task = try wait(id, for: ["confirming", "done"])
        XCTAssertEqual(task["phase"] as? String, "confirming", "\(task)")
        let card = try XCTUnwrap(task["card"] as? [String: Any])
        XCTAssertEqual(card["tool"] as? String, "file.trash")
        XCTAssertEqual(card["riskLevel"] as? Int, 2)
        XCTAssertEqual(card["clickOnly"] as? Bool, false)
        XCTAssertEqual(card["recoveryText"] as? String, "You can undo this from the result.")
        XCTAssertEqual((card["groups"] as? [[String: Any]])?.first?["samples"] as? [String], ["a.txt"])

        let answered = try parse(Bridge.taskAnswer(id: id, json: #"{"approve":false,"by":"click"}"#))
        XCTAssertEqual(answered["ok"] as? Bool, true, "\(answered)")
        let done = try wait(id, for: ["done"])
        let steps = (done["outcome"] as? [String: Any])?["steps"] as? [[String: Any]]
        XCTAssertEqual(steps?.map { $0["status"] as? String }, ["ran", "declined"])
        XCTAssertTrue(exists("a.txt"))
    }

    func testConfirmedStepRunsAndUndoPutsItBack() throws {
        try Data("a.txt".utf8).write(to: URL(fileURLWithPath: work + "/list.txt"))
        plan(Self.untrustedTrash)
        let id = try start("trash the file named in list.txt")
        let shown = try wait(id, for: ["confirming", "done"])
        XCTAssertEqual(shown["phase"] as? String, "confirming", "\(shown)")
        // Enter counts for Level 2.
        XCTAssertEqual(try parse(Bridge.taskAnswer(id: id, json: #"{"approve":true,"by":"keypress"}"#))["ok"] as? Bool, true)
        let done = try wait(id, for: ["done"])
        XCTAssertFalse(exists("a.txt"), "\(done)")
        let undone = try XCTUnwrap(try parse(Bridge.taskUndo(id: id, force: false))["task"] as? [String: Any])
        XCTAssertEqual(undone["phase"] as? String, "undone", "\(undone)")
        XCTAssertTrue(exists("a.txt"))
    }

    func testClickOnlyCardRefusesAKeypress() throws {
        let card = RunState.Card(stepId: "s1", tool: "t", title: "T", riskLevel: 3, groups: [], consequences: [],
                                 untrustedSources: [], irreversible: true, recoveryText: "", clickOnly: true, expiresAt: "")
        XCTAssertTrue(card.clickOnly)
        // An answer with no card waiting is refused.
        plan()
        let id = try start("2 + 2")
        _ = try wait(id, for: ["done"])
        XCTAssertEqual(try parse(Bridge.taskAnswer(id: id, json: #"{"approve":true,"by":"keypress"}"#))["ok"] as? Bool, false)
        XCTAssertEqual(try parse(Bridge.taskAnswer(id: id, json: #"{"approve":true,"by":"voice"}"#))["ok"] as? Bool, false)
    }

    func testTrashGoesToTheDataFolderNotTemp() throws {
        plan(#"{"calls":[{"tool":"file.trash","arguments":{"targets":["a.txt"]}}]}"#)  // the user's own target: Level 1
        let id = try start("trash a.txt")
        var task = try wait(id, for: ["confirming", "done"])
        if task["phase"] as? String == "confirming" {
            _ = Bridge.taskAnswer(id: id, json: #"{"approve":true,"by":"click"}"#)
            task = try wait(id, for: ["done"])
        }
        XCTAssertFalse(exists("a.txt"), "\(task)")
        let trashed = try FileManager.default.contentsOfDirectory(atPath: data + "/Trash")
        XCTAssertEqual(trashed, ["a.txt"])
    }

    func testTaskFolderSetting() throws {
        XCTAssertEqual(try parse(Bridge.settingSet(key: "taskFolder", value: work))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.settingGet(key: "taskFolder"))["value"] as? String, work)
        XCTAssertEqual(try parse(Bridge.settingGet(key: "offline"))["ok"] as? Bool, false)
        // A start without a folder uses the setting.
        let reply = try parse(Bridge.taskStart(json: #"{"text":"2 + 2"}"#))
        XCTAssertEqual((reply["task"] as? [String: Any])?["folder"] as? String, work)
        _ = try wait(((reply["task"] as? [String: Any])?["id"] as? String) ?? "", for: ["done"])
    }

    func testBuiltinSkillsRouteWithoutAModel() throws {
        let skills = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills/builtin").path
        let configured = try parse(Bridge.configure(json: #"{"skills":"\#(skills)"}"#))
        XCTAssertEqual(configured["skills"] as? Int, 3, "\(configured)")
        defer { _ = Bridge.configure(json: "{}") }
        try Data().write(to: URL(fileURLWithPath: work + "/Archive/old.txt"))
        let task = try wait(try start("list files in Archive"), for: ["done"])
        let outcome = try XCTUnwrap(task["outcome"] as? [String: Any])
        XCTAssertEqual(outcome["deterministic"] as? String, "skillPattern", "\(task)")
        XCTAssertEqual((outcome["steps"] as? [[String: Any]])?.map { $0["tool"] as? String }, ["file.list"])
    }

    func testMissingFolderIsRefused() throws {
        let reply = try parse(Bridge.taskStart(json: #"{"text":"2 + 2","folder":"/no/such/folder"}"#))
        XCTAssertEqual(reply["ok"] as? Bool, false)
    }

    func testListingSkipsHiddenAndShowsAges() throws {
        try Data().write(to: URL(fileURLWithPath: work + "/.hidden"))
        try Data().write(to: URL(fileURLWithPath: work + "/desktop.ini"))
        try Data().write(to: URL(fileURLWithPath: work + "/Archive/old.txt"))
        let lines = WorkspaceListing.lines(work)
        XCTAssertEqual(lines.map { $0.components(separatedBy: " (").first! }, ["- Archive/old.txt", "- a.txt"])
        XCTAssertTrue(lines[0].hasSuffix("(last modified 0 days ago)"))
    }
}
