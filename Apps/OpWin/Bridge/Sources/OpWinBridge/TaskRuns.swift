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

// Runs requests for the Windows shell (bridge 0.3.0), the same way the Mac's TaskCenter does:
// OpAgent.TaskSession plans inside the task folder, every step goes through StepExecutor, a step
// the engine wants approved waits for the user's answer, and Undo restores from the journal.
//
// The C interface is synchronous, so a run happens on a Swift task and the shell polls its state
// (op_task_state) every ~150 ms. The shell only shows the card and passes the click or key back;
// the gesture check (Level 3 needs a click on the card) happens here.

/// Where the bridge finds what ships next to the app, and where tasks keep their journal and trash.
struct RunEnvironment: Sendable {
    var dataFolder: URL
    /// The folder holding builtin skill manifests (skills/builtin in the repo; `skills` next to the exe).
    var skillsFolder: URL?

    var journalFolder: URL { dataFolder.appendingPathComponent("Journal", isDirectory: true) }
    /// Windows has no Trash API Foundation can use, so file.trash moves items here (kept with the
    /// user's data, not in %TEMP%, which Storage Sense may empty before the user undoes).
    var trashFolder: URL { dataFolder.appendingPathComponent("Trash", isDirectory: true) }
}

/// Loads the planner model when a request needs one: by default the installed llama.cpp model
/// (ModelHost); tests install a scripted planner. nil means no model is installed.
typealias ProviderFactory = @Sendable (RunEnvironment) async throws -> (any InferenceProvider)?

/// What the shell renders for one run. Field names are the JSON the shell reads.
struct RunState: Encodable, Sendable {
    enum Phase: String, Encodable, Sendable { case loadingModel, planning, confirming, done, undone }

    struct Card: Encodable, Sendable {
        struct Group: Encodable, Sendable {
            var label: String
            var count: Int
            /// Up to five paths or labels; `more` counts the rest.
            var samples: [String]
            var more: Int
        }
        var stepId: String
        var tool: String
        var title: String
        var riskLevel: Int
        var groups: [Group]
        var consequences: [String]
        /// Files or sites the step's arguments came from, when not from the user.
        var untrustedSources: [String]
        var irreversible: Bool
        /// "This can't be undone." or "You can undo this from the result."
        var recoveryText: String
        /// Level 3: only a click on the card's Confirm button counts; Enter does not.
        var clickOnly: Bool
        var expiresAt: String
    }

    struct Step: Encodable, Sendable {
        var stepId: String
        var tool: String
        /// ran, declined, denied, failed, notRun
        var status: String
        var detail: String?
        var restorable: Bool
    }

    struct Outcome: Encodable, Sendable {
        var answer: String?
        var error: String?
        var steps: [Step]
        /// "skillPattern" or "compute" when no model was used.
        var deterministic: String?
        var modelTurns: Int
        var canUndo: Bool
        /// Files the answer came from (folder knowledge), e.g. "report.pdf, page 4".
        var sources: [Source] = []
    }

    struct Source: Encodable, Sendable {
        /// Absolute for indexed folders, relative to the task folder otherwise.
        var path: String
        var label: String
    }

    var id: String
    var request: String
    var folder: String
    var phase: Phase
    var card: Card?
    var outcome: Outcome?
    var undoText: String?
    var undoing: Bool
    /// Undo found files changed since: the shell should open Recovery for this task (0.9.0).
    var needsRecovery = false
    /// "qwen3-32b on NAS" when the network model plans this task.
    var networkModel: String? = nil
}

enum TaskRunError: Error, CustomStringConvertible {
    case unknownTask(String), busy, noFolder(String), notConfirming, needsClick, cannotUndo

    var description: String {
        switch self {
        case .unknownTask(let id): "No task \(id) is running in this session."
        case .busy: "Another task is still running. Finish or cancel it first."
        case .noFolder(let path): "The task folder \(path) does not exist. Choose another in Settings."
        case .notConfirming: "This task is not waiting for a confirmation."
        case .needsClick: "This step needs a click on Confirm in the card."
        case .cannotUndo: "Nothing in this task can be undone."
        }
    }
}

