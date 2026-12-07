import Foundation
import OpCore
import OpSafety
import OpStorage

// C interface for the Windows shell. Every function returns a UTF-8 JSON string
// that the caller frees with `op_string_free`:
//   {"ok": true, ...}  or  {"ok": false, "error": "..."}
// Inputs are UTF-8, NUL-terminated. Calls are serialised by one lock, so the
// shell may call from any thread.

/// Bumped when a function is added or its JSON changes.
/// 0.2.0: tasks live in the shared SQLite store (op.sqlite, same schema as the Mac).
public let bridgeVersion = "0.2.0"

/// The store's file name inside the data folder; the Mac uses the same name.
let storeFileName = "op.sqlite"

final class BridgeState: @unchecked Sendable {
    static let shared = BridgeState()
    private let lock = NSLock()
    private var store: SQLiteStore?

    func run(_ body: (inout SQLiteStore?) throws -> String) -> String {
        lock.lock()
        defer { lock.unlock() }
        do {
            return try body(&store)
        } catch {
            return Reply.error("\(error)")
        }
    }
}

/// Runs async store work to completion for the synchronous C interface. Callers are
/// the shell's own threads (never Swift concurrency threads), so blocking is safe.
func blocking<T>(_ body: @escaping () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}

/// Written by the detached task before the semaphore is signalled, read after the wait.
final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

enum BridgeError: Error, CustomStringConvertible {
    case notOpen, emptyInput, badInput(String)

    var description: String {
        switch self {
        case .notOpen: "The data folder is not open; call op_open first."
        case .emptyInput: "The request is empty."
        case .badInput(let detail): "Could not read the input: \(detail)"
        }
    }
}

enum Reply {
    private struct Failure: Encodable { let ok = false; let error: String }

    static func error(_ message: String) -> String {
        (try? json(Failure(error: message))) ?? #"{"ok":false,"error":"unknown"}"#
    }

    /// `{"ok":true,"<key>":<value>}`
    static func ok<T: Encodable>(_ key: String, _ value: T) throws -> String {
        let keyJSON = try json(key)
        return #"{"ok":true,"# + keyJSON + ":" + (try json(value)) + "}"
    }

    static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

/// Copies a Swift string into memory the caller frees with `op_string_free`.
func makeCString(_ string: String) -> UnsafeMutablePointer<CChar> {
    let bytes = Array(string.utf8CString)
    let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
    pointer.initialize(from: bytes, count: bytes.count)
    return pointer
}

func string(_ pointer: UnsafePointer<CChar>?) -> String? {
    pointer.map { String(cString: $0) }
}

// MARK: - Functions (Swift API, used by tests and wrapped below for C)

public enum Bridge {
    struct Info: Encodable {
        let bridge: String
        let contractVersion: String
        let storage: String
        let storeSchemaVersion: Int32
        let sqliteVersion: String
    }

    struct Opened: Encodable {
        let ok = true
        let path: String
        let schemaVersion: Int32
        /// Tasks copied from an old tasks.jsonl on this open (0 when there was none).
        let importedTasks: Int
    }

    public static func info() -> String {
        let info = Info(bridge: bridgeVersion, contractVersion: "0", storage: "sqlite",
                        storeSchemaVersion: SQLiteStore.schemaVersion, sqliteVersion: SQLiteStore.libraryVersion)
        return (try? Reply.ok("info", info)) ?? Reply.error("encode")
    }

    /// Opens (or creates) the data folder, e.g. %LOCALAPPDATA%\Sevo, and the store in it.
    /// Tasks from an old tasks.jsonl are imported once.
    public static func open(directory: String) -> String {
        BridgeState.shared.run { store in
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(storeFileName)
            store = nil  // close any earlier store before opening another
            let opened = try SQLiteStore(path: url.path)
            let imported = try LegacyTaskLog.importIfPresent(in: folder, into: opened)
            let version = try blocking { try await opened.schemaVersionOnDisk() }
            store = opened
            return try Reply.json(Opened(path: url.path, schemaVersion: version, importedTasks: imported))
        }
    }

    /// Records a Quick Panel request as a task. Planning and execution arrive in later milestones.
    public static func submit(text: String, now: Date = Date()) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw BridgeError.emptyInput }
            let task = TaskRecord(id: UUID().uuidString.lowercased(), createdAt: now.timeIntervalSince1970,
                                  input: trimmed, inputMode: "text")
            try blocking { try await store.insert(task) }
            return try Reply.ok("task", task)
        }
    }

    public static func recent(limit: Int) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            let tasks = try blocking { try await store.recentTasks(limit: max(0, limit)) }
            return try Reply.ok("tasks", tasks)
        }
    }

    /// Runs the safety engine on one plan step and its tool definition (contract JSON).
    public static func decide(stepJSON: String, toolJSON: String) -> String {
        BridgeState.shared.run { _ in
            let decoder = JSONDecoder()
            let step: PlanStep
            let tool: ToolDefinition
            do {
                step = try decoder.decode(PlanStep.self, from: Data(stepJSON.utf8))
                tool = try decoder.decode(ToolDefinition.self, from: Data(toolJSON.utf8))
            } catch {
                throw BridgeError.badInput("\(error)")
            }
            return try Reply.ok("decision", RiskEngine().decide(step: step, tool: tool))
        }
    }
}

// MARK: - C entry points

@_cdecl("op_string_free")
public func op_string_free(_ pointer: UnsafeMutablePointer<CChar>?) {
    pointer?.deallocate()
}

@_cdecl("op_bridge_info")
public func op_bridge_info() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.info())
}

@_cdecl("op_open")
public func op_open(_ directory: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    guard let directory = string(directory) else { return makeCString(Reply.error("No folder given.")) }
    return makeCString(Bridge.open(directory: directory))
}

@_cdecl("op_submit")
public func op_submit(_ text: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.submit(text: string(text) ?? ""))
}

@_cdecl("op_recent")
public func op_recent(_ limit: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recent(limit: Int(limit)))
}

@_cdecl("op_decide")
public func op_decide(_ step: UnsafePointer<CChar>?, _ tool: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.decide(stepJSON: string(step) ?? "", toolJSON: string(tool) ?? ""))
}
