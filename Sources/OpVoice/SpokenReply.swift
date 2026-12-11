import Foundation
import OpCore

/// Builds the text Sevo speaks from the answer the panel shows. Speech carries the short answer
/// only: list items, tables, code and headings stay on screen, and the reply is cut to the voice's
/// sentence and word limits (`Voice.maxSentences`, `Voice.maxWords`).
public enum SpokenReply {
    public static func make(from answer: String) -> String? {
        var kept: [String] = []
        var listItems = 0
        var inCode = false
        for raw in answer.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.isEmpty { continue }
            if isListItem(line) { listItems += 1; continue }
            if line.hasPrefix("|") || line.hasPrefix("#") || line.hasPrefix(">") { continue }
            kept.append(stripMarkdown(line))
        }
        var text = kept.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        text = limit(text)
        if text.isEmpty {
            return listItems > 0 ? "Here are the \(listItems) items." : nil
        }
        return text
    }

    static func isListItem(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { return true }
        // "1. " or "12) "
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return false }
        let rest = line.dropFirst(digits.count)
        return rest.hasPrefix(". ") || rest.hasPrefix(") ")
    }

    static func stripMarkdown(_ line: String) -> String {
        var s = line
        for mark in ["**", "__", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        // [text](url) -> text
        while let open = s.range(of: "]("), let lb = s[..<open.lowerBound].lastIndex(of: "["),
              let close = s[open.upperBound...].firstIndex(of: ")") {
            let label = String(s[s.index(after: lb)..<open.lowerBound])
            s.replaceSubrange(lb...close, with: label)
        }
        return s
    }

    /// The first sentences that fit both limits; always at least one sentence, cut by words if needed.
    static func limit(_ text: String) -> String {
        let chars = Array(text)
        var sentences: [String] = []
        var start = 0
        for i in chars.indices where ".?!".contains(chars[i]) && (i + 1 == chars.count || chars[i + 1].isWhitespace) {
            sentences.append(String(chars[start...i]).trimmingCharacters(in: .whitespaces))
            start = i + 1
        }
        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { sentences.append(tail) }
        }
        var out: [String] = []
        var words = 0
        for sentence in sentences.prefix(Voice.maxSentences) {
            let n = sentence.split(whereSeparator: { $0.isWhitespace }).count
            if !out.isEmpty && words + n > Voice.maxWords { break }
            out.append(sentence)
            words += n
        }
        var result = out.joined(separator: " ")
        let all = result.split(whereSeparator: { $0.isWhitespace })
        if all.count > Voice.maxWords { result = all.prefix(Voice.maxWords).joined(separator: " ") }
        return result
    }
}
