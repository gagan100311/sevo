import Foundation
import XCTest
@testable import OpStorage

final class OpStorageTests: XCTestCase {
    func testGenesisHash() {
        XCTAssertEqual(OpStorage.genesisHash.count, 64)
    }
}

#if canImport(CSQLite3)
final class SQLiteStoreTests: XCTestCase {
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
}
#endif
