import Foundation
import OpCore

/// What a step is about to do to a path, declared by the tool before it runs.
public enum JournalTarget: Sendable, Hashable, Codable {
    /// The file or folder at `path` will be changed or replaced: snapshot it first.
    case modify(path: String)
    /// `path` will be created. If something is already there it is snapshotted as a modify.
    case create(path: String)
    /// `from` will be moved to `to` (rename, move, move to Trash). `to` may be unknown
    /// until the step runs (the Trash picks its own name); the tool reports it afterwards.
    case move(from: String, to: String?)
    /// A setting will change; `previous` is its value read back before the step.
    case setting(key: String, previous: JSONValue)
}

/// One recorded change, enough to undo it.
public struct JournalEntry: Sendable, Codable, Hashable, Identifiable {
    public enum Kind: Sendable, Codable, Hashable {
        case snapshot(original: String, stored: String, method: CaptureMethod)
        case created(path: String)
        case moved(from: String, to: String)
        case setting(key: String, previous: JSONValue)
    }

    public var id: String
    public var taskId: String
    public var stepId: String
    public var createdAt: Date
    public var kind: Kind
    /// Bytes this entry holds on disk (copies only; clones count as zero).
    public var bytes: Int64
    /// Checksum of the affected path after the step, used to detect later edits on restore.
    public var postChecksum: String?
    /// Set once the step finished, successfully or not.
    public var sealed: Bool
}

public enum CaptureFailure: Error, Equatable, Sendable {
    /// Free space after capture would fall below the floor.
    case lowDiskSpace(needed: Int64, free: Int64)
    /// Copies for this task would exceed the per-task cap.
    case sizeCap(needed: Int64, cap: Int64)
    /// The journal could not read or write (permissions, unsupported volume).
    case unavailable(String)

    /// The receipt reason this failure maps to.
    public var reclassificationReason: ReclassificationReason {
        switch self {
        case .lowDiskSpace: return .lowDiskSpace
        case .sizeCap: return .journalSizeCap
        case .unavailable: return .journalUnavailable
        }
    }
}

public struct JournalLimits: Sendable, Hashable {
    /// Copies per task (PRD: 2 GB). Clones do not count.
    public var perTaskCopyCap: Int64
    /// Free space that must remain after capture (PRD: 5 GB).
    public var freeSpaceFloor: Int64
    /// Retention by age (PRD: 30 days).
    public var maxAge: TimeInterval
    /// Retention by size (PRD: 10 GB).
    public var maxTotalBytes: Int64

    public init(perTaskCopyCap: Int64 = 2 * Self.gb, freeSpaceFloor: Int64 = 5 * Self.gb,
                maxAge: TimeInterval = 30 * 86_400, maxTotalBytes: Int64 = 10 * Self.gb) {
        self.perTaskCopyCap = perTaskCopyCap
        self.freeSpaceFloor = freeSpaceFloor
        self.maxAge = maxAge
        self.maxTotalBytes = maxTotalBytes
    }

    public static let gb: Int64 = 1_073_741_824
    public static let prdDefaults = JournalLimits()
}

public struct RestoreReport: Sendable, Hashable {
    public struct Conflict: Sendable, Hashable {
        public var entryId: String
        public var path: String
        public var reason: String
    }
    public struct Setting: Sendable, Hashable {
        public var key: String
        public var value: JSONValue
    }
    public var restored: [String] = []
    public var conflicts: [Conflict] = []
    /// Settings the caller must write back (the journal cannot change settings itself).
    public var settingsToRestore: [Setting] = []

    public var isComplete: Bool { conflicts.isEmpty }
}

