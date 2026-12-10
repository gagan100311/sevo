import Foundation
import XCTest
import OpCore
@testable import OpJournal

/// Real files, with free space and clone support simulated.
struct TestFS: JournalFileSystem {
    let base = LocalFileSystem()
    var free: Int64 = 100 * JournalLimits.gb
    var clones = false
    func exists(_ p: String) -> Bool { base.exists(p) }
    func isDirectory(_ p: String) -> Bool { base.isDirectory(p) }
    func size(_ p: String) throws -> Int64 { try base.size(p) }
    func freeSpace(at p: String) throws -> Int64 { free }
    func clone(_ s: String, to d: String) throws { if clones { try base.copy(s, to: d) } else { throw JournalFileSystemError.cloneUnsupported } }
    func canClone(_ p: String) -> Bool { clones }
    func copy(_ s: String, to d: String) throws { try base.copy(s, to: d) }
    func move(_ s: String, to d: String) throws { try base.move(s, to: d) }
    func remove(_ p: String) throws { try base.remove(p) }
    func createDirectory(_ p: String) throws { try base.createDirectory(p) }
    func checksum(_ p: String) throws -> String { try base.checksum(p) }
    func read(_ p: String) throws -> Data { try base.read(p) }
    func write(_ d: Data, to p: String) throws { try base.write(d, to: p) }
    func fingerprint(_ p: String) -> (exists: Bool, size: Int64?, modified: Double?, inode: UInt64?) { base.fingerprint(p) }
}

