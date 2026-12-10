import Foundation
import OpAgent
import OpCore
import OpJournal
import OpSafety
import OpStorage

/// One step of a past task, as the Recovery Centre shows it.
public struct RecoveryStep: Sendable, Hashable, Identifiable {
    public var id: String { stepId }
    public var stepId: String
    public var tool: String
    public var outcome: ReceiptOutcome
    public var riskLevel: RiskLevel
    public var recoveryClass: RecoveryClass
    /// Why a step that would have been restorable is not (journal full, low disk, ...).
    public var reclassifiedReason: ReclassificationReason?
    public var objects: ObjectSummary
    public var compensation: ActionReceipt.Compensation?
    /// The journal still holds this step's prior state.
    public var restorableNow: Bool
    public var restorableUntil: Date?
    public var receiptId: String
}

/// Where a past task stands.
public enum RecoveryState: String, Sendable, Hashable, Codable {
    /// Every change can be put back.
    case restorable
    /// Some changes can be put back, others not (irreversible steps, partly restored, partly expired).
    case partlyRestorable
    /// It changed things, but nothing was journaled (irreversible, or reclassified).
    case notRestorable
    /// It was restored; its journal entries are used up.
    case restored
    /// Retention removed its copies.
    case expired
    /// It changed nothing (an answer, a lookup, a read).
    case nothingChanged
}

/// A past task, with its steps and restore state.
public struct RecoveryTask: Sendable, Hashable, Identifiable {
    public var id: String
    public var request: String
    public var createdAt: Date
    public var status: TaskStatus
    public var state: RecoveryState
    public var steps: [RecoveryStep]
    /// The earliest end of the restore window among steps that can still be restored.
    public var restorableUntil: Date?
    /// Copy bytes the journal holds for it.
    public var journalBytes: Int64
    /// When this task is itself a restore: the task it restored.
    public var restoresTaskId: String?
    /// Restore tasks that undid (part of) this task, newest first.
    public var restoredBy: [String]
}

/// What a restore did.
public struct RestoreResult: Sendable {
    /// The restore's own task id (its receipt hangs off it).
    public var taskId: String
    public var outcome: RestoreOutcome
    public var receipt: ActionReceipt?
    /// The restore did not run: declined, denied or failed, with the reason.
    public var notRun: String?
}

