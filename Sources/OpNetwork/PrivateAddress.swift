import Foundation

/// Classifies IP address literals for the network model provider (docs/design/network-model-provider.md).
/// Only private, loopback, link-local and unique-local addresses count, plus Tailscale's CGNAT range
/// when the user turns it on. Pure string parsing, so it is the same on every platform.
public enum PrivateAddress {
    public enum Kind: String, Sendable, Hashable {
        case loopback, privateIPv4, linkLocal, uniqueLocal, tailscale
    }

    /// The private kind of an IP literal, or nil when it is public, unspecified, multicast or not an
    /// address at all. IPv6 literals may carry brackets or a zone (`fe80::1%en0`). IPv4-mapped IPv6
    /// (`::ffff:192.168.1.2`) is classified by its IPv4 part.
    public static func kind(of host: String, allowTailscale: Bool = false) -> Kind? {
        if let v4 = ipv4(host) { return kind(v4, allowTailscale: allowTailscale) }
        if let v6 = ipv6(host) { return kind(v6, allowTailscale: allowTailscale) }
        return nil
    }

    public static func isPrivate(_ host: String, allowTailscale: Bool = false) -> Bool {
        kind(of: host, allowTailscale: allowTailscale) != nil
    }

    /// The host without IPv6 brackets or zone, lowercased.
    public static func bare(_ host: String) -> String {
        var s = Substring(host)
        if s.hasPrefix("[") && s.hasSuffix("]") { s = s.dropFirst().dropLast() }
        return s.lowercased()
    }

    /// True when `host` is written as an IPv4 or IPv6 literal (private or not).
    public static func isLiteral(_ host: String) -> Bool { ipv4(host) != nil || ipv6(host) != nil }

    static func kind(_ a: [UInt8], allowTailscale: Bool) -> Kind? {
        switch (a[0], a[1]) {
        case (127, _): return .loopback
        case (10, _): return .privateIPv4
        case (172, 16...31): return .privateIPv4
        case (192, 168): return .privateIPv4
        case (169, 254): return .linkLocal
        case (100, 64...127): return allowTailscale ? .tailscale : nil
        default: return nil
        }
    }

    static func kind(_ a: [UInt16], allowTailscale: Bool) -> Kind? {
        if a == [0, 0, 0, 0, 0, 0, 0, 1] { return .loopback }
        // IPv4-mapped (::ffff:a.b.c.d).
        if a[0..<5].allSatisfy({ $0 == 0 }) && a[5] == 0xffff {
            let v4 = [UInt8(a[6] >> 8), UInt8(a[6] & 0xff), UInt8(a[7] >> 8), UInt8(a[7] & 0xff)]
            return kind(v4, allowTailscale: allowTailscale)
        }
        if a[0] & 0xffc0 == 0xfe80 { return .linkLocal }
        if a[0] & 0xfe00 == 0xfc00 { return .uniqueLocal }
        return nil
    }

    /// Dotted-quad IPv4 only (four decimal parts, no leading zeros), as URLs write it.
    static func ipv4(_ s: String) -> [UInt8]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(p.count > 1 && p.hasPrefix("0")), let n = UInt8(p) else { return nil }
            out.append(n)
        }
        return out
    }

    static func ipv6(_ raw: String) -> [UInt16]? {
        var s = Substring(raw)
        if s.hasPrefix("[") && s.hasSuffix("]") { s = s.dropFirst().dropLast() }
        if let zone = s.firstIndex(of: "%") { s = s[..<zone] }
        guard s.contains(":"), !s.isEmpty else { return nil }
        var tail: [UInt16] = []
        // A trailing dotted IPv4 part fills the last two groups.
        if let lastColon = s.lastIndex(of: ":"), s[s.index(after: lastColon)...].contains(".") {
            guard let v4 = ipv4(String(s[s.index(after: lastColon)...])) else { return nil }
            tail = [UInt16(v4[0]) << 8 | UInt16(v4[1]), UInt16(v4[2]) << 8 | UInt16(v4[3])]
            s = s[...lastColon]
            if s.hasSuffix(":") && !s.hasSuffix("::") { s = s.dropLast() }
        }
        func groups(_ part: Substring) -> [UInt16]? {
            if part.isEmpty { return [] }
            var out: [UInt16] = []
            for g in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard !g.isEmpty, g.count <= 4, let n = UInt16(g, radix: 16) else { return nil }
                out.append(n)
            }
            return out
        }
        let halves = s.components(separatedBy: "::")
        var result: [UInt16]
        switch halves.count {
        case 1:
            guard let all = groups(Substring(halves[0])) else { return nil }
            result = all + tail
            guard result.count == 8 else { return nil }
        case 2:
            guard let head = groups(Substring(halves[0])), let rest = groups(Substring(halves[1])) else { return nil }
            let known = head.count + rest.count + tail.count
            guard known < 8 else { return nil }
            result = head + Array(repeating: 0, count: 8 - known) + rest + tail
        default:
            return nil
        }
        return result
    }
}
