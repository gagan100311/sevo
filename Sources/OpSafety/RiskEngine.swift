import OpCore

/// What the engine tells the executor to do with a step.
public enum EngineAction: String, Sendable, Codable {
    case runAutomatically, previewAndConfirm, confirmOnScreen, approveViaHelper, pauseForApproval, deny
}

public enum EscalationReason: String, Sendable, Codable {
    case untrustedControlArgument, untrustedAddedStep, journalUnavailable, lowDiskSpace, journalSizeCap
    case scopeChanged, riskFloor, destructiveIrreversible, unattendedAboveLevel1, permissionMissing
    case personalContentDisclosed
}

public struct Escalation: Sendable, Codable, Hashable {
    public var reason: EscalationReason
    public var argument: String?
    public var sources: [ObjectRef]?

    public init(_ reason: EscalationReason, argument: String? = nil, sources: [ObjectRef]? = nil) {
        self.reason = reason
        self.argument = argument
        self.sources = sources
    }
}

public struct EngineDecision: Sendable, Codable, Hashable {
    public var riskLevel: RiskLevel
    public var recoveryClass: RecoveryClass
    public var action: EngineAction
    public var escalations: [Escalation]
    public var rulesApplied: [String]
    public var denyReason: String?
}

/// Run-time facts the engine needs beyond the step itself.
public struct StepConditions: Sendable, Hashable {
    /// The journal could not capture prior state (unsupported volume, low disk, permission denied).
    public var journalCaptureFailed: Bool
    /// The step runs inside a scheduled workflow with no one watching.
    public var unattended: Bool
    /// A stricter floor requested by the Skill that planned this step. Can only raise the level.
    public var skillRiskFloor: RiskLevel?
    /// The step would send the user's content (file text, clipboard, selection, mail) off the
    /// device, such as a web search whose query was built from a file.
    public var disclosesPersonalContent: Bool

    public init(journalCaptureFailed: Bool = false, unattended: Bool = false, skillRiskFloor: RiskLevel? = nil,
                disclosesPersonalContent: Bool = false) {
        self.disclosesPersonalContent = disclosesPersonalContent
        self.journalCaptureFailed = journalCaptureFailed
        self.unattended = unattended
        self.skillRiskFloor = skillRiskFloor
    }
}

/// Derives a risk level and an action for one plan step, following
/// contracts/v0/risk-rules.v0.json. The final level is the maximum over every
/// matching rule, the tool's riskFloor and the Skill's floor. Nothing a tool,
/// Skill or model declares can lower it.
///
/// It covers rules R001 to R013 (R007 counts every argument of a network tool as control). Confirmation
/// expiry, scope hashing and the journal arrive in M5.
public struct RiskEngine: Sendable {
    public init() {}

    public func decide(step: PlanStep, tool: ToolDefinition, conditions: StepConditions = .init()) -> EngineDecision {
        guard step.tool == tool.id else {
            return deny(tool, "Step names tool \(step.tool) but was checked against \(tool.id)")
        }
        // Every argument must have a declared role, or the engine cannot track it.
        for name in step.arguments.keys where tool.argumentRoles[name] == nil {
            return deny(tool, "Argument \(name) has no declared role in \(tool.id)")
        }

        var level = RiskLevel.readOnly
        var recovery = tool.recovery.class
        var rules: [String] = []
        var escalations: [Escalation] = []

        func apply(_ rule: String, _ ruleLevel: RiskLevel, _ escalation: Escalation? = nil) {
            rules.append(rule)
            level = max(level, ruleLevel)
            if let escalation { escalations.append(escalation) }
        }

        let isChange = [.create, .modify, .delete, .system].contains(tool.effect)

        // Run-time reclassification comes first: it changes the recovery class the rules below see.
        if conditions.journalCaptureFailed && tool.effect != .read && recovery == .restorable {
            recovery = .irreversible
            apply("R009", .consequential, Escalation(.journalUnavailable))
            if tool.destructive {
                apply("R010", .destructive, Escalation(.destructiveIrreversible))
            }
        }

        // Sending personal content cannot be taken back: a per-action disclosure (PRD).
        if conditions.disclosesPersonalContent {
            recovery = .irreversible
            apply("R012", .consequential, Escalation(.personalContentDisclosed))
        }

        if tool.effect == .read { apply("R001", .readOnly) }
        if isChange && recovery == .restorable { apply("R002", .restorable) }
        // Owner rule: every destruction asks first, even when the journal can put it back.
        if tool.destructive && recovery == .restorable { apply("R013", .consequential) }
        if recovery == .compensatable { apply("R003", .consequential) }
        if tool.effect == .send { apply("R004", .consequential) }
        if recovery == .irreversible && !tool.destructive { apply("R005", .consequential) }
        if recovery == .irreversible && tool.destructive {
            apply("R006", .destructive, Escalation(.destructiveIrreversible))
        }

        let roles = Self.effectiveRoles(of: tool)
        for name in step.arguments.keys.sorted() {
            guard let argument = step.arguments[name], roles[name] == .control, argument.isUntrusted else { continue }
            apply("R007", .consequential, Escalation(.untrustedControlArgument, argument: name, sources: argument.sourceRefs))
        }

        // Searching Sevo's own index opens no file and changes nothing; its results are untrusted
        // like any read. Late file reads still ask (R008 kept by owner decision 2026-12-11).
        let indexSearch = tool.category == .knowledge && tool.effect == .read && tool.permissions == [.fileRead]
        if !indexSearch, step.addedBy.contains(where: { !$0.isTrusted }) || step.addedAfterPlanFixed == true {
            apply("R008", .consequential, Escalation(.untrustedAddedStep))
        }

        if tool.isPrivileged { apply("R011", .privileged) }

        for floor in [tool.riskFloor, conditions.skillRiskFloor].compactMap({ $0 }) where floor > level {
            level = floor
            rules.append("floor")
            escalations.append(Escalation(.riskFloor))
        }

        var action: EngineAction
        switch level {
        case .readOnly, .restorable: action = .runAutomatically
        case .consequential: action = .previewAndConfirm
        case .destructive: action = .confirmOnScreen
        case .privileged: action = .approveViaHelper
        }

        // Unattended runs perform only Level 0-1 restorable steps; everything else waits for a person.
        if conditions.unattended && (level > .restorable || (tool.effect != .read && recovery != .restorable)) {
            if action == .runAutomatically || action == .previewAndConfirm { action = .pauseForApproval }
            escalations.append(Escalation(.unattendedAboveLevel1))
        }

        return EngineDecision(
            riskLevel: level,
            recoveryClass: recovery,
            action: action,
            escalations: escalations,
            rulesApplied: rules,
            denyReason: nil
        )
    }

    /// The roles the engine applies. Every argument of a network tool counts as control: it is
    /// what leaves the device and decides what is fetched, so a tool cannot declare a query a
    /// payload to keep untrusted text out of it (R007). Declared roles can only be raised.
    public static func effectiveRoles(of tool: ToolDefinition) -> [String: ArgumentRole] {
        guard tool.permissions.contains(.network) else { return tool.argumentRoles }
        return tool.argumentRoles.mapValues { _ in .control }
    }

    private func deny(_ tool: ToolDefinition, _ reason: String) -> EngineDecision {
        EngineDecision(
            riskLevel: max(.consequential, tool.riskFloor ?? .readOnly),
            recoveryClass: tool.recovery.class,
            action: .deny,
            escalations: [],
            rulesApplied: [],
            denyReason: reason
        )
    }
}
