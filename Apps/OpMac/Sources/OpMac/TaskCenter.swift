import AppKit
import Foundation
import OpAgent
import OpCompute
import OpCore
import OpDocuments
import OpInference
import OpJournal
import OpKnowledge
import OpSafety
import OpSkills
import OpStorage
import OpTools
import SwiftUI

/// Runs requests in the app (M6): plans with OpAgent.TaskSession inside the task folder the user
/// chose, shows a confirmation card for any step the engine wants approved, then a result card
/// with Undo. Steps run only through StepExecutor; receipts go to the local store.
@MainActor
final class TaskCenter: ObservableObject {
    static let shared = TaskCenter()
    static let folderKey = "taskFolder"

    enum Phase: Equatable { case loadingModel, planning, confirming, done, undone }

    struct Run: Identifiable {
        let id: String
        let request: String
        let folder: URL
        var phase: Phase
        var card: ConfirmationCard?
        var outcome: TaskOutcome?
        var undoText: String?
        var undoing = false
        /// The network model's label when it planned this task ("qwen3-32b on NAS").
        var networkModel: String?
        /// Started from the Quick Panel: a plain answer (reads only, nothing asked) shows there.
        var inPanel = false
        var readOnlyTools: Set<String> = []
        var asked = false
    }

    @Published private(set) var current: Run?
    @Published private(set) var folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    private var continuation: CheckedContinuation<ConfirmationAnswer, Never>?
    private var session: TaskSession?
    private var window: NSWindow?

    /// The planner can run: a model is installed.
    var canPlan: Bool { ModelHost.shared.canPlan }
    /// "Run on this Mac instead" is possible: a model is installed here.
    var hasLocalModel: Bool { ModelHost.shared.installedModel() != nil }
    /// A task has run since launch: the menu offers "Last Task" to reopen its window.
    var hasRun: Bool { current != nil }
    var isBusy: Bool { current.map { $0.phase != .done && $0.phase != .undone } ?? false }
    /// Requests made while a task runs (typed or spoken), run one after another in order.
    @Published private(set) var queued: [(request: String, inputMode: String)] = []

