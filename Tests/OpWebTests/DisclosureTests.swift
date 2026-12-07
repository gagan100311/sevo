import Foundation
import XCTest
import OpCore
import OpJournal
import OpNetwork
@testable import OpSafety
@testable import OpWeb

/// Stands in for file.readText: returns a note's text with origin localFile.
struct FakeNoteReader: ExecutableTool {
    var definition: ToolDefinition {
        ToolDefinition(id: "test.readNote", title: "Read note", category: .files, effect: .read, destructive: false,
                       recovery: ToolRecovery(class: .restorable, mechanism: .none), argumentRoles: ["path": .control],
                       supportsDryRun: false)
    }
    func preview(_ a: [String: JSONValue]) throws -> PreviewDiff { PreviewDiff() }
    func journalTargets(_ a: [String: JSONValue]) throws -> [JournalTarget] { [] }
    func run(_ a: [String: JSONValue], permit: ExecutionPermit) throws -> ToolResult {
        ToolResult(output: .object(["text": .string("Project Falcon budget overrun")]), origins: [.localFile],
                   sources: [ObjectRef(kind: "file", id: "/notes/falcon.txt", path: "falcon.txt")])
    }
}

final class DisclosureTests: XCTestCase {
    let clock = TestClock()

    func make(connect: Bool = true) async throws -> (StepExecutor, RecordedWiki, ConfirmationManager, MemoryNetworkLog) {
        let wiki = RecordedWiki()
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: NetworkPolicy(), transport: wiki, log: log)
        let service = WebLookupService(gate: gate, providers: [WikipediaProvider()], now: { [clock] in clock.now })
        try await service.setEnabled("wikipedia", true)
        let confirmations = ConfirmationManager(now: { [clock] in clock.now })
        if connect { await WebLookupService.connect(gate, to: confirmations) }
        let exec = StepExecutor(taskId: "task-d", tools: WebTools.all(service: service) + [FakeNoteReader()],
                                confirmations: confirmations, journal: nil, receipts: ReceiptChain(sink: MemoryReceiptSink()),
                                now: { [clock] in clock.now })
        return (exec, wiki, confirmations, log)
    }

    func testQueryFromFileNeedsDisclosureShowingExactQuery() async throws {
        let (exec, wiki, confirmations, _) = try await make()
        try await exec.propose(stepId: "s1", tool: "test.readNote", arguments: ["path": .literal(.string("falcon.txt"))])
        try await exec.propose(stepId: "s2", tool: "web.search", arguments: ["query": .reference(.init(fromStep: "s1", path: "text"))])
        guard case .completed = try await exec.execute("s1") else { return XCTFail() }
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertTrue(decision.escalations.contains { $0.reason == .personalContentDisclosed })
        XCTAssertEqual(decision.recoveryClass, .irreversible)
        XCTAssertEqual(record.requiredGesture, .voiceOrScreen)
        XCTAssertTrue(record.consequences.contains("Send search query: \"Project Falcon budget overrun\" to en.wikipedia.org"), "\(record.consequences)")
        XCTAssertTrue(record.consequences.contains("This cannot be undone."))
        XCTAssertTrue(wiki.sent.isEmpty, "nothing leaves before approval")

        try await confirmations.approve(record.confirmationId, by: .click)
        guard case .completed(let receipt, _) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(receipt.confirmationId, record.confirmationId)
        let request = try XCTUnwrap(wiki.sent.first)
        XCTAssertTrue(request.carriesUserContent)
        XCTAssertEqual(request.disclosureId, record.confirmationId)
        let stillOpen = await confirmations.isApprovedDisclosure(record.confirmationId, host: "en.wikipedia.org")
        XCTAssertFalse(stillOpen, "single use: closed once the step ran")
    }

    func testModelWrittenQueryAfterReadingAFileNeedsDisclosure() async throws {
        let (exec, wiki, _, _) = try await make()
        try await exec.propose(stepId: "s1", tool: "test.readNote", arguments: ["path": .literal(.string("falcon.txt"))])
        _ = try await exec.execute("s1")
        try await exec.propose(stepId: "s2", tool: "web.search", arguments: ["query": .literal(.string("falcon overrun causes"))])
        guard case .needsConfirmation(_, let decision, _) = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertTrue(decision.escalations.contains { $0.reason == .personalContentDisclosed })
        XCTAssertTrue(wiki.sent.isEmpty)
    }

    func testRefiningAfterWebSearchNeedsNoDisclosure() async throws {
        let (exec, _, _, _) = try await make()
        try await exec.propose(stepId: "s1", tool: "web.search", arguments: ["query": .literal(.string("Eiffel Tower"))])
        _ = try await exec.execute("s1")
        try await exec.propose(stepId: "s2", tool: "web.search", arguments: ["query": .literal(.string("Gustave Eiffel"))])
        guard case .needsConfirmation(_, let decision, _) = try await exec.execute("s2") else { return XCTFail("late step still asks") }
        XCTAssertFalse(decision.escalations.contains { $0.reason == .personalContentDisclosed }, "web text is not the user's content")
        XCTAssertTrue(decision.escalations.contains { $0.reason == .untrustedAddedStep })
    }

    func testGateRefusesUserContentWithoutApprovedDisclosure() async throws {
        let wiki = RecordedWiki()
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: NetworkPolicy(appDomains: ["webLookup.wikipedia": ["wikipedia.org"]]), transport: wiki, log: log)
        let confirmations = ConfirmationManager()
        await WebLookupService.connect(gate, to: confirmations)
        let w = WikipediaProvider()
        do { _ = try await w.search("secret", limit: 1, gate: gate, initiator: w.initiator, disclosureId: "made-up"); XCTFail() }
        catch let e as NetworkBlocked { XCTAssertEqual(e.reason, .disclosureNotApproved) }
        XCTAssertTrue(wiki.sent.isEmpty)

        // An approved standalone disclosure for the right host passes; the wrong host does not.
        let record = try await confirmations.requestDisclosure(taskId: "t", stepId: "s", host: "en.wikipedia.org", payloadSummary: "search query: \"secret\"")
        try await confirmations.approve(record.confirmationId, by: .click)
        _ = try await w.search("secret", limit: 1, gate: gate, initiator: w.initiator, disclosureId: record.confirmationId)
        let de = WikipediaProvider(language: "de")
        do { _ = try await de.search("secret", limit: 1, gate: gate, initiator: de.initiator, disclosureId: record.confirmationId); XCTFail() }
        catch let e as NetworkBlocked { XCTAssertEqual(e.reason, .disclosureNotApproved) }
        let entries = await log.entries
        XCTAssertEqual(entries.map(\.outcome), [.blocked, .completed, .blocked])
    }

    func testGateWithoutVerifierRefusesUserContent() async throws {
        let (exec, wiki, confirmations, _) = try await make(connect: false)
        try await exec.propose(stepId: "s1", tool: "test.readNote", arguments: ["path": .literal(.string("falcon.txt"))])
        try await exec.propose(stepId: "s2", tool: "web.search", arguments: ["query": .reference(.init(fromStep: "s1", path: "text"))])
        _ = try await exec.execute("s1")
        guard case .needsConfirmation(let record, _, _) = try await exec.execute("s2") else { return XCTFail() }
        try await confirmations.approve(record.confirmationId, by: .click)
        guard case .failed(_, let message) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertTrue(message.contains("disclosureNotApproved"), message)
        XCTAssertTrue(wiki.sent.isEmpty)
    }
}

