import Foundation
import OpCore
import OpJournal
import OpRecovery
import OpStorage
import OpTools

// The Recovery Centre for the Windows shell (bridge 0.7.0), on OpRecovery like the Mac:
// history, restore plans with per-file choices, restores as recovery.restore steps, retention.
// Items moved to the trash live in Sevo's own Trash folder; retention empties expired ones.

final class RecoveryHost: @unchecked Sendable {
    static let shared = RecoveryHost()
    private let lock = NSLock()
    private var catalog: RecoveryCatalog?
    private var root: String?

    /// The catalog for the open data folder, sharing the task runs' journal.
    func catalog(store: SQLiteStore, environment: RunEnvironment) throws -> RecoveryCatalog {
        let journal = try TaskRuns.shared.sharedJournal(environment.journalFolder.path)
        return lock.withLock {
            if let catalog, root == environment.dataFolder.path { return catalog }
            let trashFolder = environment.trashFolder.path
            let c = RecoveryCatalog(store: store, journal: journal, trash: { try FolderTrash(folder: trashFolder).trash($0) },
                                    ownTrashFolder: trashFolder)
            catalog = c
            root = environment.dataFolder.path
            return c
        }
    }

    func reset() { lock.withLock { catalog = nil; root = nil } }
}

/// What the shell renders for a past task. Field names are the JSON the shell reads.
struct RecoveryTaskView: Encodable {
    struct Step: Encodable {
        let stepId: String
        let tool: String
        let title: String
        let recoveryClass: String
        let recoveryText: String
        let restorableNow: Bool
        let samples: [String]
        let total: Int
    }
    let id: String
    let request: String
    let createdAt: Double
    let state: String
    let stateText: String
    let restorableUntil: String?
    let journalBytes: Int64
    let restoresTaskId: String?
    let steps: [Step]

    init(_ t: RecoveryTask) {
        id = t.id
        request = t.request
        createdAt = t.createdAt.timeIntervalSince1970
        state = t.state.rawValue
        stateText = Self.stateText(t)
        restorableUntil = t.restorableUntil.map(Timestamp.string)
        journalBytes = t.journalBytes
        restoresTaskId = t.restoresTaskId
        steps = t.steps.map { s in
            Step(stepId: s.stepId, tool: s.tool, title: Self.title(s), recoveryClass: s.recoveryClass.rawValue,
                 recoveryText: Self.recoveryText(s), restorableNow: s.restorableNow,
                 samples: Array(s.objects.groups.flatMap(\.samples).prefix(5).map { $0.path ?? $0.label ?? $0.id }),
                 total: s.objects.total)
        }
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return f.string(from: d)
    }

    static func stateText(_ t: RecoveryTask) -> String {
        switch t.state {
        case .restorable: return t.restorableUntil.map { "Restorable until \(day($0))" } ?? "Restorable"
        case .partlyRestorable: return "Partly restorable"
        case .notRestorable: return "Can't be restored"
        case .restored: return "Restored"
        case .expired: return "Restore window ended"
        case .nothingChanged: return t.restoresTaskId == nil ? "Changed nothing" : "Restore"
        }
    }

    static func title(_ s: RecoveryStep) -> String {
        let labels = s.objects.groups.map(\.label)
        if !labels.isEmpty { return labels.joined(separator: ", ") }
        return s.tool == RestoreTool.id ? "Restore" : s.tool
    }

    static func recoveryText(_ s: RecoveryStep) -> String {
        if let reason = s.reclassifiedReason {
            switch reason {
            case .lowDiskSpace: return "Can't be restored: the disk was nearly full, so no copy was kept."
            case .journalSizeCap: return "Can't be restored: the files were larger than the copy limit for one task."
            case .journalUnavailable, .unsupportedVolume, .permissionDenied: return "Can't be restored: no copy could be kept here."
            }
        }
        switch s.recoveryClass {
        case .restorable:
            if s.restorableNow { return s.restorableUntil.map { "Restorable until \(day($0))." } ?? "Restorable." }
            return "Already restored, or its copy was removed."
        case .compensatable: return s.compensation.map { "Can't be undone directly. \($0.description)." } ?? "Can't be undone directly."
        case .irreversible: return Voice.irreversibleNotice
        }
    }
}

