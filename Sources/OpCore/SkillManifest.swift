// Swift mirror of contracts/v0/skill-manifest.schema.json.

public struct SkillManifest: Sendable, Codable, Hashable {
    public struct Author: Sendable, Codable, Hashable {
        public var name: String
        public var url: String?
    }

    public struct Permissions: Sendable, Codable, Hashable {
        public enum FileScope: String, Sendable, Codable { case none, userSelectedOnly, grantedRoots }
        public var requested: [Permission]
        public var fileScope: FileScope?
        public var networkDomains: [String]?
        public var rationale: String?
    }

    public struct ToolUse: Sendable, Codable, Hashable {
        public var id: String
        public var versionRange: String
    }

    public struct StricterHandling: Sendable, Codable, Hashable {
        public var tool: String
        public var riskFloor: RiskLevel
    }

    public struct Slot: Sendable, Codable, Hashable {
        public var type: String
        public var options: [String]?
        public var required: Bool?
        public var description: String?
    }

    /// Exactly one source per argument.
    public struct ArgumentSource: Sendable, Codable, Hashable {
        public var slot: String?
        public var literal: JSONValue?
        public var fromStep: String?
        public var output: String?
    }

    public struct PlanTemplateStep: Sendable, Codable, Hashable {
        public var step: String
        public var tool: String
        public var arguments: [String: ArgumentSource]
        public var forEach: String?
    }

    public struct Intent: Sendable, Codable, Hashable {
        public var id: String
        public var examples: [String]
        public var deterministicPatterns: [String]?
        public var slots: [String: Slot]
        public var plan: [PlanTemplateStep]
    }

    public var manifestVersion: String
    public var id: String
    public var version: String
    public var name: String
    public var description: String
    public var author: Author
    public var license: String
    public var builtIn: Bool?
    public var editions: [Edition]
    public var permissions: Permissions
    public var tools: [ToolUse]
    public var stricterHandling: [StricterHandling]?
    public var intents: [Intent]
}
