import OpCore

/// Why a tool definition was refused.
public enum ToolDefinitionIssue: Sendable, Hashable, CustomStringConvertible {
    case unsupportedContractVersion(String)
    case malformedId(String)
    case malformedVersion(String)
    case duplicate(String)
    case inputNotObject
    case argumentRolesMismatch(missing: [String], extra: [String])
    case readToolCannotBeDestructive
    case readToolMustUseNoMechanism
    case restorableNeedsCaptureMechanism(RecoveryMechanism)
    case compensatableNeedsCompensatingTool
    case irreversibleMustUseNoMechanism
    case privilegedNeedsHelperPermission
    case noEditions

    public var description: String {
        switch self {
        case .unsupportedContractVersion(let v): "unsupported contract version \(v)"
        case .malformedId(let id): "malformed tool id \(id)"
        case .malformedVersion(let v): "malformed version \(v)"
        case .duplicate(let id): "tool \(id) is already registered"
        case .inputNotObject: "input must be a JSON Schema of type object with properties"
        case .argumentRolesMismatch(let missing, let extra): "argumentRoles mismatch; missing \(missing), extra \(extra)"
        case .readToolCannotBeDestructive: "a read tool cannot be destructive"
        case .readToolMustUseNoMechanism: "a read tool declares recovery restorable with mechanism none"
        case .restorableNeedsCaptureMechanism(let m): "restorable tools need a capture mechanism, not \(m.rawValue)"
        case .compensatableNeedsCompensatingTool: "compensatable tools must name a compensating tool"
        case .irreversibleMustUseNoMechanism: "irreversible tools use mechanism none"
        case .privilegedNeedsHelperPermission: "privileged tools must request privilegedHelper"
        case .noEditions: "a tool must list at least one edition"
        }
    }
}

public struct ToolRegistrationError: Error, Sendable, Hashable {
    public var toolId: String
    public var issues: [ToolDefinitionIssue]
}

/// The set of typed tools the engine may execute. Registration enforces the
/// cross-field rules of contracts/v0/tool.schema.json, so a tool cannot claim a
/// recovery class its mechanism cannot back.
public struct ToolRegistry: Sendable {
    public private(set) var tools: [String: ToolDefinition] = [:]

    public init() {}

    public init(_ definitions: [ToolDefinition]) throws {
        for definition in definitions { try register(definition) }
    }

    public subscript(id: String) -> ToolDefinition? { tools[id] }

    public mutating func register(_ tool: ToolDefinition) throws {
        var issues = Self.check(tool)
        if tools[tool.id] != nil { issues.append(.duplicate(tool.id)) }
        guard issues.isEmpty else { throw ToolRegistrationError(toolId: tool.id, issues: issues) }
        tools[tool.id] = tool
    }

    /// Cross-checks that compensating tools exist. Call after registering everything.
    public func unresolvedCompensatingTools() -> [String: String] {
        var missing: [String: String] = [:]
        for tool in tools.values {
            if let comp = tool.recovery.compensatingTool, tools[comp] == nil { missing[tool.id] = comp }
        }
        return missing
    }

    public static func check(_ tool: ToolDefinition) -> [ToolDefinitionIssue] {
        var issues: [ToolDefinitionIssue] = []
        if tool.contractVersion != "0" { issues.append(.unsupportedContractVersion(tool.contractVersion)) }
        if !Identifier.isDotted(tool.id) { issues.append(.malformedId(tool.id)) }
        if SemanticVersion(tool.version) == nil { issues.append(.malformedVersion(tool.version)) }
        if tool.editions.isEmpty { issues.append(.noEditions) }

        if case .object(let schema) = tool.input, schema["type"] == .string("object"),
           case .object(let properties)? = schema["properties"] {
            let declared = Set(properties.keys), roles = Set(tool.argumentRoles.keys)
            if declared != roles {
                issues.append(.argumentRolesMismatch(missing: declared.subtracting(roles).sorted(),
                                                     extra: roles.subtracting(declared).sorted()))
            }
        } else {
            issues.append(.inputNotObject)
        }

        let recovery = tool.recovery
        if tool.effect == .read {
            if tool.destructive { issues.append(.readToolCannotBeDestructive) }
            if recovery.class != .restorable || recovery.mechanism != .none { issues.append(.readToolMustUseNoMechanism) }
        } else {
            switch recovery.class {
            case .restorable:
                if recovery.mechanism == .none || recovery.mechanism == .compensatingTool {
                    issues.append(.restorableNeedsCaptureMechanism(recovery.mechanism))
                }
            case .compensatable:
                if recovery.mechanism != .compensatingTool || recovery.compensatingTool == nil {
                    issues.append(.compensatableNeedsCompensatingTool)
                }
            case .irreversible:
                if recovery.mechanism != .none { issues.append(.irreversibleMustUseNoMechanism) }
            }
        }
        if tool.isPrivileged && !tool.permissions.contains(.privilegedHelper) {
            issues.append(.privilegedNeedsHelperPermission)
        }
        return issues
    }
}

enum Identifier {
    /// Lower camel segments joined by dots, at least two segments, at most 128 characters.
    static func isDotted(_ text: String) -> Bool {
        guard text.count <= 128 else { return false }
        let segments = text.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy(isCamel)
    }

    static func isCamel<S: StringProtocol>(_ segment: S) -> Bool {
        guard let first = segment.first, first.isASCII, first.isLowercase else { return false }
        return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
