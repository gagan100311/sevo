import Foundation
import OpCore

public enum ConfirmationError: Error, Equatable, Sendable {
    case levelTooLow(RiskLevel)
    case unknown(String)
    case notPending(ConfirmationState)
    case expired
    case gestureNotAllowed(required: ConfirmationGesture, given: ResolvedBy)
    case adminAuthenticationRequired
    case notEligibleForAlwaysAllow
}

/// The answer to "may this step run now under this confirmation?".
public enum Authorization: Equatable, Sendable {
    case granted(ConfirmationRecord)
    case denied(DenialReason)

    public enum DenialReason: Equatable, Sendable {
        case unknown, notApproved(ConfirmationState), expired, scopeChanged, alreadyUsed, wrongSteps
    }
}

/// Issues and checks confirmations (PRD 6.4): specific (bound to the step ids and a scope
/// hash), expiring (120 s), single use, invalid when the scope or any affected file changes,
/// and resolved only by the gesture the risk level allows. Voice can confirm Level 2 only.
///
/// It also issues per-action disclosure ids for network requests carrying personal content:
/// a disclosure is a Level 2 confirmation whose scope is the destination and payload summary.
public actor ConfirmationManager {
    public static let defaultLifetime: TimeInterval = 120

    private let now: @Sendable () -> Date
    private let lifetime: TimeInterval
    private let makeId: @Sendable () -> String
    private var records: [String: ConfirmationRecord] = [:]
    private var used: Set<String> = []
    private var disclosures: [String: String] = [:] // confirmationId -> host
    private var active: [String: String] = [:] // confirmationId -> host, while its step runs

    public init(lifetime: TimeInterval = ConfirmationManager.defaultLifetime,
                now: @escaping @Sendable () -> Date = { Date() },
                makeId: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.lifetime = min(lifetime, Self.defaultLifetime)
        self.now = now
        self.makeId = makeId
    }

    /// Creates a pending confirmation for steps the engine decided need one.
    public func issue(taskId: String, steps: [PlanStep], decision: EngineDecision, preview: PreviewDiff) throws -> ConfirmationRecord {
        guard decision.riskLevel >= .consequential else { throw ConfirmationError.levelTooLow(decision.riskLevel) }
        let issued = now()
        let untrusted = Self.untrustedSources(steps: steps)
        var consequences = preview.consequences
        if consequences.isEmpty { consequences = preview.summary.groups.map(\.label) }
        if consequences.isEmpty { consequences = ["Run \(steps.map(\.tool).joined(separator: ", "))"] }
        if decision.recoveryClass == .irreversible { consequences.append(Voice.irreversibleNotice) }
        let record = ConfirmationRecord(
            confirmationId: makeId(), taskId: taskId, stepIds: steps.map(\.stepId), riskLevel: decision.riskLevel,
            issuedAt: Timestamp.string(issued), expiresAt: Timestamp.string(issued.addingTimeInterval(lifetime)),
            scopeHash: try ScopeHash.compute(steps: steps, preview: preview), objects: preview.summary,
            consequences: consequences, recoveryClass: decision.recoveryClass,
            untrustedSources: untrusted.isEmpty ? nil : untrusted,
            requiredGesture: ConfirmationGesture.required(for: decision.riskLevel)
        )
        records[record.confirmationId] = record
        return record
    }

    public func record(_ id: String) -> ConfirmationRecord? {
        refreshExpiry(id)
        return records[id]
    }

    /// The user approved. The gesture must be allowed for the level.
    @discardableResult
    public func approve(_ id: String, by gesture: ResolvedBy, adminAuthenticated: Bool = false) throws -> ConfirmationRecord {
        refreshExpiry(id)
        guard var record = records[id] else { throw ConfirmationError.unknown(id) }
        if record.state == .expired { throw ConfirmationError.expired }
        guard record.state == .pending else { throw ConfirmationError.notPending(record.state) }
        switch record.requiredGesture {
        case .voiceOrScreen:
            guard [.click, .keypress, .voice].contains(gesture) else {
                throw ConfirmationError.gestureNotAllowed(required: record.requiredGesture, given: gesture)
            }
        case .onScreen, .onScreenWithAdminAuth:
            guard gesture == .click || gesture == .keypress else {
                throw ConfirmationError.gestureNotAllowed(required: record.requiredGesture, given: gesture)
            }
            if record.requiredGesture == .onScreenWithAdminAuth && !adminAuthenticated {
                throw ConfirmationError.adminAuthenticationRequired
            }
        }
        record.state = .approved
        record.resolvedAt = Timestamp.string(now())
        record.resolvedBy = gesture
        records[id] = record
        return record
    }

    @discardableResult
    public func decline(_ id: String, by gesture: ResolvedBy) throws -> ConfirmationRecord {
        refreshExpiry(id)
        guard var record = records[id] else { throw ConfirmationError.unknown(id) }
        guard record.state == .pending || record.state == .approved else { throw ConfirmationError.notPending(record.state) }
        record.state = .declined
        record.resolvedAt = Timestamp.string(now())
        record.resolvedBy = gesture
        records[id] = record
        return record
    }

    /// Called immediately before execution, with the scope hash recomputed from a fresh
    /// preview. Grants once; a granted confirmation cannot be replayed.
    public func authorize(_ id: String, stepIds: [String], scopeHash: String) -> Authorization {
        refreshExpiry(id)
        guard var record = records[id] else { return .denied(.unknown) }
        if used.contains(id) { return .denied(.alreadyUsed) }
        if record.state == .expired { return .denied(.expired) }
        guard record.state == .approved else { return .denied(.notApproved(record.state)) }
        guard Set(stepIds).isSubset(of: Set(record.stepIds)) else { return .denied(.wrongSteps) }
        guard record.scopeHash == scopeHash else {
            record.state = .invalidated
            record.invalidationReason = .scopeChanged
            record.resolvedBy = .engine
            records[id] = record
            return .denied(.scopeChanged)
        }
        used.insert(id)
        return .granted(record)
    }

    /// Invalidates every open confirmation of a task, for example when its plan changes.
    public func invalidate(taskId: String, reason: InvalidationReason) {
        for (id, var record) in records where record.taskId == taskId && (record.state == .pending || record.state == .approved) && !used.contains(id) {
            record.state = .invalidated
            record.invalidationReason = reason
            record.resolvedAt = Timestamp.string(now())
            record.resolvedBy = .engine
            records[id] = record
        }
    }

    // MARK: Disclosures

    /// A pending Level 2 confirmation to send personal content to `host`.
    public func requestDisclosure(taskId: String, stepId: String, host: String, payloadSummary: String) throws -> ConfirmationRecord {
        let issued = now()
        let preview = PreviewDiff(changes: [PreviewChange(.send, ObjectRef(kind: "host", id: host, label: payloadSummary))],
                                  consequences: ["Send \(payloadSummary) to \(host)"])
        let step = PlanStep(stepId: stepId, taskId: taskId, tool: "network.disclose",
                            arguments: ["host": ArgumentValue(.string(host), origins: [.system]),
                                        "payload": ArgumentValue(.string(payloadSummary), origins: [.system])])
        let record = ConfirmationRecord(
            confirmationId: makeId(), taskId: taskId, stepIds: [stepId], riskLevel: .consequential,
            issuedAt: Timestamp.string(issued), expiresAt: Timestamp.string(issued.addingTimeInterval(lifetime)),
            scopeHash: try ScopeHash.compute(steps: [step], preview: preview), objects: preview.summary,
            consequences: preview.consequences, recoveryClass: .irreversible,
            requiredGesture: .voiceOrScreen
        )
        records[record.confirmationId] = record
        disclosures[record.confirmationId] = host.lowercased()
        return record
    }

    /// True when `id` is an approved, unexpired disclosure for `host`. Used by the network gate.
    public func isApprovedDisclosure(_ id: String, host: String) -> Bool {
        refreshExpiry(id)
        if let running = active[id] { return running == host.lowercased() }
        guard let expected = disclosures[id], expected == host.lowercased(), let record = records[id] else { return false }
        return record.state == .approved
    }

    /// The executor used confirmation `id` (which named this disclosure) to run its step: the gate
    /// may let the step's requests to `host` carry personal content until `endDisclosure`.
    public func beginDisclosure(_ id: String, host: String) {
        guard used.contains(id) else { return }
        active[id] = host.lowercased()
    }

    public func endDisclosure(_ id: String) { active.removeValue(forKey: id) }

    // MARK: Helpers

    private func refreshExpiry(_ id: String) {
        guard var record = records[id], record.state == .pending || record.state == .approved, !used.contains(id),
              let expires = Timestamp.date(record.expiresAt), now() > expires else { return }
        record.state = .expired
        record.invalidationReason = .expired
        record.resolvedBy = .timeout
        record.resolvedAt = Timestamp.string(now())
        records[id] = record
    }

    static func untrustedSources(steps: [PlanStep]) -> [ObjectRef] {
        var refs: [ObjectRef] = []
        for step in steps {
            for name in step.arguments.keys.sorted() {
                for ref in step.arguments[name]?.sourceRefs ?? [] where !refs.contains(ref) { refs.append(ref) }
            }
        }
        return refs
    }
}

/// "Always allow" is limited to Level 1 restorable categories (PRD 6.4). Higher levels can
/// never be added, so a standing permission can never skip a Level 2+ confirmation.
public struct AlwaysAllowList: Sendable, Codable, Hashable {
    public private(set) var toolIds: Set<String> = []

    public init() {}

    public static func isEligible(_ tool: ToolDefinition, decision: EngineDecision) -> Bool {
        decision.riskLevel <= .restorable && decision.recoveryClass == .restorable && tool.recovery.class == .restorable
            && !tool.destructive && !tool.isPrivileged && tool.effect != .send
    }

    public mutating func allow(_ tool: ToolDefinition, decision: EngineDecision) throws {
        guard Self.isEligible(tool, decision: decision) else { throw ConfirmationError.notEligibleForAlwaysAllow }
        toolIds.insert(tool.id)
    }

    public func covers(_ tool: ToolDefinition, decision: EngineDecision) -> Bool {
        toolIds.contains(tool.id) && Self.isEligible(tool, decision: decision)
    }
}