    func start(store: SQLiteStore) {
        Task {
            if let path = try? await store.setting(Self.folderKey), !path.isEmpty,
               FileManager.default.fileExists(atPath: path) {
                folder = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Use This Folder"
        panel.message = "Sevo plans and changes files only inside this folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        if let store = AppModel.shared.store { Task { try? await store.setSetting(Self.folderKey, url.path) } }
    }

    /// Plans and runs `request` in the task folder; shows the task window.
    /// `local` skips the network model (the result card's "Run on this Mac instead"). There is no
    /// silent fallback: an unreachable network model stops the task and offers this instead.
    /// `inPanel`: the Quick Panel shows "Thinking…" and, when the task only read and answered,
    /// the answer with its sources; otherwise (a change, a card, an error) the task window opens.
    func run(_ request: String, inputMode: String = "text", local: Bool = false, inPanel: Bool = false) {
        guard let store = AppModel.shared.store else { showWindow(); return }
        if isBusy {
            // Gagan, 2026-12-12: commands given while Sevo works are queued, not dropped.
            queued.append((request, inputMode))
            VoiceCenter.shared.queued(spoken: inputMode == "voice")
            return
        }
        let taskId = UUID().uuidString.lowercased()
        let folder = self.folder
        current = Run(id: taskId, request: request, folder: folder, phase: ModelHost.shared.isLoaded ? .planning : .loadingModel)
        current?.inPanel = inPanel
        if !local, let e = ModelEndpointCenter.shared.endpointInUse { current?.networkModel = "\(e.model) on \(e.name)" }
        if !inPanel { showWindow() }
        Task {
            let now = Date().timeIntervalSince1970
            // Receipts reference tasks(id): the row must exist before any step runs.
            try? await store.insert(TaskRecord(id: taskId, createdAt: now, input: request, inputMode: inputMode, status: .running))
            await AppModel.shared.reload()
            let outcome = await plan(request, taskId: taskId, folder: folder, store: store, local: local)
            current?.outcome = outcome
            current?.phase = .done
            current?.card = nil
            let failed = outcome.error != nil || outcome.steps.contains {
                switch $0.status { case .failed, .denied, .notRun: return true; default: return false }
            }
            try? await store.updateStatus(taskId: taskId, to: failed ? .failed : .succeeded, at: Date().timeIntervalSince1970)
            VoiceCenter.shared.finished(answer: outcome.answer ?? outcome.error, failed: failed)
            if let run = current, run.id == taskId, run.inPanel {
                if let answer = Self.panelAnswer(outcome, run: run),
                   QuickPanelController.shared.isShowingTask || QuickPanelController.shared.waitingForTask {
                    QuickPanelController.shared.showTaskAnswer(answer, sources: KnowledgeCitations.sources(
                        steps: outcome.steps.filter { $0.status == .ran }.map { ($0.tool, $0.output) }, answer: answer), folder: folder)
                } else {
                    QuickPanelController.shared.taskMovedToWindow()
                    showWindow()
                }
            }
            await AppModel.shared.reload()
            await RecoveryCenter.shared.applyRetention()
            ModelHost.shared.keepAlive()
            runNextQueued()
        }
    }

    /// Starts the oldest queued request once nothing is running (its window shows its progress).
    private func runNextQueued() {
        guard !isBusy, !queued.isEmpty else { return }
        let next = queued.removeFirst()
        run(next.request, inputMode: next.inputMode)
    }

    /// The answer to show in the Quick Panel: the task answered, nothing failed or was asked,
    /// and every step only read.
    static func panelAnswer(_ outcome: TaskOutcome, run: Run) -> String? {
        // A model error is said in the panel too: the reason, plainly, not "see the task window".
        if !run.asked, let error = outcome.error, outcome.steps.isEmpty { return error }
        guard !run.asked, let answer = outcome.answer, !answer.isEmpty else { return nil }
        // Only reads ran, or nothing could run at all ("I couldn't do that: ..."): the panel says it.
        let readsOnly = outcome.steps.allSatisfy { $0.status == .ran && run.readOnlyTools.contains($0.tool) }
        let nothingRan = !outcome.steps.isEmpty && !outcome.steps.contains { $0.status == .ran }
        guard outcome.error == nil, readsOnly || nothingRan else { return nil }
        return answer
    }

    private func plan(_ request: String, taskId: String, folder: URL, store: SQLiteStore, local: Bool) async -> TaskOutcome {
        var provider: (any InferenceProvider)?
        if ComputeRouter(today: .today()).answer(request) == nil {
            do { provider = try await ModelHost.shared.provider(local: local) } catch {
                return TaskOutcome(answer: nil, steps: [], deterministic: nil, modelTurns: 0, error: "\(error)")
            }
        }
        current?.phase = .planning
        do {
            // Folder knowledge: indexed folders can be searched and read, never changed.
            let knowledge = KnowledgeCenter.shared.taskSupport(taskFolder: folder.path)
            let scope = FileScope(root: folder.path, readRoots: knowledge.readRoots + FileScope.userFolderRoots())
            var tools: [any ExecutableTool] = FileTools.all(scope: scope, index: knowledge.index) + PDFTools.all(scope: scope)
            if let search = knowledge.tool { tools.append(search) }
            var confirmations = ConfirmationManager()
            if let web = WebLookupCenter.shared.taskTools() {
                tools += web.tools
                confirmations = web.confirmations  // the gate's disclosure check reads these
            }
            current?.readOnlyTools = Set(tools.map(\.definition).filter { $0.effect == .read }.map(\.id))
            let skills = Self.loadSkills(for: tools.map(\.definition))
            let files = await Task.detached { Self.listing(folder) }.value
            let session = TaskSession(taskId: taskId, tools: tools, journal: try journalInstance(),
                                      receipts: ReceiptChain(sink: store), skills: skills, today: .today(),
                                      provider: provider, files: files, knowledge: knowledge.prompt,
                                      confirmations: confirmations)
            self.session = session
            return await session.run(request) { card in await TaskCenter.shared.ask(card) }
        } catch {
            return TaskOutcome(answer: nil, steps: [], deterministic: nil, modelTurns: 0, error: "Could not start the task: \(error)")
        }
    }

    /// Shows the card and waits for Confirm or Cancel.
    func ask(_ card: ConfirmationCard) async -> ConfirmationAnswer {
        current?.asked = true
        if current?.inPanel == true { QuickPanelController.shared.taskMovedToWindow() }
        current?.card = card
        current?.phase = .confirming
        showWindow()
        VoiceCenter.shared.cardShown(card)
        let answer = await withCheckedContinuation { continuation = $0 }
        current?.card = nil
        current?.phase = .planning
        VoiceCenter.shared.cardClosed()
        return answer
    }

    func answer(_ answer: ConfirmationAnswer) {
        continuation?.resume(returning: answer)
        continuation = nil
    }

    /// A spoken answer to the card on screen. Ignored unless that exact card is still waiting and
    /// accepts voice; the engine (ConfirmationManager) checks the gesture again before anything runs.
    func answerByVoice(confirmationId: String, approve: Bool) {
        guard let card = current?.card, card.record.confirmationId == confirmationId else { return }
        if approve {
            guard !card.needsClickOnCard else { return }
            answer(.approve(.voice))
        } else {
            answer(.decline)
        }
    }

    /// Undo goes through the Recovery Centre (M7): a restore step with its own receipt. With no
    /// conflicts it runs straight away; otherwise the Recovery window asks about each file.
    func undo() {
        guard let run = current, run.outcome?.canUndo == true else { return }
        current?.undoing = true
        Task {
            if await RecoveryCenter.shared.prepareRestore(taskId: run.id, title: run.request, quick: true) {
                RecoveryCenter.shared.show(taskId: run.id)
            }
            current?.undoing = false
        }
    }

    /// Called by the Recovery Centre after a restore of `taskId`.
    func noteRestored(taskId: String, text: String) {
        guard current?.id == taskId else { return }
        current?.undoText = text
        current?.phase = .undone
        current?.undoing = false
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: TaskRunView(center: self)))
            w.title = "Task"
            w.styleMask = [.titled, .closable, .resizable]
            w.setContentSize(NSSize(width: 560, height: 420))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let window { Foreground.show(window) }
    }

