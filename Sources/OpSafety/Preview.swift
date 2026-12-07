import Foundation
import OpCore
import OpJournal

/// What a file looked like when a preview was made. Any difference at execution time
/// invalidates the confirmation (PRD: invalid if affected files change).
public struct FileFingerprint: Sendable, Codable, Hashable {
    public var path: String
    public var exists: Bool
    public var size: Int64?
    public var modified: Double?
    public var inode: UInt64?
    /// SHA-256 of the content, for files up to `FileFingerprint.contentHashLimit` bytes.
    /// Size, time and inode alone miss a same-size rewrite that lands in the same clock tick
    /// (Windows stamps files with a ~16 ms clock, Linux with a few ms) or that keeps its time.
    public var contentHash: String?

    /// Files up to this size are hashed when a preview is made and again before execution.
    public static let contentHashLimit: Int64 = 1 << 20

    public init(path: String, exists: Bool, size: Int64? = nil, modified: Double? = nil, inode: UInt64? = nil,
                contentHash: String? = nil) {
        self.path = path
        self.exists = exists
        self.size = size
        self.modified = modified
        self.inode = inode
        self.contentHash = contentHash
    }

    /// The content hash to record for `path`: regular files up to the limit, else nil.
    public static func contentHash(of path: String, size: Int64?, fs: any JournalFileSystem) -> String? {
        guard let size, size <= contentHashLimit, !fs.isDirectory(path) else { return nil }
        // A link's own size says nothing about what it points to; size and time cover it.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { return nil }
        return try? fs.checksum(path)
    }
}

/// One change a step would make.
public struct PreviewChange: Sendable, Codable, Hashable {
    public var change: ChangeKind
    public var object: ObjectRef
    public var before: String?
    public var after: String?

    public init(_ change: ChangeKind, _ object: ObjectRef, before: String? = nil, after: String? = nil) {
        self.change = change
        self.object = object
        self.before = before
        self.after = after
    }
}

/// The dry-run result of a step: every change it would make, the state of the files it
/// depends on, and the consequences shown to the user. The confirmation shows it and its
/// scope hash covers it.
public struct PreviewDiff: Sendable, Codable, Hashable {
    public var changes: [PreviewChange]
    public var fingerprints: [FileFingerprint]
    public var consequences: [String]

    public init(changes: [PreviewChange] = [], fingerprints: [FileFingerprint] = [], consequences: [String] = []) {
        self.changes = changes
        self.fingerprints = fingerprints
        self.consequences = consequences
    }

    public static let maxSamples = 10

    /// Grouped by change kind, with counts and up to 10 samples per group, in a stable order.
    public var summary: ObjectSummary {
        var groups: [ObjectSummary.Group] = []
        for kind in ChangeKind.allCases {
            let items = changes.filter { $0.change == kind }
            guard !items.isEmpty else { continue }
            let label = "\(Self.verb(kind)) \(items.count) \(items.count == 1 ? Self.noun(items[0].object.kind) : Self.noun(items[0].object.kind) + "s")"
            groups.append(.init(label: label, change: kind, count: items.count,
                                samples: Array(items.prefix(Self.maxSamples).map(\.object))))
        }
        return ObjectSummary(total: changes.count, groups: groups)
    }

    static func verb(_ kind: ChangeKind) -> String {
        switch kind {
        case .create: return "Create"
        case .modify: return "Change"
        case .rename: return "Rename"
        case .move: return "Move"
        case .trash: return "Move to Trash"
        case .delete: return "Delete permanently"
        case .send: return "Send"
        case .setting: return "Change setting:"
        case .other: return "Affect"
        }
    }

    static func noun(_ kind: String) -> String { kind.isEmpty ? "item" : kind }
}

public enum ScopeHash {
    struct Scope: Encodable {
        struct Step: Encodable {
            let stepId: String
            let tool: String
            let toolVersion: String
            let arguments: [String: JSONValue]
        }
        let steps: [Step]
        let changes: [PreviewChange]
        let fingerprints: [FileFingerprint]
    }

    /// SHA-256 over the canonical step arguments, the changes and the fingerprint of every
    /// affected object. Recomputed immediately before execution.
    public static func compute(steps: [PlanStep], preview: PreviewDiff) throws -> String {
        let scope = Scope(
            steps: steps.sorted { $0.stepId < $1.stepId }.map {
                Scope.Step(stepId: $0.stepId, tool: $0.tool, toolVersion: $0.toolVersion,
                           arguments: $0.arguments.mapValues(\.value))
            },
            changes: preview.changes,
            fingerprints: preview.fingerprints.sorted { $0.path < $1.path }
        )
        return SHA256.hex(try CanonicalJSON.string(scope))
    }
}
