import Foundation
import XCTest
import OpCore
@testable import OpStorage

final class OpStorageTests: XCTestCase {
    func testGenesisHash() {
        XCTAssertEqual(OpStorage.genesisHash.count, 64)
    }
}

#if canImport(CSQLite3) || os(Windows)
final class SQLiteStoreTests: XCTestCase {
    func entry(_ id: String, at time: Double, outcome: NetworkLogEntry.Outcome = .completed, host: String = "huggingface.co",
               status: Int? = 200, detail: String? = nil) -> NetworkLogEntry {
        NetworkLogEntry(id: id, timestamp: Date(timeIntervalSince1970: time), initiator: "modelDownload", purpose: "Download",
                        method: "GET", host: host, path: "/x?token=…", bytesSent: 0, bytesReceived: 1234,
                        payloadSummary: "", outcome: outcome, status: status, detail: detail, durationMs: 12.5)
    }

    func testNetworkLogRoundTripFilterAndPrune() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let day = 86_400.0
        let now = 1_800_000_000.0
        await store.record(entry("old", at: now - 40 * day))
        await store.record(entry("blocked", at: now - 1 * day, outcome: .blocked, host: "tracker.example", status: nil, detail: "domainNotAllowed"))
        await store.record(entry("new", at: now))
        let all = try await store.networkLog()
        XCTAssertEqual(all.map(\.id), ["new", "blocked", "old"])
        XCTAssertEqual(all[0], entry("new", at: now))
        XCTAssertNil(all[1].status)
        XCTAssertEqual(all[1].detail, "domainNotAllowed")
        let blocked = try await store.networkLog(outcome: .blocked)
        XCTAssertEqual(blocked.map(\.id), ["blocked"])
        let hf = try await store.networkLog(host: "huggingface.co")
        XCTAssertEqual(hf.map(\.id), ["new", "old"])
        let removed = try await store.pruneNetworkLog(now: Date(timeIntervalSince1970: now))
        XCTAssertEqual(removed, 1)
        let remaining = try await store.networkLog()
        XCTAssertEqual(remaining.map(\.id), ["new", "blocked"])
    }

    func testStoreReopensAtCurrentVersion() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("op-store-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let store = try SQLiteStore(path: path)
            await store.record(entry("kept", at: 1_800_000_000))
        }
        let reopened = try SQLiteStore(path: path)
        let version = try await reopened.schemaVersionOnDisk()
        XCTAssertEqual(version, 2)
        let ids = try await reopened.networkLog().map(\.id)
        XCTAssertEqual(ids, ["kept"])
    }

    func testSchemaIsCreated() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let version = try await store.schemaVersionOnDisk()
        XCTAssertEqual(version, SQLiteStore.schemaVersion)
    }

    func testTasksRoundTripNewestFirst() async throws {
        let store = try SQLiteStore(path: ":memory:")
        try await store.insert(TaskRecord(id: "a", createdAt: 1, input: "merge these PDFs"))
        try await store.insert(TaskRecord(id: "b", createdAt: 2, input: "volume 40 — “quotes” and emoji 📄", inputMode: "voice"))
        try await store.updateStatus(taskId: "a", to: .succeeded, at: 3)
        let tasks = try await store.recentTasks()
        XCTAssertEqual(tasks.map(\.id), ["b", "a"])
        XCTAssertEqual(tasks[0].input, "volume 40 — “quotes” and emoji 📄")
        XCTAssertEqual(tasks[0].inputMode, "voice")
        XCTAssertEqual(tasks[1].status, .succeeded)
        XCTAssertEqual(tasks[1].updatedAt, 3)
    }

    func testDuplicateTaskIdFails() async throws {
        let store = try SQLiteStore(path: ":memory:")
        try await store.insert(TaskRecord(id: "a", createdAt: 1, input: "x"))
        do {
            try await store.insert(TaskRecord(id: "a", createdAt: 2, input: "y"))
            XCTFail("expected a constraint error")
        } catch StoreError.sql {
        }
    }

    func testSettingsUpsert() async throws {
        let store = try SQLiteStore(path: ":memory:")
        let empty = try await store.setting("defaultInputMode")
        XCTAssertNil(empty)
        try await store.setSetting("defaultInputMode", "text")
        try await store.setSetting("defaultInputMode", "lastUsed")
        let value = try await store.setting("defaultInputMode")
        XCTAssertEqual(value, "lastUsed")
    }

    func testReopenKeepsData() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("op-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let store = try SQLiteStore(path: path)
            try await store.insert(TaskRecord(id: "keep", createdAt: 1, input: "persist me"))
        }
        let reopened = try SQLiteStore(path: path)
        let tasks = try await reopened.recentTasks()
        XCTAssertEqual(tasks.map(\.id), ["keep"])
    }

    func testImportTasksSkipsKnownIdsAndCanRepeat() async throws {
        let store = try SQLiteStore(path: ":memory:")
        try await store.insert(TaskRecord(id: "a", createdAt: 1, input: "already here"))
        let batch = [TaskRecord(id: "a", createdAt: 1, input: "duplicate"),
                     TaskRecord(id: "b", createdAt: 2, input: "new one")]
        let added = try await store.importTasks(batch)
        XCTAssertEqual(added, 1)
        let again = try await store.importTasks(batch)
        XCTAssertEqual(again, 0)
        let tasks = try await store.recentTasks()
        XCTAssertEqual(tasks.map(\.input), ["new one", "already here"])
    }

    func testLibraryVersionIsReported() {
        XCTAssertTrue(SQLiteStore.libraryVersion.hasPrefix("3."), SQLiteStore.libraryVersion)
    }
}
#endif
