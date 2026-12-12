import Foundation
import XCTest
import OpCore
import OpInference
@testable import OpWinBridge

/// Bridge 0.9.0: the Recovery Centre over the C interface's Swift API.
final class RecoveryBridgeTests: XCTestCase {
    var data = ""
    var work = ""

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-recovery-\(UUID().uuidString)").path
        data = base + "/data"
        work = base + "/work"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
    }

    override func tearDown() {
        TaskRuns.shared.providerFactory = { _ in nil }
        try? FileManager.default.removeItem(atPath: (data as NSString).deletingLastPathComponent)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// Runs "create notes.txt" through the planner and waits for it to finish.
    private func createNotes() throws -> String {
        let planner = ScriptedPlanner([#"{"calls":[{"tool":"file.createText","arguments":{"path":"notes.txt","text":"draft"}}]}"#])
        TaskRuns.shared.providerFactory = { _ in planner }
        let reply = try parse(Bridge.taskStart(json: try json(["text": "create notes.txt", "folder": work])))
        let id = try XCTUnwrap((reply["task"] as? [String: Any])?["id"] as? String)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let task = try XCTUnwrap(try parse(Bridge.taskState(id: id))["task"] as? [String: Any])
            if task["phase"] as? String == "done" { return id }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("task never finished")
        return id
    }

    func testHistoryListsTheTaskAsRestorable() throws {
        let id = try createNotes()
        let tasks = try XCTUnwrap(try parse(Bridge.recoveryTasks(query: "notes", limit: 50))["tasks"] as? [[String: Any]])
        let task = try XCTUnwrap(tasks.first { $0["id"] as? String == id })
        XCTAssertEqual(task["state"] as? String, "restorable")
        XCTAssertTrue((task["stateText"] as? String)?.hasPrefix("Restorable") == true)
        let one = try XCTUnwrap(try parse(Bridge.recoveryTask(id: id))["task"] as? [String: Any])
        XCTAssertEqual((one["steps"] as? [[String: Any]])?.first?["restorableNow"] as? Bool, true)
    }

    func testUndoAsksForRecoveryWhenEditedThenRestoreAsCopy() throws {
        let id = try createNotes()
        try Data("my edits".utf8).write(to: URL(fileURLWithPath: work + "/notes.txt"))

        let undo = try XCTUnwrap(try parse(Bridge.taskUndo(id: id, force: true))["task"] as? [String: Any])
        XCTAssertEqual(undo["needsRecovery"] as? Bool, true, "force no longer overwrites")
        XCTAssertEqual(undo["phase"] as? String, "done")
        XCTAssertEqual(try String(contentsOfFile: work + "/notes.txt", encoding: .utf8), "my edits")

        let planReply = try parse(Bridge.recoveryPlan(json: try json(["taskId": id])))
        let plan = try XCTUnwrap(planReply["plan"] as? [String: Any])
        let item = try XCTUnwrap((plan["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["status"] as? String, "changedSince")
        XCTAssertEqual(item["choices"] as? [String], ["keepCurrent", "moveToTrash"])
        let entry = try XCTUnwrap(item["entryId"] as? String)

        let restore = try parse(Bridge.recoveryRestore(json: try json(["taskId": id, "plan": plan, "choices": [entry: "moveToTrash"]])))
        let result = try XCTUnwrap(restore["result"] as? [String: Any], "\(restore)")
        XCTAssertEqual(result["text"] as? String, "Moved 1 edited file to Sevo's Trash.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: work + "/notes.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: data + "/Trash/notes.txt"))
        let state = try XCTUnwrap(try parse(Bridge.taskState(id: id))["task"] as? [String: Any])
        XCTAssertEqual(state["phase"] as? String, "undone")
    }

    func testRetentionSettingsRoundTrip() throws {
        let get = try XCTUnwrap(try parse(Bridge.recoveryRetentionGet())["retention"] as? [String: Any])
        XCTAssertEqual(get["days"] as? Int, 30)
        XCTAssertEqual(get["gigabytes"] as? Int, 10)
        XCTAssertEqual(try parse(Bridge.recoveryRetentionSet(days: 7, gigabytes: 5))["ok"] as? Bool, true)
        let again = try XCTUnwrap(try parse(Bridge.recoveryRetentionGet())["retention"] as? [String: Any])
        XCTAssertEqual(again["days"] as? Int, 7)
        XCTAssertEqual(try parse(Bridge.recoveryRetentionSet(days: 3, gigabytes: 5))["ok"] as? Bool, false)
    }

    func testForgetMakesTheTaskExpire() throws {
        let id = try createNotes()
        XCTAssertEqual(try parse(Bridge.recoveryForget(id: id))["ok"] as? Bool, true)
        let task = try XCTUnwrap(try parse(Bridge.recoveryTask(id: id))["task"] as? [String: Any])
        XCTAssertEqual(task["state"] as? String, "expired")
        XCTAssertTrue(FileManager.default.fileExists(atPath: work + "/notes.txt"))
    }
}
