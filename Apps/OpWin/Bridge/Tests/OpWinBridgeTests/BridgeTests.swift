import Foundation
import XCTest
@testable import OpWinBridge

final class BridgeTests: XCTestCase {
    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func tempFolder() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("opwin-\(UUID().uuidString)").path
    }

    func testInfo() throws {
        let reply = try parse(Bridge.info())
        XCTAssertEqual(reply["ok"] as? Bool, true)
        let info = try XCTUnwrap(reply["info"] as? [String: Any])
        XCTAssertEqual(info["bridge"] as? String, bridgeVersion)
        XCTAssertEqual(info["storage"] as? String, "sqlite")
        XCTAssertEqual(info["storeSchemaVersion"] as? Int, 2)
        XCTAssertTrue((info["sqliteVersion"] as? String)?.hasPrefix("3.") == true, "\(info)")
    }

    func testOpenCreatesTheSharedStore() throws {
        let folder = tempFolder()
        let reply = try parse(Bridge.open(directory: folder))
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        XCTAssertEqual((reply["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }, "op.sqlite")
        XCTAssertEqual(reply["schemaVersion"] as? Int, 2)
        XCTAssertEqual(reply["importedTasks"] as? Int, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/op.sqlite"))
    }

    func testTasksSurviveReopen() throws {
        let folder = tempFolder()
        _ = Bridge.open(directory: folder)
        _ = Bridge.submit(text: "keep me", now: Date(timeIntervalSince1970: 50))
        _ = Bridge.open(directory: tempFolder())  // another store in between
        XCTAssertEqual((try parse(Bridge.recent(limit: 10))["tasks"] as? [Any])?.count, 0)
        _ = Bridge.open(directory: folder)
        let tasks = try XCTUnwrap(try parse(Bridge.recent(limit: 10))["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks.map { $0["input"] as? String }, ["keep me"])
    }

    func testOldTaskLogIsImportedOnce() throws {
        let folder = tempFolder()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let log = """
        {"createdAt":100,"id":"old-1","input":"first old","inputMode":"text","status":"received","updatedAt":100}
        {"createdAt":200,"id":"old-2","input":"second old","inputMode":"text","status":"succeeded","updatedAt":250}
        {"createdAt":300,"id":"torn
        """
        try Data(log.utf8).write(to: URL(fileURLWithPath: folder + "/tasks.jsonl"))

        let reply = try parse(Bridge.open(directory: folder))
        XCTAssertEqual(reply["importedTasks"] as? Int, 2, "\(reply)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/tasks.jsonl"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/tasks.jsonl.imported"))

        let tasks = try XCTUnwrap(try parse(Bridge.recent(limit: 10))["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks.map { $0["id"] as? String }, ["old-2", "old-1"])
        XCTAssertEqual(tasks.first?["status"] as? String, "succeeded")
        XCTAssertEqual(tasks.first?["updatedAt"] as? Double, 250)

        // Reopening does not import again.
        XCTAssertEqual(try parse(Bridge.open(directory: folder))["importedTasks"] as? Int, 0)
        XCTAssertEqual((try parse(Bridge.recent(limit: 10))["tasks"] as? [Any])?.count, 2)
    }

    func testInterruptedImportDoesNotDuplicate() throws {
        // As if the app stopped after copying the tasks but before renaming the log.
        let folder = tempFolder()
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let line = #"{"createdAt":100,"id":"old-1","input":"old","inputMode":"text","status":"received","updatedAt":100}"#
        let url = URL(fileURLWithPath: folder + "/tasks.jsonl")
        try Data((line + "\n").utf8).write(to: url)
        _ = Bridge.open(directory: folder)
        try Data((line + "\n").utf8).write(to: url)
        let reply = try parse(Bridge.open(directory: folder))
        XCTAssertEqual(reply["importedTasks"] as? Int, 0)
        XCTAssertEqual((try parse(Bridge.recent(limit: 10))["tasks"] as? [Any])?.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/tasks.jsonl.imported"))
    }

    func testSubmitAndRecentNewestFirst() throws {
        XCTAssertEqual(try parse(Bridge.open(directory: tempFolder()))["ok"] as? Bool, true)
        _ = Bridge.submit(text: "first", now: Date(timeIntervalSince1970: 100))
        _ = Bridge.submit(text: "  second \n", now: Date(timeIntervalSince1970: 200))
        let reply = try parse(Bridge.recent(limit: 10))
        let tasks = try XCTUnwrap(reply["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks.map { $0["input"] as? String }, ["second", "first"])
        XCTAssertEqual(tasks.first?["status"] as? String, "received")
        XCTAssertEqual((try parse(Bridge.recent(limit: 1))["tasks"] as? [Any])?.count, 1)
    }

    func testEmptyRequestIsRejected() throws {
        _ = Bridge.open(directory: tempFolder())
        let reply = try parse(Bridge.submit(text: "   "))
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertNotNil(reply["error"] as? String)
    }

    func testDecideUsesTheSafetyEngine() throws {
        let tool = """
        {"contractVersion":"0","id":"file.deletePermanent","version":"0.1.0","title":"Delete permanently",
         "category":"files","effect":"delete","destructive":true,
         "recovery":{"class":"irreversible","mechanism":"none"},"input":{"type":"object"},
         "argumentRoles":{"targets":"control"},"supportsDryRun":false,"editions":["windows"],"permissions":["fileWrite"]}
        """
        let step = """
        {"stepId":"1","taskId":"t","tool":"file.deletePermanent","toolVersion":"0.1.0",
         "arguments":{"targets":{"value":"C:\\\\Users\\\\Public\\\\report.docx","origins":["user"]}},
         "addedBy":["user"],"dependsOn":[]}
        """
        let reply = try parse(Bridge.decide(stepJSON: step, toolJSON: tool))
        let decision = try XCTUnwrap(reply["decision"] as? [String: Any], "\(reply)")
        XCTAssertEqual(decision["action"] as? String, "confirmOnScreen")
        XCTAssertEqual(decision["riskLevel"] as? Int, 3)
    }

    func testDecideRejectsMalformedInput() throws {
        let reply = try parse(Bridge.decide(stepJSON: "{}", toolJSON: "{}"))
        XCTAssertEqual(reply["ok"] as? Bool, false)
    }

    func testCStringRoundTrip() {
        let pointer = op_bridge_info()
        XCTAssertTrue(String(cString: pointer).contains(#""ok":true"#))
        op_string_free(pointer)
    }
}
