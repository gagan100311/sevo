import Foundation

// Swift mirrors of contracts/v0 confirmation.schema.json, action-receipt.schema.json and the
// shared objectSummary, used by the M5 safety engine, the journal and the store.

public enum ChangeKind: String, Sendable, Codable, CaseIterable {
    case create, modify, rename, move, trash, delete, send, setting, other
}

/// Grouped view of affected objects, with counts and samples (common.schema.json#/$defs/objectSummary).
public struct ObjectSummary: Sendable, Codable, Hashable {
    public struct Group: Sendable, Codable, Hashable {
        public var label: String
        public var change: ChangeKind?
        public var count: Int
        public var samples: [ObjectRef]

        public init(label: String, change: ChangeKind?, count: Int, samples: [ObjectRef]) {
            self.label = label
            self.change = change
            self.count = count
            self.samples = samples
        }
    }
    public var total: Int
    public var groups: [Group]

    public init(total: Int, groups: [Group]) {
        self.total = total
        self.groups = groups
    }

    public static let empty = ObjectSummary(total: 0, groups: [])
}

public enum ConfirmationGesture: String, Sendable, Codable {
    /// Voice, click or keypress. Allowed only at Level 2.
    case voiceOrScreen
    /// A click or keypress on the preview itself.
    case onScreen
    /// On-screen gesture plus administrator authentication (Level 4, through the privileged helper).
    case onScreenWithAdminAuth

    /// The gesture the PRD requires for a level. Levels below 2 never need a confirmation.
    public static func required(for level: RiskLevel) -> ConfirmationGesture {
        switch level {
        case .readOnly, .restorable, .consequential: return .voiceOrScreen
        case .destructive: return .onScreen
        case .privileged: return .onScreenWithAdminAuth
        }
    }
}

public enum ConfirmationState: String, Sendable, Codable {
    case pending, approved, declined, expired, invalidated
}

public enum InvalidationReason: String, Sendable, Codable {
    case scopeChanged, objectsChanged, expired, planChanged, engineRestarted
}

public enum ResolvedBy: String, Sendable, Codable {
    case click, keypress, voice, timeout, engine
}

/// A specific, expiring request for approval of Level 2+ steps.
public struct ConfirmationRecord: Sendable, Codable, Hashable {
    public var confirmationId: String
    public var taskId: String
    public var stepIds: [String]
    public var riskLevel: RiskLevel
    public var issuedAt: String
    public var expiresAt: String
    public var scopeHash: String
    public var objects: ObjectSummary
    public var consequences: [String]
    public var recoveryClass: RecoveryClass
    public var untrustedSources: [ObjectRef]?
    public var requiredGesture: ConfirmationGesture
    public var state: ConfirmationState
    public var invalidationReason: InvalidationReason?
    public var resolvedAt: String?
    public var resolvedBy: ResolvedBy?

    public init(confirmationId: String, taskId: String, stepIds: [String], riskLevel: RiskLevel,
                issuedAt: String, expiresAt: String, scopeHash: String, objects: ObjectSummary,
                consequences: [String], recoveryClass: RecoveryClass, untrustedSources: [ObjectRef]? = nil,
                requiredGesture: ConfirmationGesture, state: ConfirmationState = .pending) {
        self.confirmationId = confirmationId
        self.taskId = taskId
        self.stepIds = stepIds
        self.riskLevel = riskLevel
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.scopeHash = scopeHash
        self.objects = objects
        self.consequences = consequences
        self.recoveryClass = recoveryClass
        self.untrustedSources = untrustedSources
        self.requiredGesture = requiredGesture
        self.state = state
    }
}

public enum ReceiptOutcome: String, Sendable, Codable {
    case succeeded, failed, partial, skippedDeclined, skippedExpired
}

public enum ReclassificationReason: String, Sendable, Codable {
    case journalUnavailable, lowDiskSpace, journalSizeCap, unsupportedVolume, permissionDenied
}

/// Where a receipt chain starts after its oldest receipts were removed by history retention (M7):
/// the sequence and hash of the last removed receipt. The first kept receipt links to it.
public struct ReceiptCheckpoint: Sendable, Codable, Hashable {
    public var sequence: Int
    public var hash: String
    public init(sequence: Int, hash: String) {
        self.sequence = sequence
        self.hash = hash
    }
}

/// Append-only record of one executed (or skipped) step. Receipts are hash-chained.
public struct ActionReceipt: Sendable, Codable, Hashable {
    public struct Reclassified: Sendable, Codable, Hashable {
        public var from: RecoveryClass
        public var reason: ReclassificationReason
        public init(from: RecoveryClass, reason: ReclassificationReason) {
            self.from = from
            self.reason = reason
        }
    }
    public struct Compensation: Sendable, Codable, Hashable {
        public var tool: String
        public var description: String
        public init(tool: String, description: String) {
            self.tool = tool
            self.description = description
        }
    }