/// One run: its state for the shell, its session (for Undo) and the pending confirmation.
final class TaskRun: @unchecked Sendable {
    private let lock = NSLock()
    private var _state: RunState
    private var continuation: CheckedContinuation<ConfirmationAnswer, Never>?
    private var pendingCard: ConfirmationCard?
    var session: TaskSession?

    init(state: RunState) { _state = state }

    var state: RunState { lock.withLock { _state } }

    /// The card waiting for an answer, for voice (which reads its record, not the shell's view).
    var waitingCard: ConfirmationCard? { lock.withLock { pendingCard } }

    func update(_ change: (inout RunState) -> Void) { lock.withLock { change(&_state) } }

    /// Called by TaskSession: shows the card and waits for op_task_answer.
    func ask(_ card: ConfirmationCard) async -> ConfirmationAnswer {
        await withCheckedContinuation { (c: CheckedContinuation<ConfirmationAnswer, Never>) in
            lock.withLock {
                continuation = c
                pendingCard = card
                _state.card = TaskRun.view(card)
                _state.phase = .confirming
            }
        }
    }

    /// The shell's answer. A Level 3 card accepts only a click on the card.
    func answer(approve: Bool, by gesture: ResolvedBy) throws {
        let c: CheckedContinuation<ConfirmationAnswer, Never> = try lock.withLock {
            guard let c = continuation, let card = pendingCard else { throw TaskRunError.notConfirming }
            if approve && card.needsClickOnCard && gesture != .click { throw TaskRunError.needsClick }
            if approve && gesture == .voice && card.record.requiredGesture != .voiceOrScreen { throw TaskRunError.needsClick }
            continuation = nil
            pendingCard = nil
            _state.card = nil
            _state.phase = .planning
            return c
        }
        c.resume(returning: approve ? .approve(gesture) : .decline)
    }

    static func view(_ card: ConfirmationCard) -> RunState.Card {
        let record = card.record
        let irreversible = record.recoveryClass == .irreversible
        return RunState.Card(
            stepId: card.stepId, tool: card.tool, title: card.toolTitle, riskLevel: record.riskLevel.rawValue,
            groups: record.objects.groups.map { g in
                let samples = g.samples.prefix(5).map { $0.path ?? $0.label ?? $0.id }
                return .init(label: g.label, count: g.count, samples: Array(samples), more: max(0, g.count - samples.count))
            },
            consequences: record.consequences,
            untrustedSources: (record.untrustedSources ?? []).compactMap { $0.path ?? $0.label },
            irreversible: irreversible,
            recoveryText: irreversible ? Voice.irreversibleNotice : "You can undo this from the result.",
            clickOnly: card.needsClickOnCard, expiresAt: record.expiresAt)
    }

    static func view(_ outcome: TaskOutcome) -> RunState.Outcome {
        RunState.Outcome(
            answer: outcome.answer, error: outcome.error,
            steps: outcome.steps.map { s in
                let (status, detail): (String, String?) = switch s.status {
                case .ran: ("ran", nil)
                case .declined: ("declined", "Cancelled")
                case .denied(let r): ("denied", "Not allowed: \(r)")
                case .failed(let r): ("failed", "Failed: \(r)")
                case .notRun(let r): ("notRun", "Did not run: \(r)")
                }
                return .init(stepId: s.stepId, tool: s.tool, status: status, detail: detail, restorable: s.restorable)
            },
            deterministic: outcome.deterministic, modelTurns: outcome.modelTurns, canUndo: outcome.canUndo,
            sources: KnowledgeCitations.sources(steps: outcome.steps.filter { $0.status == .ran }.map { ($0.tool, $0.output) },
                                                answer: outcome.answer)
                .map { RunState.Source(path: KnowledgeHost.native($0.path), label: $0.label) })
    }
}

/// The runs of this session. One task at a time, like the Mac.
final class TaskRuns: @unchecked Sendable {
    static let shared = TaskRuns()
    static let folderKey = "taskFolder"

