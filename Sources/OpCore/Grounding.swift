import Foundation

/// Checks that an answer written from tool results (files read, web results) does not state
/// figures those results never gave: times, dates, years and other numbers. A small local model
/// that can't find the answer tends to invent one ("the flight leaves at 14:00"); this catches the
/// figures, the most harmful kind of invention, without judging wording.
///
/// Names are not checked: paraphrase makes them unreliable to match, and a wrong name is rarer
/// than a wrong number in the eval runs so far.
public enum AnswerGrounding {
    public static let version = "g1"
    public static let notSure = "I'm not sure: what I read doesn't say."

    /// A figure in the answer that appears in none of the sources.
    public struct Claim: Sendable, Hashable {
        public var text: String
        public var kind: Kind
        public enum Kind: String, Sendable { case time, number }
    }

    /// Figures in `answer` that none of `sources` (results, the request, the context) contain.
    /// Small counting numbers (0 to 12) are allowed unless they are part of a time, and so is a
    /// number one step of arithmetic away from two source numbers ("24 days, 9 used" -> 15).
    public static func unsupported(_ answer: String, sources: [String]) -> [Claim] {
        let haystackNumbers = Set(sources.flatMap { numbers(in: $0).map(\.value) })
        let derived = derivable(from: haystackNumbers)
        let haystackTimes = Set(sources.flatMap { times(in: $0) })
        var claims: [Claim] = []
        var covered: [Range<String.Index>] = []
        for (range, time) in timeMatches(in: answer) {
            covered.append(range)
            if !haystackTimes.contains(time) { claims.append(Claim(text: String(answer[range]), kind: .time)) }
        }
        for n in numbers(in: answer) where !covered.contains(where: { $0.overlaps(n.range) }) {
            guard let v = Double(n.value), v > 12 || n.value.contains(".") else { continue }
            if haystackNumbers.contains(n.value) || derived.contains(where: { abs($0 - v) < 0.005 * max(1, abs(v)) }) { continue }
            claims.append(Claim(text: String(answer[n.range]), kind: .number))
        }
        return claims
    }

    /// The answer, or "not sure" when it states figures the sources don't contain.
    public static func guarded(_ answer: String, sources: [String]) -> (answer: String, replaced: [Claim]) {
        let claims = unsupported(answer, sources: sources)
        return claims.isEmpty ? (answer, []) : (notSure, claims)
    }

    // MARK: Matching

    struct NumberMatch { var range: Range<String.Index>; var value: String }

    /// Numbers with thousands separators removed: "19,341" -> "19341", "5.5" -> "5.5".
    static func numbers(in text: String) -> [NumberMatch] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}\d])\d{1,3}(?:[,\x{202F}\x{00A0} ]\d{3})+(?:\.\d+)?(?!\d)|(?<![\p{L}\d.])\d+(?:\.\d+)?(?!\d)"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            var v = String(text[r]).filter { $0.isNumber || $0 == "." }
            if v.hasSuffix(".") { v.removeLast() }
            if v.contains("."), let d = Double(v), d == d.rounded() { v = String(Int(d)) }
            if !v.contains(".") { v = String(v.drop(while: { $0 == "0" })); if v.isEmpty { v = "0" } }
            return NumberMatch(range: r, value: v)
        }
    }

    /// Times as minutes after midnight: "14:00", "2 pm", "2:30pm", "9am".
    static func timeMatches(in text: String) -> [(Range<String.Index>, Int)] {
        guard let regex = try? NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})(?::(\d{2}))?\s?(a\.?m|p\.?m)(?![\p{L}])|(?<![\d.:])(\d{1,2}):(\d{2})(?![\d:])"#, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            if let h = group(1).flatMap(Int.init) {
                let minute = group(2).flatMap(Int.init) ?? 0
                let pm = group(3)?.lowercased().hasPrefix("p") == true
                guard (1...12).contains(h), minute < 60 else { return nil }
                return (r, ((h % 12) + (pm ? 12 : 0)) * 60 + minute)
            }
            guard let h = group(4).flatMap(Int.init), let minute = group(5).flatMap(Int.init), h < 24, minute < 60 else { return nil }
            return (r, h * 60 + minute)
        }
    }

    static func times(in text: String) -> [Int] { timeMatches(in: text).map(\.1) }

    /// Sums, differences, products and ratios of pairs of source numbers (at most 40 numbers).
    static func derivable(from values: Set<String>) -> [Double] {
        let xs = values.compactMap(Double.init).prefix(40)
        var out: [Double] = []
        for a in xs { for b in xs {
            out.append(a + b); out.append(a - b); out.append(a * b)
            if b != 0 { out.append(a / b); out.append(a / b * 100) }
        } }
        return out
    }
}
