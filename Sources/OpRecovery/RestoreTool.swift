import Foundation
import OpCore
import OpJournal
import OpSafety

/// `recovery.restore` (M7): applies a restore plan from the journal. It runs through
/// StepExecutor like every other tool, so a restore gets a receipt in the same chain, and the
/// executor captures the current state first, so a restore can itself be restored.
///
/// Arguments: `plan` (a `RestorePlan` as JSON) and `choices` (entry id -> `RestorePlan.Choice`).
/// Both come from the Recovery Centre, never from the planner model.
public struct RestoreTool: ExecutableTool {
    public static let id = "recovery.restore"

    let journal: Journal
    let fs: any JournalFileSystem
    let trash: (@Sendable (String) throws -> String)?

    /// `trash` moves a path to the Trash and returns where it went (Mac: the system Trash;
    /// Windows: Sevo's Trash folder). Without it, "move to Trash" falls back to keep current.
    public init(journal: Journal, fileSystem: any JournalFileSystem = LocalFileSystem(),
                trash: (@Sendable (String) throws -> String)? = nil) {
        self.journal = journal
        self.fs = fileSystem
        self.trash = trash
    }

    public static let definition = ToolDefinition(
        id: id, title: "Restore", category: .files, effect: .modify, destructive: false,
        recovery: ToolRecovery(class: .restorable, mechanism: .journalCopy),
        input: .object([
            "type": .string("object"), "required": .array([.string("plan")]),
            "properties": .object([
                "plan": .object(["type": .string("object")]),
                "choices": .object(["type": .string("object"), "additionalProperties": .object(["type": .string("string")])]),
            ]),
            "additionalProperties": .bool(false),
        ]),
        argumentRoles: ["plan": .control, "choices": .control],
        supportsDryRun: true, editions: [.direct, .appStore, .windows], permissions: [.fileWrite])

    public var definition: ToolDefinition { Self.definition }

    /// Builds the arguments for a plan and the user's choices.
    public static func arguments(plan: RestorePlan, choices: [String: RestorePlan.Choice]) throws -> [String: JSONValue] {
        ["plan": try CanonicalJSON.value(of: plan),
         "choices": .object(choices.mapValues { .string($0.rawValue) })]
    }

    static func decode(_ args: [String: JSONValue]) throws -> (RestorePlan, [String: RestorePlan.Choice]) {
        guard let planValue = args["plan"] else { throw RecoveryError.badArguments("plan") }
        let plan = try JSONDecoder().decode(RestorePlan.self, from: Data(try CanonicalJSON.string(planValue).utf8))
        var choices: [String: RestorePlan.Choice] = [:]
        if case .object(let raw)? = args["choices"] {
            for (key, value) in raw {
                guard case .string(let s) = value, let choice = RestorePlan.Choice(rawValue: s) else {
                    throw RecoveryError.badArguments("choices")
                }
                choices[key] = choice
            }
        }
        return (plan, choices)
    }

    /// What each item will do, in order, after the user's choices.
    static func effective(_ plan: RestorePlan, _ choices: [String: RestorePlan.Choice]) -> [(RestorePlan.Item, RestorePlan.Choice?)] {
        plan.items.map { item in
            if item.status == .ready { return (item, nil) }
            let choice = choices[item.entryId] ?? item.choices.first ?? .keepCurrent
            return (item, item.choices.contains(choice) ? choice : .keepCurrent)
        }
    }

    public func preview(_ args: [String: JSONValue]) throws -> PreviewDiff {
        let (plan, choices) = try Self.decode(args)
        var diff = PreviewDiff()
        for (item, choice) in Self.effective(plan, choices) {
            let ref = ObjectRef(kind: fs.isDirectory(item.currentPath ?? item.path) ? "folder" : "file", id: item.path,
                                path: item.path, label: (item.path as NSString).lastPathComponent)
            switch (item.action, choice) {
            case (_, .keepCurrent?): continue
            case (.putBack, nil): diff.changes.append(PreviewChange(.modify, ref, before: nil, after: "earlier version"))
            case (.moveBack, nil): diff.changes.append(PreviewChange(.move, ref, before: item.currentPath, after: item.path))
            case (.removeCreated, nil): diff.changes.append(PreviewChange(.delete, ref))
            case (.writeSetting, nil):
                diff.changes.append(PreviewChange(.setting, ObjectRef(kind: "setting", id: item.path, label: item.path)))
            case (_, .restoreAsCopy?): diff.changes.append(PreviewChange(.create, ref, before: nil, after: item.copyPath))
            case (_, .moveToTrash?): diff.changes.append(PreviewChange(.trash, ref))
            }
            for p in [item.path, item.currentPath, item.copyPath].compactMap({ $0 }) {
                let f = fs.fingerprint(p)
                diff.fingerprints.append(FileFingerprint(path: p, exists: f.exists, size: f.size, modified: f.modified, inode: f.inode,
                                                         contentHash: FileFingerprint.contentHash(of: p, size: f.size, fs: fs)))
            }
        }
        return diff
    }

    /// The current state of everything the restore will change, so it can be put back.
    public func journalTargets(_ args: [String: JSONValue]) throws -> [JournalTarget] {
        let (plan, choices) = try Self.decode(args)
        var targets: [JournalTarget] = []
        for (item, choice) in Self.effective(plan, choices) {
            switch (item.action, choice) {
            case (_, .keepCurrent?), (.writeSetting, _): continue
            case (.putBack, nil): targets.append(.create(path: item.path))
            case (.removeCreated, nil): if fs.exists(item.path) { targets.append(.modify(path: item.path)) }
            case (.moveBack, nil): if let current = item.currentPath { targets.append(.move(from: current, to: item.path)) }
            case (_, .restoreAsCopy?): if let copy = item.copyPath { targets.append(.create(path: copy)) }
            case (_, .moveToTrash?): targets.append(.move(from: item.path, to: nil))
            }
        }
        return targets
    }

    public func run(_ args: [String: JSONValue], permit: ExecutionPermit) async throws -> ToolResult {
        let (plan, choices) = try Self.decode(args)
        let outcome = try await journal.restore(plan: plan, choices: choices, trash: trash)
        return ToolResult(output: try CanonicalJSON.value(of: outcome), origins: [.system],
                          moves: outcome.trashed.map { PathMove(from: $0.from, to: $0.to) })
    }
}

public enum RecoveryError: Error, Equatable, Sendable {
    case badArguments(String)
    case unknownTask(String)
    case noJournal
    /// The executor did not complete the restore step (denied, paused, needs a confirmation).
    case notRun(String)
}