    private let lock = NSLock()
    private var runs: [String: TaskRun] = [:]
    private var journal: Journal?
    private var journalRoot: String?
    /// The network model when the user chose it in Settings, else the model on this computer.
    var providerFactory: ProviderFactory = { env in
        if let remote = ModelEndpointHost.shared.providerInUse() { return remote }
        return try ModelHost.shared.provider(data: env.dataFolder)
    }
    static let localFactory: ProviderFactory = { env in try ModelHost.shared.provider(data: env.dataFolder) }

    func run(_ id: String) throws -> TaskRun {
        guard let run = lock.withLock({ runs[id] }) else { throw TaskRunError.unknownTask(id) }
        return run
    }

    var isBusy: Bool {
        lock.withLock { runs.values.contains { [.loadingModel, .planning, .confirming].contains($0.state.phase) } }
    }

    /// Records the task and starts planning it in `folder`. Returns the run's first state.
    func start(request: String, folder: String, store: SQLiteStore, environment: RunEnvironment,
               inputMode: String = "text", now: Date = Date(), local: Bool = false) throws -> RunState {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw TaskRunError.noFolder(folder)
        }
        if isBusy { throw TaskRunError.busy }
        let journal = try sharedJournal(environment.journalFolder.path)
        let id = UUID().uuidString.lowercased()
        let run = TaskRun(state: RunState(id: id, request: request, folder: folder, phase: .planning,
                                          card: nil, outcome: nil, undoText: nil, undoing: false))
        let networkModel = local ? nil : ModelEndpointHost.shared.view.inUse
        run.update { $0.networkModel = networkModel }
        lock.withLock { runs[id] = run }
        let record = TaskRecord(id: id, createdAt: now.timeIntervalSince1970, input: request, inputMode: inputMode, status: .running)
        // Receipts reference tasks(id): the row must exist before any step runs.
        try blocking { try await store.insert(record) }