final class AttachmentDisclosureTests: XCTestCase {
    /// An attached file's text fixes the plan; a query the model then writes counts as carrying
    /// it, even when it rewords the file ("Halvorsen Maritime AS Bergen" without the comma).
    func testModelQueryAfterAttachedFileNeedsDisclosure() async throws {
        let wiki = RecordedWiki()
        let gate = NetworkGate(policy: NetworkPolicy(), transport: wiki, log: MemoryNetworkLog())
        let service = WebLookupService(gate: gate, providers: [WikipediaProvider()])
        try await service.setEnabled("wikipedia", true)
        let exec = StepExecutor(taskId: "t", tools: WebTools.all(service: service), confirmations: ConfirmationManager(),
                                journal: nil, receipts: ReceiptChain(sink: MemoryReceiptSink()))
        await exec.noteUntrusted(UntrustedText("Client: Halvorsen Maritime AS, Bergen.", origin: .localFile,
                                               source: ObjectRef(kind: "file", id: "/w/contract.txt", path: "contract.txt")))
        try await exec.propose(stepId: "s1", tool: "web.search", arguments: ["query": .literal(.string("Halvorsen Maritime AS Bergen"))])
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertTrue(decision.escalations.contains { $0.reason == .personalContentDisclosed })
        XCTAssertTrue(record.consequences.contains("Send search query: \"Halvorsen Maritime AS Bergen\" to en.wikipedia.org"))
        XCTAssertTrue(wiki.sent.isEmpty)
    }
}
