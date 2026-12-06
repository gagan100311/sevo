import Foundation

/// A deterministic answer: computed by code, never by a model.
public struct ComputeAnswer: Sendable, Hashable {
    public enum Kind: String, Sendable, Codable { case arithmetic, percentage, loan, unitConversion, date }
    public var kind: Kind
    /// The main numeric result, when there is one.
    public var value: Double?
    /// The resulting date, for date arithmetic.
    public var date: CivilDate?
    /// What the operator shows the user.
    public var text: String

    public init(kind: Kind, value: Double?, date: CivilDate? = nil, text: String) {
        self.kind = kind; self.value = value; self.date = date; self.text = text
    }
}

/// Answers calculator, percentage, loan, unit and date questions without a model (PRD: deterministic
/// paths for calculator-class requests). Returns nil for anything it does not fully understand, so
/// the request falls through to the planner; it never guesses.
public struct ComputeRouter: Sendable {
    public var today: CivilDate

    public init(today: CivilDate = .today()) { self.today = today }

    static let arithmeticLeading: Set<String> = ["what", "is", "calculate", "compute", "calc", "evaluate", "eval",
                                                 "the", "solve", "how", "much"]

    public func answer(_ prompt: String) -> ComputeAnswer? {
        let tokens = Lexer.tokens(prompt)
        guard !tokens.isEmpty, tokens.contains(where: { $0.number != nil || $0.isWord(["today", "tomorrow", "yesterday", "date"]) }) else {
            return nil
        }
        if let a = Dates.answer(tokens, today: today) { return a }
        if let a = Finance.loanAnswer(tokens) { return a }
        if let a = Units.answer(tokens) { return a }
        if let a = Finance.percentAnswer(tokens) { return a }
        return arithmetic(tokens)
    }

    func arithmetic(_ tokens: [Token]) -> ComputeAnswer? {
        var t = Array(tokens.drop { $0.isWord(Self.arithmeticLeading) })
        while let last = t.last, last.symbol == "=" { t.removeLast() }
        let numbers = t.filter { $0.number != nil }.count
        let operators = t.filter { tok in
            if let s = tok.symbol { return "+-*/^".contains(s) }
            return tok.word.map { Expression.wordOperators[$0] != nil } ?? false
        }.count
        guard numbers >= 2, operators >= 1, let value = Expression.evaluate(t) else { return nil }
        let shown = Self.render(t)
        return ComputeAnswer(kind: .arithmetic, value: value, text: "\(shown) = \(Format.number(value, decimals: 6))")
    }

    static func render(_ tokens: [Token]) -> String {
        tokens.map { t -> String in
            switch t {
            case .number(let n): return Format.number(n, decimals: 6)
            case .word(let w): return w
            case .symbol(let s): return String(s)
            }
        }.joined(separator: " ")
    }
}
