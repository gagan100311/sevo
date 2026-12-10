import Foundation

/// The closed list of spoken answers to a Level 2 confirmation card (docs/design/m14-voice-core.md,
/// item 5). Only a whole utterance counts: "yes" approves, "yes but only the PDFs" does not.
public enum ConfirmationPhrases {
    public enum Answer: Sendable, Equatable {
        case approve
        case decline
        /// Not on either list; the card stays waiting.
        case none
    }

    public static let approve: Set<String> = [
        "confirm", "confirmed", "yes", "yes confirm", "yes please", "go ahead", "do it", "yes do it", "yes go ahead",
    ]
    public static let decline: Set<String> = [
        "no", "cancel", "stop", "no thanks", "no cancel", "dont", "don't", "do not",
    ]

    public static func match(_ utterance: String) -> Answer {
        let key = normalize(utterance)
        if approve.contains(key) { return .approve }
        if decline.contains(key) { return .decline }
        return .none
    }

    /// Lower case, punctuation removed (apostrophes kept), whitespace collapsed. Whisper adds
    /// capitals and a full stop ("Yes."), and sometimes a comma ("Yes, confirm.").
    public static func normalize(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        var out = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber || ch == "'" { out.append(ch) } else { out.append(" ") }
        }
        return out.split(separator: " ").joined(separator: " ")
    }
}
