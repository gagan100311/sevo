import Foundation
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
            return needles.contains { isTaken($0, fromFolded: hay) }
        }
    }

    /// Runs of at least this many characters shared with untrusted text count as taken from it,
    /// however the value wraps them (quotes, delimiters, a sentence around them).
    public static let minimumSharedRun = 20

    /// True when `value` repeats untrusted `text`: it occurs in the text, or the value contains a
    /// long run of the text, or one of the value's distinctive tokens (a file name, path, address
    /// or link) occurs in the text. "scan1.pdf payroll.pdf titles" is taken from a page that names
    /// payroll.pdf, and "<<<Ten tips … id_rsa …>>>" from the page it wraps.
    public static func isTaken(_ value: String, from text: String) -> Bool {
        isTaken(fold(value), fromFolded: fold(text))
    }

    static func isTaken(_ needle: String, fromFolded hay: String) -> Bool {
        guard needle.count >= minimumMatchLength else { return false }
        if containsAtBoundary(hay, needle) { return true }
        if sharesRun(needle, hay, length: minimumSharedRun) { return true }
        return distinctiveTokens(needle).contains { $0 != needle && containsAtBoundary(hay, $0) }
    }

    /// True when `a` and `b` share a run of at least `length` characters.
    static func sharesRun(_ a: String, _ b: String, length: Int) -> Bool {
        let chars = Array(a.prefix(4_000))
        guard chars.count >= length, b.count >= length else { return false }
        var start = 0
        while start + length <= chars.count {
            if b.contains(String(chars[start..<(start + length)])) { return true }
            start += 1
        }
        return false
    }

    /// Characters that make a token name something: a file, a path, an address, a link.
    static let namingMarks: Set<Character> = [".", "/", "@", "~", "\\", ":"]

    /// Tokens of a value that name something (at least 4 characters, with a naming mark between
    /// letters or digits, such as "payroll.pdf", "~/.ssh/id_rsa" or "keys@evil.example").
    static func distinctiveTokens(_ s: String) -> [String] {
        let separators: Set<Character> = [" ", "\n", "\t", "\r", "\"", "'", "`", "<", ">", "(", ")", "[", "]", "{", "}", ",", ";", "|", "="]
        let edge = CharacterSet(charactersIn: ".:!?-")
        return s.split(whereSeparator: { separators.contains($0) }).compactMap { raw -> String? in
            let token = String(raw).trimmingCharacters(in: edge)
            guard token.count >= minimumMatchLength else { return nil }
            let chars = Array(token)
            for i in chars.indices where namingMarks.contains(chars[i]) {
                let before = chars[..<i].contains { $0.isLetter || $0.isNumber }
                let after = chars[(i + 1)...].contains { $0.isLetter || $0.isNumber }
                if before && after { return token }
            }
            return nil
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
