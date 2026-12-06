#if canImport(CSQLite3)
import CSQLite3
import OpCore

/// Local SQLite store for tasks, settings and receipts. One connection, used
/// from one actor. WAL mode; schema versioned with PRAGMA user_version.
public actor SQLiteStore {
    public static let schemaVersion: Int32 = 1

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

    public func updateStatus(taskId: String, to status: TaskStatus, at time: Double) throws {
        let s = try Statement(try handle(), "UPDATE tasks SET status = ?, updated_at = ? WHERE id = ?;")
        s.bind(1, status.rawValue)
        s.bind(2, time)
        s.bind(3, taskId)
        _ = try s.step()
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
}
#endif
