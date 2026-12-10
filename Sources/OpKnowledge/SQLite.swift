#if canImport(CSQLite3)
import CSQLite3
#else
import CSQLiteVendored
#endif
import Foundation

public enum KnowledgeError: Error, Equatable, Sendable, CustomStringConvertible {
    case open(String)
    case sql(String, code: Int32)
    /// The SQLite library was built without FTS5 or the trigram tokenizer.
    case fullTextSearchUnavailable(String)
    case notAFolder(String)
    case excluded(String)
    case alreadyCovered(folder: String, by: String)
    case notIndexed(String)
    case nothingIndexed

    public var description: String {
        switch self {
        case .open(let m): return "Could not open the knowledge index: \(m)"
        case .sql(let m, let code): return "Knowledge index error \(code): \(m)"
        case .fullTextSearchUnavailable(let m): return "Full-text search is not available in this SQLite build: \(m)"
        case .notAFolder(let p): return "\(p) is not a folder"
        case .excluded(let p): return "\(p) holds system or private data and can't be indexed"
        case .alreadyCovered(let folder, let by): return "\(folder) is already indexed as part of \(by)"
        case .notIndexed(let p): return "\(p) is not an indexed folder"
        case .nothingIndexed: return "No folders are indexed yet. Add one in Settings > Knowledge."
        }
    }
}

/// Owns the sqlite3 handle. Only `KnowledgeIndex` touches it, under its lock.
final class KnowledgeConnection: @unchecked Sendable {
    let pointer: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close(handle)
            throw KnowledgeError.open(message)
        }
        pointer = handle
    }

    deinit { sqlite3_close(pointer) }

    func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(pointer, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "code \(rc)"
            sqlite3_free(error)
            throw KnowledgeError.sql(message, code: rc)
        }
    }

    func prepare(_ sql: String) throws -> KnowledgeStatement { try KnowledgeStatement(pointer, sql) }

    var lastInsertRowId: Int64 { sqlite3_last_insert_rowid(pointer) }
    var changes: Int { Int(sqlite3_changes(pointer)) }

    static var libraryVersion: String { String(cString: sqlite3_libversion()) }
}

/// Thin prepared-statement wrapper. Not shared across threads.
final class KnowledgeStatement {
    private let db: OpaquePointer
    private var statement: OpaquePointer?
    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        let rc = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard rc == SQLITE_OK else { throw KnowledgeError.sql(String(cString: sqlite3_errmsg(db)), code: rc) }
    }

    deinit { sqlite3_finalize(statement) }

    @discardableResult
    func bind(_ index: Int32, _ value: String?) -> Self {
        if let value { sqlite3_bind_text(statement, index, value, -1, Self.transient) } else { sqlite3_bind_null(statement, index) }
        return self
    }
    @discardableResult
    func bind(_ index: Int32, _ value: Int64?) -> Self {
        if let value { sqlite3_bind_int64(statement, index, value) } else { sqlite3_bind_null(statement, index) }
        return self
    }
    @discardableResult
    func bind(_ index: Int32, _ value: Double?) -> Self {
        if let value { sqlite3_bind_double(statement, index, value) } else { sqlite3_bind_null(statement, index) }
        return self
    }

    /// True when a row is available, false when done.
    func step() throws -> Bool {
        let rc = sqlite3_step(statement)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw KnowledgeError.sql(String(cString: sqlite3_errmsg(db)), code: rc)
        }
    }

    func run() throws { while try step() {} }

    func reset() {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func text(_ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: pointer)
    }
    func optionalText(_ column: Int32) -> String? { isNull(column) ? nil : text(column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func optionalInt(_ column: Int32) -> Int? { isNull(column) ? nil : Int(int64(column)) }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
}
