import AppKit
import Foundation
import OpAgent
import OpCore
import OpJournal
import OpRecovery
import OpStorage
import OpTools
import SwiftUI

/// The Recovery Centre on the Mac (M7): past tasks, restores with per-file choices, retention.
/// All of it goes through OpRecovery.RecoveryCatalog; restores run as recovery.restore steps.
@MainActor
final class RecoveryCenter: ObservableObject {
    static let shared = RecoveryCenter()

    @Published private(set) var tasks: [RecoveryTask] = []
    @Published var query = "" { didSet { Task { await reload() } } }
    @Published var selectedId: String?
    @Published private(set) var selected: RecoveryTask?
    /// The restore sheet: what will happen, and the user's choice per conflicting item.
    @Published var pending: PendingRestore?
    @Published private(set) var lastResult: String?
    @Published private(set) var usageBytes: Int64 = 0
    @Published private(set) var retention = RetentionSettings()
    @Published private(set) var error: String?

    struct PendingRestore: Identifiable {
        let id = UUID()
        let taskId: String
        let title: String
        var plan: RestorePlan
        var choices: [String: RestorePlan.Choice] = [:]
        var running = false
    }

    private var catalog: RecoveryCatalog?
    private var journal: Journal?
    private var timer: Timer?

    /// The one journal the app uses; TaskCenter writes to it, Recovery reads and restores.
    func sharedJournal() throws -> Journal {
        if let journal { return journal }
        let root = AppModel.storeURL.deletingLastPathComponent().appendingPathComponent("Journal", isDirectory: true)
        let j = try Journal(root: root.path)
        journal = j
        return j
    }

    func start(store: SQLiteStore) {
        do {
            catalog = RecoveryCatalog(store: store, journal: try sharedJournal(), trash: { try SystemTrash().trash($0) })
        } catch {
            self.error = "Could not open the journal: \(error)"
            return
        }
        Task { await applyRetention() }
        timer = Timer.scheduledTimer(withTimeInterval: 86_400, repeats: true) { _ in
            Task { @MainActor in await RecoveryCenter.shared.applyRetention() }
        }
    }

    func applyRetention() async {
        guard let catalog else { return }
        _ = try? await catalog.applyRetention()
        await reload()
    }

    func reload() async {
        guard let catalog else { return }
        do {
            tasks = try await catalog.tasks(query: query)
            let usage = try await catalog.usage()
            usageBytes = usage.bytes
            retention = usage.settings
            if let id = selectedId { selected = try await catalog.task(id: id) } else { selected = nil }
        } catch {
            self.error = "\(error)"
        }
    }

    func select(_ id: String?) {
        selectedId = id
        Task { await reload() }
    }

    func show(taskId: String? = nil) {
        if let taskId { select(taskId) }
        RecoveryWindow.show()
    }

    // MARK: Restore

    /// Plans a restore and opens the sheet. With no conflicts and `quick`, restores right away.
    func beginRestore(taskId: String, stepId: String? = nil, title: String) {
        Task { await prepareRestore(taskId: taskId, stepId: stepId, title: title, quick: false) }
    }

    /// Returns true when the sheet is open and waiting for the user's choices.
    @discardableResult
    func prepareRestore(taskId: String, stepId: String? = nil, title: String, quick: Bool) async -> Bool {
        guard let catalog else { return false }
        let plan = await catalog.plan(taskId: taskId, stepId: stepId)
        guard !plan.items.isEmpty else {
            lastResult = "Nothing left to restore."
            TaskCenter.shared.noteRestored(taskId: taskId, text: "Nothing left to restore.")
            return false
        }
        pending = PendingRestore(taskId: taskId, title: title, plan: plan)
        if quick && plan.conflicts.isEmpty && plan.laterSteps.isEmpty {
            await confirmRestore()
            return false
        }
        return true
    }

