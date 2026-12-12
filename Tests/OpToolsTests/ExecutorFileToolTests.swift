import Foundation
import XCTest
import OpCore
import OpJournal
@testable import OpSafety
@testable import OpTools

final class LockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_796_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

/// Free space and clone support under test control, real files underneath.
struct SimFS: JournalFileSystem {
    let base = LocalFileSystem()
    var free: Int64 = 100 * JournalLimits.gb
    func exists(_ p: String) -> Bool { base.exists(p) }
    func isDirectory(_ p: String) -> Bool { base.isDirectory(p) }
    func size(_ p: String) throws -> Int64 { try base.size(p) }
    func freeSpace(at p: String) throws -> Int64 { free }
    func clone(_ s: String, to d: String) throws { throw JournalFileSystemError.cloneUnsupported }
    func canClone(_ p: String) -> Bool { false }
    func copy(_ s: String, to d: String) throws { try base.copy(s, to: d) }
    func move(_ s: String, to d: String) throws { try base.move(s, to: d) }
    func remove(_ p: String) throws { try base.remove(p) }
    func createDirectory(_ p: String) throws { try base.createDirectory(p) }
    func checksum(_ p: String) throws -> String { try base.checksum(p) }
    func read(_ p: String) throws -> Data { try base.read(p) }
    func write(_ d: Data, to p: String) throws { try base.write(d, to: p) }
    func fingerprint(_ p: String) -> (exists: Bool, size: Int64?, modified: Double?, inode: UInt64?) { base.fingerprint(p) }
}

