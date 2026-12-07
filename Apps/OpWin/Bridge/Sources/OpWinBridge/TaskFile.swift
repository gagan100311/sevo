import Foundation
import OpStorage

/// Interim task log for Windows: one JSON TaskRecord per line in tasks.jsonl.
/// OpStorage's SQLite store does not build on Windows yet (no system SQLite);
/// once SQLite is bundled for Windows the bridge switches to SQLiteStore and
/// imports this file once.
struct TaskFile {
    static let format = "jsonl"

    let url: URL

    init(directory: String) throws {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("tasks.jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw StoreError.open("Could not create \(url.path)")
            }
        }
    }

    func append(_ task: TaskRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(task)
        line.append(0x0A)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// Newest first. Lines that do not decode (a torn last write) are skipped.
    func recent(limit: Int) throws -> [TaskRecord] {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        let records = data.split(separator: 0x0A).compactMap { try? decoder.decode(TaskRecord.self, from: Data($0)) }
        return Array(records.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }
}