    /// Adds the later steps that touched the same files, so the restore can be exact.
    func includeLaterSteps() {
        guard let catalog, var p = pending else { return }
        Task {
            let refs = [RestorePlan.StepRef]() + p.plan.items.map { .init(taskId: $0.taskId, stepId: $0.stepId) } + p.plan.laterSteps
            var seen = Set<RestorePlan.StepRef>()
            p.plan = await catalog.plan(steps: refs.filter { seen.insert($0).inserted })
            p.choices = [:]
            pending = p
        }
    }

    func confirmRestore() async {
        guard let catalog, var p = pending else { return }
        p.running = true
        pending = p
        do {
            let result = try await catalog.restore(taskId: p.taskId, plan: p.plan, choices: p.choices) { card in
                await RecoveryCenter.shared.ask(card)
            }
            lastResult = Self.describe(result)
            TaskCenter.shared.noteRestored(taskId: p.taskId, text: lastResult ?? "")
        } catch {
            lastResult = "Couldn't restore: \(error)"
        }
        pending = nil
        await reload()
    }

    /// Only when the engine wants approval for a restore (the journal couldn't capture the
    /// current state, so this restore would not itself be restorable). A click on the alert's
    /// button is the on-screen gesture.
    func ask(_ card: ConfirmationCard) async -> ConfirmationAnswer {
        let alert = NSAlert()
        alert.messageText = "Restore without a way back?"
        alert.informativeText = (card.record.consequences + [Voice.irreversibleNotice]).joined(separator: "\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Restore")
        Foreground.activate()
        return alert.runModal() == .alertSecondButtonReturn ? .approve(.click) : .decline
    }

    static func describe(_ result: RestoreResult) -> String {
        if let reason = result.notRun { return "Nothing was restored: \(reason)." }
        let o = result.outcome
        var parts: [String] = []
        if !o.restored.isEmpty { parts.append("Put back \(o.restored.count) change\(o.restored.count == 1 ? "" : "s").") }
        if !o.copies.isEmpty { parts.append("Saved \(o.copies.count) earlier version\(o.copies.count == 1 ? "" : "s") as copies.") }
        if !o.trashed.isEmpty { parts.append("Moved \(o.trashed.count) edited file\(o.trashed.count == 1 ? "" : "s") to the Trash.") }
        if !o.kept.isEmpty { parts.append("Left \(o.kept.count) file\(o.kept.count == 1 ? "" : "s") as \(o.kept.count == 1 ? "it is" : "they are"); you can restore \(o.kept.count == 1 ? "it" : "them") later.") }
        if !o.failed.isEmpty { parts.append("\(o.failed.count) changed while you were choosing, so I left \(o.failed.count == 1 ? "it" : "them") alone.") }
        return parts.isEmpty ? "Nothing needed putting back." : parts.joined(separator: " ")
    }

    // MARK: Retention

    func setRetention(days: Int? = nil, gigabytes: Int? = nil) {
        guard let store = AppModel.shared.store else { return }
        var r = retention
        if let days { r.days = days }
        if let gigabytes { r.gigabytes = gigabytes }
        Task {
            try? await r.save(to: store)
            await applyRetention()
        }
    }

    func forget(taskId: String) {
        guard let catalog else { return }
        Task {
            _ = try? await catalog.forget(taskId: taskId)
            await reload()
        }
    }

    /// Call only after the on-screen confirmation (Level 3).
    func clearAllCopies() {
        guard let catalog else { return }
        Task {
            _ = try? await catalog.forgetAll()
            await reload()
        }
    }

    /// Call only after the on-screen confirmation (Level 3).
    func clearHistory() {
        guard let catalog else { return }
        Task {
            _ = try? await catalog.clearHistory()
            selectedId = nil
            await reload()
            await AppModel.shared.reload()
        }
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

@MainActor
enum RecoveryWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: RecoveryView(center: RecoveryCenter.shared)))
            w.title = "Recovery"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.setContentSize(NSSize(width: 880, height: 540))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        Task { await RecoveryCenter.shared.reload() }
        if let window { Foreground.show(window) }
    }
}
