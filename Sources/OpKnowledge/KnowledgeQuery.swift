import Foundation

/// Turns the model's free-text query into FTS5 MATCH expressions. The query is never passed
/// to FTS5 as syntax: every word is quoted, so operators (AND, OR, NOT, NEAR), column filters,
/// `*`, `^` and stray quotes in the query are plain words and can't cause an error or widen
/// the search.
public enum KnowledgeQuery {
    /// At most this many words are used; the rest of a long query is dropped.
    public static let maxWords = 12

    /// Words of the query: runs of letters and digits, lowercased, in order, without repeats.
    public static func words(_ query: String) -> [String] {
        var out: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty, !out.contains(current) { out.append(current) }
            current = ""
        }
        for scalar in query.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) { current.unicodeScalars.append(scalar) } else { flush() }
        }
        flush()
        return Array(out.prefix(maxWords))
    }

    static func quoted(_ word: String) -> String { "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// Every word must appear (FTS5 implicit AND). Nil when the query has no words.
    public static func all(_ query: String) -> String? {
        let w = words(query)
        return w.isEmpty ? nil : w.map(quoted).joined(separator: " ")
    }

    /// Any word may appear, ranked by BM25. Nil when the query has no words.
    public static func any(_ query: String) -> String? {
        let w = words(query)
        return w.isEmpty ? nil : w.map(quoted).joined(separator: " OR ")
    }

    /// For the trigram name index: every word of 3 or more characters must appear somewhere in
    /// the name or path. Shorter words can't be matched by trigrams and are left out; nil when
    /// none is long enough.
    public static func names(_ query: String) -> String? {
        let w = words(query).filter { $0.count >= 3 }
        return w.isEmpty ? nil : w.map(quoted).joined(separator: " ")
    }
}

/// A piece of a file's text that search results point to: a PDF page, or a run of lines.
public struct KnowledgeChunk: Sendable, Hashable {
    public var text: String
    /// 1-based PDF page, for PDFs.
    public var page: Int?
    /// 1-based first and last line, for text files.
    public var lineStart: Int?
    public var lineEnd: Int?

    public init(text: String, page: Int? = nil, lineStart: Int? = nil, lineEnd: Int? = nil) {
        self.text = text
        self.page = page
        self.lineStart = lineStart
        self.lineEnd = lineEnd
    }
}

public enum TextChunker {
    /// Target chunk size in characters. A chunk ends on a line boundary once it reaches this
    /// size; a single longer line is split into pieces of this size.
    public static let target = 2_000

    /// Splits text into chunks of about `target` characters on line boundaries, each with its
    /// line range. Blank-only text gives no chunks.
    public static func chunks(_ text: String, target: Int = TextChunker.target) -> [KnowledgeChunk] {
        var out: [KnowledgeChunk] = []
        var buffer = ""
        var start = 1
        var line = 0
        func emit(through end: Int) {
            if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(KnowledgeChunk(text: buffer, lineStart: start, lineEnd: end))
            }
            buffer = ""
            start = end + 1
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            line += 1
            var rest = Substring(raw)
            while rest.count > target {
                // A very long line: flush what we have, then cut the line into pieces.
                if !buffer.isEmpty { emit(through: line - 1); start = line }
                buffer = String(rest.prefix(target))
                rest = rest.dropFirst(target)
                out.append(KnowledgeChunk(text: buffer, lineStart: line, lineEnd: line))
                buffer = ""
                start = line
            }
            buffer += buffer.isEmpty ? String(rest) : "\n" + rest
            if buffer.count >= target { emit(through: line) }
        }
        emit(through: line)
        return out
    }
}
