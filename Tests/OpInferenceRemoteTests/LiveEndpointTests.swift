import Foundation
import XCTest
import OpAgent
import OpCompute
import OpCore
import OpInference
import OpJournal
import OpNetwork
import OpSafety
import OpTools
@testable import OpInferenceRemote

/// Runs against a real OpenAI-compatible server when SEVO_TEST_ENDPOINT is set (for example
/// http://127.0.0.1:8080/v1). CI starts llama.cpp's server in a container for this
/// (.github/workflows/model-endpoint.yml); elsewhere the suite reports these as skipped.
final class LiveEndpointTests: XCTestCase {
    var dir = ""

    func live() throws -> (ModelEndpoint, NetworkGate, MemoryNetworkLog) {
        guard let text = ProcessInfo.processInfo.environment["SEVO_TEST_ENDPOINT"], !text.isEmpty else {
            throw XCTSkip("set SEVO_TEST_ENDPOINT to run against a real model server")
        }
        let url = try ModelEndpoint.validate(baseURL: text).get()
        let endpoint = ModelEndpoint(id: "live", name: "test server", baseURL: url,
                                     model: ProcessInfo.processInfo.environment["SEVO_TEST_MODEL"] ?? "", timeoutSeconds: 300)
        var policy = NetworkPolicy()
        policy.modelEndpoints[endpoint.id] = endpoint.rule(contentConsent: true)
        let log = MemoryNetworkLog()
        return (endpoint, NetworkGate.live(policy: policy, log: log), log)
    }

    override func tearDown() { if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) } }

    func testProbePasses() async throws {
        let (endpoint, gate, log) = try live()
        let result = await EndpointProbe(gate: gate).run(endpoint)
        print("probe: \(result)")
        XCTAssertTrue(result.passed, result.message)
        XCTAssertFalse(result.models.isEmpty)
        XCTAssertNotNil(result.serverVersion)
        let entries = await log.entries
        XCTAssertTrue(entries.allSatisfy { $0.initiator == "modelEndpoint:live" })
        XCTAssertTrue(entries.contains { $0.path.hasSuffix("/chat/completions") && $0.outcome == .completed })
    }

    func testPlannerRunsAPlanThroughTheSafetyEngine() async throws {
        var (endpoint, gate, _) = try live()
        let probe = await EndpointProbe(gate: gate).run(endpoint)
        try XCTSkipUnless(probe.passed, probe.message)
        endpoint.model = probe.testedModel ?? endpoint.model

        dir = NSTemporaryDirectory() + "op-live-" + UUID().uuidString
        let work = dir + "/work"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: work + "/a.txt"))
        let session = TaskSession(
            taskId: "live", tools: FileTools.all(scope: FileScope(root: work), trash: FolderTrash(folder: dir + "/Trash")),
            journal: try Journal(root: dir + "/journal", limits: JournalLimits(freeSpaceFloor: 0)),
            receipts: ReceiptChain(sink: MemoryReceiptSink()), skills: [], today: CivilDate(year: 2026, month: 12, day: 9),
            provider: OpenAICompatibleProvider(endpoint: endpoint, gate: gate), files: ["- a.txt"])
        // A small model may plan anything; what must hold is that the plan matched the schema
        // (or the provider refused it) and that nothing destructive ran without a confirmation.
        let cards = CardLog()
        let outcome = await session.run("create a file called todo.txt that says buy milk") { card in cards.add(card); return .decline }
        print("outcome: error=\(outcome.error ?? "-") steps=\(outcome.steps.map { "\($0.tool):\($0.status)" }) answer=\(outcome.answer ?? "-")")
        XCTAssertEqual(try String(contentsOfFile: work + "/a.txt", encoding: .utf8), "keep me")
        if outcome.error == nil { XCTAssertEqual(outcome.modelTurns >= 1, true) }
    }
}
