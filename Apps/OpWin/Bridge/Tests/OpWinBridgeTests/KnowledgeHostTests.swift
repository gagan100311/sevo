import Foundation
import XCTest
@testable import OpWinBridge

final class KnowledgeHostTests: XCTestCase {
    var data = ""
    var work = ""
    var notes = ""

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-knowledge-\(UUID().uuidString)").path
        data = base + "/data"
        work = base + "/work"
        notes = base + "/notes"
        for d in [work, notes] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try Data("Lease terms\nThe lease renews on 1 March 2027 unless either side gives notice.\n".utf8)
            .write(to: URL(fileURLWithPath: notes + "/lease.txt"))
        // Temp is under AppData on Windows, which knowledge refuses to index; use a home elsewhere.
        KnowledgeHost.home = base + "/no-such-home"
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
    }

    override func tearDown() {
        KnowledgeHost.home = NSHomeDirectory()
        TaskRuns.shared.providerFactory = { _ in nil }
        try? FileManager.default.removeItem(atPath: (data as NSString).deletingLastPathComponent)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func indexNotes() throws {
        XCTAssertEqual(try parse(Bridge.knowledgeAdd(path: notes))["ok"] as? Bool, true)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let folders = try parse(Bridge.knowledgeState())["folders"] as? [[String: Any]]
            if let f = folders?.first, (f["fileCount"] as? Int ?? 0) > 0, f["lastScan"] != nil { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("notes never indexed")
    }

    func testStateStartsEmptyThenAddedFolderIsIndexed() throws {
        let empty = try parse(Bridge.knowledgeState())
        XCTAssertEqual(empty["ok"] as? Bool, true)
        XCTAssertEqual((empty["folders"] as? [Any])?.count, 0)
        XCTAssertEqual(empty["activity"] as? String, "idle")
        try indexNotes()
        // A folder inside an indexed one is refused.
        try FileManager.default.createDirectory(atPath: notes + "/sub", withIntermediateDirectories: true)
        XCTAssertEqual(try parse(Bridge.knowledgeAdd(path: notes + "/sub"))["ok"] as? Bool, false)
        XCTAssertEqual(try parse(Bridge.knowledgeChanged(json: #"["\#(notes)/lease.txt"]"#))["noted"] as? Int, 1)
        XCTAssertEqual(try parse(Bridge.knowledgePause(path: notes, paused: true))["ok"] as? Bool, true)
        XCTAssertEqual((try parse(Bridge.knowledgeState())["folders"] as? [[String: Any]])?.first?["state"] as? String, "paused")
        XCTAssertEqual(try parse(Bridge.knowledgePauseAll(true))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.knowledgeState())["pausedByUser"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.knowledgeRemove(path: notes))["ok"] as? Bool, true)
        XCTAssertEqual((try parse(Bridge.knowledgeState())["folders"] as? [Any])?.count, 0)
        XCTAssertEqual(try parse(Bridge.knowledgeChanged(json: "not json"))["ok"] as? Bool, false)
    }

    func testTaskSearchesIndexedFolderAndListsTheSource() throws {
        try indexNotes()
        let planner = ScriptedPlanner([
            #"{"calls":[{"tool":"knowledge.search","arguments":{"query":"lease renews"}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"The lease renews on 1 March 2027 (lease.txt)."}}]}"#,
        ])
        TaskRuns.shared.providerFactory = { _ in planner }
        let body = try JSONSerialization.data(withJSONObject: ["text": "when does the lease renew?", "folder": work])
        let reply = try parse(Bridge.taskStart(json: String(decoding: body, as: UTF8.self)))
        let id = try XCTUnwrap((reply["task"] as? [String: Any])?["id"] as? String)
        var task: [String: Any] = [:]
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            task = try XCTUnwrap(try parse(Bridge.taskState(id: id))["task"] as? [String: Any])
            if task["phase"] as? String == "done" { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let outcome = try XCTUnwrap(task["outcome"] as? [String: Any], "\(task)")
        XCTAssertEqual(outcome["answer"] as? String, "The lease renews on 1 March 2027 (lease.txt).", "\(outcome)")
        let sources = try XCTUnwrap(outcome["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.map { $0["label"] as? String }, ["lease.txt, lines 1-3"])
        XCTAssertTrue((sources.first?["path"] as? String)?.hasSuffix("lease.txt") == true)
    }

    func testWritesStayOutOfIndexedFolders() throws {
        try indexNotes()
        let support = KnowledgeHost.shared.taskSupport()
        XCTAssertEqual(support.readRoots.count, 1)
        XCTAssertNotNil(support.tool)
        XCTAssertTrue(support.prompt?.contains("knowledge.search") == true)
    }
}
