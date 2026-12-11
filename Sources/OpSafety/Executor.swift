import Foundation
import OpCore
import OpJournal

/// Proof that the step executor is calling a tool. Only OpSafety can create one, so a tool's
/// `run` cannot be reached from anywhere else: the compiler enforces "tools only run through
/// the safety engine".
public struct ExecutionPermit: Sendable {
    public let taskId: String
    public let stepId: String
    /// The approved disclosure for this step, when it sends personal content off the device.
    /// Network tools pass it to NetworkGate, which checks it with the confirmation manager.
    public let disclosureId: String?
    init(taskId: String, stepId: String, disclosureId: String? = nil) {
        self.taskId = taskId
        self.stepId = stepId
        self.disclosureId = disclosureId
    }
}

/// What a network tool would send, and where: shown word for word in the confirmation.
public struct NetworkDisclosure: Sendable, Hashable {
    public var host: String
    /// The exact content that leaves the device: "search query: \"…\"".
    public var payloadSummary: String
    public init(host: String, payloadSummary: String) {
        self.host = host
        self.payloadSummary = payloadSummary
    }
}

/// A tool that sends arguments off the device. When an argument carries personal content the
/// executor asks for a per-action disclosure before running it.
public protocol NetworkDisclosingTool: ExecutableTool {
    func disclosure(_ arguments: [String: JSONValue]) async throws -> NetworkDisclosure
}

/// What a tool returns after running.
public struct ToolResult: Sendable, Hashable {
    public var output: JSONValue
    /// Where the output came from. A file read returns `.localFile` (or `.web` for downloaded
    /// files); a pure computation over trusted input returns `.system`.
    public var origins: [Origin]
    public var sources: [ObjectRef]
    /// Moves whose destination the tool chose at run time (the Trash), for the journal.
    public var moves: [PathMove]

    public init(output: JSONValue = .null, origins: [Origin] = [.system], sources: [ObjectRef] = [], moves: [PathMove] = []) {
        self.output = output
        self.origins = origins
        self.sources = sources
        self.moves = moves
    }
}

