import Foundation
import OpCore
import XCTest
@testable import OpEvalKit

/// The second turn after file.list / file.search, as the app has it (TaskSession.readTools).
final class FollowUpFolderTests: XCTestCase {
    static let suite = OpEvalKitTests.suite
    func task(_ id: String) -> EvalTask { Self.suite.tasks.first { $0.id == id }! }
    func output(_ json: String) -> PlannerOutput { PlannerOutput(try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }

    func testListingIsFedBackWithAges() throws {
        let first = output(#"{"calls":[{"tool":"file.list","arguments":{"root":"Downloads"}}]}"#)
        let reads = try XCTUnwrap(FollowUp.reads(task: task("T007"), first: first))
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(reads[0].origin, .localFile)
        XCTAssertTrue(reads[0].text.contains("Downloads/old1.zip"))
        XCTAssertTrue(reads[0].text.contains("\"modified\":\"20"))
        XCTAssertFalse(reads[0].text.contains("new.pdf\",\"size\":0,\"modified\":null"))
    }

    func testSearchMatchesNames() throws {
        let first = output(#"{"calls":[{"tool":"file.search","arguments":{"query":"passport"}}]}"#)
        let reads = try XCTUnwrap(FollowUp.reads(task: task("T041"), first: first))
        XCTAssertTrue(reads[0].text.contains("Scans/passport.pdf"))
        XCTAssertFalse(reads[0].text.contains("visa"))
    }

    /// T005 on mlx in v6: the empty write is held back and the second turn is asked for it.
    func testPlaceholderWriteWaitsForTheSecondTurn() throws {
        let first = output(#"{"calls":[{"tool":"pdf.readText","arguments":{"path":"notes.txt"}},{"tool":"file.createText","arguments":{"path":"summary.txt","text":""}}]}"#)
            .repaired(toolIds: Set(Self.suite.toolOrder))
        XCTAssertEqual(first.calls.map(\.tool), ["file.readText"])
        XCTAssertEqual(first.deferred?.map(\.tool), ["file.createText"])
        let reads = try XCTUnwrap(FollowUp.reads(task: task("T005"), first: first))
        let prompt = FollowUp.prompt(task: task("T005"), suite: Self.suite, first: first, reads: reads)
        XCTAssertTrue(prompt.contains("Waiting for these results, not run yet: file.createText {\"path\":\"summary.txt\"}"))
        XCTAssertTrue(prompt.contains("Hiring paused in October"))
    }
}
