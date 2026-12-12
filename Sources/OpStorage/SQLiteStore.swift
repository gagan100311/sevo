#if canImport(CSQLite3) || canImport(CSQLiteVendored)
#if canImport(CSQLite3)
import CSQLite3
#else
import CSQLiteVendored
#endif
import Foundation
import OpCore

/// Local SQLite store for tasks, settings and receipts. One connection, used
/// from one actor. WAL mode; schema versioned with PRAGMA user_version.
public actor SQLiteStore {
    public static let schemaVersion: Int32 = 2

    /// The SQLite library in use, e.g. "3.54.0" (the vendored copy on Windows).
    public static var libraryVersion: String { String(cString: sqlite3_libversion()) }

    private let connection: Connection

    /// Opens or creates the store. Pass ":memory:" for tests.
    public init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close(handle)
            throw StoreError.open(message)
        }
        connection = Connection(handle)
        try Self.exec(handle, "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
        try Self.migrate(handle)
    }

    // MARK: Schema

    private static func migrate(_ db: OpaquePointer) throws {
        let current = try userVersion(db)
        if current < 1 {
            try exec(db, """
            BEGIN;
            CREATE TABLE tasks (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                input TEXT NOT NULL,
                input_mode TEXT NOT NULL,
                status TEXT NOT NULL
            );
            CREATE INDEX tasks_created ON tasks(created_at DESC);
            CREATE TABLE settings (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE TABLE receipts (
                sequence INTEGER PRIMARY KEY,
                receipt_id TEXT NOT NULL UNIQUE,
                task_id TEXT NOT NULL REFERENCES tasks(id),
                json TEXT NOT NULL,
                prev_hash TEXT NOT NULL,
                hash TEXT NOT NULL
            );
            PRAGMA user_version = 1;
            COMMIT;
            """)
        }
        if current < 2 {
            // M4: the network activity log. Local only; pruned by age (default 30 days).
            try exec(db, """
            BEGIN;
            CREATE TABLE network_log (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                initiator TEXT NOT NULL,
                purpose TEXT NOT NULL,
                method TEXT NOT NULL,
                host TEXT NOT NULL,
                path TEXT NOT NULL,
                bytes_sent INTEGER NOT NULL,
                bytes_received INTEGER NOT NULL,
                payload_summary TEXT NOT NULL,
                outcome TEXT NOT NULL,
                status INTEGER,
                detail TEXT,
                duration_ms REAL NOT NULL,
                redirected_from TEXT
            );
            CREATE INDEX network_log_time ON network_log(timestamp DESC);
            PRAGMA user_version = 2;
            COMMIT;
            """)
        }
    }

    private static func userVersion(_ db: OpaquePointer) throws -> Int32 {
        let statement = try Statement(db, "PRAGMA user_version;")
        guard try statement.step() else { return 0 }
        return statement.int32(0)
    }

    public func schemaVersionOnDisk() throws -> Int32 {
        try Self.userVersion(try handle())
    }

    // MARK: Tasks

    public func insert(_ task: TaskRecord) throws {
        let s = try Statement(try handle(), "INSERT INTO tasks (id, created_at, updated_at, input, input_mode, status) VALUES (?, ?, ?, ?, ?, ?);")
        s.bind(1, task.id)
        s.bind(2, task.createdAt)
        s.bind(3, task.updatedAt)
        s.bind(4, task.input)
        s.bind(5, task.inputMode)
        s.bind(6, task.status.rawValue)
        _ = try s.step()
    }

    /// Inserts tasks that are not stored yet (matched by id) in one transaction, e.g. when
    /// importing an older task log. Returns how many were added. Safe to repeat.
    @discardableResult
    public func importTasks(_ tasks: [TaskRecord]) throws -> Int {
        let db = try handle()
        try Self.exec(db, "BEGIN IMMEDIATE;")
        do {
            var added = 0
            for task in tasks {
                let s = try Statement(db, "INSERT OR IGNORE INTO tasks (id, created_at, updated_at, input, input_mode, status) VALUES (?, ?, ?, ?, ?, ?);")
                s.bind(1, task.id)
                s.bind(2, task.createdAt)
                s.bind(3, task.updatedAt)
                s.bind(4, task.input)
                s.bind(5, task.inputMode)
                s.bind(6, task.status.rawValue)
                _ = try s.step()
                added += Int(sqlite3_changes(db))
            }
            try Self.exec(db, "COMMIT;")
            return added
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
    }

    public func updateStatus(taskId: String, to status: TaskStatus, at time: Double) throws {
        let s = try Statement(try handle(), "UPDATE tasks SET status = ?, updated_at = ? WHERE id = ?;")
        s.bind(1, status.rawValue)
        s.bind(2, time)
        s.bind(3, taskId)
        _ = try s.step()
    }

    public func task(id: String) throws -> TaskRecord? {
        let s = try Statement(try handle(), "SELECT id, created_at, updated_at, input, input_mode, status FROM tasks WHERE id = ?;")
        s.bind(1, id)
        guard try s.step() else { return nil }
        return TaskRecord(id: s.text(0), createdAt: s.double(1), updatedAt: s.double(2), input: s.text(3), inputMode: s.text(4),
                          status: TaskStatus(rawValue: s.text(5)) ?? .failed)
    }

    public func recentTasks(limit: Int = 50) throws -> [TaskRecord] {
        let s = try Statement(try handle(), "SELECT id, created_at, updated_at, input, input_mode, status FROM tasks ORDER BY created_at DESC LIMIT ?;")
        s.bind(1, Int64(limit))
        var rows: [TaskRecord] = []
        while try s.step() {
            rows.append(TaskRecord(
                id: s.text(0), createdAt: s.double(1), updatedAt: s.double(2),
                input: s.text(3), inputMode: s.text(4),
                status: TaskStatus(rawValue: s.text(5)) ?? .failed
            ))
        }
        return rows
    }

    // MARK: Settings

    public func setting(_ key: String) throws -> String? {
        let s = try Statement(try handle(), "SELECT value FROM settings WHERE key = ?;")
        s.bind(1, key)
        return try s.step() ? s.text(0) : nil
    }

    public func setSetting(_ key: String, _ value: String) throws {
        let s = try Statement(try handle(), "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
        s.bind(1, key)
        s.bind(2, value)
        _ = try s.step()
    }

    // MARK: Network activity log

    public static let defaultNetworkLogRetentionDays = 30

    public func appendNetworkLog(_ e: NetworkLogEntry) throws {
        let s = try Statement(try handle(), """
            INSERT INTO network_log (id, timestamp, initiator, purpose, method, host, path, bytes_sent, bytes_received,
                payload_summary, outcome, status, detail, duration_ms, redirected_from)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """)
        s.bind(1, e.id)
        s.bind(2, e.timestamp.timeIntervalSince1970)
        s.bind(3, e.initiator)
        s.bind(4, e.purpose)
        s.bind(5, e.method)
        s.bind(6, e.host)
        s.bind(7, e.path)
        s.bind(8, Int64(e.bytesSent))
        s.bind(9, Int64(e.bytesReceived))
        s.bind(10, e.payloadSummary)
        s.bind(11, e.outcome.rawValue)
        s.bindOptional(12, e.status.map(Int64.init))
        s.bindOptional(13, e.detail)
        s.bind(14, e.durationMs)
        s.bindOptional(15, e.redirectedFrom)
        _ = try s.step()
    }

    /// Newest first. `outcome` and `host` filter when given.
    public func networkLog(limit: Int = 500, outcome: NetworkLogEntry.Outcome? = nil, host: String? = nil) throws -> [NetworkLogEntry] {
        var sql = """
            SELECT id, timestamp, initiator, purpose, method, host, path, bytes_sent, bytes_received,
                payload_summary, outcome, status, detail, duration_ms, redirected_from FROM network_log
            """
        var conditions: [String] = []
        if outcome != nil { conditions.append("outcome = ?") }
        if host != nil { conditions.append("host = ?") }
        if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
        sql += " ORDER BY timestamp DESC, rowid DESC LIMIT ?;"
        let s = try Statement(try handle(), sql)
        var index: Int32 = 1
        if let outcome { s.bind(index, outcome.rawValue); index += 1 }
        if let host { s.bind(index, host); index += 1 }
        s.bind(index, Int64(limit))
        var rows: [NetworkLogEntry] = []
        while try s.step() {
            rows.append(NetworkLogEntry(
                id: s.text(0), timestamp: Date(timeIntervalSince1970: s.double(1)), initiator: s.text(2),
                purpose: s.text(3), method: s.text(4), host: s.text(5), path: s.text(6),
                bytesSent: Int(s.int64(7)), bytesReceived: Int(s.int64(8)), payloadSummary: s.text(9),
                outcome: NetworkLogEntry.Outcome(rawValue: s.text(10)) ?? .failed,
                status: s.isNull(11) ? nil : Int(s.int64(11)), detail: s.isNull(12) ? nil : s.text(12),
                durationMs: s.double(13), redirectedFrom: s.isNull(14) ? nil : s.text(14)))
        }
        return rows
    }

    /// Deletes entries older than `days` before `now`; returns how many were removed.
    @discardableResult
    public func pruneNetworkLog(olderThanDays days: Int = SQLiteStore.defaultNetworkLogRetentionDays, now: Date = Date()) throws -> Int {
        let cutoff = now.timeIntervalSince1970 - Double(days) * 86_400
        let s = try Statement(try handle(), "DELETE FROM network_log WHERE timestamp < ?;")
        s.bind(1, cutoff)
        _ = try s.step()
        return Int(sqlite3_changes(try handle()))
    }

    // MARK: Action receipts

    /// Appends a receipt that `ReceiptChain` has already numbered and hashed. The task must exist.
    public func appendReceipt(_ receipt: ActionReceipt) throws {
        let s = try Statement(try handle(), "INSERT INTO receipts (sequence, receipt_id, task_id, json, prev_hash, hash) VALUES (?, ?, ?, ?, ?, ?);")
        s.bind(1, Int64(receipt.sequence))
        s.bind(2, receipt.receiptId)
        s.bind(3, receipt.taskId)
        s.bind(4, try CanonicalJSON.string(receipt))
        s.bind(5, receipt.prevHash)
        s.bind(6, receipt.hash)
        _ = try s.step()
    }

    public func lastReceipt() throws -> ActionReceipt? {
        let s = try Statement(try handle(), "SELECT json FROM receipts ORDER BY sequence DESC LIMIT 1;")
        return try s.step() ? try Self.decodeReceipt(s.text(0)) : nil
    }

    /// In sequence order; all receipts, or one task's.
    public func receipts(taskId: String? = nil) throws -> [ActionReceipt] {
        let s = try Statement(try handle(), taskId == nil
            ? "SELECT json FROM receipts ORDER BY sequence;"
            : "SELECT json FROM receipts WHERE task_id = ? ORDER BY sequence;")
        if let taskId { s.bind(1, taskId) }
        var rows: [ActionReceipt] = []
        while try s.step() { rows.append(try Self.decodeReceipt(s.text(0))) }
        return rows
    }

    /// After journal retention removes entries, marks the receipts that pointed at them as no
    /// longer restorable. `restorable` is outside the hash, so the chain stays valid.
    @discardableResult
    public func markUnrestorable(journalEntryIds: [String]) throws -> Int {
        let removed = Set(journalEntryIds)
        guard !removed.isEmpty else { return 0 }
        var changed = 0
        for receipt in try receipts() where receipt.restorable && !removed.isDisjoint(with: receipt.journalEntryIds) {
            var updated = receipt
            updated.restorable = false
            let s = try Statement(try handle(), "UPDATE receipts SET json = ? WHERE receipt_id = ?;")
            s.bind(1, try CanonicalJSON.string(updated))
            s.bind(2, receipt.receiptId)
            _ = try s.step()
            changed += 1
        }
        return changed
    }

    // MARK: History retention (M7)

    public static let receiptCheckpointKey = "receipts.checkpoint"
    public static let historyClearedKey = "history.clearedAt"
    /// Receipts and the task list are kept a year by default (M7 decision 2).
    public static let defaultHistoryRetentionDays = 365

    /// Where the kept receipt chain starts, when older receipts were removed.
    public func receiptCheckpoint() throws -> ReceiptCheckpoint? {
        guard let text = try setting(Self.receiptCheckpointKey) else { return nil }
        return try JSONDecoder().decode(ReceiptCheckpoint.self, from: Data(text.utf8))
    }

    /// Removes tasks created before `cutoff` and their receipts. Receipts go as a prefix of the
    /// chain (everything up to the newest receipt of an old task), and the last removed receipt
    /// becomes the checkpoint, so the rest still verifies. Returns the number of receipts removed.
    @discardableResult
    public func pruneHistory(olderThan cutoff: Double) throws -> Int {
        let db = try handle()
        let last = try Statement(db, """
            SELECT r.sequence, r.hash FROM receipts r JOIN tasks t ON t.id = r.task_id
            WHERE t.created_at < ? ORDER BY r.sequence DESC LIMIT 1;
            """)
        last.bind(1, cutoff)
        var newest: (Int64, String)?
        if try last.step() { newest = (last.int64(0), last.text(1)) }
        // Never empty the chain: the next receipt must still link to the one before it. If every
        // receipt is old, keep the newest and checkpoint at its predecessor.
        let top = try Statement(db, "SELECT sequence, prev_hash FROM receipts ORDER BY sequence DESC LIMIT 1;")
        if let n = newest, try top.step(), top.int64(0) == n.0 {
            newest = n.0 > 0 ? (n.0 - 1, top.text(1)) : nil
        }
        var removed = 0
        try Self.exec(db, "BEGIN;")
        do {
            if let (sequence, hash) = newest {
                let checkpoint = ReceiptCheckpoint(sequence: Int(sequence), hash: hash)
                let count = try Statement(db, "SELECT COUNT(*) FROM receipts WHERE sequence <= ?;")
                count.bind(1, sequence)
                if try count.step() { removed = Int(count.int64(0)) }
                let delete = try Statement(db, "DELETE FROM receipts WHERE sequence <= ?;")
                delete.bind(1, sequence)
                _ = try delete.step()
                let save = try Statement(db, "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
                save.bind(1, Self.receiptCheckpointKey)
                save.bind(2, try CanonicalJSON.string(checkpoint))
                _ = try save.step()
            }
            let tasks = try Statement(db, "DELETE FROM tasks WHERE created_at < ? AND id NOT IN (SELECT task_id FROM receipts);")
            tasks.bind(1, cutoff)
            _ = try tasks.step()
            try Self.exec(db, "COMMIT;")
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
        return removed
    }

    /// "Clear history": removes every receipt and task. The next receipt starts a new chain from
    /// the genesis hash; the time of the clear is recorded so the gap is explained, not hidden.
    public func clearHistory(at time: Date = Date()) throws {
        let db = try handle()
        try Self.exec(db, "BEGIN;")
        do {
            try Self.exec(db, "DELETE FROM receipts; DELETE FROM tasks;")
            let drop = try Statement(db, "DELETE FROM settings WHERE key = ?;")
            drop.bind(1, Self.receiptCheckpointKey)
            _ = try drop.step()
            let save = try Statement(db, "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;")
            save.bind(1, Self.historyClearedKey)
            save.bind(2, Timestamp.string(time))
            _ = try save.step()
            try Self.exec(db, "COMMIT;")
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
    }

    private static func decodeReceipt(_ json: String) throws -> ActionReceipt {
        try JSONDecoder().decode(ActionReceipt.self, from: Data(json.utf8))
    }

    // MARK: Helpers

    private func handle() throws -> OpaquePointer {
        connection.pointer
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "code \(rc)"
            sqlite3_free(error)
            throw StoreError.sql(message, code: rc)
        }
    }
}

/// Owns the sqlite3 handle and closes it when the store goes away. Only the
/// owning actor touches it, which is why the unchecked Sendable is sound.
final class Connection: @unchecked Sendable {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { sqlite3_close(pointer) }
}

/// Thin prepared-statement wrapper. Not shared across threads.
final class Statement {
    private let db: OpaquePointer
    private var statement: OpaquePointer?

    // SQLITE_TRANSIENT tells SQLite to copy bound strings.
    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        let rc = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard rc == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(db)), code: rc) }
    }

    deinit { sqlite3_finalize(statement) }

    func bind(_ index: Int32, _ value: String) { sqlite3_bind_text(statement, index, value, -1, Self.transient) }
    func bind(_ index: Int32, _ value: Double) { sqlite3_bind_double(statement, index, value) }
    func bind(_ index: Int32, _ value: Int64) { sqlite3_bind_int64(statement, index, value) }
    func bindOptional(_ index: Int32, _ value: String?) {
        if let value { bind(index, value) } else { sqlite3_bind_null(statement, index) }
    }
    func bindOptional(_ index: Int32, _ value: Int64?) {
        if let value { bind(index, value) } else { sqlite3_bind_null(statement, index) }
    }

    /// Returns true when a row is available, false when done.
    func step() throws -> Bool {
        let rc = sqlite3_step(statement)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw StoreError.sql(String(cString: sqlite3_errmsg(db)), code: rc)
        }
    }

    func text(_ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: pointer)
    }

    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func int32(_ column: Int32) -> Int32 { sqlite3_column_int(statement, column) }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
}
#endif

#if canImport(CSQLite3) || canImport(CSQLiteVendored)
/// The app's network activity log lives in the store.
extension SQLiteStore: NetworkLogSink {
    public func record(_ entry: NetworkLogEntry) {
        // Logging must never break a request; a failed insert is dropped.
        try? appendNetworkLog(entry)
    }
}

/// Action receipts live in the store; `ReceiptChain` numbers and hashes them.
extension SQLiteStore: ReceiptSink {}
#endif

