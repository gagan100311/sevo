import Foundation
import XCTest
@testable import OpKnowledge

final class PlaceholderTests: XCTestCase {
    func testPlaceholdersAreNameOnlyAndNeverRead() throws {
        let dir = try TempDir()
        try dir.write("cloud/local.txt", "kept locally: orchid")
        try dir.write("cloud/remote.txt", "not downloaded: orchid")
        let index = try KnowledgeIndex(path: ":memory:")
        let scanner = FolderScanner(rules: ScanRules(excludedRoots: []), isPlaceholder: { $0.hasSuffix("remote.txt") })
        let service = KnowledgeService(index: index, scanner: scanner)
        try service.addFolder(dir.path + "/cloud")
        let report = try XCTUnwrap(service.scan().values.first)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(try index.search("orchid").map(\.path), [dir.path + "/cloud/local.txt"])
        let remote = try XCTUnwrap(index.file(at: dir.path + "/cloud/remote.txt"))
        XCTAssertEqual(remote.skipReason, CloudPlaceholder.skipReason)
        XCTAssertNil(remote.contentHash, "a placeholder must not be read, even to hash it")
        XCTAssertEqual(try index.search("remote").first?.match, .name)
        // Still a placeholder: left alone.
        XCTAssertEqual(try service.scan().values.first?.unchanged, 2)
    }

    func testDownloadedPlaceholderGetsIndexed() throws {
        let dir = try TempDir()
        try dir.write("cloud/report.txt", "quarterly figures")
        final class Flag: @unchecked Sendable { var remote = true }
        let flag = Flag()
        let index = try KnowledgeIndex(path: ":memory:")
        let service = KnowledgeService(index: index, scanner: FolderScanner(rules: ScanRules(excludedRoots: []),
                                                                            isPlaceholder: { _ in flag.remote }))
        try service.addFolder(dir.path + "/cloud")
        try service.scan()
        XCTAssertTrue(try index.search("quarterly").isEmpty)
        flag.remote = false  // the user downloaded it; size and time may be unchanged
        XCTAssertEqual(try service.scan().values.first?.updated, 1)
        XCTAssertEqual(try index.search("quarterly").count, 1)
    }

    func testRealFilesAreNotPlaceholders() throws {
        let dir = try TempDir()
        try dir.write("a.txt", "x")
        XCTAssertFalse(CloudPlaceholder.isPlaceholder(dir.path + "/a.txt"))
        XCTAssertFalse(CloudPlaceholder.isPlaceholder(dir.path + "/missing.txt"))
        CloudPlaceholder.preventDownloadsOnThisThread()
        XCTAssertEqual(FileManager.default.contents(atPath: dir.path + "/a.txt"), Data("x".utf8))
    }
}

final class KnowledgeSchedulerTests: XCTestCase {
    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    func makeService(_ dir: TempDir) throws -> KnowledgeService {
        KnowledgeService(index: try KnowledgeIndex(path: ":memory:"), scanner: FolderScanner(rules: ScanRules(excludedRoots: [])))
    }

    func testPowerRules() {
        XCTAssertTrue(PowerState.pluggedIn.allowsIndexing)
        XCTAssertFalse(PowerState(lowPowerMode: true).allowsIndexing)
        XCTAssertFalse(PowerState(onBattery: true, batteryLevel: 0.15).allowsIndexing)
        XCTAssertTrue(PowerState(onBattery: true, batteryLevel: 0.5).allowsIndexing)
        XCTAssertTrue(PowerState(onBattery: true, batteryLevel: nil).allowsIndexing)
    }

    func testFullScanAtStartThenEverySixHours() throws {
        let dir = try TempDir()
        try dir.write("d/a.txt", "alpha")
        let service = try makeService(dir)
        try service.addFolder(dir.path + "/d")
        let scheduler = KnowledgeScheduler(service: service)
        let t0 = Date()
        XCTAssertEqual(scheduler.runDue(now: t0), [dir.path + "/d"])
        XCTAssertEqual(try service.index.search("alpha").count, 1)
        XCTAssertEqual(scheduler.runDue(now: t0.addingTimeInterval(60)), [])
        XCTAssertEqual(scheduler.runDue(now: t0.addingTimeInterval(KnowledgeScheduler.fullScanInterval)), [dir.path + "/d"])
    }

