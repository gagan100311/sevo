import Foundation

/// A proleptic Gregorian calendar date, computed without Foundation's Calendar so that results
/// are identical on every platform and in every time zone.
public struct CivilDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year; self.month = month; self.day = day
    }

    public init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), parts[2] >= 1,
              parts[2] <= CivilDate.daysIn(month: parts[1], year: parts[0]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// Today in the given time zone (the user's, by default).
    public static func today(in timeZone: TimeZone = .current, now: Date = Date()) -> CivilDate {
        let seconds = now.timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: now))
        return CivilDate(daysSinceEpoch: Int((seconds / 86400).rounded(.down)))
    }

    public static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }

    public static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Days since 1970-01-01 (H. Hinnant's days_from_civil).
    public var daysSinceEpoch: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public init(daysSinceEpoch: Int) {
        let z = daysSinceEpoch + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        self.init(year: yoe + era * 400 + (m <= 2 ? 1 : 0), month: m, day: d)
    }

    public func adding(days: Int) -> CivilDate { CivilDate(daysSinceEpoch: daysSinceEpoch + days) }

    /// Adds calendar months; the day is clamped to the target month's length (31 Jan + 1 month = 28/29 Feb).
    public func adding(months: Int) -> CivilDate {
        let total = year * 12 + (month - 1) + months
        let y = Int((Double(total) / 12).rounded(.down))
        let m = total - y * 12 + 1
        return CivilDate(year: y, month: m, day: min(day, CivilDate.daysIn(month: m, year: y)))
    }

    public static let weekdays = ["Thursday", "Friday", "Saturday", "Sunday", "Monday", "Tuesday", "Wednesday"]
    public static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August",
                                    "September", "October", "November", "December"]

    public var weekday: String {
        let r = daysSinceEpoch % 7
        return CivilDate.weekdays[r >= 0 ? r : r + 7]
    }

    public var iso: String {
        let m = month < 10 ? "0\(month)" : "\(month)"
        let d = day < 10 ? "0\(day)" : "\(day)"
        return "\(year)-\(m)-\(d)"
    }

    /// "Wednesday, 20 January 2027"
    public var long: String { "\(weekday), \(day) \(CivilDate.monthNames[month - 1]) \(year)" }
    public var description: String { iso }

    public static func < (a: CivilDate, b: CivilDate) -> Bool { a.daysSinceEpoch < b.daysSinceEpoch }
}

/// Date questions: "45 days after 6 December 2026", "3 weeks from today", "days between X and Y",
/// "how many days until 1 January", "what day is 25 December 2026".
enum Dates {
    static let months: [String: Int] = {
        var m: [String: Int] = [:]
        for (i, name) in Lexer.monthNames.enumerated() {
            m[name] = i + 1
            m[String(name.prefix(3))] = i + 1
        }
        m["sept"] = 9
        return m
    }()

    /// Parses a date at `index`; returns it and the tokens used.
    static func date(in tokens: [Token], at index: Int, today: CivilDate) -> (CivilDate, Int)? {
        datePart(in: tokens, at: index, today: today).map { ($0.date, $0.used) }
    }

    struct Parsed { var date: CivilDate; var used: Int; var explicitYear: Bool }

    static func datePart(in tokens: [Token], at index: Int, today: CivilDate) -> Parsed? {
        guard index < tokens.count else { return nil }
        if let w = tokens[index].word {
            switch w {
            case "today", "now": return Parsed(date: today, used: 1, explicitYear: true)
            case "tomorrow": return Parsed(date: today.adding(days: 1), used: 1, explicitYear: true)
            case "yesterday": return Parsed(date: today.adding(days: -1), used: 1, explicitYear: true)
            default: break
            }
            // Month D [YYYY]
            if let m = months[w], index + 1 < tokens.count, let d = tokens[index + 1].number, d == d.rounded() {
                var used = 2
                var y = today.year
                var explicitYear = false
                if index + 2 < tokens.count, let yy = tokens[index + 2].number, yy >= 1000, yy == yy.rounded() {
                    y = Int(yy); used = 3; explicitYear = true
                }
                return build(y, m, Int(d)).map { Parsed(date: $0, used: used, explicitYear: explicitYear) }
            }
            return nil
        }
        // D Month [YYYY]  ("of" allowed: "6th of December")
        if let d = tokens[index].number, d == d.rounded(), d >= 1, d <= 31 {
            var j = index + 1
            if j < tokens.count, tokens[j].word == "of" { j += 1 }
            guard j < tokens.count, let w = tokens[j].word, let m = months[w] else { return nil }
            var used = j + 1 - index
            var y = today.year
            var explicitYear = false
            if j + 1 < tokens.count, let yy = tokens[j + 1].number, yy >= 1000, yy == yy.rounded() {
                y = Int(yy); used += 1; explicitYear = true
            }
            return build(y, m, Int(d)).map { Parsed(date: $0, used: used, explicitYear: explicitYear) }
        }
        return nil
    }

