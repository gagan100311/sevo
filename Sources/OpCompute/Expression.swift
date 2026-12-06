import Foundation

/// Arithmetic over tokens: + - * / ^, parentheses, unary minus, and a postfix % that
/// divides by 100. Words "plus", "minus", "times", "x", "multiplied by", "divided by",
/// "over" and "into" are read as operators.
enum Expression {
    static let wordOperators: [String: Character] = [
        "plus": "+", "add": "+", "minus": "-", "less": "-", "times": "*", "x": "*", "multiplied": "*",
        "into": "*", "divided": "/", "over": "/", "mod": "%",
    ]
    static let filler: Set<String> = ["by", "and"]

    /// Maps operator words to symbols; returns nil if any other word remains.
    static func symbolic(_ tokens: [Token]) -> [Token]? {
        var out: [Token] = []
        for t in tokens {
            switch t {
            case .word(let w):
                if let op = wordOperators[w] {
                    if op == "%" { return nil }
                    out.append(.symbol(op))
                } else if filler.contains(w), out.last?.symbol != nil {
                    continue
                } else {
                    return nil
                }
            default:
                out.append(t)
            }
        }
        return out
    }

    static func evaluate(_ tokens: [Token]) -> Double? {
        guard let symbolic = symbolic(tokens) else { return nil }
        var parser = Parser(tokens: symbolic)
        guard let value = parser.expression(), parser.position == symbolic.count, value.isFinite else { return nil }
        return value
    }

    struct Parser {
        let tokens: [Token]
        var position = 0

        var current: Token? { position < tokens.count ? tokens[position] : nil }
        mutating func take(_ c: Character) -> Bool {
            if current?.symbol == c { position += 1; return true }
            return false
        }

        mutating func expression() -> Double? {
            guard var value = term() else { return nil }
            while true {
                if take("+") { guard let r = term() else { return nil }; value += r }
                else if take("-") { guard let r = term() else { return nil }; value -= r }
                else { return value }
            }
        }

        mutating func term() -> Double? {
            guard var value = power() else { return nil }
            while true {
                if take("*") { guard let r = power() else { return nil }; value *= r }
                else if take("/") { guard let r = power(), r != 0 else { return nil }; value /= r }
                else { return value }
            }
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if take("^") {
                guard let exponent = power() else { return nil }
                return Foundation.pow(base, exponent)
            }
            return base
        }

        mutating func unary() -> Double? {
            if take("-") { return unary().map { -$0 } }
            if take("+") { return unary() }
            return postfix()
        }

        mutating func postfix() -> Double? {
            guard var value = primary() else { return nil }
            while take("%") { value /= 100 }
            return value
        }

        mutating func primary() -> Double? {
            if let n = current?.number { position += 1; return n }
            if take("(") {
                guard let value = expression(), take(")") else { return nil }
                return value
            }
            return nil
        }
    }
}

enum Format {
    /// Up to `decimals` places, trailing zeros dropped, thousands grouped with commas.
    static func number(_ value: Double, decimals: Int = 4) -> String {
        if value.isNaN || value.isInfinite { return "\(value)" }
        let factor = Foundation.pow(10.0, Double(decimals))
        var rounded = (value * factor).rounded() / factor
        if rounded == 0 { rounded = 0 }  // no "-0"
        let negative = rounded < 0
        let magnitude = abs(rounded)
        let whole = magnitude.rounded(.towardZero)
        var fraction = magnitude - whole
        var wholeDigits = String(format: "%.0f", whole)
        var fractionText = ""
        if decimals > 0 {
            fraction = (fraction * factor).rounded()
            if fraction >= factor { // rounding carried into the whole part
                wholeDigits = String(format: "%.0f", whole + 1)
                fraction = 0
            }
            if fraction > 0 {
                var digits = String(format: "%.0f", fraction)
                while digits.count < decimals { digits = "0" + digits }
                while digits.hasSuffix("0") { digits.removeLast() }
                fractionText = "." + digits
            }
        }
        var grouped = ""
        for (i, c) in wholeDigits.reversed().enumerated() {
            if i > 0 && i % 3 == 0 { grouped.append(",") }
            grouped.append(c)
        }
        return (negative ? "-" : "") + String(grouped.reversed()) + fractionText
    }

    static func money(_ value: Double) -> String { number(value, decimals: 2) }
}