extension RestoreResult {
    /// One plain sentence or two for the shell, as on the Mac.
    var text: String {
        if let reason = notRun { return "Nothing was restored: \(reason)." }
        let o = outcome
        var parts: [String] = []
        if !o.restored.isEmpty { parts.append("Put back \(o.restored.count) change\(o.restored.count == 1 ? "" : "s").") }
        if !o.copies.isEmpty { parts.append("Saved \(o.copies.count) earlier version\(o.copies.count == 1 ? "" : "s") as copies.") }
        if !o.trashed.isEmpty { parts.append("Moved \(o.trashed.count) edited file\(o.trashed.count == 1 ? "" : "s") to Sevo's Trash.") }
        if !o.kept.isEmpty { parts.append("Left \(o.kept.count) file\(o.kept.count == 1 ? "" : "s") as \(o.kept.count == 1 ? "it is" : "they are"); you can restore later.") }
        if !o.failed.isEmpty { parts.append("\(o.failed.count) changed while you were choosing, so I left \(o.failed.count == 1 ? "it" : "them") alone.") }
        return parts.isEmpty ? "Nothing needed putting back." : parts.joined(separator: " ")
    }
}

extension Bridge {
    /// The catalog for the open store and data folder.
    static func recoveryCatalog(_ store: SQLiteStore?) throws -> RecoveryCatalog {
        guard let store, let data = BridgeState.shared.dataFolder else { throw BridgeError.notOpen }
        return try RecoveryHost.shared.catalog(store: store, environment: RunEnvironment(dataFolder: data, skillsFolder: nil))
    }

