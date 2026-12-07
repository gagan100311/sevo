import Foundation
import OpStorage

/// The task log that bridge 0.1 wrote before Windows had SQLite: one JSON TaskRecord per
/// line in tasks.jsonl. On open, its tasks are copied into the store and the file is
/// renamed to tasks.jsonl.imported, so it is read only once. A crash between the copy
/// and the rename is harmless: the next open copies again and known ids are skipped.
enum LegacyTaskLog {
    static let fileName = "tasks.jsonl"
    static let importedSuffix = ".imported"

    /// Lines that do not decode (for example a torn last write) are skipped.
    static func read(_ url: URL) throws -> [TaskRecord] {
        let decoder = JSONDecoder()
        return try Data(contentsOf: url).split(separator: 0x0A).compactMap {
            try? decoder.decode(TaskRecord.self, from: Data($0))
        }
    }

    /// Returns how many tasks were added to the store (0 when there is no old log).
    static func importIfPresent(in folder: URL, into store: SQLiteStore) throws -> Int {
        let log = folder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: log.path) else { return 0 }
        let records = try read(log)
        let added = try blocking { try await store.importTasks(records) }
        var target = folder.appendingPathComponent(fileName + importedSuffix)
        if FileManager.default.fileExists(atPath: target.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            target = folder.appendingPathComponent("\(fileName).\(stamp)\(importedSuffix)")
        }
        try FileManager.default.moveItem(at: log, to: target)
        return added
    }
}
