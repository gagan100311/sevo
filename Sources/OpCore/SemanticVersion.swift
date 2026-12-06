/// Minimal semantic version and range support for tool version ranges in manifests:
/// "1.2.3" (exact), "^1.2.3" (compatible), "*" (any).
public struct SemanticVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init?(_ text: String) {
        let core = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
        let parts = core.split(separator: ".").map { Int($0) }
        guard parts.count == 3, let major = parts[0], let minor = parts[1], let patch = parts[2],
              major >= 0, minor >= 0, patch >= 0 else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// Returns nil if the range is malformed.
    public static func satisfies(_ version: String, range: String) -> Bool? {
        guard let v = SemanticVersion(version) else { return nil }
        if range == "*" { return true }
        if range.hasPrefix("^") {
            guard let base = SemanticVersion(String(range.dropFirst())) else { return nil }
            guard v >= base else { return false }
            if base.major > 0 { return v.major == base.major }
            if base.minor > 0 { return v.major == 0 && v.minor == base.minor }
            return v == base
        }
        guard let exact = SemanticVersion(range) else { return nil }
        return v == exact
    }
}