    public var receiptId: String
    public var sequence: Int
    public var taskId: String
    public var stepId: String
    public var tool: String
    public var toolVersion: String
    public var startedAt: String
    public var finishedAt: String
    public var outcome: ReceiptOutcome
    public var error: String?
    public var riskLevel: RiskLevel
    public var recoveryClass: RecoveryClass
    public var reclassified: Reclassified?
    public var confirmationId: String?
    public var objects: ObjectSummary
    public var journalEntryIds: [String]
    /// Mutable status: set to false when journal retention removes the entries. Excluded from
    /// the hash so that update does not break the chain.
    public var restorable: Bool
    public var restorableUntil: String?
    public var compensation: Compensation?
    public var redacted: Bool?
    public var prevHash: String
    public var hash: String

    public init(receiptId: String, sequence: Int = 0, taskId: String, stepId: String, tool: String,
                toolVersion: String, startedAt: String, finishedAt: String, outcome: ReceiptOutcome,
                error: String? = nil, riskLevel: RiskLevel, recoveryClass: RecoveryClass,
                reclassified: Reclassified? = nil, confirmationId: String? = nil, objects: ObjectSummary,
                journalEntryIds: [String] = [], restorable: Bool, restorableUntil: String? = nil,
                compensation: Compensation? = nil, redacted: Bool? = nil, prevHash: String = "", hash: String = "") {
        self.receiptId = receiptId
        self.sequence = sequence
        self.taskId = taskId
        self.stepId = stepId
        self.tool = tool
        self.toolVersion = toolVersion
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.error = error
        self.riskLevel = riskLevel
        self.recoveryClass = recoveryClass
        self.reclassified = reclassified
        self.confirmationId = confirmationId
        self.objects = objects
        self.journalEntryIds = journalEntryIds
        self.restorable = restorable
        self.restorableUntil = restorableUntil
        self.compensation = compensation
        self.redacted = redacted
        self.prevHash = prevHash
        self.hash = hash
    }

    public static let genesisHash = String(repeating: "0", count: 64)

    /// SHA-256 of the canonical JSON of this receipt without `hash` and `restorable`.
    public func computeHash() throws -> String {
        guard case .object(var fields) = try CanonicalJSON.value(of: self) else {
            throw CanonicalJSON.Error.notAnObject
        }
        fields["hash"] = nil
        fields["restorable"] = nil
        return SHA256.hex(try CanonicalJSON.string(JSONValue.object(fields)))
    }
}

/// Where receipts are kept. The SQLite store implements it; tests use memory.
public protocol ReceiptSink: Sendable {
    func appendReceipt(_ receipt: ActionReceipt) async throws
    func lastReceipt() async throws -> ActionReceipt?
}

/// Sorted-key JSON without slash escaping, so that the same value hashes the same everywhere.
public enum CanonicalJSON {
    public enum Error: Swift.Error { case notAnObject, notUTF8 }

    public static func data<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func string<T: Encodable>(_ value: T) throws -> String {
        guard let text = String(data: try data(value), encoding: .utf8) else { throw Error.notUTF8 }
        return text
    }

    public static func value<T: Encodable>(of value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: try data(value))
    }
}

/// ISO 8601 timestamps with milliseconds, UTC, as the contracts use.
public enum Timestamp {
    public static func string(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    public static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }
}

extension JSONValue {
    /// Looks up a dotted path with optional indexes, such as `items[0].name`. Empty path is self.
    public func value(at path: String?) -> JSONValue? {
        guard let path, !path.isEmpty else { return self }
        var current: JSONValue? = self
        for raw in path.split(separator: ".", omittingEmptySubsequences: false) {
            var segment = Substring(raw)
            var indexes: [Int] = []
            while segment.hasSuffix("]"), let open = segment.lastIndex(of: "[") {
                guard let index = Int(segment[segment.index(after: open)..<segment.index(before: segment.endIndex)]) else { return nil }
                indexes.insert(index, at: 0)
                segment = segment[..<open]
            }
            if !segment.isEmpty {
                guard case .object(let object)? = current else { return nil }
                current = object[String(segment)]
            }
            for index in indexes {
                guard case .array(let list)? = current, list.indices.contains(index) else { return nil }
                current = list[index]
            }
        }
        return current
    }

    /// Every string inside this value, depth first.
    public var allStrings: [String] {
        switch self {
        case .string(let s): return [s]
        case .array(let list): return list.flatMap(\.allStrings)
        case .object(let object): return object.keys.sorted().flatMap { object[$0]!.allStrings }
        default: return []
        }
    }
}