        let factory = local ? Self.localFactory : providerFactory
        Task.detached {
            let outcome = await Self.plan(run: run, request: request, folder: folder, store: store,
                                          journal: journal, environment: environment, factory: factory)
            let failed = outcome.error != nil || outcome.steps.contains { if case .failed = $0.status { return true }; return false }
            try? await store.updateStatus(taskId: id, to: failed ? .failed : .succeeded, at: Date().timeIntervalSince1970)
            run.update { $0.outcome = TaskRun.view(outcome); $0.card = nil; $0.phase = .done }
            if let catalog = try? RecoveryHost.shared.catalog(store: store, environment: environment) {
                _ = try? await catalog.applyRetention()
            }
        }
        return run.state
    }

    private static func plan(run: TaskRun, request: String, folder: String, store: SQLiteStore, journal: Journal,
                             environment: RunEnvironment, factory: ProviderFactory) async -> TaskOutcome {
        var provider: (any InferenceProvider)?
        if ComputeRouter(today: .today()).answer(request) == nil {
            if !ModelHost.shared.isLoaded && run.state.networkModel == nil { run.update { $0.phase = .loadingModel } }
            do { provider = try await factory(environment) } catch {
                return TaskOutcome(error: "The model could not be loaded: \(error)")
            }
        }
        run.update { $0.phase = .planning }
        // Folder knowledge: indexed folders can be searched and read, never changed.
        let knowledge = KnowledgeHost.shared.taskSupport()
        let scope = FileScope(root: folder, readRoots: knowledge.readRoots + FileScope.userFolderRoots())
        var tools: [any ExecutableTool] = FileTools.all(scope: scope, trash: FolderTrash(folder: environment.trashFolder.path),
                                                        index: knowledge.index)
            + PDFTools.all(scope: scope)
        if let search = knowledge.tool { tools.append(search) }
        let skills = loadSkills(from: environment.skillsFolder, for: tools.map(\.definition))
        let session = TaskSession(taskId: run.state.id, tools: tools, journal: journal, receipts: ReceiptChain(sink: store),
                                  skills: skills, today: .today(), provider: provider, files: WorkspaceListing.lines(folder),
                                  knowledge: knowledge.prompt)
        run.session = session
        return await session.run(request) { card in await run.ask(card) }
    }

    func answer(_ id: String, approve: Bool, by gesture: ResolvedBy) throws -> RunState {
        let run = try run(id)
        try run.answer(approve: approve, by: gesture)
        return run.state
    }

    /// Puts back what the task changed. Files edited since are left alone unless `force`.
    func undo(_ id: String, force: Bool) throws -> RunState {
        let run = try run(id)
        guard let session = run.session, run.state.outcome?.canUndo == true, run.state.phase == .done else {
            throw TaskRunError.cannotUndo
        }
        run.update { $0.undoing = true }
        do {
            let report = try blocking { try await session.undo(force: force) }
            run.update {
                $0.undoText = Self.undoText(report)
                $0.phase = .undone
                $0.undoing = false
            }
        } catch {
            run.update { $0.undoText = "Couldn't undo: \(error)"; $0.undoing = false }
        }
        return run.state
    }

    /// After a restore from Recovery: the task window shows what happened.
    func noteRestored(taskId: String, text: String) {
        guard let run = lock.withLock({ runs[taskId] }) else { return }
        run.update {
            $0.undoText = text
            $0.phase = .undone
            $0.undoing = false
            $0.needsRecovery = false
        }
    }

    static func undoText(_ report: RestoreReport) -> String {
        let put = report.restored.count
        var text = put == 0 ? "Nothing needed putting back." : "Put back \(put) change\(put == 1 ? "" : "s")."
        if !report.conflicts.isEmpty {
            text += " \(report.conflicts.count) file\(report.conflicts.count == 1 ? " was" : "s were") changed since, so left as they are: "
                + report.conflicts.map(\.path).joined(separator: ", ")
        }
        return text
    }

    /// The one journal for the data folder; tasks write to it and Recovery restores from it.
    func sharedJournal(_ root: String) throws -> Journal {
        try lock.withLock {
            if let journal, journalRoot == root { return journal }
            let j = try Journal(root: root)
            journal = j
            journalRoot = root
            return j
        }
    }

    /// Forgets finished runs and the journal handle (a new data folder was opened).
    func reset() {
        lock.withLock {
            runs = runs.filter { [.loadingModel, .planning, .confirming].contains($0.value.state.phase) }
            journal = nil
            journalRoot = nil
        }
    }

    /// How many skill manifests the folder holds (op_configure reports it).
    static func loadSkillCount(_ folder: URL?) -> Int {
        guard let folder else { return 0 }
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.count
    }

    /// Built-in skills whose tools are all available here; others are left out.
    static func loadSkills(from folder: URL?, for tools: [ToolDefinition]) -> [SkillManifest] {
        guard let folder, let registry = try? ToolRegistry(tools) else { return [] }
        let validator = ManifestValidator(registry: registry)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { file in (try? Data(contentsOf: file)).flatMap { validator.validate($0).manifest } }
    }
}

/// The workspace lines the planner sees, as on the Mac: up to 200 visible files, two levels deep, with ages.
enum WorkspaceListing {
    static func lines(_ folder: String, now: Date = Date()) -> [String] {
        let fm = FileManager.default
        var lines: [String] = []
        func walk(_ dir: String, _ prefix: String, depth: Int) {
            guard depth <= 2, lines.count < 200,
                  let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted() where !name.hasPrefix(".") && !Self.hiddenOnWindows(name) {
                if lines.count >= 200 { return }
                let path = (dir as NSString).appendingPathComponent(name)
                let rel = prefix.isEmpty ? name : prefix + "/" + name
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue { walk(path, rel, depth: depth + 1); continue }
                if let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                    let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
                    lines.append("- \(rel) (last modified \(days) days ago)")
                } else {
                    lines.append("- \(rel)")
                }
            }
        }
        walk(folder, "", depth: 0)
        if lines.count >= 200 { lines.append("- … more files not listed") }
        return lines
    }

    /// Files Explorer hides by default and nobody asks about.
    static func hiddenOnWindows(_ name: String) -> Bool {
        ["desktop.ini", "thumbs.db"].contains(name.lowercased())
    }
}
