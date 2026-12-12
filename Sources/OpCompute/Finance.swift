import Foundation

/// Percentages and loan EMIs.
enum Finance {
    static let leading: Set<String> = ["what", "is", "calculate", "compute", "find", "the", "work", "out", "how", "much"]
    static let levyWords: Set<String> = ["gst", "tax", "vat", "tip", "service", "charge", "commission", "interest",
                                         "fee", "cess", "tds", "markup"]
    static let discountWords: Set<String> = ["discount", "off"]

    static func strip(_ tokens: [Token]) -> [Token] {
        var t = Array(tokens.drop { $0.isWord(leading) })
        while let last = t.last, last.symbol == "=" { t.removeLast() }
        return t
    }

    static func percentAnswer(_ input: [Token]) -> ComputeAnswer? {
        let t = strip(input)
        guard t.count >= 3 else { return nil }
        func pct(_ i: Int) -> Double? {
            guard i + 1 < t.count, let n = t[i].number else { return nil }
            if t[i + 1].symbol == "%" || t[i + 1].isWord(["percent", "per", "pc"]) { return n }
            return nil
        }
        func pctWidth(_ i: Int) -> Int { (i + 2 < t.count && t[i + 1].word == "per" && t[i + 2].word == "cent") ? 3 : 2 }

        // "N% of M"
        if let p = pct(0) {
            var j = pctWidth(0)
            if j < t.count, t[j].word == "of", j + 2 == t.count, let m = t[j + 1].number {
                let r = p / 100 * m
                return ComputeAnswer(kind: .percentage, value: r, text: "\(Format.number(p)) % of \(Format.number(m)) = \(Format.money(r))")
            }
            // "N% <levy> on M", "N% off M", "N% discount on M"
            var levy: String? = nil
            var discount = false
            while j < t.count, let w = t[j].word, levyWords.contains(w) || discountWords.contains(w) {
                if discountWords.contains(w) { discount = true } else { levy = levy.map { "\($0) \(w)" } ?? w }
                j += 1
            }
            if j < t.count, t[j].isWord(["on", "for"]) { j += 1 }
            if j + 1 == t.count, let m = t[j].number, levy != nil || discount {
                let amount = p / 100 * m
                if discount {
                    return ComputeAnswer(kind: .percentage, value: m - amount,
                                         text: "\(Format.number(p)) % off \(Format.money(m)): you save \(Format.money(amount)) and pay \(Format.money(m - amount))")
                }
                let name = levy!.uppercased().count <= 4 ? levy!.uppercased() : levy!
                return ComputeAnswer(kind: .percentage, value: amount,
                                     text: "\(name) at \(Format.number(p)) % on \(Format.money(m)) is \(Format.money(amount)); total with \(name) is \(Format.money(m + amount))")
            }
        }
        // "M plus|+|minus|- N%"
        if t.count >= 4, let m = t[0].number, t[1].symbol == "+" || t[1].symbol == "-" || t[1].isWord(["plus", "minus"]),
           let p = pct(2), 2 + pctWidth(2) == t.count {
            let up = t[1].symbol == "+" || t[1].word == "plus"
            let r = up ? m * (1 + p / 100) : m * (1 - p / 100)
            return ComputeAnswer(kind: .percentage, value: r,
                                 text: "\(Format.money(m)) \(up ? "plus" : "minus") \(Format.number(p)) % = \(Format.money(r))")
        }
        // "N is what percent of M" / "what percent of M is N" (input before stripping keeps "what")
        let w = input.compactMap(\.word)
        if w.contains("percent") || w.contains("percentage") || input.contains(where: { $0.symbol == "%" }) {
            let nums = input.compactMap(\.number)
            if nums.count == 2, w.contains("what"), w.contains("of") {
                // The number right after "of" is the whole.
                if let ofIndex = input.firstIndex(where: { $0.word == "of" }), ofIndex + 1 < input.count,
                   let whole = input[ofIndex + 1].number, whole != 0 {
                    let part = nums[0] == whole ? nums[1] : nums[0]
                    let r = part / whole * 100
                    return ComputeAnswer(kind: .percentage, value: r,
                                         text: "\(Format.number(part)) is \(Format.number(r, decimals: 2)) % of \(Format.number(whole))")
                }
            }
        }
        return nil
    }

    /// "EMI for a 10 lakh loan at 9% for 5 years", "monthly payment on 250000 at 6.5% over 30 years".
    static func loanAnswer(_ t: [Token]) -> ComputeAnswer? {
        let words = Set(t.compactMap(\.word))
        let paymentWord = words.contains("monthly") || words.contains("payment") || words.contains("instalment") || words.contains("installment")
        // "monthly payment on 500000 at 9% for 5 years" names no loan but is one: a monthly
        // payment, a rate and a term (the rest of the parse still requires all three).
        guard words.contains("emi") || (words.contains("loan") || words.contains("mortgage")) && paymentWord
            || words.contains("monthly") && (words.contains("payment") || words.contains("repayment"))
            || words.contains("instalment") || words.contains("installment")
        else { return nil }
        var principal: Double?, rate: Double?, months: Double?
        for i in t.indices {
            guard let n = t[i].number else { continue }
            let next = i + 1 < t.count ? t[i + 1] : nil
            if next?.symbol == "%" || next?.isWord(["percent", "pc"]) == true || next?.word == "per" && (i + 2 < t.count && t[i + 2].word == "cent") {
                rate = rate ?? n
            } else if next?.isWord(["year", "years", "yr", "yrs"]) == true {
                months = months ?? n * 12
            } else if next?.isWord(["month", "months", "mo"]) == true {
                months = months ?? n
            } else if principal == nil {
                principal = n
            }
        }
        guard let p = principal, let annual = rate, let n = months, p > 0, n >= 1, n == n.rounded(), annual >= 0, annual < 100 else {
            return nil
        }
        let r = annual / 12 / 100
        let emi = r == 0 ? p / n : p * r * Foundation.pow(1 + r, n) / (Foundation.pow(1 + r, n) - 1)
        let total = emi * n
        return ComputeAnswer(
            kind: .loan, value: emi,
            text: "EMI: \(Format.money(emi)) per month for \(Int(n)) months on \(Format.money(p)) at \(Format.number(annual)) % a year. Total paid \(Format.money(total)), of which interest \(Format.money(total - p)).")
    }
}