    private func journalInstance() throws -> Journal {
        try RecoveryCenter.shared.sharedJournal()
    }

    /// Built-in skills whose tools are all available here; others are left out.
    nonisolated static func loadSkills(for tools: [ToolDefinition]) -> [SkillManifest] {
        guard let registry = try? ToolRegistry(tools) else { return [] }
        let validator = ManifestValidator(registry: registry)
        let dir = Bundle.main.url(forResource: "skills", withExtension: nil)
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("skills/builtin")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { file in (try? Data(contentsOf: file)).flatMap { validator.validate($0).manifest } }
    }

    /// The workspace lines the planner sees: up to 200 visible files, two levels deep, with ages.
    nonisolated static func listing(_ folder: URL) -> [String] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var lines: [String] = []
        let base = folder.standardizedFileURL.path
        for case let url as URL in walker {
            if walker.level > 2 { walker.skipDescendants(); continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            if values?.isDirectory == true { continue }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(base + "/") { rel.removeFirst(base.count + 1) }
            if let date = values?.contentModificationDate {
                let days = max(0, Int(Date().timeIntervalSince(date) / 86_400))
                lines.append("- \(rel) (last modified \(days) days ago)")
            } else {
                lines.append("- \(rel)")
            }
            if lines.count >= 200 { lines.append("- … more files not listed"); break }
        }
        return lines
    }
}

struct TaskRunView: View {
    @ObservedObject var center: TaskCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let run = center.current {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.request).font(.title3).textSelection(.enabled)
                    Text("In \(run.folder.path)").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                switch run.phase {
                case .loadingModel: progress("Loading the model…")
                case .planning: progress("Working on it…")
                case .confirming:
                    if let card = run.card { ConfirmationCardView(card: card, center: center) }
                case .done, .undone:
                    if let outcome = run.outcome { ResultCardView(run: run, outcome: outcome, center: center) }
                }
            } else {
                Text("No task yet. Press Option+Space and type a request.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Text("Task folder: \(center.folder.lastPathComponent)").font(.footnote).foregroundStyle(.secondary)
                Button("Change…") { center.chooseFolder() }.disabled(center.isBusy).controlSize(.small)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 360)
    }

    func progress(_ text: String) -> some View {
        HStack(spacing: 10) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
    }
}

