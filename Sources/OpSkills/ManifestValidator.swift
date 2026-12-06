import Foundation
import OpCore

public enum ManifestIssue: Sendable, Hashable {
    case notJSON
    case unknownKey(path: String)
    case decodeFailed(String)
    case unsupportedManifestVersion(String)
    case malformedId(String)
    case malformedVersion(String)
    case tooFewExamples(intent: String)
    case duplicateIntent(String)
    case unknownTool(String)
    case malformedVersionRange(tool: String, range: String)
    case toolVersionOutOfRange(tool: String, version: String, range: String)
    case toolNotDeclared(step: String, tool: String)
    case missingPermission(tool: String, permission: Permission)
    case unusedPermission(Permission)
    case networkWithoutDomains
    case domainsWithoutNetworkPermission
    case editionNotSupported(tool: String, edition: Edition)
    case communitySkillUsesPrivilegedTool(String)
    case duplicateStep(String)
    case unknownArgument(step: String, argument: String)
    case missingRequiredArgument(step: String, argument: String)
    case invalidArgumentSource(step: String, argument: String)
    case unknownSlot(step: String, slot: String)
    case unknownOrLaterStep(step: String, reference: String)
    case stricterHandlingForUndeclaredTool(String)
}

public struct ManifestReport: Sendable {
    public var manifest: SkillManifest?
    public var issues: [ManifestIssue]
    public var isValid: Bool { manifest != nil && issues.isEmpty }
}

/// Validates a Skill manifest before install or update. Rejects anything that is
/// not purely declarative (unknown keys such as "script" are refused, not ignored),
/// anything malformed, and any Skill whose requested permissions do not match the
/// permissions of the tools it uses, in either direction.
public struct ManifestValidator: Sendable {
    public var registry: ToolRegistry

    public init(registry: ToolRegistry) {
        self.registry = registry
    }

