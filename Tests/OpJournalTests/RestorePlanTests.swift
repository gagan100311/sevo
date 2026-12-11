import Foundation
import XCTest
import OpCore
@testable import OpJournal

/// M7: restore plans, per-item choices, restore as a copy, later steps, forget.
final class RestorePlanTests: XCTestCase {
    var dir = ""
    var journalDir: String { dir + "/journal" }

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-restoreplan-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir + "/work", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/trash", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path(name))) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: path(name)))).map { String(decoding: $0, as: UTF8.self) } }
    func path(_ name: String) -> String { dir + "/work/" + name }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }

    func journal() throws -> Journal { try Journal(root: journalDir, fileSystem: TestFS()) }

    /// Overwrite a.txt in one step: capture, change, seal.
    func overwrite(_ j: Journal, task: String = "t", step: String = "s1", _ name: String, to text: String) async throws {
        _ = try await j.capture(taskId: task, stepId: step, targets: [.modify(path: path(name))])
        try write(name, text)
        try await j.seal(taskId: task, stepId: step)
    }

    func testUnchangedIsReadyAndRestoresExactly() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertEqual(plan.items[0].status, .ready)
        XCTAssertEqual(plan.items[0].action, .putBack)
        XCTAssertTrue(plan.conflicts.isEmpty)
        let outcome = try await j.restore(plan: plan)
        XCTAssertTrue(outcome.isComplete)
        XCTAssertEqual(outcome.restored, [plan.items[0].entryId])
        XCTAssertEqual(read("a.txt"), "original")
        let left = await j.allEntries
        XCTAssertTrue(left.isEmpty)
    }

    func testEditedSinceKeepsCurrentByDefault() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        try write("a.txt", "edited by the user")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].status, .changedSince)
        XCTAssertEqual(plan.items[0].choices, [.keepCurrent, .restoreAsCopy])
        let outcome = try await j.restore(plan: plan)
        XCTAssertEqual(outcome.kept, [plan.items[0].entryId])
        XCTAssertEqual(read("a.txt"), "edited by the user", "nothing is overwritten silently")
        let left = await j.allEntries
        XCTAssertEqual(left.count, 1, "a kept entry stays restorable")
    }

    func testEditedSinceRestoreAsCopy() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        try write("a.txt", "edited by the user")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].copyPath, path("a (restored).txt"))
        let outcome = try await j.restore(plan: plan, choices: [plan.items[0].entryId: .restoreAsCopy])
        XCTAssertEqual(outcome.copies.map(\.path), [path("a (restored).txt")])
        XCTAssertEqual(read("a.txt"), "edited by the user")
        XCTAssertEqual(read("a (restored).txt"), "original")
    }

    func testDeletedSinceOffersCopy() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        try FileManager.default.removeItem(atPath: path("a.txt"))
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].status, .changedSince)
        XCTAssertEqual(plan.items[0].reason, "Deleted since the task ran")
        _ = try await j.restore(plan: plan, choices: [plan.items[0].entryId: .restoreAsCopy])
        XCTAssertEqual(read("a (restored).txt"), "original")
    }

    func testCreatedThenEditedCanOnlyBeKeptOrTrashed() async throws {
        let j = try journal()
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.create(path: path("new.txt"))])
        try write("new.txt", "made by the step")
        try await j.seal(taskId: "t", stepId: "s1")
        try write("new.txt", "then edited")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].action, .removeCreated)
        XCTAssertEqual(plan.items[0].choices, [.keepCurrent, .moveToTrash])
        let trashDir = dir + "/trash"
        let outcome = try await j.restore(plan: plan, choices: [plan.items[0].entryId: .moveToTrash], trash: { p in
            let to = trashDir + "/" + (p as NSString).lastPathComponent
            try FileManager.default.moveItem(atPath: p, toPath: to)
            return to
        })
        XCTAssertEqual(outcome.trashed.first?.to, trashDir + "/new.txt")
        XCTAssertFalse(exists("new.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashDir + "/new.txt"), "never deleted outright")
    }

    func testMoveToTrashWithoutTrashKeeps() async throws {
        let j = try journal()
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.create(path: path("new.txt"))])
        try write("new.txt", "made")
        try await j.seal(taskId: "t", stepId: "s1")
        try write("new.txt", "edited")
        let plan = await j.plan(taskId: "t")
        let outcome = try await j.restore(plan: plan, choices: [plan.items[0].entryId: .moveToTrash])
        XCTAssertEqual(outcome.kept.count, 1)
        XCTAssertTrue(exists("new.txt"))
    }

    func testMovedLocationTakenRestoresAsCopy() async throws {
        try write("a.txt", "original")
        let j = try journal()
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.move(from: path("a.txt"), to: path("b.txt"))])
        try FileManager.default.moveItem(atPath: path("a.txt"), toPath: path("b.txt"))
        try await j.seal(taskId: "t", stepId: "s1")
        try write("a.txt", "something new")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].status, .locationTaken)
        XCTAssertEqual(plan.items[0].currentPath, path("b.txt"))
        _ = try await j.restore(plan: plan, choices: [plan.items[0].entryId: .restoreAsCopy])
        XCTAssertEqual(read("a.txt"), "something new")
        XCTAssertEqual(read("a (restored).txt"), "original")
    }

    func testMovedThenGoneCanOnlyBeKept() async throws {
        try write("a.txt", "x")
        let j = try journal()
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.move(from: path("a.txt"), to: nil)])
        try FileManager.default.moveItem(atPath: path("a.txt"), toPath: dir + "/trash/a.txt")
        try await j.seal(taskId: "t", stepId: "s1", moves: [(path("a.txt"), dir + "/trash/a.txt")])
        try FileManager.default.removeItem(atPath: dir + "/trash/a.txt")  // the Trash was emptied
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].status, .gone)
        XCTAssertEqual(plan.items[0].choices, [.keepCurrent])
    }

    func testLaterStepsAcrossTasks() async throws {
        let j = try journal()
        _ = try await j.capture(taskId: "t1", stepId: "s1", targets: [.create(path: path("a.txt"))])
        try write("a.txt", "made by task 1")
        try await j.seal(taskId: "t1", stepId: "s1")
        try await overwrite(j, task: "t2", step: "s1", "a.txt", to: "changed by task 2")
        let plan = await j.plan(taskId: "t1")
        XCTAssertEqual(plan.items[0].status, .changedSince)
        XCTAssertEqual(plan.laterSteps, [RestorePlan.StepRef(taskId: "t2", stepId: "s1")])
        // Restoring task 2 first makes task 1 exact again.
        _ = try await j.restore(plan: await j.plan(taskId: "t2"))
        let again = await j.plan(taskId: "t1")
        XCTAssertEqual(again.items[0].status, .ready)
        XCTAssertTrue(again.laterSteps.isEmpty)
        _ = try await j.restore(plan: again)
        XCTAssertFalse(exists("a.txt"))
    }

    func testSameStepIdInTwoTasksDoesNotMix() async throws {
        try write("a.txt", "1")
        try write("b.txt", "2")
        let j = try journal()
        _ = try await j.capture(taskId: "t1", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        try await overwrite(j, task: "t2", step: "s1", "b.txt", to: "22")
        let t1 = await j.entries(taskId: "t1", stepId: "s1")
        let t2 = await j.entries(taskId: "t2", stepId: "s1")
        XCTAssertEqual(t1.count, 1)
        XCTAssertEqual(t2.count, 1)
        XCTAssertFalse(t1[0].sealed, "sealing task 2's s1 leaves task 1's s1 alone")
    }

    func testChangedAfterPlanningIsNotApplied() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        let plan = await j.plan(taskId: "t")
        try write("a.txt", "edited while the sheet was open")
        let outcome = try await j.restore(plan: plan)
        XCTAssertEqual(outcome.failed.count, 1)
        XCTAssertEqual(read("a.txt"), "edited while the sheet was open")
    }

    func testForgetRemovesCopiesAndReportsIds() async throws {
        try write("a.txt", "original")
        let j = try journal()
        try await overwrite(j, "a.txt", to: "by the step")
        let bytes = await j.bytes(taskId: "t")
        XCTAssertEqual(bytes, 8)
        let removed = try await j.forget(taskId: "t")
        XCTAssertEqual(removed.count, 1)
        let left = await j.allEntries
        XCTAssertTrue(left.isEmpty)
        let stored = try FileManager.default.contentsOfDirectory(atPath: journalDir + "/store")
        XCTAssertTrue(stored.isEmpty)
    }

    func testSettingPlansAWriteBack() async throws {
        let j = try journal()
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.setting(key: "offline", previous: .bool(true))])
        try await j.seal(taskId: "t", stepId: "s1")
        let plan = await j.plan(taskId: "t")
        XCTAssertEqual(plan.items[0].action, .writeSetting)
        let outcome = try await j.restore(plan: plan)
        XCTAssertEqual(outcome.settingsToRestore.first?.key, "offline")
        XCTAssertEqual(outcome.settingsToRestore.first?.value, .bool(true))
    }

    func testCopyPathNaming() {
        var taken: Set<String> = ["/w/a (restored).txt"]
        XCTAssertEqual(Journal.copyPath(for: "/w/a.txt", exists: { taken.contains($0) }), "/w/a (restored 2).txt")
        taken = []
        XCTAssertEqual(Journal.copyPath(for: "/w/Folder", exists: { taken.contains($0) }), "/w/Folder (restored)")
    }
}