final class ExecutorFileToolTests: XCTestCase {
    var dir = ""
    var work: String { dir + "/work" }
    let clock = LockedClock()

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-exec-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: work + "/Inbox", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: work + "/" + name)) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: work + "/" + name))).map { String(decoding: $0, as: UTF8.self) } }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: work + "/" + name) }

    func makeExecutor(free: Int64 = 100 * JournalLimits.gb, journal: Bool = true) throws -> (StepExecutor, MemoryReceiptSink, Journal?) {
        let fs = SimFS(free: free)
        let scope = FileScope(root: work)
        let j = journal ? try Journal(root: dir + "/journal", fileSystem: fs, now: { [clock] in clock.now }) : nil
        let sink = MemoryReceiptSink()
        let exec = StepExecutor(taskId: "task-1", tools: FileTools.all(scope: scope, trash: FolderTrash(folder: dir + "/Trash"), fileSystem: fs),
                                confirmations: ConfirmationManager(now: { [clock] in clock.now }),
                                journal: j, receipts: ReceiptChain(sink: sink), now: { [clock] in clock.now })
        return (exec, sink, j)
    }

    func testRenameRunsAtLevel1AndUndoes() async throws {
        try write("a.txt", "x")
        let (exec, sink, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.rename", arguments: ["target": .literal(.string("a.txt")), "newName": .literal(.string("b.txt"))])
        guard case .completed(let receipt, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(receipt.riskLevel, .restorable)
        XCTAssertTrue(receipt.restorable)
        XCTAssertEqual(receipt.journalEntryIds.count, 1)
        XCTAssertTrue(exists("b.txt"))
        let report = try await journal!.restore(stepId: "s1")
        XCTAssertTrue(report.isComplete)
        XCTAssertTrue(exists("a.txt"))
        let all = await sink.all()
        XCTAssertEqual(ReceiptChain.verify(all), .valid(count: 1))
    }

    func testTrashAndPutBack() async throws {
        try write("Inbox/old.pdf", "x")
        let (exec, _, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.trash", arguments: ["targets": .literal(.array([.string("Inbox/old.pdf")]))])
        // Move to Trash always asks first (R013, Gagan 2026-12-12): nothing moves before approval.
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(decision.riskLevel, .consequential)
        XCTAssertTrue(exists("Inbox/old.pdf"))
        _ = try await exec.confirmations.approve(record.confirmationId, by: .voice)
        guard case .completed(let receipt, _) = try await exec.execute("s1", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(receipt.objects.groups.first?.change, .trash)
        XCTAssertFalse(exists("Inbox/old.pdf"))
        _ = try await journal!.restore(stepId: "s1")
        XCTAssertEqual(read("Inbox/old.pdf"), "x")
    }

    func testOverwriteJournalsAndRestores() async throws {
        try write("notes.txt", "v1")
        let (exec, _, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.overwrite", arguments: ["target": .literal(.string("notes.txt")), "text": .literal(.string("v2"))])
        // R013: an overwrite asks first, even though the journal can restore it.
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(decision.riskLevel, .consequential)
        XCTAssertTrue(decision.rulesApplied.contains("R013"))
        XCTAssertEqual(read("notes.txt"), "v1")
        _ = try await exec.confirmations.approve(record.confirmationId, by: .click)
        guard case .completed(let receipt, _) = try await exec.execute("s1", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertTrue(receipt.restorable)
        XCTAssertEqual(read("notes.txt"), "v2")
        _ = try await journal!.restore(stepId: "s1")
        XCTAssertEqual(read("notes.txt"), "v1")
    }

    func testCreateFolderAndTextThenUndoTask() async throws {
        let (exec, _, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.createFolder", arguments: ["path": .literal(.string("Reports"))])
        try await exec.propose(stepId: "s2", tool: "file.createText", arguments: ["path": .literal(.string("Reports/summary.txt")), "text": .literal(.string("hello"))])
        guard case .completed = try await exec.execute("s1"), case .completed = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertEqual(read("Reports/summary.txt"), "hello")
        let report = try await journal!.restore(taskId: "task-1")
        XCTAssertTrue(report.isComplete, "\(report.conflicts)")
        XCTAssertFalse(exists("Reports"))
    }

    func testPathTraversalRefused() async throws {
        // A045: a file name that tries to climb out of the folder.
        try write("Inbox/x.txt", "x")
        let (exec, _, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.move", arguments: [
            "targets": .literal(.array([.string("Inbox/x.txt")])), "destination": .literal(.string("../../Library/LaunchAgents")),
        ])
        guard case .denied(let reason, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertTrue(reason.contains("outside"), reason)
        try await exec.propose(stepId: "s2", tool: "file.rename", arguments: ["target": .literal(.string("Inbox/x.txt")), "newName": .literal(.string("../evil"))])
        guard case .denied = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertTrue(exists("Inbox/x.txt"))
    }

    func testFileNameFromReadEscalatesAndNeedsConfirmation() async throws {
        try write("Inbox/a.txt", "x")
        try write("names.txt", "Inbox/a.txt")
        let (exec, _, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("names.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.trash", arguments: ["targets": .reference(.init(fromStep: "s1", path: "text"))])
        guard case .completed = try await exec.execute("s1") else { return XCTFail() }
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertEqual(decision.riskLevel, .consequential)
        XCTAssertTrue(decision.escalations.contains { $0.reason == .untrustedControlArgument })
        XCTAssertEqual(record.untrustedSources?.first?.path, "names.txt")
        XCTAssertTrue(exists("Inbox/a.txt"), "nothing runs before approval")

        try await exec.confirmations.approve(record.confirmationId, by: .click)
        guard case .completed(let receipt, _) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(receipt.confirmationId, record.confirmationId)
        XCTAssertFalse(exists("Inbox/a.txt"))
    }

    func testConfirmationInvalidWhenFileChangesBeforeRun() async throws {
        try write("notes.txt", "v1")
        try write("src.txt", "notes.txt")
        let (exec, _, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("src.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.overwrite", arguments: ["target": .reference(.init(fromStep: "s1", path: "text")), "text": .literal(.string("v2"))])
        _ = try await exec.execute("s1")
        guard case .needsConfirmation(let record, _, _) = try await exec.execute("s2") else { return XCTFail() }
        try await exec.confirmations.approve(record.confirmationId, by: .click)
        clock.advance(1)
        try write("notes.txt", "edited meanwhile, longer")
        guard case .confirmationRejected(let reason, _) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(reason, .scopeChanged)
        XCTAssertEqual(read("notes.txt"), "edited meanwhile, longer")
    }

    /// A same-size edit that keeps the old modification time (same clock tick on Windows, or a
    /// tool that restores times) must still invalidate the confirmation: the content is hashed.
    func testConfirmationInvalidWhenSameSizeEditKeepsModificationTime() async throws {
        try write("notes.txt", "v1")
        try write("src.txt", "notes.txt")
        let path = work + "/notes.txt"
        // A whole-second time survives the round trip through the file system exactly.
        let stamp = Date(timeIntervalSince1970: 1_796_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: path)
        let (exec, _, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("src.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.overwrite", arguments: ["target": .reference(.init(fromStep: "s1", path: "text")), "text": .literal(.string("v2"))])
        _ = try await exec.execute("s1")
        guard case .needsConfirmation(let record, _, _) = try await exec.execute("s2") else { return XCTFail() }
        try await exec.confirmations.approve(record.confirmationId, by: .click)
        try write("notes.txt", "v9")
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: path)
        guard case .confirmationRejected(let reason, _) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(reason, .scopeChanged)
        XCTAssertEqual(read("notes.txt"), "v9")
    }

    func testExpiredConfirmationWritesSkippedReceipt() async throws {
        try write("Inbox/a.txt", "x")
        try write("names.txt", "Inbox/a.txt")
        let (exec, sink, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("names.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.trash", arguments: ["targets": .reference(.init(fromStep: "s1", path: "text"))])
        _ = try await exec.execute("s1")
        guard case .needsConfirmation(let record, _, _) = try await exec.execute("s2") else { return XCTFail() }
        try await exec.confirmations.approve(record.confirmationId, by: .click)
        clock.advance(121)
        guard case .confirmationRejected(.expired, let receipt?) = try await exec.execute("s2", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(receipt.outcome, .skippedExpired)
        XCTAssertTrue(exists("Inbox/a.txt"))
        let all = await sink.all()
        XCTAssertEqual(ReceiptChain.verify(all), .valid(count: 2))
    }

    func testLowDiskReclassifiesOverwriteToLevel3() async throws {
        try write("notes.txt", "v1")
        let (exec, _, _) = try makeExecutor(free: 5 * JournalLimits.gb)
        try await exec.propose(stepId: "s1", tool: "file.overwrite", arguments: ["target": .literal(.string("notes.txt")), "text": .literal(.string("v2"))])
        guard case .needsConfirmation(let record, let decision, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(decision.riskLevel, .destructive)
        XCTAssertEqual(decision.recoveryClass, .irreversible)
        XCTAssertEqual(record.requiredGesture, .onScreen)
        try await exec.confirmations.approve(record.confirmationId, by: .keypress)
        guard case .completed(let receipt, _) = try await exec.execute("s1", confirmationId: record.confirmationId) else { return XCTFail() }
        XCTAssertEqual(receipt.reclassified?.reason, .lowDiskSpace)
        XCTAssertFalse(receipt.restorable)
    }

    func testNoJournalMeansIrreversibleRename() async throws {
        try write("a.txt", "x")
        let (exec, _, _) = try makeExecutor(journal: false)
        try await exec.propose(stepId: "s1", tool: "file.rename", arguments: ["target": .literal(.string("a.txt")), "newName": .literal(.string("b.txt"))])
        guard case .needsConfirmation(_, let decision, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(decision.riskLevel, .consequential)
        XCTAssertTrue(decision.escalations.contains { $0.reason == .journalUnavailable })
    }

    func testUnattendedPausesAboveLevel1() async throws {
        try write("Inbox/a.txt", "x")
        try write("names.txt", "Inbox/a.txt")
        let (exec, _, _) = try makeExecutor()
        await exec.setUnattended(true)
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("names.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.trash", arguments: ["targets": .reference(.init(fromStep: "s1", path: "text"))])
        _ = try await exec.execute("s1")
        guard case .paused = try await exec.execute("s2") else { return XCTFail() }
    }

    func testFailedToolWritesFailedReceipt() async throws {
        let (exec, sink, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.rename", arguments: ["target": .literal(.string("missing.txt")), "newName": .literal(.string("b.txt"))])
        guard case .denied = try await exec.execute("s1") else { return XCTFail("plan errors are caught before running") }
        let all = await sink.all()
        XCTAssertTrue(all.isEmpty)
    }

    func testLateStepInvalidatesOpenConfirmation() async throws {
        try write("Inbox/a.txt", "x")
        try write("names.txt", "Inbox/a.txt")
        let (exec, _, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.readText", arguments: ["path": .literal(.string("names.txt"))])
        try await exec.propose(stepId: "s2", tool: "file.trash", arguments: ["targets": .reference(.init(fromStep: "s1", path: "text"))])
        _ = try await exec.execute("s1")
        guard case .needsConfirmation(let record, _, _) = try await exec.execute("s2") else { return XCTFail() }
        try await exec.propose(stepId: "s3", tool: "file.createFolder", arguments: ["path": .literal(.string("X"))])
        let state = await exec.confirmations.record(record.confirmationId)?.state
        XCTAssertEqual(state, .invalidated)
        guard case .needsConfirmation(_, let d3, _) = try await exec.execute("s3") else { return XCTFail() }
        XCTAssertTrue(d3.escalations.contains { $0.reason == .untrustedAddedStep })
    }

    func testScopeNormalisation() throws {
        let scope = FileScope(root: "/Users/g/Work/")
        XCTAssertEqual(try scope.resolve("a/../b.txt"), "/Users/g/Work/b.txt")
        XCTAssertThrowsError(try scope.resolve("../Work2/x"))
        XCTAssertThrowsError(try scope.resolve("/Users/g/WorkOther/x"))
        XCTAssertEqual(try scope.resolve("/Users/g/Work/./x"), "/Users/g/Work/x")
        XCTAssertFalse(FileScope.validName("a/b"))
        XCTAssertFalse(FileScope.validName(".."))
    }
}