/// The Recovery Centre's core (M7): lists past tasks from the store's receipts and the journal,
/// plans restores, runs them through StepExecutor as `recovery.restore` steps, and applies
/// retention. Both apps use it; neither touches the journal directly.
public actor RecoveryCatalog {
    /// `inputMode` of a restore task: "restore:<task id>". Lets the history link a restore to the
    /// task it undid without a schema change.
    public static let restoreModePrefix = "restore:"

    public let store: SQLiteStore
    public let journal: Journal
    let fs: any JournalFileSystem
    let trash: (@Sendable (String) throws -> String)?
    /// Sevo's own Trash folder (Windows). Retention empties expired items in it; nil on the Mac,
    /// where the system Trash is the user's.
    let ownTrashFolder: String?
    let now: @Sendable () -> Date
    let makeId: @Sendable () -> String
    /// Setting keys that a restore may write back. Others are reported, not written.
    let ownedSettings: Set<String>

    public init(store: SQLiteStore, journal: Journal, fileSystem: any JournalFileSystem = LocalFileSystem(),
                trash: (@Sendable (String) throws -> String)? = nil, ownTrashFolder: String? = nil,
                ownedSettings: Set<String> = [],
                now: @escaping @Sendable () -> Date = { Date() },
                makeId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.store = store
        self.journal = journal
        self.fs = fileSystem
        self.trash = trash
        self.ownTrashFolder = ownTrashFolder
        self.ownedSettings = ownedSettings
        self.now = now
        self.makeId = makeId
    }

    // MARK: History

    /// Past tasks, newest first. `query` matches the request text and the names of changed files.
    public func tasks(query: String? = nil, limit: Int = 200) async throws -> [RecoveryTask] {
        let records = try await store.recentTasks(limit: limit)
        let receipts = Dictionary(grouping: try await store.receipts(), by: \.taskId)
        let live = Dictionary(grouping: await journal.allEntries, by: \.taskId)
        var restoredBy: [String: [String]] = [:]
        for r in records {
            if let target = Self.restoredTask(r) { restoredBy[target, default: []].append(r.id) }
        }
        var tasks = records.map { r in
            Self.build(r, receipts: receipts[r.id] ?? [], live: live[r.id] ?? [], restoredBy: restoredBy[r.id] ?? [])
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !q.isEmpty {
            tasks = tasks.filter { t in
                t.request.lowercased().contains(q) || t.steps.contains { s in
                    s.objects.groups.contains { g in
                        g.samples.contains { ($0.label ?? $0.path ?? $0.id).lowercased().contains(q) }
                    }
                }
            }
        }
        return tasks
    }

    public func task(id: String) async throws -> RecoveryTask? {
        guard let record = try await store.task(id: id) else { return nil }
        let all = try await store.recentTasks(limit: 10_000)
        let restoredBy = all.filter { Self.restoredTask($0) == id }.map(\.id)
        return Self.build(record, receipts: try await store.receipts(taskId: id),
                          live: await journal.entries(taskId: id), restoredBy: restoredBy)
    }

    static func restoredTask(_ r: TaskRecord) -> String? {
        r.inputMode.hasPrefix(restoreModePrefix) ? String(r.inputMode.dropFirst(restoreModePrefix.count)) : nil
    }

    static func build(_ r: TaskRecord, receipts: [ActionReceipt], live: [JournalEntry], restoredBy: [String]) -> RecoveryTask {
        let liveIds = Set(live.map(\.id))
        let steps = receipts.map { rc in
            RecoveryStep(stepId: rc.stepId, tool: rc.tool, outcome: rc.outcome, riskLevel: rc.riskLevel,
                         recoveryClass: rc.recoveryClass, reclassifiedReason: rc.reclassified?.reason, objects: rc.objects,
                         compensation: rc.compensation,
                         restorableNow: rc.restorable && rc.journalEntryIds.contains(where: liveIds.contains),
                         restorableUntil: rc.restorableUntil.flatMap(Timestamp.date), receiptId: rc.receiptId)
        }
        let ran: Set<ReceiptOutcome> = [.succeeded, .failed, .partial]
        let changing = receipts.filter { ran.contains($0.outcome) && ($0.objects.total > 0 || !$0.journalEntryIds.isEmpty) }
        let journaled = changing.filter { !$0.journalEntryIds.isEmpty }
        let state: RecoveryState
        if changing.isEmpty {
            state = .nothingChanged
        } else if !live.isEmpty {
            let all = changing.allSatisfy { rc in rc.restorable && rc.journalEntryIds.allSatisfy(liveIds.contains) }
            state = all ? .restorable : .partlyRestorable
        } else if journaled.contains(where: \.restorable) {
            state = .restored
        } else if !journaled.isEmpty {
            state = .expired
        } else {
            state = .notRestorable
        }
        let until = steps.filter(\.restorableNow).compactMap(\.restorableUntil).min()
        return RecoveryTask(id: r.id, request: r.input, createdAt: Date(timeIntervalSince1970: r.createdAt), status: r.status,
                            state: state, steps: steps, restorableUntil: until, journalBytes: live.reduce(0) { $0 + $1.bytes },
                            restoresTaskId: restoredTask(r), restoredBy: restoredBy)
    }

    // MARK: Restore

    /// Plans restoring a task, or one of its steps. Shows what will happen before anything runs.
    public func plan(taskId: String, stepId: String? = nil) async -> RestorePlan {
        await journal.plan(taskId: taskId, stepId: stepId)
    }

    /// Plans restoring the given steps (for "also restore the later steps that changed this file").
    public func plan(steps: [RestorePlan.StepRef]) async -> RestorePlan {
        var ids: [String] = []
        for ref in steps { ids += await journal.entries(taskId: ref.taskId, stepId: ref.stepId).map(\.id) }
        return await journal.plan(entryIds: ids)
    }

    /// Runs a plan as a `recovery.restore` step of a new task, so it gets a receipt and can itself
    /// be restored. `confirm` is asked only if the engine wants approval (for example when the
    /// journal cannot capture the current state and the step is reclassified).
    public func restore(taskId: String, plan: RestorePlan, choices: [String: RestorePlan.Choice] = [:],
                        confirm: @escaping @Sendable (ConfirmationCard) async -> ConfirmationAnswer = { _ in .decline }) async throws -> RestoreResult {
        let request = try await store.task(id: taskId)?.input ?? taskId
        let restoreId = makeId()
        let started = now().timeIntervalSince1970
        try await store.insert(TaskRecord(id: restoreId, createdAt: started, input: "Restore: \(request)",
                                          inputMode: Self.restoreModePrefix + taskId, status: .running))
        let tool = RestoreTool(journal: journal, fileSystem: fs, trash: trash)
        let executor = StepExecutor(taskId: restoreId, tools: [tool], confirmations: ConfirmationManager(), journal: journal,
                                    receipts: ReceiptChain(sink: store), now: now, makeId: makeId)
        let args = try RestoreTool.arguments(plan: plan, choices: choices)
        _ = try await executor.propose(stepId: "s1", tool: RestoreTool.id, arguments: args.mapValues { .literal($0) })

        var result = RestoreResult(taskId: restoreId, outcome: RestoreOutcome(), receipt: nil, notRun: nil)
        var outcome = try await executor.execute("s1")
        if case .needsConfirmation(let record, let decision, let preview) = outcome {
            let card = ConfirmationCard(stepId: "s1", tool: RestoreTool.id, toolTitle: RestoreTool.definition.title,
                                        record: record, preview: preview, decision: decision)
            switch await confirm(card) {
            case .decline:
                _ = try? await executor.confirmations.decline(record.confirmationId, by: .click)
                result.notRun = "Declined"
            case .approve(let gesture):
                _ = try await executor.confirmations.approve(record.confirmationId, by: gesture)
                outcome = try await executor.execute("s1", confirmationId: record.confirmationId)
            }
        }
        if result.notRun == nil {
            switch outcome {
            case .completed(let receipt, let toolResult):
                result.receipt = receipt
                result.outcome = try JSONDecoder().decode(RestoreOutcome.self, from: Data(try CanonicalJSON.string(toolResult.output).utf8))
                try await writeBackSettings(result.outcome.settingsToRestore)
            case .failed(let receipt, let error):
                result.receipt = receipt
                result.notRun = error
            case .denied(let reason, _): result.notRun = reason
            case .paused: result.notRun = "Waiting for approval"
            case .confirmationRejected(let reason, let receipt):
                result.receipt = receipt
                result.notRun = String(describing: reason)
            case .needsConfirmation: result.notRun = "Still needs confirmation"
            }
        }
        let status: TaskStatus = result.notRun == nil ? .succeeded : (result.notRun == "Declined" ? .cancelled : .failed)
        try await store.updateStatus(taskId: restoreId, to: status, at: now().timeIntervalSince1970)
        return result
    }

    private func writeBackSettings(_ settings: [RestoreOutcome.Setting]) async throws {
        for s in settings where ownedSettings.contains(s.key) {
            let text: String
            if case .string(let v) = s.value { text = v } else { text = try CanonicalJSON.string(s.value) }
            try await store.setSetting(s.key, text)
        }
    }

    // MARK: Retention

    /// Applies retention from settings: removes expired copies, marks their receipts as no
    /// longer restorable, and empties expired items from Sevo's own Trash folder. Run at launch,
    /// after each task and once a day.
    /// `history: false` leaves tasks and receipts alone (used while a data folder is being opened,
    /// when an import of older tasks may have just run).
    @discardableResult
    public func applyRetention(history: Bool = true) async throws -> RetentionReport {
        let settings = try await RetentionSettings.load(from: store)
        let removed = try await journal.prune(maxAge: settings.maxAge, maxTotalBytes: settings.maxBytes)
        var report = try await finish(removed)
        // History (tasks and receipts) is kept a year, separately from the copies (decision 2).
        guard history else { return report }
        let cutoff = now().addingTimeInterval(-Double(SQLiteStore.defaultHistoryRetentionDays) * 86_400)
        report.receiptsRemoved = try await store.pruneHistory(olderThan: cutoff.timeIntervalSince1970)
        return report
    }

    /// "Clear history": every task and receipt, and every restore copy (nothing could reach them
    /// any more). The next receipt starts a new chain. The app confirms on screen first (Level 3).
    @discardableResult
    public func clearHistory() async throws -> RetentionReport {
        let report = try await forgetAll()
        try await store.clearHistory(at: now())
        return report
    }

    /// Checks the stored receipt chain from its start or its checkpoint.
    public func verifyHistory() async throws -> ReceiptChain.Verification {
        ReceiptChain.verify(try await store.receipts(), from: try await store.receiptCheckpoint())
    }

    /// "Forget copies for this task": frees its journal space; it can no longer be restored.
    @discardableResult
    public func forget(taskId: String) async throws -> RetentionReport {
        let entries = await journal.entries(taskId: taskId)
        _ = try await journal.forget(taskId: taskId)
        return try await finish(entries)
    }

    /// "Clear all copies". The app must show a Level 3 confirmation on screen first.
    @discardableResult
    public func forgetAll() async throws -> RetentionReport {
        let entries = await journal.allEntries
        _ = try await journal.forgetAll()
        return try await finish(entries)
    }

    /// Journal size and the limits in force, for the Recovery footer.
    public func usage() async throws -> (bytes: Int64, settings: RetentionSettings) {
        (await journal.totalBytes, try await RetentionSettings.load(from: store))
    }

    private func finish(_ removed: [JournalEntry]) async throws -> RetentionReport {
        var report = RetentionReport()
        report.removedEntries = removed.count
        report.freedBytes = removed.reduce(0) { $0 + $1.bytes }
        report.receiptsMarked = try await store.markUnrestorable(journalEntryIds: removed.map(\.id))
        if let folder = ownTrashFolder {
            for e in removed {
                guard case .moved(_, let to) = e.kind, Self.isInside(to, folder: folder), fs.exists(to) else { continue }
                // The item went to Sevo's Trash in a task whose restore window has now ended.
                try? fs.remove(to)
                report.trashItemsEmptied += 1
            }
        }
        return report
    }

    static func isInside(_ path: String, folder: String) -> Bool {
        let f = folder.hasSuffix("/") || folder.hasSuffix("\\") ? String(folder.dropLast()) : folder
        return path.hasPrefix(f + "/") || path.hasPrefix(f + "\\")
    }
}

public struct RetentionReport: Sendable, Hashable {
    public var removedEntries = 0
    public var freedBytes: Int64 = 0
    public var receiptsMarked = 0
    public var trashItemsEmptied = 0
    /// Receipts removed by history retention (older than a year).
    public var receiptsRemoved = 0
    public init() {}
}