    public static func recoveryTasks(query: String, limit: Int) -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            let tasks = try blocking { try await catalog.tasks(query: query, limit: max(1, min(limit, 1000))) }
            return try Reply.ok("tasks", tasks.map(RecoveryTaskView.init))
        }
    }

    public static func recoveryTask(id: String) -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            guard let task = try blocking({ try await catalog.task(id: id) }) else { throw RecoveryError.unknownTask(id) }
            return try Reply.ok("task", RecoveryTaskView(task))
        }
    }

    struct PlanRequest: Decodable {
        var taskId: String
        var stepId: String?
        /// Also restore the later steps that touched the same files.
        var includeLater: Bool?
    }

    /// What a restore would do. The shell shows it, collects choices, and passes it back.
    public static func recoveryPlan(json: String) -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            let request: PlanRequest
            do { request = try JSONDecoder().decode(PlanRequest.self, from: Data(json.utf8)) } catch { throw BridgeError.badInput("\(error)") }
            var plan = try blocking { await catalog.plan(taskId: request.taskId, stepId: request.stepId) }
            if request.includeLater == true, !plan.laterSteps.isEmpty {
                var seen = Set<RestorePlan.StepRef>()
                let refs = (plan.items.map { RestorePlan.StepRef(taskId: $0.taskId, stepId: $0.stepId) } + plan.laterSteps)
                    .filter { seen.insert($0).inserted }
                plan = try blocking { await catalog.plan(steps: refs) }
            }
            return try Reply.ok("plan", plan)
        }
    }

    struct RestoreRequest: Decodable {
        var taskId: String
        var plan: RestorePlan
        var choices: [String: RestorePlan.Choice]?
    }

    struct RestoreReply: Encodable {
        let taskId: String
        let text: String
        let outcome: RestoreOutcome
        let notRun: String?
    }

    /// Runs a plan as a recovery.restore step. If the engine wants approval (the journal can't
    /// capture the current state), the restore is not run and the reply says so.
    public static func recoveryRestore(json: String) -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            let request: RestoreRequest
            do { request = try JSONDecoder().decode(RestoreRequest.self, from: Data(json.utf8)) } catch { throw BridgeError.badInput("\(error)") }
            let result = try blocking {
                try await catalog.restore(taskId: request.taskId, plan: request.plan, choices: request.choices ?? [:])
            }
            if result.notRun == nil { TaskRuns.shared.noteRestored(taskId: request.taskId, text: result.text) }
            return try Reply.ok("result", RestoreReply(taskId: result.taskId, text: result.text, outcome: result.outcome, notRun: result.notRun))
        }
    }

    struct RetentionView: Codable {
        var days: Int
        var gigabytes: Int
        var dayChoices: [Int]?
        var gigabyteChoices: [Int]?
        var bytesInUse: Int64?
    }

    public static func recoveryRetentionGet() -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            let usage = try blocking { try await catalog.usage() }
            return try Reply.ok("retention", RetentionView(days: usage.settings.days, gigabytes: usage.settings.gigabytes,
                                                           dayChoices: RetentionSettings.dayChoices,
                                                           gigabyteChoices: RetentionSettings.gigabyteChoices, bytesInUse: usage.bytes))
        }
    }

    public static func recoveryRetentionSet(days: Int, gigabytes: Int) -> String {
        BridgeState.shared.run { store in
            guard let store else { throw BridgeError.notOpen }
            let catalog = try recoveryCatalog(store)
            try blocking { try await RetentionSettings(days: days, gigabytes: gigabytes).save(to: store) }
            _ = try blocking { try await catalog.applyRetention() }
            return try Reply.ok("retention", RetentionView(days: days, gigabytes: gigabytes))
        }
    }

    struct RetentionResult: Encodable {
        let removedEntries: Int
        let freedBytes: Int64
        let receiptsMarked: Int
        let trashItemsEmptied: Int
        init(_ r: RetentionReport) {
            removedEntries = r.removedEntries
            freedBytes = r.freedBytes
            receiptsMarked = r.receiptsMarked
            trashItemsEmptied = r.trashItemsEmptied
        }
    }

    /// "Clear history": every task, receipt and restore copy. The shell confirms on screen first.
    public static func recoveryClearHistory() -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            return try Reply.ok("report", RetentionResult(try blocking { try await catalog.clearHistory() }))
        }
    }

    public static func recoveryApplyRetention() -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            return try Reply.ok("report", RetentionResult(try blocking { try await catalog.applyRetention() }))
        }
    }

    /// "Forget copies" for one task, or for all when `id` is empty. The shell confirms "all"
    /// on screen first (Level 3).
    public static func recoveryForget(id: String) -> String {
        BridgeState.shared.run { store in
            let catalog = try recoveryCatalog(store)
            let report = try blocking { id.isEmpty ? try await catalog.forgetAll() : try await catalog.forget(taskId: id) }
            return try Reply.ok("report", RetentionResult(report))
        }
    }
}

// MARK: - C entry points (0.7.0)

@_cdecl("op_recovery_tasks")
public func op_recovery_tasks(_ query: UnsafePointer<CChar>?, _ limit: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryTasks(query: string(query) ?? "", limit: Int(limit)))
}

@_cdecl("op_recovery_task")
public func op_recovery_task(_ id: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryTask(id: string(id) ?? ""))
}

@_cdecl("op_recovery_plan")
public func op_recovery_plan(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryPlan(json: string(json) ?? ""))
}

@_cdecl("op_recovery_restore")
public func op_recovery_restore(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryRestore(json: string(json) ?? ""))
}

@_cdecl("op_recovery_retention_get")
public func op_recovery_retention_get() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryRetentionGet())
}

@_cdecl("op_recovery_retention_set")
public func op_recovery_retention_set(_ days: Int32, _ gigabytes: Int32) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryRetentionSet(days: Int(days), gigabytes: Int(gigabytes)))
}

@_cdecl("op_recovery_apply_retention")
public func op_recovery_apply_retention() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryApplyRetention())
}

@_cdecl("op_recovery_clear_history")
public func op_recovery_clear_history() -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryClearHistory())
}

@_cdecl("op_recovery_forget")
public func op_recovery_forget(_ id: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar> {
    makeCString(Bridge.recoveryForget(id: string(id) ?? ""))
}
