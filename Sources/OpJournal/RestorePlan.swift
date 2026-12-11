import Foundation
import OpCore

/// What restoring one journal entry would do (M7). Built by `Journal.plan` before anything is
/// touched, shown to the user, then passed back to `Journal.restore(plan:choices:trash:)`.
public struct RestorePlan: Sendable, Hashable, Codable {
    public enum Action: String, Sendable, Hashable, Codable {
        /// Put the journal copy back over (or at) the original path.
        case putBack
        /// Move the item from where the step put it back to where it was.
        case moveBack
        /// Remove a file or folder the step created.
        case removeCreated
        /// Write a setting's previous value back (done by the caller).
        case writeSetting
    }

    public enum Status: String, Sendable, Hashable, Codable {
        /// Unchanged since the step: restoring is exact.
        case ready
        /// Edited (or deleted) since the step.
        case changedSince
        /// Something new is at the original location.
        case locationTaken
        /// The item is no longer where the step left it (emptied from the Trash, volume gone).
        case gone
    }

    /// What to do with an item that is not `ready`. Nothing is overwritten silently.
    public enum Choice: String, Sendable, Hashable, Codable {
        /// Leave the current file as it is. The entry stays in the journal, so it can still be
        /// restored later (this is also "skip").
        case keepCurrent
        /// Put the earlier version next to the current one, as "name (restored).ext".
        case restoreAsCopy
        /// For a created file edited since: move it to the Trash instead of removing it.
        case moveToTrash
    }

    /// A step, named by its task, that touched the same path after the selected entries.
    public struct StepRef: Sendable, Hashable, Codable {
        public var taskId: String
        public var stepId: String
        public init(taskId: String, stepId: String) {
            self.taskId = taskId
            self.stepId = stepId
        }
    }

    public struct Item: Sendable, Hashable, Codable, Identifiable {
        public var id: String { entryId }
        public var entryId: String
        public var taskId: String
        public var stepId: String
        public var action: Action
        /// Where the item ends up when restored (the original path).
        public var path: String
        /// Where the item is now, when different (the Trash, the new name).
        public var currentPath: String?
        public var status: Status
        /// Plain-language reason when not ready.
        public var reason: String?
        /// The choices offered when not ready; the first is the default.
        public var choices: [Choice]
        /// Where "restore as a copy" would write, fixed at plan time.
        public var copyPath: String?
        /// For a setting: the value to write back.
        public var settingKey: String?
        public var settingValue: JSONValue?
        /// Later steps (not in this plan) that touched the same path. Restoring them first
        /// usually turns a conflict into an exact restore.
        public var laterSteps: [StepRef]
    }

    /// Newest first: the order restore applies them in.
    public var items: [Item]

    public var conflicts: [Item] { items.filter { $0.status != .ready } }
    public var laterSteps: [StepRef] {
        var seen: Set<StepRef> = []
        return items.flatMap(\.laterSteps).filter { seen.insert($0).inserted }
    }

    public init(items: [Item]) {
        self.items = items
    }
}

/// The outcome of `restore(plan:choices:trash:)`, per entry.
public struct RestoreOutcome: Sendable, Hashable, Codable {
    public struct Copy: Sendable, Hashable, Codable {
        public var entryId: String
        public var path: String
    }
    public struct Failure: Sendable, Hashable, Codable {
        public var entryId: String
        public var path: String
        public var reason: String
    }
    public struct Setting: Sendable, Hashable, Codable {
        public var key: String
        public var value: JSONValue
    }
    /// Put back exactly.
    public var restored: [String] = []
    /// Restored as a copy next to the current file.
    public var copies: [Copy] = []
    public struct Trashed: Sendable, Hashable, Codable {
        public var entryId: String
        public var from: String
        public var to: String
    }
    /// Created files that were edited since, moved to the Trash.
    public var trashed: [Trashed] = []
    /// Left as they are; their entries stay restorable.
    public var kept: [String] = []
    /// Found changed at restore time although the plan said ready, or the file system refused.
    public var failed: [Failure] = []
    /// Settings the caller must write back.
    public var settingsToRestore: [Setting] = []
    public var isComplete: Bool { kept.isEmpty && failed.isEmpty }

    public init() {}
}

extension Journal {
    /// Bytes the journal holds for one task (copies only).
    public func bytes(taskId: String) -> Int64 {
        entries.filter { $0.taskId == taskId }.reduce(0) { $0 + $1.bytes }
    }

