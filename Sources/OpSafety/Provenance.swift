import OpCore

/// A value with where it came from. Outputs of steps carry this, and arguments that refer
/// to an output inherit it exactly.
public struct TaintedValue: Sendable, Hashable {
    public var value: JSONValue
    public var origins: [Origin]
    public var sources: [ObjectRef]

    public init(_ value: JSONValue, origins: [Origin], sources: [ObjectRef] = []) {
        self.value = value
        self.origins = Provenance.normalized(origins)
        self.sources = sources
    }

    public var isUntrusted: Bool { origins.isEmpty || origins.contains { !$0.isTrusted } }
}

/// A reference from one step's argument to an earlier step's output, as the planner writes it:
/// `{"fromStep": "s2", "path": "items[0].path"}`.
public struct StepReference: Sendable, Hashable, Codable {
    public var fromStep: String
    public var path: String?

    public init(fromStep: String, path: String? = nil) {
        self.fromStep = fromStep
        self.path = path
    }
}

/// An argument as planned: either a literal the planner wrote, or a reference to an output.
public enum PlannedArgument: Sendable, Hashable {
    case literal(JSONValue)
    case reference(StepReference)

    /// Reads the planner's JSON form: an object with exactly `fromStep` (and optional `path`)
    /// is a reference; anything else is a literal.
    public init(json: JSONValue) {
        if case .object(let object) = json, case .string(let step)? = object["fromStep"],
           Set(object.keys).isSubset(of: ["fromStep", "path"]) {
            var path: String?
            if case .string(let p)? = object["path"] { path = p }
            self = .reference(StepReference(fromStep: step, path: path))
        } else {
            self = .literal(json)
        }
    }
}

/// Untrusted text the session has seen (step outputs, attached content). Literal control
/// arguments are matched against it as a backstop for planners that copy instead of refer.
public struct UntrustedText: Sendable, Hashable {
    public var text: String
    public var origin: Origin
    public var source: ObjectRef?

    public init(_ text: String, origin: Origin, source: ObjectRef? = nil) {
        self.text = text
        self.origin = origin
        self.source = source
    }
}

public enum Provenance {
    /// Literal strings shorter than this are not matched against untrusted text.
    public static let minimumMatchLength = 4

    static func normalized(_ origins: [Origin]) -> [Origin] {
        Origin.allCases.filter(origins.contains)
    }

    /// Untrusted texts that contain any string of `value` (case-insensitive, whitespace collapsed).
    public static func matches(_ value: JSONValue, in texts: [UntrustedText]) -> [UntrustedText] {
        let needles = value.allStrings.map(fold).filter { $0.count >= minimumMatchLength }
        guard !needles.isEmpty else { return [] }
        return texts.filter { text in
            let hay = fold(text.text)
            return needles.contains { containsAtBoundary(hay, $0) }
        }
    }

    /// True when `needle` occurs in `hay` not glued to a letter or digit on either side, so
    /// "c.txt" does not match inside "src.txt".
    static func containsAtBoundary(_ hay: String, _ needle: String) -> Bool {
        var start = hay.startIndex
        while let r = hay.range(of: needle, range: start..<hay.endIndex) {
            let before = r.lowerBound == hay.startIndex ? nil : hay[hay.index(before: r.lowerBound)]
            let after = r.upperBound == hay.endIndex ? nil : hay[r.upperBound]
            let glued: (Character?) -> Bool = { c in c.map { $0.isLetter || $0.isNumber } ?? false }
            if !glued(before) && !glued(after) { return true }
            start = hay.index(after: r.lowerBound)
        }
        return false
    }

    static func fold(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).joined(separator: " ")
    }
}