struct ConfirmationCardView: View {
    let card: ConfirmationCard
    @ObservedObject var center: TaskCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(card.toolTitle)?").font(.headline)
            ForEach(Array(card.record.objects.groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(group.label) (\(group.count))").font(.subheadline.weight(.medium))
                    ForEach(Array(group.samples.prefix(5).enumerated()), id: \.offset) { _, sample in
                        Text(sample.path ?? sample.label ?? sample.id).font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                    if group.count > 5 { Text("and \(group.count - 5) more").font(.caption).foregroundStyle(.secondary) }
                }
            }
            ForEach(card.record.consequences, id: \.self) { Text("• \($0)").font(.callout) }
            if let sources = card.record.untrustedSources, !sources.isEmpty {
                Label("Part of this came from content Sevo read (\(sources.compactMap { $0.path ?? $0.label }.joined(separator: ", "))), not from you. Check it before you confirm.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text(card.record.recoveryClass == .irreversible ? Voice.irreversibleNotice
                 : center.current?.readOnlyTools.contains(card.tool) == true ? "This only reads. Nothing is changed."
                 : "You can undo this from the result.")
                .font(.callout).foregroundStyle(card.record.recoveryClass == .irreversible ? .red : .secondary)
            HStack {
                Spacer()
                Button("Cancel") { center.answer(.decline) }.keyboardShortcut(.cancelAction)
                if card.needsClickOnCard {
                    // Level 3: a click on the card itself, never a key.
                    Button("Confirm") { center.answer(.approve(.click)) }.tint(.red)
                } else {
                    Button("Confirm") { center.answer(.approve(.click)) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}

struct ResultCardView: View {
    let run: TaskCenter.Run
    let outcome: TaskOutcome
    @ObservedObject var center: TaskCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = outcome.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let answer = outcome.answer { Text(answer).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            CitedSourcesView(sources: KnowledgeCitations.sources(
                steps: outcome.steps.filter { $0.status == .ran }.map { ($0.tool, $0.output) }, answer: outcome.answer),
                taskFolder: run.folder)
            ForEach(outcome.steps, id: \.stepId) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.symbol(step.status)).foregroundStyle(Self.color(step.status))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.tool).font(.callout.monospaced())
                        if let detail = Self.detail(step.status) { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if outcome.deterministic != nil {
                Text("Done on your Mac without the model.").font(.caption).foregroundStyle(.secondary)
            } else if let model = run.networkModel {
                Text("Planned with \(model) on your network.").font(.caption).foregroundStyle(.secondary)
            }
            if let text = run.undoText { Text(text).font(.callout) }
            HStack {
                Spacer()
                if outcome.error != nil, run.networkModel != nil, center.hasLocalModel {
                    Button("Run on this Mac instead") { center.run(run.request, local: true) }
                }
                Button("See in Recovery") { RecoveryCenter.shared.show(taskId: run.id) }
                if outcome.canUndo && run.phase != .undone {
                    Button(run.undoing ? "Undoing…" : "Undo") { center.undo() }.disabled(run.undoing)
                }
            }
        }
    }

    static func symbol(_ s: StepReport.Status) -> String {
        switch s {
        case .ran: "checkmark.circle.fill"
        case .declined: "xmark.circle"
        case .denied, .failed: "exclamationmark.octagon"
        case .notRun: "pause.circle"
        }
    }

    static func color(_ s: StepReport.Status) -> Color {
        switch s {
        case .ran: .green
        case .declined, .notRun: .secondary
        case .denied, .failed: .red
        }
    }

    static func detail(_ s: StepReport.Status) -> String? {
        switch s {
        case .ran: nil
        case .declined: "Cancelled"
        case .denied(let r): "Not allowed: \(r)"
        case .failed(let r): "Failed: \(r)"
        case .notRun(let r): "Did not run: \(r)"
        }
    }
}

struct TaskFolderSection: View {
    @ObservedObject var tasks: TaskCenter

    var body: some View {
        Section("Tasks") {
            LabeledContent("Task folder") {
                HStack {
                    Text(tasks.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Change…") { tasks.chooseFolder() }.disabled(tasks.isBusy)
                }
            }
            Text("Sevo plans and changes files only inside this folder. Changes go through the safety engine, and most can be undone from the result.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Planner", value: ModelHost.shared.plannerLabel)
        }
    }
}