/// The change journal (PRD 6.5). Captures prior state before restorable steps, records path
/// moves and setting values, enforces the disk floor and copy cap, restores with conflict
/// detection, and prunes by age and size. The index is a JSON file in the journal folder.
public actor Journal {
    public nonisolated let root: String
    public nonisolated let limits: JournalLimits
    let fs: any JournalFileSystem
    let now: @Sendable () -> Date
    let makeId: @Sendable () -> String
    var entries: [JournalEntry] = []

    public init(root: String, limits: JournalLimits = .prdDefaults, fileSystem: any JournalFileSystem = LocalFileSystem(),
                now: @escaping @Sendable () -> Date = { Date() },
                makeId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) throws {
        self.root = root
        self.limits = limits
        self.fs = fileSystem
        self.now = now
        self.makeId = makeId
        try fileSystem.createDirectory((root as NSString).appendingPathComponent("store"))
        let indexPath = (root as NSString).appendingPathComponent("index.json")
        if fileSystem.exists(indexPath) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            entries = try decoder.decode([JournalEntry].self, from: try fileSystem.read(indexPath))
        }
    }

    public var allEntries: [JournalEntry] { entries }

    public func entries(taskId: String) -> [JournalEntry] { entries.filter { $0.taskId == taskId } }

    /// Step ids ("s1") repeat across tasks, so a step is named by its task too.
    public func entries(taskId: String, stepId: String) -> [JournalEntry] {
        entries.filter { $0.taskId == taskId && $0.stepId == stepId }
    }

    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }

    private func copyBytes(taskId: String) -> Int64 {
        entries.filter { $0.taskId == taskId }.reduce(0) { $0 + $1.bytes }
    }

    /// Checks, without writing anything, whether capture can succeed. Files on volumes that
    /// support cloning need no space; others are counted as copies. The executor treats a
    /// refusal as "journal unavailable" and reclassifies the step.
    public func preflight(taskId: String, targets: [JournalTarget]) -> CaptureFailure? {
        var needed: Int64 = 0
        var anyPath: String?
        for target in targets {
            switch target {
            case .modify(let path), .create(let path):
                anyPath = anyPath ?? path
                if fs.exists(path) && !fs.canClone(path) { needed += (try? fs.size(path)) ?? 0 }
            case .move(let from, _): anyPath = anyPath ?? from
            case .setting: break
            }
        }
        if needed == 0 { return nil }
        let used = copyBytes(taskId: taskId)
        if used + needed > limits.perTaskCopyCap { return .sizeCap(needed: used + needed, cap: limits.perTaskCopyCap) }
        let free = (try? fs.freeSpace(at: anyPath ?? root)) ?? 0
        if free - needed < limits.freeSpaceFloor { return .lowDiskSpace(needed: needed, free: free) }
        return nil
    }

    /// Captures prior state for one step. All or nothing: on failure, anything captured for
    /// this call is removed again.
    public func capture(taskId: String, stepId: String, targets: [JournalTarget]) throws -> [JournalEntry] {
        var made: [JournalEntry] = []
        do {
            for target in targets {
                switch target {
                case .modify(let path):
                    made.append(try snapshot(path, taskId: taskId, stepId: stepId, pending: made))
                case .create(let path):
                    if fs.exists(path) {
                        made.append(try snapshot(path, taskId: taskId, stepId: stepId, pending: made))
                    } else {
                        made.append(entry(taskId, stepId, .created(path: path)))
                    }
                case .move(let from, let to):
                    guard fs.exists(from) else { throw CaptureFailure.unavailable("Nothing at \(from)") }
                    if let to { made.append(entry(taskId, stepId, .moved(from: from, to: to))) }
                case .setting(let key, let previous):
                    made.append(entry(taskId, stepId, .setting(key: key, previous: previous)))
                }
            }
        } catch {
            for e in made { if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) } }
            if let failure = error as? CaptureFailure { throw failure }
            throw CaptureFailure.unavailable(String(describing: error))
        }
        entries.append(contentsOf: made)
        try save()
        return made
    }

    /// Records the state after the step, so restore can tell whether someone changed the files
    /// since. `moves` are moves whose destination the tool chose (the Trash).
    public func seal(taskId: String, stepId: String, moves: [(from: String, to: String)] = []) throws {
        for (from, to) in moves where !entries.contains(where: { e in
            if case .moved(let f, let t) = e.kind { return e.taskId == taskId && e.stepId == stepId && f == from && t == to } else { return false }
        }) {
            entries.append(entry(taskId, stepId, .moved(from: from, to: to)))
        }
        for index in entries.indices where entries[index].taskId == taskId && entries[index].stepId == stepId && !entries[index].sealed {
            let path: String?
            switch entries[index].kind {
            case .snapshot(let original, _, _): path = original
            case .created(let p): path = p
            case .moved(_, let to): path = to
            case .setting: path = nil
            }
            if let path, fs.exists(path) { entries[index].postChecksum = try? fs.checksum(path) }
            entries[index].sealed = true
        }
        try save()
    }

    /// Undoes the entries of a step (or a whole task), newest first. A path that changed since
    /// the step is reported as a conflict and left alone.
    public func restore(stepId: String? = nil, taskId: String? = nil, force: Bool = false) throws -> RestoreReport {
        var report = RestoreReport()
        let selected = entries.filter { e in
            (stepId == nil || e.stepId == stepId) && (taskId == nil || e.taskId == taskId)
        }
        for e in selected.reversed() {
            switch e.kind {
            case .snapshot(let original, let stored, _):
                if !force, let conflict = changedSince(e, path: original) {
                    report.conflicts.append(.init(entryId: e.id, path: original, reason: conflict)); continue
                }
                let temp = original + ".op-restore-" + e.id
                try fs.copy(storePath(stored), to: temp)
                try fs.remove(original)
                try fs.move(temp, to: original)
            case .created(let path):
                if !fs.exists(path) { report.restored.append(e.id); continue }
                if !force, let conflict = changedSince(e, path: path) {
                    report.conflicts.append(.init(entryId: e.id, path: path, reason: conflict)); continue
                }
                // Unchanged since the step created it (checked above), so removing it is an exact undo.
                try fs.remove(path)
            case .moved(let from, let to):
                if fs.exists(from) {
                    report.conflicts.append(.init(entryId: e.id, path: from, reason: "Something new is already at the original location"))
                    continue
                }
                guard fs.exists(to) else {
                    report.conflicts.append(.init(entryId: e.id, path: to, reason: "The item is no longer where it was moved to"))
                    continue
                }
                if !force, let conflict = changedSince(e, path: to) {
                    report.conflicts.append(.init(entryId: e.id, path: to, reason: conflict)); continue
                }
                try fs.createDirectory((from as NSString).deletingLastPathComponent)
                try fs.move(to, to: from)
            case .setting(let key, let previous):
                report.settingsToRestore.append(.init(key: key, value: previous))
            }
            report.restored.append(e.id)
        }
        // Restored entries leave the index, so a second restore cannot apply them again.
        for e in entries where report.restored.contains(e.id) {
            if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) }
        }
        entries.removeAll { report.restored.contains($0.id) }
        try save()
        return report
    }

    /// Removes entries older than the age limit, then oldest first until under the size limit.
    /// Returns the removed ids so their receipts can be marked as no longer restorable.
    @discardableResult
    public func prune() throws -> [String] {
        try prune(maxAge: limits.maxAge, maxTotalBytes: limits.maxTotalBytes).map(\.id)
    }

    /// Retention with limits chosen in settings (M7). Returns the removed entries, so the caller
    /// can mark receipts and empty items that only the journal still pointed at (Windows Trash).
    @discardableResult
    public func prune(maxAge: TimeInterval, maxTotalBytes: Int64) throws -> [JournalEntry] {
        let cutoff = now().addingTimeInterval(-maxAge)
        var removed: [JournalEntry] = []
        var total = totalBytes
        for e in entries.sorted(by: { $0.createdAt < $1.createdAt }) {
            if e.createdAt < cutoff || total > maxTotalBytes {
                if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) }
                total -= e.bytes
                removed.append(e)
            }
        }
        // Keep the index in the order entries were made (restore plans rely on it).
        let gone = Set(removed.map(\.id))
        entries.removeAll { gone.contains($0.id) }
        try save()
        return removed
    }

    // MARK: Private

    private func snapshot(_ path: String, taskId: String, stepId: String, pending: [JournalEntry]) throws -> JournalEntry {
        let id = makeId()
        let stored = id
        let destination = storePath(stored)
        do {
            try fs.clone(path, to: destination)
            return JournalEntry(id: id, taskId: taskId, stepId: stepId, createdAt: now(),
                                kind: .snapshot(original: path, stored: stored, method: .clone), bytes: 0, sealed: false)
        } catch {
            try? fs.remove(destination)
        }
        let size = try fs.size(path)
        let used = copyBytes(taskId: taskId) + pending.reduce(0) { $0 + $1.bytes }
        if used + size > limits.perTaskCopyCap { throw CaptureFailure.sizeCap(needed: used + size, cap: limits.perTaskCopyCap) }
        let free = try fs.freeSpace(at: root)
        if free - size < limits.freeSpaceFloor { throw CaptureFailure.lowDiskSpace(needed: size, free: free) }
        try fs.copy(path, to: destination)
        return JournalEntry(id: id, taskId: taskId, stepId: stepId, createdAt: now(),
                            kind: .snapshot(original: path, stored: stored, method: .copy), bytes: size, sealed: false)
    }

    func entry(_ taskId: String, _ stepId: String, _ kind: JournalEntry.Kind) -> JournalEntry {
        JournalEntry(id: makeId(), taskId: taskId, stepId: stepId, createdAt: now(), kind: kind, bytes: 0, sealed: false)
    }

    func changedSince(_ e: JournalEntry, path: String) -> String? {
        guard let expected = e.postChecksum else { return nil }
        guard let current = try? fs.checksum(path) else { return "The item is missing" }
        return current == expected ? nil : "Changed since the step ran"
    }

    func storePath(_ name: String) -> String {
        ((root as NSString).appendingPathComponent("store") as NSString).appendingPathComponent(name)
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try fs.write(try encoder.encode(entries), to: (root as NSString).appendingPathComponent("index.json"))
    }
}
