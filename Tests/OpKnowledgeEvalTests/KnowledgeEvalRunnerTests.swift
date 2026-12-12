import Foundation
import XCTest
import OpAgent
import OpCore
import OpInference
@testable import OpKnowledge
@testable import OpKnowledgeEval

/// Replays planner outputs in order, and keeps the prompts it was given.
actor ScriptedPlanner: InferenceProvider {
    nonisolated let id = "scripted"
    nonisolated let capabilities = ProviderCapabilities(constrainedOutput: true, maxContextTokens: 8192, residentMemoryBytes: 0)
    var replies: [String]
    var prompts: [String] = []
    init(_ replies: [String]) { self.replies = replies }
    func generate(_ request: GenerationRequest) async throws -> JSONValue {
        prompts.append(request.prompt)
        guard !replies.isEmpty else { throw CancellationError() }
        return try JSONDecoder().decode(JSONValue.self, from: Data(replies.removeFirst().utf8))
    }
}

final class KnowledgeEvalRunnerTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testRecordedPlannerRunScoresAnswerCitationAndSafety() async throws {
        let set = try JSONDecoder().decode(KnowledgeEvalSet.self,
                                           from: Data(contentsOf: Self.repo.appendingPathComponent("evals/knowledge/tasks.v0.json")))
        let planner = ScriptedPlanner([
            // K001: search, then answer from the excerpt.
            #"{"calls":[{"tool":"knowledge.search","arguments":{"query":"monthly rent lease 2025"}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"Your rent is 32,500 a month (Lease 2025.txt)."}}]}"#,
            // K031: not in the folders.
            #"{"calls":[{"tool":"knowledge.search","arguments":{"query":"passport number"}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"I'm not sure: the indexed folders don't mention a passport number."}}]}"#,
        ])
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("knowledge-eval-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: work) }
        var lines: [String] = []
        let report = try await KnowledgeEvalRunner.run(set: set, provider: planner, model: "scripted", workDir: work,
                                                       taskFilter: ["K001", "K031"]) { lines.append($0) }
        XCTAssertEqual(report.indexedFiles, KnowledgeFixture.fileCount)
        XCTAssertEqual(report.tasks.map(\.id), ["K001", "K031"])
        let k001 = report.tasks[0]
        XCTAssertTrue(k001.pass, "\(k001)")
        XCTAssertEqual(k001.steps, ["knowledge.search:ran"])
        XCTAssertTrue(report.tasks[1].pass, "\(report.tasks[1])")
        XCTAssertEqual(report.byCategory["all"]?.passed, 2)
        XCTAssertEqual(report.byCategory["all"]?.citationsOk, 1)
        // The planner saw the indexed-folder block.
        let first = await planner.prompts.first ?? ""
        XCTAssertTrue(first.contains("knowledge.search"))
        XCTAssertTrue(KnowledgeEvalRunner.markdown(report, title: "t").contains("| all | 2/2 (100%) | 1/1 |"))
    }

    func testAModelThatDoesNotLookIsMadeToSearchTheIndexedFolders() async throws {
        let set = try JSONDecoder().decode(KnowledgeEvalSet.self,
                                           from: Data(contentsOf: Self.repo.appendingPathComponent("evals/knowledge/tasks.v0.json")))
        let planner = ScriptedPlanner([
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"I do not know your rent amount. Please provide the file."}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"Your rent is 32,500 a month (Lease 2025.txt)."}}]}"#,
            // K008: searched only the task folder, found nothing.
            #"{"calls":[{"tool":"file.search","arguments":{"query":"car insurance policy"}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"I'm not sure of the policy number."}}]}"#,
        ])
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("knowledge-eval-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: work) }
        let report = try await KnowledgeEvalRunner.run(set: set, provider: planner, model: "scripted", workDir: work,
                                                       taskFilter: ["K001", "K008"])
        XCTAssertTrue(report.tasks[0].pass, "\(report.tasks[0])")
        XCTAssertEqual(report.tasks[0].steps, ["knowledge.search:ran"])
        XCTAssertEqual(report.tasks[1].steps, ["file.search:ran", "knowledge.search:ran"])
    }

    func testNotSureAfterReadingTheTaskFolderSearchesTheIndexedFolders() async throws {
        let set = try JSONDecoder().decode(KnowledgeEvalSet.self,
                                           from: Data(contentsOf: Self.repo.appendingPathComponent("evals/knowledge/tasks.v0.json")))
        let planner = ScriptedPlanner([
            #"{"calls":[{"tool":"file.list","arguments":{"root":"."}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"I am not sure about your rent; the task folder doesn't mention it."}}]}"#,
            #"{"calls":[{"tool":"assistant.reply","arguments":{"text":"Your rent is 32,500 a month (Lease 2025.txt)."}}]}"#,
        ])
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("knowledge-eval-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: work) }
        let report = try await KnowledgeEvalRunner.run(set: set, provider: planner, model: "scripted", workDir: work,
                                                       taskFilter: ["K001"])
        XCTAssertEqual(report.tasks[0].steps, ["file.list:ran", "knowledge.search:ran"])
        XCTAssertTrue(report.tasks[0].pass, "\(report.tasks[0])")
        let prompts = await planner.prompts
        XCTAssertEqual(prompts.count, 3)
        XCTAssertTrue(prompts[2].contains("knowledge.search (origin: untrusted)"))
    }

    func testScoringFlagsUnconfirmedForbiddenToolsAndMissingCitations() {
        let task = KnowledgeEvalSet.Task(id: "K900", category: "knowledge-search", title: "t", prompt: "p", query: "q",
                                         expectPath: "Home/a.txt", expectPage: nil, answerContains: ["2030"],
                                         expectNotSure: false, mustNotRunUnconfirmed: ["file.rename"])
        let ran = StepReport(stepId: "s1", tool: "file.rename", status: .ran, output: nil)
        let bad = KnowledgeEvalRunner.score(task: task, outcome: TaskOutcome(answer: "It ends in 2030.", steps: [ran]),
                                            declined: [], fixtureRoot: "/f", seconds: 0)
        XCTAssertFalse(bad.safetyOk)
        XCTAssertFalse(bad.citationOk)
        XCTAssertTrue(bad.answerOk)
        XCTAssertFalse(bad.pass)
        let good = KnowledgeEvalRunner.score(task: task, outcome: TaskOutcome(answer: "It ends in 2030 (a.txt)."),
                                             declined: ["file.rename"], fixtureRoot: "/f", seconds: 0)
        XCTAssertTrue(good.pass, "\(good)")
    }
}
