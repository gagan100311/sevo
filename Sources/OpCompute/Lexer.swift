import Foundation

/// A token of a lower-cased prompt. Numbers absorb thousands separators, ordinal
/// suffixes ("6th") and scale words ("10 lakh", "2.5k", "3 million").
public enum Token: Sendable, Hashable {
    case number(Double)
    case word(String)
    case symbol(Character)

    var number: Double? { if case .number(let n) = self { n } else { nil } }
    var word: String? { if case .word(let w) = self { w } else { nil } }
    var symbol: Character? { if case .symbol(let s) = self { s } else { nil } }
    func isWord(_ options: Set<String>) -> Bool { word.map(options.contains) ?? false }
}

enum Lexer {
    static let scales: [String: Double] = [
        "hundred": 100, "thousand": 1_000, "k": 1_000, "lakh": 100_000, "lakhs": 100_000, "lac": 100_000,
        "lacs": 100_000, "million": 1_000_000, "mn": 1_000_000, "crore": 10_000_000, "crores": 10_000_000,
        "cr": 10_000_000, "billion": 1_000_000_000, "bn": 1_000_000_000,
    ]
    static let ordinals: Set<String> = ["st", "nd", "rd", "th"]
    static let symbols: Set<Character> = ["+", "-", "*", "/", "^", "(", ")", "%", "="]
    static let multiWord: [(String, String)] = [
        ("km/h", " kph "), ("km per hour", " kph "), ("kilometres per hour", " kph "), ("kilometers per hour", " kph "),
        ("miles per hour", " mph "), ("mi/h", " mph "), ("m/s", " mps "), ("metres per second", " mps "),
        ("meters per second", " mps "), ("×", "*"), ("÷", "/"), ("−", "-"), ("°", " "), ("what's", "what is"),
        ("whats", "what is"),
    ]

    static func normalize(_ text: String) -> String {
        var s = text.lowercased()
        for (from, to) in multiWord { s = s.replacingOccurrences(of: from, with: to) }
        // ISO dates become "6 december 2026" so the date parser sees one form.
        s = replaceISODates(s)
        // Thousands separators between digits ("12,500", "10,00,000").
        var out = ""
        let chars = Array(s)
        for (i, c) in chars.enumerated() {
            if c == ",", i > 0, i + 1 < chars.count, chars[i - 1].isNumber, chars[i + 1].isNumber { continue }
            out.append(c)
        }
        return out
    }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august",
                             "september", "october", "november", "december"]

    static func replaceISODates(_ s: String) -> String {
        let chars = Array(s)
        var out = ""
        var i = 0
        func digits(_ at: Int, _ n: Int) -> Int? {
            guard at + n <= chars.count else { return nil }
            var v = 0
            for k in at..<(at + n) {
                guard let d = chars[k].wholeNumberValue, chars[k].isASCII else { return nil }
                v = v * 10 + d
            }
            return v
        }
        while i < chars.count {
            let boundaryBefore = i == 0 || !(chars[i - 1].isNumber || chars[i - 1].isLetter)
            if boundaryBefore, let y = digits(i, 4), i + 10 <= chars.count, chars[i + 4] == "-", chars[i + 7] == "-",
               let m = digits(i + 5, 2), let d = digits(i + 8, 2), (1...12).contains(m), (1...31).contains(d),
               i + 10 == chars.count || !chars[i + 10].isNumber {
                out += "\(d) \(monthNames[m - 1]) \(y)"
                i += 10
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    static func tokens(_ text: String) -> [Token] {
        let chars = Array(normalize(text))
        var result: [Token] = []
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace || c == "," || c == "?" || c == "!" || c == ":" || c == ";" || c == "\"" {
                i += 1
                continue
            }
            if c.isNumber && c.isASCII || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var j = i
                var text = ""
                var sawDot = false
                while j < chars.count, chars[j].isASCII, chars[j].isNumber || (chars[j] == "." && !sawDot
                    && j + 1 < chars.count && chars[j + 1].isNumber) {
                    if chars[j] == "." { sawDot = true }
                    text.append(chars[j])
                    j += 1
                }
                guard var value = Double(text) else { i = j; continue }
                // Letters glued to the number: an ordinal, "k", or a unit ("5km").
                var k = j
                var glued = ""
                while k < chars.count, chars[k].isLetter { glued.append(chars[k]); k += 1 }
                if !glued.isEmpty {
                    if ordinals.contains(glued) {
                        j = k
                    } else if let scale = scales[glued] {
                        value *= scale
                        j = k
                    }
                }
                result.append(.number(value))
                i = j
                continue
            }
            if c.isLetter || c == "'" {
                var j = i
                var w = ""
                while j < chars.count, chars[j].isLetter || chars[j] == "'" { w.append(chars[j]); j += 1 }
                w = w.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                if w.hasSuffix("'s") { w.removeLast(2) }
                if !w.isEmpty {
                    // "10 lakh": a scale word right after a number multiplies it.
                    if let scale = scales[w], w != "k", case .number(let n)? = result.last {
                        result[result.count - 1] = .number(n * scale)
                    } else {
                        result.append(.word(w))
                    }
                }
                i = j
                continue
            }
            if symbols.contains(c) { result.append(.symbol(c)) }
            // Currency signs and other punctuation are ignored; a trailing "." too.
            i += 1
        }
        return result
    }
}
