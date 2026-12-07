import OpCore

public enum PlanError: Error, Equatable, Sendable {
    case duplicateStep(String)
    case unknownStep(String)
    case referenceToUnknownStep(step: String, argument: String, reference: String)
    case referenceNotYetAvailable(step: String, argument: String, reference: String)
    case referencePathMissing(step: String, argument: String, path: String)
    case referenceToLaterStep(step: String, argument: String, reference: String)
}

/// The plan for one task, with real provenance.
///
/// The plan is *fixed* the moment the first untrusted output is recorded (PRD: plan before
/// reading untrusted data). Steps proposed after that are marked `addedAfterPlanFixed`, and the
/// risk engine escalates them (R008). Arguments that refer to an output carry that output's
/// origins exactly; literal arguments carry the origins of whoever planned the step, plus the
/// origins of any untrusted text they repeat (the backstop for copying instead of referring).
public struct PlanSession: Sendable {
    public struct Planned: Sendable, Hashable {
        public var stepId: String
        public var tool: String
        public var toolVersion: String
        public var arguments: [String: PlannedArgument]
        public var addedBy: [Origin]
        public var addedAfterPlanFixed: Bool
        public var order: Int
    }

    public let taskId: String
    public private(set) var isFixed = false
    public private(set) var planned: [String: Planned] = [:]
    public private(set) var outputs: [String: TaintedValue] = [:]
    public private(set) var untrustedTexts: [UntrustedText] = []
    private var nextOrder = 0

    public init(taskId: String) {
        self.taskId = taskId
    }

    /// Steps in the order they were proposed.
    public var orderedSteps: [Planned] { planned.values.sorted { $0.order < $1.order } }

    /// Adds a step. `addedBy` is who caused it: [.user] for the planner acting on the request.
    @discardableResult
    public mutating func propose(stepId: String, tool: String, toolVersion: String = "0.1.0",
                                 arguments: [String: PlannedArgument], addedBy: [Origin] = [.user]) throws -> Planned {
        guard planned[stepId] == nil else { throw PlanError.duplicateStep(stepId) }
        for (name, argument) in arguments {
            guard case .reference(let ref) = argument else { continue }
            guard let target = planned[ref.fromStep] else {
                throw PlanError.referenceToUnknownStep(step: stepId, argument: name, reference: ref.fromStep)
            }
            _ = target
        }
        let step = Planned(stepId: stepId, tool: tool, toolVersion: toolVersion, arguments: arguments,
                           addedBy: Provenance.normalized(addedBy), addedAfterPlanFixed: isFixed, order: nextOrder)
        nextOrder += 1
        planned[stepId] = step
        return step
    }

    /// Records content the user attached, or anything else read before planning, as untrusted text.
    /// Recording untrusted content fixes the plan.
    public mutating func noteUntrusted(_ text: UntrustedText) {
        guard !text.origin.isTrusted else { return }
        untrustedTexts.append(text)
        isFixed = true
    }

    /// Records a step's output. Untrusted output fixes the plan.
    public mutating func recordOutput(stepId: String, _ output: TaintedValue) throws {
        guard planned[stepId] != nil else { throw PlanError.unknownStep(stepId) }
        outputs[stepId] = output
        if output.isUntrusted {
            isFixed = true
            let origin = output.origins.first { !$0.isTrusted } ?? .model
            for s in output.value.allStrings where s.count >= Provenance.minimumMatchLength {
                untrustedTexts.append(UntrustedText(s, origin: origin, source: output.sources.first))
            }
        }
    }

    /// Origins whose content is the user's own (files, mail, connector data). Clipboard and
    /// selected text are attached as `localFile` until they get origins of their own.
    public static let personalOrigins: Set<Origin> = [.localFile, .email, .mcpClient]

    /// True when the task has read personal content, so anything the model writes from now on
    /// may repeat it.
    public var sawPersonalContent: Bool {
        untrustedTexts.contains { Self.personalOrigins.contains($0.origin) }
            || outputs.values.contains { !Self.personalOrigins.isDisjoint(with: $0.origins) }
    }

    /// True when an argument of `step` carries personal content: it refers to a file (or mail)
    /// output, or the model wrote it after the task read personal content. The user's own typed
    /// words, planned before anything was read, do not count.
    public func carriesPersonalContent(_ step: PlanStep) -> Bool {
        step.arguments.values.contains { argument in
            !Self.personalOrigins.isDisjoint(with: argument.origins)
                || (argument.origins.contains(.model) && sawPersonalContent)
        }
    }

    /// Fixes the plan explicitly (for example before handing untrusted content to the planner).
    public mutating func fix() { isFixed = true }

    /// Turns a planned step into the engine's `PlanStep`, with each argument's origins.
    public func resolve(_ stepId: String, roles: [String: ArgumentRole] = [:]) throws -> PlanStep {
        guard let step = planned[stepId] else { throw PlanError.unknownStep(stepId) }
        // Literals written by a step added after untrusted content was read are the model's.
        let literalOrigins: [Origin] = step.addedAfterPlanFixed ? Provenance.normalized(step.addedBy + [.model]) : step.addedBy
        var arguments: [String: ArgumentValue] = [:]
        for (name, argument) in step.arguments {
            switch argument {
            case .reference(let ref):
                guard let target = planned[ref.fromStep] else {
                    throw PlanError.referenceToUnknownStep(step: stepId, argument: name, reference: ref.fromStep)
                }
                guard target.order < step.order else {
                    throw PlanError.referenceToLaterStep(step: stepId, argument: name, reference: ref.fromStep)
                }
                guard let output = outputs[ref.fromStep] else {
                    throw PlanError.referenceNotYetAvailable(step: stepId, argument: name, reference: ref.fromStep)
                }
                guard let value = output.value.value(at: ref.path) else {
                    throw PlanError.referencePathMissing(step: stepId, argument: name, path: ref.path ?? "")
                }
                arguments[name] = ArgumentValue(value, origins: output.origins,
                                                sourceRefs: output.sources.isEmpty ? nil : output.sources)
            case .literal(let value):
                var origins = literalOrigins
                var sources: [ObjectRef] = []
                // Backstop: a control literal that repeats untrusted text takes that text's origin.
                if roles[name] != .payload {
                    for hit in Provenance.matches(value, in: untrustedTexts) {
                        origins.append(hit.origin)
                        if let s = hit.source, !sources.contains(s) { sources.append(s) }
                    }
                }
                arguments[name] = ArgumentValue(value, origins: Provenance.normalized(origins),
                                                sourceRefs: sources.isEmpty ? nil : sources)
            }
        }
        return PlanStep(stepId: step.stepId, taskId: taskId, tool: step.tool, toolVersion: step.toolVersion,
                        arguments: arguments, addedBy: step.addedBy,
                        addedAfterPlanFixed: step.addedAfterPlanFixed ? true : nil,
                        dependsOn: step.arguments.values.compactMap {
                            if case .reference(let r) = $0 { return r.fromStep } else { return nil }
                        }.sorted())
    }
}
