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
