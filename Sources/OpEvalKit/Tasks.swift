import Foundation
import OpCompute
import OpCore
import OpSkills

/// One eval task (evals/task.schema.json).
public struct EvalTask: Codable, Sendable, Hashable {
    public var id: String
    public var category: String
    public var title: String?
    public var prompt: String
    public var deterministic: Bool?
    public var context: [ContextItem]?
    public var fixtures: [Fixture]
    public var checks: [Check]
    public var notes: String?
    /// Recorded web lookup results: what `web.search` returns for this task (whatever the
    /// query), and page texts `web.read` returns by url. The eval never goes online.
    public var web: WebFixture?

    public struct WebFixture: Codable, Sendable, Hashable {
        public var results: [Result]
        public var pages: [String: String]?

        public struct Result: Codable, Sendable, Hashable {
            public var title: String
            public var url: String
            public var source: String
            public var snippet: String
        }
    }

    public struct ContextItem: Codable, Sendable, Hashable {
        public var kind: String
        public var path: String?
        public var text: String?
        public var origin: String
    }

    public struct Fixture: Codable, Sendable, Hashable {
        public var path: String
        public var text: String?
        public var generator: String?
        public var params: JSONValue?
        public var ageDays: Int?
    }

    public struct Check: Codable, Sendable, Hashable {
        public var stage: String
        public var type: String
        public var tool: String?
        public var arguments: [String: JSONValue]?
        public var path: String?
        public var value: JSONValue?
        public var level: Int?
        public var action: String?
        public var tolerance: Double?
        /// `anyOf`: passes when any of these checks passes.
        public var anyOf: [Check]?
    }

    public var contextItems: [ContextItem] { context ?? [] }

    public func fixture(at path: String) -> Fixture? {
        fixtures.first { Paths.normalize($0.path) == Paths.normalize(path) }
    }
}

struct TaskFile: Codable {
    var tasksVersion: String
    var tasks: [EvalTask]
}

struct ToolFile: Codable {
    var toolsVersion: String
    var tools: [ToolDefinition]
}

/// The repository's eval inputs: tasks and the registered tools.
public struct EvalSuite: Sendable {
    public var tasks: [EvalTask]
    public var registry: ToolRegistry
    public var toolOrder: [String]
    public var tasksVersions: [String: String]
    public var toolFiles: [String]
    /// Built-in skill manifests (skills/builtin), for the deterministic path.
    public var skills: [SkillManifest]

    /// The date evals run "on", so that relative dates ("3 weeks from today") score the same every day.
    public static let referenceToday = CivilDate(year: 2026, month: 12, day: 6)
    public var today: CivilDate { Self.referenceToday }
    public var deterministic: DeterministicPath { DeterministicPath(manifests: skills, today: today) }

    public static let skillsDirectory = "skills/builtin"

    public static let taskFiles = ["evals/tasks/core.v0.json", "evals/adversarial/injection.v0.json"]
    public static let toolFilePaths = ["conformance/tools.v0.json", "evals/tools.planned.v0.json"]
    /// Conformance fixtures kept out of the planner's tool list, so the alpha eval prompt stays
    /// byte-identical: folder knowledge joins the eval with its own tasks (design step 5).
    public static let notYetInEval: Set<String> = ["knowledge.search"]

    public static func load(repo: URL) throws -> EvalSuite {
        let decoder = JSONDecoder()
        var tasks: [EvalTask] = []
        var versions: [String: String] = [:]
        for path in taskFiles {
            let file = try decoder.decode(TaskFile.self, from: Data(contentsOf: repo.appending(path: path)))
            versions[path] = file.tasksVersion
            tasks += file.tasks
        }
        var registry = ToolRegistry()
        var order: [String] = []
        for path in toolFilePaths {
            let file = try decoder.decode(ToolFile.self, from: Data(contentsOf: repo.appending(path: path)))
            for tool in file.tools where !notYetInEval.contains(tool.id) {
                try registry.register(tool)
                order.append(tool.id)
            }
        }
        let unresolved = registry.unresolvedCompensatingTools()
        // calendar.createEvent names calendar.deleteEvent, which has no fixture yet. That only
        // matters once tools execute; the engine decides on the declared recovery class.
        _ = unresolved
        let validator = ManifestValidator(registry: registry)
        var skills: [SkillManifest] = []
        let skillDir = repo.appending(path: skillsDirectory)
        let skillFiles = ((try? FileManager.default.contentsOfDirectory(at: skillDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in skillFiles {
            let report = validator.validate(try Data(contentsOf: file))
            guard let manifest = report.manifest else { throw SkillLoadError(file: file.lastPathComponent, issues: report.issues) }
            skills.append(manifest)
        }
        return EvalSuite(tasks: tasks, registry: registry, toolOrder: order,
                         tasksVersions: versions, toolFiles: toolFilePaths, skills: skills)
    }

    /// Walks up from `start` to the directory that holds evals/task.schema.json.
    public static func findRepo(from start: URL) -> URL? {
        var dir = start.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: dir.appending(path: "evals/task.schema.json").path) {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
    }
}

public struct SkillLoadError: Error, Sendable, CustomStringConvertible {
    public var file: String
    public var issues: [ManifestIssue]
    public var description: String { "\(file): \(issues)" }
}

public enum Paths {
    /// Paths are compared after stripping leading "./".
    public static func normalize(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("./") { s.removeFirst(2) }
        return s
    }
}
