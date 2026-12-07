import Foundation

/// The product voice, decided by the owner on 2026-12-07: "Calm professional" (docs/design/voice.md).
///
/// It covers two things: the model's own replies (the text of `assistant.reply`) and the fixed
/// wording the app shows (confirmations, receipts, errors). Confirmations are never written by the
/// model; the safety engine builds them from the strings here, so a model cannot soften a warning.
public enum Voice {
    public static let id = "calm-professional"

    /// One line for the planner prompt. Kept short so a 4B model follows it reliably.
    public static let styleInstruction =
        "Write the text of a reply calmly and plainly: lead with the answer in one or two short sentences. "
        + "No exclamation marks, filler or emoji, and do not name yourself."

    // MARK: Fixed wording

    /// Added to every confirmation whose recovery class is irreversible.
    public static let irreversibleNotice = "This can't be undone."

    // MARK: Style check

    /// Openers that add nothing. Compared case-insensitively at the start of a reply.
    public static let fillerOpeners = [
        "sure", "certainly", "of course", "absolutely", "great question", "good question", "happy to help",
        "i'd be happy to", "i would be happy to", "i'd be glad to", "no problem", "as an ai",
    ]

    /// A reply longer than this many sentences, or words, is flagged as long. The instruction asks
    /// to lead with one or two sentences; summaries may add detail after that, so the limit is looser.
    public static let maxSentences = 3
    public static let maxWords = 60

    public enum Issue: String, Codable, Sendable, CaseIterable {
        case exclamation, emoji, filler, selfName, long
    }

    /// What in a reply departs from the voice. Empty means it fits.
    public static func issues(in reply: String) -> [Issue] {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var found: [Issue] = []
        let chars = Array(text)
        if chars.indices.contains(where: { chars[$0] == "!" && (($0 + 1 == chars.count) || chars[$0 + 1] != "=") }) {
            found.append(.exclamation)
        }
        if text.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { found.append(.emoji) }
        let lower = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if fillerOpeners.contains(where: { opener in
            guard lower.hasPrefix(opener) else { return false }
            let rest = lower.dropFirst(opener.count)
            return rest.first.map { !$0.isLetter } ?? true
        }) {
            found.append(.filler)
        }
        if lower.range(of: #"\b(i am|i'm|this is) (sevo|op)\b"#, options: .regularExpression) != nil {
            found.append(.selfName)
        }
        let words = lower.split(whereSeparator: { $0.isWhitespace }).count
        if sentenceCount(text) > maxSentences || words > maxWords { found.append(.long) }
        return found
    }

    /// Sentence ends: ".", "?" or "!" followed by whitespace or the end. "4.5" and "e.g." mid-word do not count.
    static func sentenceCount(_ text: String) -> Int {
        let chars = Array(text)
        var count = 0
        for i in chars.indices where ".?!".contains(chars[i]) {
            if i + 1 == chars.count || chars[i + 1].isWhitespace { count += 1 }
        }
        if let last = chars.last, !".?!".contains(last) { count += 1 }
        return count
    }
}