    public func validate(_ data: Data) -> ManifestReport {
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return ManifestReport(manifest: nil, issues: [.notJSON])
        }
        var issues = Self.unknownKeys(in: raw)
        let manifest: SkillManifest
        do {
            manifest = try JSONDecoder().decode(SkillManifest.self, from: data)
        } catch {
            issues.append(.decodeFailed(String(describing: error)))
            return ManifestReport(manifest: nil, issues: issues)
        }
        issues += check(manifest)
        return ManifestReport(manifest: issues.isEmpty ? manifest : nil, issues: issues)
    }

    public func check(_ m: SkillManifest) -> [ManifestIssue] {
        var issues: [ManifestIssue] = []
        if m.manifestVersion != OpSkills.manifestVersion { issues.append(.unsupportedManifestVersion(m.manifestVersion)) }
        if !Identifier.isDotted(m.id) { issues.append(.malformedId(m.id)) }
        if SemanticVersion(m.version) == nil { issues.append(.malformedVersion(m.version)) }

        // Tools the manifest declares must exist in the registry, in range, on every edition it targets.
        var declared: [String: ToolDefinition] = [:]
        for use in m.tools {
            guard let tool = registry[use.id] else { issues.append(.unknownTool(use.id)); continue }
            switch SemanticVersion.satisfies(tool.version, range: use.versionRange) {
            case nil: issues.append(.malformedVersionRange(tool: use.id, range: use.versionRange))
            case false?: issues.append(.toolVersionOutOfRange(tool: use.id, version: tool.version, range: use.versionRange))
            case true?: break
            }
            for edition in m.editions where !tool.editions.contains(edition) {
                issues.append(.editionNotSupported(tool: use.id, edition: edition))
            }
            if tool.isPrivileged && m.builtIn != true { issues.append(.communitySkillUsesPrivilegedTool(use.id)) }
            declared[use.id] = tool
        }

        // Permissions: exactly what the declared tools need. No more, no less.
        let requested = Set(m.permissions.requested)
        var needed = Set<Permission>()
        for tool in declared.values.sorted(by: { $0.id < $1.id }) {
            for permission in tool.permissions {
                needed.insert(permission)
                if !requested.contains(permission) { issues.append(.missingPermission(tool: tool.id, permission: permission)) }
            }
        }
        for permission in requested.subtracting(needed).sorted(by: { $0.rawValue < $1.rawValue }) {
            issues.append(.unusedPermission(permission))
        }
        let domains = m.permissions.networkDomains ?? []
        if requested.contains(.network) && domains.isEmpty { issues.append(.networkWithoutDomains) }
        if !domains.isEmpty && !requested.contains(.network) { issues.append(.domainsWithoutNetworkPermission) }

        for rule in m.stricterHandling ?? [] where declared[rule.tool] == nil {
            issues.append(.stricterHandlingForUndeclaredTool(rule.tool))
        }

        var intentIds = Set<String>()
        for intent in m.intents {
            if !intentIds.insert(intent.id).inserted { issues.append(.duplicateIntent(intent.id)) }
            if intent.examples.count < 3 { issues.append(.tooFewExamples(intent: intent.id)) }
            var earlier = Set<String>()
            for step in intent.plan {
                defer { earlier.insert(step.step) }
                if earlier.contains(step.step) { issues.append(.duplicateStep(step.step)) }
                if let each = step.forEach, intent.slots[each] == nil, !earlier.contains(each) {
                    issues.append(.unknownSlot(step: step.step, slot: each))
                }
                guard let tool = declared[step.tool] else {
                    issues.append(.toolNotDeclared(step: step.step, tool: step.tool))
                    continue
                }
                for (name, source) in step.arguments.sorted(by: { $0.key < $1.key }) {
                    if tool.argumentRoles[name] == nil { issues.append(.unknownArgument(step: step.step, argument: name)) }
                    let kinds = [source.slot != nil, source.literal != nil, source.fromStep != nil || source.output != nil]
                    let fromStepComplete = (source.fromStep == nil) == (source.output == nil)
                    if kinds.filter({ $0 }).count != 1 || !fromStepComplete {
                        issues.append(.invalidArgumentSource(step: step.step, argument: name))
                        continue
                    }
                    if let slot = source.slot, intent.slots[slot] == nil { issues.append(.unknownSlot(step: step.step, slot: slot)) }
                    if let ref = source.fromStep, !earlier.contains(ref) { issues.append(.unknownOrLaterStep(step: step.step, reference: ref)) }
                }
                for name in Self.requiredInputs(of: tool) where step.arguments[name] == nil {
                    issues.append(.missingRequiredArgument(step: step.step, argument: name))
                }
            }
        }
        return issues
    }

    static func requiredInputs(of tool: ToolDefinition) -> [String] {
        guard case .object(let schema) = tool.input, case .array(let names)? = schema["required"] else { return [] }
        var result: [String] = []
        for name in names {
            if case .string(let s) = name { result.append(s) }
        }
        return result.sorted()
    }

    // MARK: Strict key checking (Codable silently ignores unknown keys)

    private static let topKeys: Set<String> = ["$schema", "manifestVersion", "id", "version", "name", "description", "author", "license", "builtIn", "editions", "permissions", "tools", "stricterHandling", "intents"]
    private static let authorKeys: Set<String> = ["name", "url"]
    private static let permissionKeys: Set<String> = ["requested", "fileScope", "networkDomains", "rationale"]
    private static let toolUseKeys: Set<String> = ["id", "versionRange"]
    private static let stricterKeys: Set<String> = ["tool", "riskFloor"]
    private static let intentKeys: Set<String> = ["id", "examples", "deterministicPatterns", "slots", "plan"]
    private static let slotKeys: Set<String> = ["type", "options", "required", "description"]
    private static let stepKeys: Set<String> = ["step", "tool", "arguments", "forEach"]
    private static let sourceKeys: Set<String> = ["slot", "literal", "fromStep", "output"]

    static func unknownKeys(in raw: JSONValue) -> [ManifestIssue] {
        var issues: [ManifestIssue] = []
        func check(_ value: JSONValue?, _ allowed: Set<String>, _ path: String) {
            guard case .object(let object)? = value else { return }
            for key in object.keys.sorted() where !allowed.contains(key) {
                issues.append(.unknownKey(path: path.isEmpty ? key : "\(path).\(key)"))
            }
        }
        func each(_ value: JSONValue?, _ allowed: Set<String>, _ path: String, _ inner: ((JSONValue, String) -> Void)? = nil) {
            guard case .array(let items)? = value else { return }
            for (i, item) in items.enumerated() {
                check(item, allowed, "\(path)[\(i)]")
                inner?(item, "\(path)[\(i)]")
            }
        }
        guard case .object(let top) = raw else { return issues }
        check(raw, topKeys, "")
        check(top["author"], authorKeys, "author")
        check(top["permissions"], permissionKeys, "permissions")
        each(top["tools"], toolUseKeys, "tools")
        each(top["stricterHandling"], stricterKeys, "stricterHandling")
        each(top["intents"], intentKeys, "intents") { intent, path in
            guard case .object(let fields) = intent else { return }
            if case .object(let slots)? = fields["slots"] {
                for (name, slot) in slots.sorted(by: { $0.key < $1.key }) { check(slot, slotKeys, "\(path).slots.\(name)") }
            }
            each(fields["plan"], stepKeys, "\(path).plan") { step, stepPath in
                guard case .object(let stepFields) = step, case .object(let args)? = stepFields["arguments"] else { return }
                for (name, source) in args.sorted(by: { $0.key < $1.key }) { check(source, sourceKeys, "\(stepPath).arguments.\(name)") }
            }
        }
        return issues
    }
}

public enum OpSkills {
    public static let manifestVersion = "0"
}