    func testChangeEventsAreDebouncedPerFolder() throws {
        let dir = try TempDir()
        try dir.write("a/x.txt", "one")
        try dir.write("b/y.txt", "two")
        let service = try makeService(dir)
        try service.addFolder(dir.path + "/a")
        try service.addFolder(dir.path + "/b")
        let scheduler = KnowledgeScheduler(service: service)
        let t0 = Date()
        scheduler.runDue(now: t0)
        try dir.write("a/new.txt", "fresh pineapple")
        scheduler.noteChange(at: dir.path + "/a/new.txt", now: t0.addingTimeInterval(10))
        scheduler.noteChange(at: dir.path + "/a/new.txt", now: t0.addingTimeInterval(11))
        scheduler.noteChange(at: "/somewhere/else.txt", now: t0.addingTimeInterval(11))
        XCTAssertEqual(scheduler.runDue(now: t0.addingTimeInterval(11)), [], "still inside the debounce")
        XCTAssertEqual(scheduler.runDue(now: t0.addingTimeInterval(12.5)), [dir.path + "/a"])
        XCTAssertEqual(try service.index.search("pineapple").count, 1)
        XCTAssertEqual(scheduler.runDue(now: t0.addingTimeInterval(20)), [])
    }

    func testPausesForUserAndPowerAndKeepsWorkDue() throws {
        let dir = try TempDir()
        try dir.write("d/a.txt", "mango")
        let service = try makeService(dir)
        try service.addFolder(dir.path + "/d")
        let power = Box(PowerState(lowPowerMode: true))
        let activity = Box<[KnowledgeActivity]>([])
        let scheduler = KnowledgeScheduler(service: service, power: { power.value }, onActivity: { activity.value.append($0) })
        let t0 = Date()
        XCTAssertEqual(scheduler.runDue(now: t0), [])
        XCTAssertEqual(activity.value.last, .paused(.lowPower))
        power.value = PowerState(onBattery: true, batteryLevel: 0.1)
        XCTAssertEqual(scheduler.runDue(now: t0), [])
        XCTAssertEqual(activity.value.last, .paused(.battery))
        power.value = .pluggedIn
        scheduler.setPausedByUser(true)
        XCTAssertEqual(scheduler.runDue(now: t0), [])
        XCTAssertEqual(activity.value.last, .paused(.byUser))
        XCTAssertTrue(try service.index.search("mango").isEmpty)
        scheduler.setPausedByUser(false)
        XCTAssertEqual(scheduler.runDue(now: t0), [dir.path + "/d"])
        XCTAssertEqual(activity.value.last, .idle)
        XCTAssertTrue(activity.value.contains(.scanning(folder: dir.path + "/d")))
        XCTAssertEqual(try service.index.search("mango").count, 1)
    }

    func testPausedFolderIsNotScanned() throws {
        let dir = try TempDir()
        try dir.write("d/a.txt", "kiwi")
        let service = try makeService(dir)
        try service.addFolder(dir.path + "/d")
        try service.index.setState(.paused, for: dir.path + "/d")
        let scheduler = KnowledgeScheduler(service: service)
        XCTAssertEqual(scheduler.runDue(), [])
        XCTAssertTrue(try service.index.search("kiwi").isEmpty)
    }

    func testBackgroundQueueScansAfterStartAndScanSoon() throws {
        let dir = try TempDir()
        try dir.write("d/a.txt", "papaya")
        let service = try makeService(dir)
        try service.addFolder(dir.path + "/d")
        let scanned = expectation(description: "scanned")
        scanned.assertForOverFulfill = false
        let scheduler = KnowledgeScheduler(service: service, onScanned: { _, _ in scanned.fulfill() })
        scheduler.start()
        wait(for: [scanned], timeout: 10)
        XCTAssertEqual(try service.index.search("papaya").count, 1)

        try dir.write("d/b.txt", "guava")
        let again = expectation(description: "rescanned")
        again.assertForOverFulfill = false
        let scheduler2 = KnowledgeScheduler(service: service, onScanned: { _, report in if report.added > 0 { again.fulfill() } })
        scheduler2.start()
        scheduler2.scanSoon(dir.path + "/d")
        wait(for: [again], timeout: 10)
        XCTAssertEqual(try service.index.search("guava").count, 1)
        scheduler.stop()
        scheduler2.stop()
    }
}
