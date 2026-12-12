import Foundation
import XCTest
import OpCore
import OpJournal
import OpSafety
import OpStorage
import OpTools
@testable import OpRecovery

/// M7 core: history from receipts and the journal, restore as a receipted step, retention.
final class RecoveryCatalogTests: XCTestCase {
    var dir = ""
    var work: String { dir + "/work" }
    var trashDir: String { dir + "/trash" }

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-recovery-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: trashDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: work + "/" + name)) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: work + "/" + name))).map { String(decoding: $0, as: UTF8.self) } }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: work + "/" + name) }

    struct Env {
        let store: SQLiteStore
        let journal: Journal
        let catalog: RecoveryCatalog
    }

    func makeEnv(now: @escaping @Sendable () -> Date = { Date() }) throws -> Env {
        let store = try SQLiteStore(path: ":memory:")
        let journal = try Journal(root: dir + "/journal", now: now)
        let trash = trashDir
        let catalog = RecoveryCatalog(store: store, journal: journal, trash: { p in
            try FolderTrash(folder: trash).trash(p)
        }, ownTrashFolder: trashDir, ownedSettings: ["offline"], now: now)
        return Env(store: store, journal: journal, catalog: catalog)
    }

    /// Runs one file step as a task, the way the apps do.
    @discardableResult
    func runTask(_ env: Env, id: String, request: String, tool: String, _ args: [String: JSONValue]) async throws -> ActionReceipt {
        try await env.store.insert(TaskRecord(id: id, createdAt: Date().timeIntervalSince1970, input: request, status: .running))
        let scope = FileScope(root: work)
        let tools: [any ExecutableTool] = [RenameTool(scope: scope), CreateTextTool(scope: scope),
                                           TrashTool(scope: scope, trash: FolderTrash(folder: trashDir))]
        let exec = StepExecutor(taskId: id, tools: tools, confirmations: ConfirmationManager(), journal: env.journal,
                                receipts: ReceiptChain(sink: env.store))
        _ = try await exec.propose(stepId: "s1", tool: tool, arguments: args.mapValues { .literal($0) })
        var result = try await exec.execute("s1")
        if case .needsConfirmation(let record, _, _) = result {  // Move to Trash asks first (R013)
            _ = try await exec.confirmations.approve(record.confirmationId, by: .click)
            result = try await exec.execute("s1", confirmationId: record.confirmationId)
        }
        guard case .completed(let receipt, _) = result else {
            XCTFail("step did not complete"); throw RecoveryError.notRun("test")
        }
        try await env.store.updateStatus(taskId: id, to: .succeeded, at: Date().timeIntervalSince1970)
        return receipt
    }

    func testHistoryShowsRestorableTask() async throws {
        try write("a.txt", "x")
        let env = try makeEnv()
        try await runTask(env, id: "t1", request: "rename a to b", tool: "file.rename", ["target": .string("a.txt"), "newName": .string("b.txt")])
        let tasks = try await env.catalog.tasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].state, .restorable)
        XCTAssertEqual(tasks[0].steps.first?.restorableNow, true)
        XCTAssertNotNil(tasks[0].restorableUntil)
        let found = try await env.catalog.tasks(query: "RENAME")
        XCTAssertEqual(found.count, 1)
        let none = try await env.catalog.tasks(query: "invoice")
        XCTAssertTrue(none.isEmpty)
    }

    func testRestoreRunsAsReceiptedStepAndCanBeRestoredAgain() async throws {
        try write("a.txt", "x")
        let env = try makeEnv()
        try await runTask(env, id: "t1", request: "rename a to b", tool: "file.rename", ["target": .string("a.txt"), "newName": .string("b.txt")])
        let plan = await env.catalog.plan(taskId: "t1")
        XCTAssertTrue(plan.conflicts.isEmpty)
        let result = try await env.catalog.restore(taskId: "t1", plan: plan)
        XCTAssertNil(result.notRun)
        XCTAssertEqual(result.outcome.restored.count, 1)
        XCTAssertEqual(read("a.txt"), "x")
        XCTAssertFalse(exists("b.txt"))
        XCTAssertEqual(result.receipt?.tool, RestoreTool.id)
        XCTAssertEqual(result.receipt?.riskLevel, .restorable)
        XCTAssertEqual(result.receipt?.restorable, true, "the restore captured the current state first")

        let original = try await env.catalog.task(id: "t1")
        XCTAssertEqual(original?.state, .restored)
        XCTAssertEqual(original?.restoredBy, [result.taskId])
        let restoreTask = try await env.catalog.task(id: result.taskId)
        XCTAssertEqual(restoreTask?.restoresTaskId, "t1")
        XCTAssertEqual(restoreTask?.state, .restorable)

        // Changed my mind: restore the restore.
        let again = try await env.catalog.restore(taskId: result.taskId, plan: await env.catalog.plan(taskId: result.taskId))
        XCTAssertNil(again.notRun)
        XCTAssertEqual(read("b.txt"), "x")
        XCTAssertFalse(exists("a.txt"))

        // The chain still verifies with the restore receipts in it.
        let receipts = try await env.store.receipts()
        XCTAssertEqual(ReceiptChain.verify(receipts), .valid(count: 3))
    }

    func testConflictKeepsCurrentUnlessChosen() async throws {
        let env = try makeEnv()
        try await runTask(env, id: "t1", request: "make notes", tool: "file.createText", ["path": .string("notes.txt"), "text": .string("draft")])
        try write("notes.txt", "my edits")
        let plan = await env.catalog.plan(taskId: "t1")
        XCTAssertEqual(plan.conflicts.count, 1)
        let kept = try await env.catalog.restore(taskId: "t1", plan: plan)
        XCTAssertEqual(kept.outcome.kept.count, 1)
        XCTAssertEqual(read("notes.txt"), "my edits")
        let trashed = try await env.catalog.restore(taskId: "t1", plan: await env.catalog.plan(taskId: "t1"),
                                                    choices: [plan.items[0].entryId: .moveToTrash])
        XCTAssertEqual(trashed.outcome.trashed.count, 1)
        XCTAssertFalse(exists("notes.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir + "/notes.txt"))
    }

    func testRetentionMarksReceiptsAndEmptiesOwnTrash() async throws {
        try write("old.txt", "x")
        let clock = Clock()
        let env = try makeEnv(now: { clock.now })
        try await runTask(env, id: "t1", request: "trash old", tool: "file.trash", ["targets": .array([.string("old.txt")])])
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir + "/old.txt"))
        try await RetentionSettings(days: 7, gigabytes: 10).save(to: env.store)
        clock.now = clock.now.addingTimeInterval(8 * 86_400)
        let report = try await env.catalog.applyRetention()
        XCTAssertEqual(report.removedEntries, 1)
        XCTAssertEqual(report.receiptsMarked, 1)
        XCTAssertEqual(report.trashItemsEmptied, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashDir + "/old.txt"))
        let task = try await env.catalog.task(id: "t1")
        XCTAssertEqual(task?.state, .expired)
        let receipts = try await env.store.receipts()
        XCTAssertEqual(ReceiptChain.verify(receipts), .valid(count: 1))
    }

    func testForgetMakesTaskNotRestorable() async throws {
        try write("a.txt", "x")
        let env = try makeEnv()
        try await runTask(env, id: "t1", request: "rename", tool: "file.rename", ["target": .string("a.txt"), "newName": .string("b.txt")])
        let report = try await env.catalog.forget(taskId: "t1")
        XCTAssertEqual(report.receiptsMarked, 1)
        let task = try await env.catalog.task(id: "t1")
        XCTAssertEqual(task?.state, .expired)
        XCTAssertEqual(read("b.txt"), "x", "forgetting copies changes no files")
    }

    func testRetentionSettingsDefaultsAndChoices() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let defaults = try await RetentionSettings.load(from: store)
        XCTAssertEqual(defaults, RetentionSettings(days: 30, gigabytes: 10))
        try await store.setSetting(RetentionSettings.daysKey, "12345")
        let fallback = try await RetentionSettings.load(from: store)
        XCTAssertEqual(fallback.days, 30, "unknown values fall back to the default")
        do {
            try await RetentionSettings(days: 1, gigabytes: 10).save(to: store)
            XCTFail("values outside the choices are refused")
        } catch {}
    }

    func testOwnTrashCheckIsPathAware() {
        XCTAssertTrue(RecoveryCatalog.isInside("/d/Trash/a.txt", folder: "/d/Trash"))
        XCTAssertFalse(RecoveryCatalog.isInside("/d/Trash2/a.txt", folder: "/d/Trash"))
        XCTAssertTrue(RecoveryCatalog.isInside("C:\\d\\Trash\\a.txt", folder: "C:\\d\\Trash"))
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date()
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// History retention (decision 2): receipts and tasks kept a year, Clear history.
final class HistoryRetentionTests: XCTestCase {
    func receipt(_ task: String, _ n: Int) -> ActionReceipt {
        ActionReceipt(receiptId: "r\(n)", taskId: task, stepId: "s1", tool: "file.rename", toolVersion: "0.1.0",
                      startedAt: "2026-01-01T00:00:00Z", finishedAt: "2026-01-01T00:00:00Z", outcome: .succeeded,
                      riskLevel: .restorable, recoveryClass: .restorable, objects: ObjectSummary(total: 0, groups: []), restorable: false)
    }

    func testPruneKeepsAVerifiableChain() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let chain = ReceiptChain(sink: store)
        let old = Date().addingTimeInterval(-400 * 86_400).timeIntervalSince1970
        try await store.insert(TaskRecord(id: "old", createdAt: old, input: "old task"))
        try await store.insert(TaskRecord(id: "new", createdAt: Date().timeIntervalSince1970, input: "new task"))
        for n in 0..<3 { try await chain.append(receipt("old", n)) }
        for n in 3..<5 { try await chain.append(receipt("new", n)) }
        let removed = try await store.pruneHistory(olderThan: Date().addingTimeInterval(-365 * 86_400).timeIntervalSince1970)
        XCTAssertEqual(removed, 3)
        let kept = try await store.receipts()
        XCTAssertEqual(kept.map(\.sequence), [3, 4])
        let checkpoint = try await store.receiptCheckpoint()
        XCTAssertEqual(checkpoint?.sequence, 2)
        XCTAssertEqual(ReceiptChain.verify(kept, from: checkpoint), .valid(count: 2))
        let tasks = try await store.recentTasks(limit: 10)
        XCTAssertEqual(tasks.map(\.id), ["new"])
        // New receipts keep linking after the prune.
        try await ReceiptChain(sink: store).append(receipt("new", 5))
        let all = try await store.receipts()
        XCTAssertEqual(ReceiptChain.verify(all, from: checkpoint), .valid(count: 3))
    }

    func testPruneNeverEmptiesTheChain() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let chain = ReceiptChain(sink: store)
        let old = Date().addingTimeInterval(-400 * 86_400).timeIntervalSince1970
        try await store.insert(TaskRecord(id: "old", createdAt: old, input: "old task"))
        for n in 0..<3 { try await chain.append(receipt("old", n)) }
        _ = try await store.pruneHistory(olderThan: Date().timeIntervalSince1970)
        let kept = try await store.receipts()
        XCTAssertEqual(kept.map(\.sequence), [2])
        let checkpoint = try await store.receiptCheckpoint()
        XCTAssertEqual(ReceiptChain.verify(kept, from: checkpoint), .valid(count: 1))
    }

    func testClearHistoryStartsANewChain() async throws {
        let store = try SQLiteStore(path: ":memory:")
        try await store.insert(TaskRecord(id: "t", createdAt: Date().timeIntervalSince1970, input: "task"))
        try await ReceiptChain(sink: store).append(receipt("t", 0))
        try await store.clearHistory()
        let receipts = try await store.receipts()
        XCTAssertTrue(receipts.isEmpty)
        let tasks = try await store.recentTasks(limit: 10)
        XCTAssertTrue(tasks.isEmpty)
        let cleared = try await store.setting(SQLiteStore.historyClearedKey)
        XCTAssertNotNil(cleared)
        try await store.insert(TaskRecord(id: "u", createdAt: Date().timeIntervalSince1970, input: "next"))
        let fresh = try await ReceiptChain(sink: store).append(receipt("u", 1))
        XCTAssertEqual(fresh.sequence, 0)
        XCTAssertEqual(fresh.prevHash, ActionReceipt.genesisHash)
    }
}