    static func build(_ y: Int, _ m: Int, _ d: Int) -> CivilDate? {
        guard d >= 1, d <= CivilDate.daysIn(month: m, year: y) else { return nil }
        return CivilDate(year: y, month: m, day: d)
    }

    static let unitWords: [String: (days: Int, months: Int)] = [
        "day": (1, 0), "days": (1, 0), "week": (7, 0), "weeks": (7, 0), "fortnight": (14, 0), "fortnights": (14, 0),
        "month": (0, 1), "months": (0, 1), "year": (0, 12), "years": (0, 12),
    ]
    static let filler: Set<String> = ["what", "is", "date", "the", "will", "it", "be", "was", "which", "day", "on", "falls"]

    static func shift(_ date: CivilDate, amount: Int, unit: (days: Int, months: Int)) -> CivilDate {
        unit.months != 0 ? date.adding(months: amount * unit.months) : date.adding(days: amount * unit.days)
    }

    static func answer(_ tokens: [Token], today: CivilDate) -> ComputeAnswer? {
        let words = tokens.compactMap(\.word)

        // "N unit after|from|before DATE", "N unit from now|today", "N unit ago", "in N unit"
        for i in tokens.indices {
            guard let n = tokens[i].number, n == n.rounded(), i + 1 < tokens.count,
                  let unitWord = tokens[i + 1].word, let unit = unitWords[unitWord] else { continue }
            // Only filler words may come before the amount.
            guard tokens[..<i].allSatisfy({ $0.isWord(filler.union(["in"])) }) else { continue }
            let amount = Int(n)
            var j = i + 2
            var sign = 1
            var base = today
            if j == tokens.count, i > 0, tokens[i - 1].word == "in" {
                // "in 3 weeks"
            } else if j < tokens.count, tokens[j].word == "ago" {
                sign = -1; j += 1
            } else if j < tokens.count, tokens[j].isWord(["after", "from", "since", "before", "later"]) {
                if tokens[j].word == "before" { sign = -1 }
                if tokens[j].word == "later" { j += 1 } else {
                    j += 1
                    guard let (d, used) = date(in: tokens, at: j, today: today) else { continue }
                    base = d; j += used
                }
            } else { continue }
            guard tokens[j...].allSatisfy({ $0.isWord(["be", "is", "was"]) }) else { continue }
            let result = shift(base, amount: sign * amount, unit: unit)
            let direction = sign > 0 ? "after" : "before"
            let unitText = amount == 1 ? String(unitWord.hasSuffix("s") ? unitWord.dropLast() : Substring(unitWord))
                                       : (unitWord.hasSuffix("s") ? unitWord : unitWord + "s")
            return ComputeAnswer(kind: .date, value: nil, date: result,
                                 text: "\(amount) \(unitText) \(direction) \(base.long) is \(result.long) (\(result.iso)).")
        }

        // "days between A and B", "how many days from A to B", "how many days until|till|to B"
        if words.contains("days") || words.contains("weeks") {
            let weeks = !words.contains("days")
            var dates: [CivilDate] = []
            var explicit: [Bool] = []
            var i = 0
            while i < tokens.count {
                if let p = datePart(in: tokens, at: i, today: today) {
                    dates.append(p.date); explicit.append(p.explicitYear); i += p.used
                } else { i += 1 }
            }
            // "until 1 January" with no year means the next 1 January.
            if dates.count == 1, !explicit[0], dates[0] < today { dates[0] = dates[0].adding(months: 12) }
            let untilLike = words.contains { ["until", "till", "to", "before"].contains($0) }
            let betweenLike = words.contains { ["between", "from"].contains($0) }
            var span: (CivilDate, CivilDate)?
            if dates.count == 2, betweenLike || untilLike { span = (dates[0], dates[1]) }
            else if dates.count == 1, untilLike { span = (today, dates[0]) }
            else if dates.count == 1, words.contains("since") { span = (dates[0], today) }
            if let (a, b) = span {
                let days = b.daysSinceEpoch - a.daysSinceEpoch
                if weeks {
                    let w = Double(days) / 7
                    return ComputeAnswer(kind: .date, value: w,
                                         text: "\(Format.number(w, decimals: 1)) weeks from \(a.long) to \(b.long).")
                }
                return ComputeAnswer(kind: .date, value: Double(days),
                                     text: "\(days) days from \(a.long) to \(b.long).")
            }
        }

        // "what day is|was DATE", "what day of the week is DATE"
        if words.first == "what", words.contains("day") {
            for i in tokens.indices {
                if let (d, used) = date(in: tokens, at: i, today: today), i + used >= tokens.count - 1,
                   tokens[(i + used)...].allSatisfy({ $0.isWord(["be", "fall", "on"]) }) {
                    return ComputeAnswer(kind: .date, value: nil, date: d, text: "\(d.long) (\(d.iso)).")
                }
            }
        }

        // "what is today's date", "date today", "what's the date"
        if words.contains("date"), words.allSatisfy({ ["what", "is", "the", "date", "today", "s"].contains($0) }) {
            return ComputeAnswer(kind: .date, value: nil, date: today, text: "Today is \(today.long) (\(today.iso)).")
        }
        return nil
    }
}