    /// Plans restoring a step, a whole task, or chosen entries, newest first, without touching
    /// anything. Each item gets a status from the same checksum test restore uses, the choices
    /// that fit it, and the later steps that touched the same path.
    public func plan(taskId: String? = nil, stepId: String? = nil, entryIds: [String]? = nil) -> RestorePlan {
        let wanted = entryIds.map(Set.init)
        let selected = entries.filter { e in
            (taskId == nil || e.taskId == taskId) && (stepId == nil || e.stepId == stepId)
                && (wanted == nil || wanted!.contains(e.id))
        }
        let selectedIds = Set(selected.map(\.id))
        var reservedCopies: Set<String> = []
        var items: [RestorePlan.Item] = []
        for e in selected.reversed() {
            var item = describe(e)
            item.laterSteps = laterSteps(after: e, excluding: selectedIds)
            if item.choices.contains(.restoreAsCopy) {
                // Next to the original location, for moves and snapshots alike.
                let copy = Self.copyPath(for: item.path, exists: { self.fs.exists($0) || reservedCopies.contains($0) })
                reservedCopies.insert(copy)
                item.copyPath = copy
            }
            items.append(item)
        }
        return RestorePlan(items: items)
    }

    /// Applies a plan. Ready items are restored exactly. Items that are not ready follow
    /// `choices` (default: keep current). Each item is checked again just before it is applied:
    /// if it changed after planning, it is left alone and reported as failed.
    /// `trash` moves a path to the Trash and returns where it went; without it, `moveToTrash`
    /// falls back to keep current.
    public func restore(plan: RestorePlan, choices: [String: RestorePlan.Choice] = [:],
                        trash: (@Sendable (String) throws -> String)? = nil) throws -> RestoreOutcome {
        var outcome = RestoreOutcome()
        var removeIds: Set<String> = []
        for planned in plan.items {
            guard let e = entries.first(where: { $0.id == planned.entryId }) else { continue }
            let now = describe(e)
            if now.status != planned.status {
                outcome.failed.append(.init(entryId: e.id, path: planned.path, reason: "Changed after the restore was planned"))
                continue
            }
            do {
                if now.status == .ready {
                    try applyExact(e, outcome: &outcome)
                    removeIds.insert(e.id)
                    continue
                }
                let choice = choices[e.id] ?? planned.choices.first ?? .keepCurrent
                guard planned.choices.contains(choice) else { outcome.kept.append(e.id); continue }
                switch choice {
                case .keepCurrent:
                    outcome.kept.append(e.id)
                case .restoreAsCopy:
                    guard let copy = planned.copyPath, !fs.exists(copy) else {
                        outcome.failed.append(.init(entryId: e.id, path: planned.path, reason: "The copy's name is taken"))
                        continue
                    }
                    try fs.createDirectory((copy as NSString).deletingLastPathComponent)
                    switch e.kind {
                    case .snapshot(_, let stored, _): try fs.copy(storePath(stored), to: copy)
                    case .moved(_, let to): try fs.copy(to, to: copy)
                    case .created, .setting: break
                    }
                    outcome.copies.append(.init(entryId: e.id, path: copy))
                    removeIds.insert(e.id)
                case .moveToTrash:
                    guard let trash, case .created(let path) = e.kind else { outcome.kept.append(e.id); continue }
                    let went = try trash(path)
                    outcome.trashed.append(.init(entryId: e.id, from: path, to: went))
                    removeIds.insert(e.id)
                }
            } catch {
                outcome.failed.append(.init(entryId: e.id, path: planned.path, reason: String(describing: error)))
            }
        }
        for e in entries where removeIds.contains(e.id) {
            if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) }
        }
        entries.removeAll { removeIds.contains($0.id) }
        try save()
        return outcome
    }

    /// Removes a task's entries and their copies ("Forget copies for this task"). Returns the
    /// removed ids so their receipts can be marked as no longer restorable.
    @discardableResult
    public func forget(taskId: String) throws -> [String] {
        let gone = entries.filter { $0.taskId == taskId }
        for e in gone { if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) } }
        entries.removeAll { $0.taskId == taskId }
        try save()
        return gone.map(\.id)
    }

    /// Removes every entry and copy ("Clear all copies").
    @discardableResult
    public func forgetAll() throws -> [String] {
        let ids = entries.map(\.id)
        for e in entries { if case .snapshot(_, let stored, _) = e.kind { try? fs.remove(storePath(stored)) } }
        entries.removeAll()
        try save()
        return ids
    }

    /// "name.ext" -> "name (restored).ext", then "name (restored 2).ext", in the same folder.
    public static func copyPath(for path: String, exists: (String) -> Bool) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 1
        while true {
            let suffix = n == 1 ? " (restored)" : " (restored \(n))"
            let candidate = (folder as NSString).appendingPathComponent(stem + suffix + (ext.isEmpty ? "" : "." + ext))
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    // MARK: Internals

    func describe(_ e: JournalEntry) -> RestorePlan.Item {
        func item(_ action: RestorePlan.Action, _ path: String, current: String? = nil, _ status: RestorePlan.Status = .ready,
                  _ reason: String? = nil, _ choices: [RestorePlan.Choice] = []) -> RestorePlan.Item {
            RestorePlan.Item(entryId: e.id, taskId: e.taskId, stepId: e.stepId, action: action, path: path, currentPath: current,
                             status: status, reason: reason, choices: choices, copyPath: nil, settingKey: nil, settingValue: nil,
                             laterSteps: [])
        }
        switch e.kind {
        case .snapshot(let original, _, _):
            guard e.postChecksum != nil else { return item(.putBack, original) }
            if !fs.exists(original) {
                return item(.putBack, original, .changedSince, "Deleted since the task ran", [.keepCurrent, .restoreAsCopy])
            }
            if let conflict = changedSince(e, path: original) {
                return item(.putBack, original, .changedSince, conflict, [.keepCurrent, .restoreAsCopy])
            }
            return item(.putBack, original)
        case .created(let path):
            if !fs.exists(path) { return item(.removeCreated, path) }
            if let conflict = changedSince(e, path: path) {
                return item(.removeCreated, path, .changedSince, conflict, [.keepCurrent, .moveToTrash])
            }
            return item(.removeCreated, path)
        case .moved(let from, let to):
            if !fs.exists(to) {
                return item(.moveBack, from, current: to, .gone, "No longer where the task put it", [.keepCurrent])
            }
            if fs.exists(from) {
                return item(.moveBack, from, current: to, .locationTaken, "Something new is at the original location",
                            [.keepCurrent, .restoreAsCopy])
            }
            if let conflict = changedSince(e, path: to) {
                return item(.moveBack, from, current: to, .changedSince, conflict, [.keepCurrent, .restoreAsCopy])
            }
            return item(.moveBack, from, current: to)
        case .setting(let key, let previous):
            var i = item(.writeSetting, key)
            i.settingKey = key
            i.settingValue = previous
            return i
        }
    }

    private func applyExact(_ e: JournalEntry, outcome: inout RestoreOutcome) throws {
        switch e.kind {
        case .snapshot(let original, let stored, _):
            let temp = original + ".op-restore-" + e.id
            try fs.createDirectory((original as NSString).deletingLastPathComponent)
            try fs.copy(storePath(stored), to: temp)
            try fs.remove(original)
            try fs.move(temp, to: original)
        case .created(let path):
            try fs.remove(path)
        case .moved(let from, let to):
            try fs.createDirectory((from as NSString).deletingLastPathComponent)
            try fs.move(to, to: from)
        case .setting(let key, let previous):
            outcome.settingsToRestore.append(.init(key: key, value: previous))
        }
        outcome.restored.append(e.id)
    }

    private func laterSteps(after e: JournalEntry, excluding selected: Set<String>) -> [RestorePlan.StepRef] {
        let mine = e.paths
        guard !mine.isEmpty else { return [] }
        var seen: Set<RestorePlan.StepRef> = []
        var refs: [RestorePlan.StepRef] = []
        // The index is in the order entries were made, so "later" is position, not timestamp.
        guard let start = entries.firstIndex(where: { $0.id == e.id }) else { return [] }
        for other in entries[(start + 1)...] where !selected.contains(other.id) {
            guard !(other.taskId == e.taskId && other.stepId == e.stepId) else { continue }
            if mine.contains(where: { p in other.paths.contains { Self.overlaps(p, $0) } }) {
                let ref = RestorePlan.StepRef(taskId: other.taskId, stepId: other.stepId)
                if seen.insert(ref).inserted { refs.append(ref) }
            }
        }
        return refs
    }

    /// The same path, or one inside the other (a folder and a file in it).
    static func overlaps(_ a: String, _ b: String) -> Bool {
        a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") || a.hasPrefix(b + "\\") || b.hasPrefix(a + "\\")
    }
}

extension JournalEntry {
    /// Every path this entry touches.
    var paths: [String] {
        switch kind {
        case .snapshot(let original, _, _): return [original]
        case .created(let path): return [path]
        case .moved(let from, let to): return [from, to]
        case .setting: return []
        }
    }
}
