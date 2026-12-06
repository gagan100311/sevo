// Swift mirrors of the JSON Schema contracts in contracts/v0.
// The schemas are the source of truth; keep these types in step with them.

/// 0 read-only, 1 restorable low risk, 2 consequential or compensatable,
/// 3 destructive or irreversible, 4 privileged. Only the safety engine sets it.
public enum RiskLevel: Int, Sendable, Codable, Comparable, CaseIterable {
    case readOnly = 0
    case restorable = 1
    case consequential = 2
    case destructive = 3
    case privileged = 4

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum RecoveryClass: String, Sendable, Codable, CaseIterable {
    case restorable, compensatable, irreversible
}

public enum RecoveryMechanism: String, Sendable, Codable {
    case none, journalClone, journalCopy, trash, pathRecord, settingReadback, compensatingTool
}

/// Where a piece of context came from. Only `user` and `system` are trusted.
public enum Origin: String, Sendable, Codable, CaseIterable {
    case user, system, localFile, web, email, mcpClient, communitySkill, model

    public var isTrusted: Bool { self == .user || self == .system }
}

/// control = decides what is acted on or what runs next. payload = content written into an output.
public enum ArgumentRole: String, Sendable, Codable {
    case control, payload
}

public enum ToolEffect: String, Sendable, Codable {
    case read, create, modify, delete, send, system
}

public enum ToolCategory: String, Sendable, Codable {
    case documents, files, system, apps, calculator, clipboard, knowledge, productivity, diagnostics, media
}

public enum Edition: String, Sendable, Codable {
    case direct, appStore, windows
}

public enum Permission: String, Sendable, Codable {
    case fileRead, fileWrite, accessibility, eventPosting, automation, calendar, reminders
    case contacts, clipboard, screenCapture, microphone, network, privilegedHelper
}

public struct ToolRecovery: Sendable, Codable, Hashable {
    public var `class`: RecoveryClass
    public var mechanism: RecoveryMechanism
    public var compensatingTool: String?

    public init(class recoveryClass: RecoveryClass, mechanism: RecoveryMechanism, compensatingTool: String? = nil) {
        self.class = recoveryClass
        self.mechanism = mechanism
        self.compensatingTool = compensatingTool
    }
}

/// A typed native tool (contracts/v0/tool.schema.json). Tools state facts about
/// themselves; they never state their own risk level.
public struct ToolDefinition: Sendable, Codable, Hashable {
    public var contractVersion: String
    public var id: String
    public var version: String
    public var title: String
    public var description: String?
    public var category: ToolCategory
    public var effect: ToolEffect
    public var destructive: Bool
    public var privileged: Bool?
    public var recovery: ToolRecovery
    public var riskFloor: RiskLevel?
    public var input: JSONValue
    public var argumentRoles: [String: ArgumentRole]
    public var output: JSONValue?
    public var supportsDryRun: Bool
    public var editions: [Edition]
    public var permissions: [Permission]

    public init(
        id: String,
        version: String = "0.1.0",
        title: String,
        category: ToolCategory,
        effect: ToolEffect,
        destructive: Bool,
        privileged: Bool? = nil,
        recovery: ToolRecovery,
        riskFloor: RiskLevel? = nil,
        input: JSONValue = .object(["type": .string("object"), "properties": .object([:])]),
        argumentRoles: [String: ArgumentRole],
        supportsDryRun: Bool = true,
        editions: [Edition] = [.direct],
        permissions: [Permission] = []
    ) {
        self.contractVersion = "0"
        self.id = id
        self.version = version
        self.title = title
        self.description = nil
        self.category = category
        self.effect = effect
        self.destructive = destructive
        self.privileged = privileged
        self.recovery = recovery
        self.riskFloor = riskFloor
        self.input = input
        self.argumentRoles = argumentRoles
        self.output = nil
        self.supportsDryRun = supportsDryRun
        self.editions = editions
        self.permissions = permissions
    }

    public var isPrivileged: Bool { privileged ?? false }
}

public struct ObjectRef: Sendable, Codable, Hashable {
    public var kind: String
    public var id: String
    public var path: String?
    public var label: String?

    public init(kind: String, id: String, path: String? = nil, label: String? = nil) {
        self.kind = kind
        self.id = id
        self.path = path
        self.label = label
    }
}

public struct ArgumentValue: Sendable, Codable, Hashable {
    public var value: JSONValue
    public var origins: [Origin]
    public var sourceRefs: [ObjectRef]?

    public init(_ value: JSONValue, origins: [Origin], sourceRefs: [ObjectRef]? = nil) {
        self.value = value
        self.origins = origins
        self.sourceRefs = sourceRefs
    }

    /// Mixed origins count as untrusted if any contributor is untrusted.
    public var isUntrusted: Bool { origins.isEmpty || origins.contains { !$0.isTrusted } }
}

/// One step of a plan as the planner proposes it (contracts/v0/plan-step.schema.json).
public struct PlanStep: Sendable, Codable, Hashable {
    public var stepId: String
    public var taskId: String
    public var tool: String
    public var toolVersion: String
    public var arguments: [String: ArgumentValue]
    public var addedBy: [Origin]
    public var addedAfterPlanFixed: Bool?
    public var dependsOn: [String]

    public init(
        stepId: String,
        taskId: String,
        tool: String,
        toolVersion: String = "0.1.0",
        arguments: [String: ArgumentValue],
        addedBy: [Origin] = [.user],
        addedAfterPlanFixed: Bool? = nil,
        dependsOn: [String] = []
    ) {
        self.stepId = stepId
        self.taskId = taskId
        self.tool = tool
        self.toolVersion = toolVersion
        self.arguments = arguments
        self.addedBy = addedBy
        self.addedAfterPlanFixed = addedAfterPlanFixed
        self.dependsOn = dependsOn
    }
}