public struct PathMove: Sendable, Hashable {
    public var from: String
    public var to: String
    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// A native tool the executor can run. Tools describe themselves, preview their changes and
/// declare what the journal must capture; they never decide their own risk.
public protocol ExecutableTool: Sendable {
    var definition: ToolDefinition { get }
    /// Dry run: what would change, and the fingerprints of everything it depends on.
    func preview(_ arguments: [String: JSONValue]) throws -> PreviewDiff
    /// What the journal must capture before `run`.
    func journalTargets(_ arguments: [String: JSONValue]) throws -> [JournalTarget]
    /// Async so tools that reach the network (through NetworkGate) can await; file tools stay synchronous.
    func run(_ arguments: [String: JSONValue], permit: ExecutionPermit) async throws -> ToolResult
}

/// What happened when the executor was asked to run a step.
public enum StepOutcome: Sendable {
    case completed(ActionReceipt, ToolResult)
    /// The step needs the user's approval. Show the record, then call `execute` again with its id.
    case needsConfirmation(ConfirmationRecord, EngineDecision, PreviewDiff)
    /// Waiting for a person (unattended run above Level 1).
    case paused(EngineDecision)
    case denied(String, EngineDecision?)
    /// The confirmation could not be used: expired, changed scope, declined, already used.
    case confirmationRejected(Authorization.DenialReason, ActionReceipt?)
    /// The tool threw. The receipt records the failure; journal entries stay restorable.
    case failed(ActionReceipt, String)
}

public enum ExecutorError: Error, Equatable, Sendable {
    case unknownTool(String)
    case plan(PlanError)
}

/// Runs plan steps through the safety pipeline: resolve provenance, decide, preview, confirm,
/// capture, run, seal, receipt. The only caller of `ExecutableTool.run`.
public actor StepExecutor {
    public private(set) var session: PlanSession
    public let engine = RiskEngine()
    public let confirmations: ConfirmationManager
    public let journal: Journal?
    public let receipts: ReceiptChain
    private var tools: [String: any ExecutableTool]
    private let now: @Sendable () -> Date
    private let makeId: @Sendable () -> String
    public var unattended = false
    public var skillRiskFloor: RiskLevel?
    public var alwaysAllow = AlwaysAllowList()
    /// Capture failures seen at run time, so a retry is decided with them even if a later
    /// preflight would pass (the decision must not flip back and forth).
    private var captureFailures: [String: CaptureFailure] = [:]

    public init(taskId: String, tools: [any ExecutableTool], confirmations: ConfirmationManager, journal: Journal?,
                receipts: ReceiptChain, now: @escaping @Sendable () -> Date = { Date() },
                makeId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.session = PlanSession(taskId: taskId)
        self.tools = Dictionary(tools.map { ($0.definition.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.confirmations = confirmations
        self.journal = journal
        self.receipts = receipts
        self.now = now
        self.makeId = makeId
    }

    public func setUnattended(_ value: Bool) { unattended = value }

    // MARK: Planning

    /// Adds a step to the plan. After untrusted content was read, the step counts as added late.
    @discardableResult
    public func propose(stepId: String, tool: String, arguments: [String: PlannedArgument], addedBy: [Origin] = [.user]) async throws -> PlanSession.Planned {
        guard let t = tools[tool] else { throw ExecutorError.unknownTool(tool) }
        do {
            let step = try session.propose(stepId: stepId, tool: tool, toolVersion: t.definition.version,
                                           arguments: arguments, addedBy: addedBy)
            if step.addedAfterPlanFixed { await confirmations.invalidate(taskId: session.taskId, reason: .planChanged) }
            return step
        } catch let e as PlanError { throw ExecutorError.plan(e) }
    }

    /// Records untrusted content the planner saw (attachments). Fixes the plan.
    public func noteUntrusted(_ text: UntrustedText) { session.noteUntrusted(text) }

    // MARK: Execution

    public func execute(_ stepId: String, confirmationId: String? = nil) async throws -> StepOutcome {
        let started = now()
        let step: PlanStep
        guard let planned = session.planned[stepId] else { throw ExecutorError.plan(.unknownStep(stepId)) }
        guard let tool = tools[planned.tool] else { throw ExecutorError.unknownTool(planned.tool) }
        let def = tool.definition
        do { step = try session.resolve(stepId, roles: RiskEngine.effectiveRoles(of: def)) } catch let e as PlanError { throw ExecutorError.plan(e) }
        let arguments = step.arguments.mapValues(\.value)

        // Can the journal capture what this step changes? If not, the engine reclassifies it.
        var targets: [JournalTarget] = []
        var captureProblem: CaptureFailure?
        let needsJournal = def.effect != .read && def.recovery.class == .restorable && Self.usesJournal(def.recovery.mechanism)
        if needsJournal {
            do { targets = try tool.journalTargets(arguments) } catch { return .denied("Could not plan the change: \(error)", nil) }
            if let journal {
                captureProblem = await journal.preflight(taskId: session.taskId, targets: targets)
                ?? captureFailures[stepId]
            } else {
                captureProblem = .unavailable("No journal")
            }
        }

        // Would this step send the user's content off the device?
        var disclosure: NetworkDisclosure?
        if let sender = tool as? any NetworkDisclosingTool, session.carriesPersonalContent(step) {
            do { disclosure = try await sender.disclosure(arguments) } catch { return .denied("Could not prepare the request: \(error)", nil) }
        }

        var decision = engine.decide(step: step, tool: def, conditions: StepConditions(
            journalCaptureFailed: captureProblem != nil, unattended: unattended, skillRiskFloor: skillRiskFloor,
            disclosesPersonalContent: disclosure != nil))

        switch decision.action {
        case .deny:
            return .denied(decision.denyReason ?? "Not allowed", decision)
        case .approveViaHelper:
            return .denied("Level 4 steps need the privileged helper, which is not installed yet.", decision)
        case .pauseForApproval:
            return .paused(decision)
        case .runAutomatically, .previewAndConfirm, .confirmOnScreen:
            break
        }

        var preview: PreviewDiff
        do { preview = def.supportsDryRun ? try tool.preview(arguments) : PreviewDiff() } catch {
            return .denied("Preview failed: \(error)", decision)
        }
        if let disclosure {
            preview.changes.append(PreviewChange(.send, ObjectRef(kind: "host", id: disclosure.host, label: disclosure.payloadSummary)))
            preview.consequences.append("Send \(disclosure.payloadSummary) to \(disclosure.host)")
        }

        var usedConfirmation: String?
        if decision.action != .runAutomatically {
            guard let confirmationId else {
                let record = try await confirmations.issue(taskId: session.taskId, steps: [step], decision: decision, preview: preview)
                return .needsConfirmation(record, decision, preview)
            }
            let scope = try ScopeHash.compute(steps: [step], preview: preview)
            switch await confirmations.authorize(confirmationId, stepIds: [stepId], scopeHash: scope) {
            case .granted(let record):
                guard record.riskLevel >= decision.riskLevel else { return .confirmationRejected(.scopeChanged, nil) }
                usedConfirmation = record.confirmationId
            case .denied(let reason):
                var receipt: ActionReceipt?
                if reason == .expired || reason == .notApproved(.declined) {
                    receipt = try await appendReceipt(step: step, def: def, decision: decision, started: started,
                                                      outcome: reason == .expired ? .skippedExpired : .skippedDeclined,
                                                      confirmationId: confirmationId, preview: preview, journalIds: [],
                                                      reclassified: nil, error: nil)
                }
                return .confirmationRejected(reason, receipt)
            }
        }

        // Capture. A failure here (the disk filled since preflight) reclassifies the step and
        // needs a fresh decision, and possibly a stronger confirmation.
        var journalIds: [String] = []
        var reclassified: ActionReceipt.Reclassified?
        if let problem = captureProblem {
            reclassified = .init(from: def.recovery.class, reason: problem.reclassificationReason)
        } else if needsJournal, let journal {
            do {
                journalIds = try await journal.capture(taskId: session.taskId, stepId: stepId, targets: targets).map(\.id)
            } catch let failure as CaptureFailure {
                captureFailures[stepId] = failure
                let redecided = engine.decide(step: step, tool: def, conditions: StepConditions(
                    journalCaptureFailed: true, unattended: unattended, skillRiskFloor: skillRiskFloor))
                if redecided.riskLevel > decision.riskLevel || (redecided.action != .runAutomatically && usedConfirmation == nil) {
                    let record = try await confirmations.issue(taskId: session.taskId, steps: [step], decision: redecided, preview: preview)
                    return .needsConfirmation(record, redecided, preview)
                }
                decision = redecided
                reclassified = .init(from: def.recovery.class, reason: failure.reclassificationReason)
            }
        }

        let result: ToolResult
        let disclosureId = disclosure == nil ? nil : usedConfirmation
        if let disclosure, let disclosureId { await confirmations.beginDisclosure(disclosureId, host: disclosure.host) }
        do {
            result = try await tool.run(arguments, permit: ExecutionPermit(taskId: session.taskId, stepId: stepId, disclosureId: disclosureId))
            if let disclosureId { await confirmations.endDisclosure(disclosureId) }
        } catch {
            if let disclosureId { await confirmations.endDisclosure(disclosureId) }
            if !journalIds.isEmpty { try? await journal?.seal(taskId: session.taskId, stepId: stepId) }
            let receipt = try await appendReceipt(step: step, def: def, decision: decision, started: started, outcome: .failed,
                                                  confirmationId: usedConfirmation, preview: preview, journalIds: journalIds,
                                                  reclassified: reclassified, error: String(describing: error))
            return .failed(receipt, String(describing: error))
        }

        if needsJournal, reclassified == nil, let journal {
            try await journal.seal(taskId: session.taskId, stepId: stepId, moves: result.moves.map { ($0.from, $0.to) })
            journalIds = await journal.entries(taskId: session.taskId, stepId: stepId).map(\.id)
        }
        try session.recordOutput(stepId: stepId, TaintedValue(result.output, origins: result.origins, sources: result.sources))

        let receipt = try await appendReceipt(step: step, def: def, decision: decision, started: started, outcome: .succeeded,
                                              confirmationId: usedConfirmation, preview: preview, journalIds: journalIds,
                                              reclassified: reclassified, error: nil)
        return .completed(receipt, result)
    }

    // MARK: Helpers

    static func usesJournal(_ mechanism: RecoveryMechanism) -> Bool {
        [.journalClone, .journalCopy, .trash, .pathRecord, .settingReadback].contains(mechanism)
    }

    private func appendReceipt(step: PlanStep, def: ToolDefinition, decision: EngineDecision, started: Date,
                               outcome: ReceiptOutcome, confirmationId: String?, preview: PreviewDiff,
                               journalIds: [String], reclassified: ActionReceipt.Reclassified?, error: String?) async throws -> ActionReceipt {
        let recovery = reclassified == nil ? decision.recoveryClass : .irreversible
        let restorable = recovery == .restorable && !journalIds.isEmpty && outcome != .skippedDeclined && outcome != .skippedExpired
        var compensation: ActionReceipt.Compensation?
        if recovery == .compensatable, let tool = def.recovery.compensatingTool {
            compensation = .init(tool: tool, description: "Undo with \(tool)")
        }
        let until = restorable ? Timestamp.string(now().addingTimeInterval(journal?.limits.maxAge ?? 0)) : nil
        let draft = ActionReceipt(
            receiptId: makeId(), taskId: session.taskId, stepId: step.stepId, tool: def.id, toolVersion: def.version,
            startedAt: Timestamp.string(started), finishedAt: Timestamp.string(now()), outcome: outcome, error: error,
            riskLevel: decision.riskLevel, recoveryClass: recovery, reclassified: reclassified,
            confirmationId: confirmationId, objects: preview.summary, journalEntryIds: journalIds,
            restorable: restorable, restorableUntil: until, compensation: compensation)
        return try await receipts.append(draft)
    }
}