final class JournalTests: XCTestCase {
    var dir = ""
    var journalDir: String { dir + "/journal" }

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-journal-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir + "/work", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: dir + "/work/" + name)) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: dir + "/work/" + name))).map { String(decoding: $0, as: UTF8.self) } }
    func path(_ name: String) -> String { dir + "/work/" + name }

    func testSnapshotAndRestoreOverwrite() async throws {
        try write("a.txt", "original")
        let j = try Journal(root: journalDir, fileSystem: TestFS())
        let entries = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        guard case .snapshot(_, _, let method) = entries[0].kind else { return XCTFail() }
        XCTAssertEqual(method, .copy)
        XCTAssertEqual(entries[0].bytes, 8)
        try write("a.txt", "changed")
        try await j.seal(taskId: "t", stepId: "s1")
        let report = try await j.restore(stepId: "s1")
        XCTAssertTrue(report.isComplete)
        XCTAssertEqual(read("a.txt"), "original")
        let left = await j.allEntries
        XCTAssertTrue(left.isEmpty, "restored entries leave the index")
    }

    func testCloneCountsNoBytes() async throws {
        try write("a.txt", "original")
        let j = try Journal(root: journalDir, fileSystem: TestFS(clones: true))
        let e = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        XCTAssertEqual(e[0].bytes, 0)
        guard case .snapshot(_, _, .clone) = e[0].kind else { return XCTFail() }
    }

    func testConflictWhenEditedAfterStep() async throws {
        try write("a.txt", "original")
        let j = try Journal(root: journalDir, fileSystem: TestFS())
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        try write("a.txt", "by the step")
        try await j.seal(taskId: "t", stepId: "s1")
        try write("a.txt", "edited later by the user")
        let report = try await j.restore(stepId: "s1")
        XCTAssertEqual(report.conflicts.count, 1)
        XCTAssertEqual(read("a.txt"), "edited later by the user")
        let forced = try await j.restore(stepId: "s1", force: true)
        XCTAssertTrue(forced.isComplete)
        XCTAssertEqual(read("a.txt"), "original")
    }

    func testMoveAndCreateUndo() async throws {
        try write("a.txt", "x")
        let j = try Journal(root: journalDir, fileSystem: TestFS())
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.move(from: path("a.txt"), to: path("b.txt")), .create(path: path("new"))])
        try FileManager.default.moveItem(atPath: path("a.txt"), toPath: path("b.txt"))
        try FileManager.default.createDirectory(atPath: path("new"), withIntermediateDirectories: false)
        try await j.seal(taskId: "t", stepId: "s1")
        let r = try await j.restore(taskId: "t")
        XCTAssertTrue(r.isComplete, "\(r.conflicts)")
        XCTAssertEqual(read("a.txt"), "x")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("b.txt")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("new")))
    }

    func testMoveBackRefusedWhenOriginalTaken() async throws {
        try write("a.txt", "x")
        let j = try Journal(root: journalDir, fileSystem: TestFS())
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.move(from: path("a.txt"), to: path("b.txt"))])
        try FileManager.default.moveItem(atPath: path("a.txt"), toPath: path("b.txt"))
        try await j.seal(taskId: "t", stepId: "s1")
        try write("a.txt", "a new file with the old name")
        let r = try await j.restore(stepId: "s1")
        XCTAssertEqual(r.conflicts.count, 1)
        XCTAssertEqual(read("a.txt"), "a new file with the old name")
    }

    func testTrashMoveRecordedAtSeal() async throws {
        try write("a.txt", "x")
        let j = try Journal(root: journalDir, fileSystem: TestFS())
        _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.move(from: path("a.txt"), to: nil)])
        try FileManager.default.createDirectory(atPath: dir + "/trash", withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: path("a.txt"), toPath: dir + "/trash/a.txt")
        try await j.seal(taskId: "t", stepId: "s1", moves: [(path("a.txt"), dir + "/trash/a.txt")])
        let count = await j.entries(taskId: "t", stepId: "s1").count
        XCTAssertEqual(count, 1)
        _ = try await j.restore(stepId: "s1")
        XCTAssertEqual(read("a.txt"), "x")
    }

    func testLowDiskSpaceRefusesCapture() async throws {
        try write("a.txt", String(repeating: "x", count: 1000))
        let j = try Journal(root: journalDir, fileSystem: TestFS(free: 5 * JournalLimits.gb + 500))
        let pre = await j.preflight(taskId: "t", targets: [.modify(path: path("a.txt"))])
        XCTAssertEqual(pre, .lowDiskSpace(needed: 1000, free: 5 * JournalLimits.gb + 500))
        do { _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt"))]); XCTFail() }
        catch { XCTAssertEqual((error as? CaptureFailure)?.reclassificationReason, .lowDiskSpace) }
        let none = await j.allEntries
        XCTAssertTrue(none.isEmpty)
    }

    func testPerTaskCapIsCumulativeAndAllOrNothing() async throws {
        try write("a.txt", String(repeating: "x", count: 600))
        try write("b.txt", String(repeating: "y", count: 600))
        let limits = JournalLimits(perTaskCopyCap: 1000)
        let j = try Journal(root: journalDir, limits: limits, fileSystem: TestFS())
        do {
            _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt")), .modify(path: path("b.txt"))])
            XCTFail()
        } catch { XCTAssertEqual(error as? CaptureFailure, .sizeCap(needed: 1200, cap: 1000)) }
        let none = await j.allEntries
        XCTAssertTrue(none.isEmpty)
        let stored = try FileManager.default.contentsOfDirectory(atPath: journalDir + "/store")
        XCTAssertTrue(stored.isEmpty, "partial capture removed")
        // Another task has its own cap.
        _ = try await j.capture(taskId: "t2", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        let pre = await j.preflight(taskId: "t2", targets: [.modify(path: path("b.txt"))])
        XCTAssertEqual(pre, .sizeCap(needed: 1200, cap: 1000))
    }

    func testRetentionByAgeAndSize() async throws {
        let clock = TestClock()
        try write("a.txt", String(repeating: "x", count: 100))
        let j = try Journal(root: journalDir, limits: JournalLimits(maxAge: 30 * 86_400, maxTotalBytes: 150), fileSystem: TestFS(),
                            now: { clock.now })
        let old = try await j.capture(taskId: "t1", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        clock.t += 31 * 86_400
        let removedByAge = try await j.prune()
        XCTAssertEqual(removedByAge, old.map(\.id))
        let e1 = try await j.capture(taskId: "t2", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        clock.t += 1
        _ = try await j.capture(taskId: "t3", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        let removedBySize = try await j.prune()
        XCTAssertEqual(removedBySize, e1.map(\.id), "oldest goes first when over 150 bytes")
        let total = await j.totalBytes
        XCTAssertEqual(total, 100)
    }

    func testIndexPersists() async throws {
        try write("a.txt", "x")
        do {
            let j = try Journal(root: journalDir, fileSystem: TestFS())
            _ = try await j.capture(taskId: "t", stepId: "s1", targets: [.modify(path: path("a.txt"))])
        }
        let reopened = try Journal(root: journalDir, fileSystem: TestFS())
        let count = await reopened.allEntries.count
        XCTAssertEqual(count, 1)
    }

    func testPRDDefaults() {
        let d = JournalLimits.prdDefaults
        XCTAssertEqual(d.perTaskCopyCap, 2 * JournalLimits.gb)
        XCTAssertEqual(d.freeSpaceFloor, 5 * JournalLimits.gb)
        XCTAssertEqual(d.maxAge, 30 * 86_400)
        XCTAssertEqual(d.maxTotalBytes, 10 * JournalLimits.gb)
    }
}

final class TestClock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_796_000_000)
    var now: Date { t }
}
