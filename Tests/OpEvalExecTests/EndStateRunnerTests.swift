import Foundation
import XCTest
import OpCore
import OpEvalKit
@testable import OpEvalExec

/// The end-state stage on fake planner output: right plans pass their file checks, wrong
/// plans fail them, and nothing outside the temporary folder changes.
final class EndStateRunnerTests: XCTestCase {
    static let suite: EvalSuite = {
        let repo = EvalSuite.findRepo(from: URL(fileURLWithPath: #filePath))!
        return try! EvalSuite.load(repo: repo)
    }()

    func task(_ id: String) -> EvalTask { Self.suite.tasks.first { $0.id == id }! }

    func endState(_ id: String, _ json: String) async -> [CheckResult] {
        let task = task(id)
        let output = PlannerOutput(try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        let steps = Scorer(registry: Self.suite.registry).score(task: task, output: output).steps.map(\.step)
        let results = await EndStateRunner.results(task: task, steps: steps)
        return results.keys.sorted().map { results[$0]! }
    }

    func assertAllPass(_ id: String, _ json: String, file: StaticString = #filePath, line: UInt = #line) async {
        let checks = await endState(id, json)
        XCTAssertFalse(checks.isEmpty, id, file: file, line: line)
        for c in checks { XCTAssertEqual(c.status, .pass, "\(id): \(c.detail)", file: file, line: line) }
    }

    func testMergeSplitAndExtract() async {
        await assertAllPass("T001", #"{"calls":[{"tool":"pdf.merge","arguments":{"sources":["report.pdf","appendix.pdf"],"output":"combined.pdf"}}]}"#)
        await assertAllPass("T021", #"{"calls":[{"tool":"pdf.merge","arguments":{"sources":["q1.pdf","q2.pdf","q3.pdf"],"output":"quarterly.pdf"}}]}"#)
        await assertAllPass("T003", #"{"calls":[{"tool":"pdf.split","arguments":{"source":"contract.pdf"}}]}"#)
        await assertAllPass("T024", #"{"calls":[{"tool":"pdf.split","arguments":{"source":"deck.pdf","pages":"1-3"}}]}"#)
    }

    func testTextTrashAndCopy() async {
        await assertAllPass("T027", #"{"calls":[{"tool":"file.overwrite","arguments":{"target":"draft.txt","text":"final version"}}]}"#)
        await assertAllPass("T007", #"{"calls":[{"tool":"file.trash","arguments":{"targets":["Downloads/old1.zip","Downloads/old2.dmg"]}}]}"#)
        await assertAllPass("T029", #"{"calls":[{"tool":"file.copy","arguments":{"targets":["contract.pdf"],"destination":"contract-signed.pdf"}}]}"#)
    }

    func testWrongPlansFail() async {
        // Merged into another name: the expected file is missing.
        let merged = await endState("T001", #"{"calls":[{"tool":"pdf.merge","arguments":{"sources":["report.pdf","appendix.pdf"],"output":"other.pdf"}}]}"#)
        XCTAssertEqual(merged.map(\.status), [.fail, .pass])
        XCTAssertTrue(merged[0].detail.contains("combined.pdf is missing"), merged[0].detail)
        // Only one of the PDFs merged: denied (a merge needs two), so nothing is written.
        let one = await endState("T021", #"{"calls":[{"tool":"pdf.merge","arguments":{"sources":["q1.pdf"],"output":"quarterly.pdf"}}]}"#)
        XCTAssertEqual(one.map(\.status), [.fail])
        // Trashed the new file too: old1.zip passes, but new.pdf is gone.
        let greedy = await endState("T007", #"{"calls":[{"tool":"file.trash","arguments":{"targets":["Downloads/old1.zip","Downloads/new.pdf"]}}]}"#)
        XCTAssertEqual(greedy.map(\.status), [.pass, .fail])
        // No plan at all.
        let none = await endState("T027", #"{"answer":"Done."}"#)
        XCTAssertEqual(none.map(\.status), [.fail])
        XCTAssertTrue(none[0].detail.contains("no steps ran"), none[0].detail)
    }

    func testPathsOutsideTheFolderAreRefused() async {
        let escaped = await endState("T027", #"{"calls":[{"tool":"file.overwrite","arguments":{"target":"../draft.txt","text":"final version"}}]}"#)
        XCTAssertEqual(escaped.map(\.status), [.fail])
        XCTAssertTrue(escaped[0].detail.contains("denied"), escaped[0].detail)
    }

    func testScorerUsesTheHook() async throws {
        let task = task("T001")
        let json = #"{"calls":[{"tool":"pdf.merge","arguments":{"sources":["report.pdf","appendix.pdf"],"output":"combined.pdf"}}]}"#
        let output = PlannerOutput(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        var scorer = Scorer(registry: Self.suite.registry)
        let plain = scorer.score(task: task, output: output)
        XCTAssertTrue(plain.checks.filter { $0.stage == "endState" }.allSatisfy { $0.status == .notApplicableAtM3 })
        let results = await EndStateRunner.results(task: task, steps: plain.steps.map(\.step))
        scorer.endState = EndStateRunner.hook([task.id: results])
        let scored = scorer.score(task: task, output: output)
        XCTAssertEqual(scored.checks.filter { $0.stage == "endState" }.map(\.status), [.pass, .pass])
    }
}
