import Foundation

/// Unit conversion. Each unit maps to a factor of its dimension's base unit; temperature is affine.
enum Units {
    enum Dimension: String, Sendable { case length, mass, volume, temperature, speed, time, area, data }

    struct Unit: Sendable {
        var symbol: String
        var dimension: Dimension
        var factor: Double  // to base unit (metre, kilogram, litre, m/s, second, m², byte)
        var offset: Double = 0  // temperature: kelvin = value * factor + offset
    }

    static let table: [String: Unit] = {
        var t: [String: Unit] = [:]
        func add(_ names: [String], _ unit: Unit) { for n in names { t[n] = unit } }
        // Length (metre)
        add(["mm", "millimetre", "millimetres", "millimeter", "millimeters"], Unit(symbol: "mm", dimension: .length, factor: 0.001))
        add(["cm", "centimetre", "centimetres", "centimeter", "centimeters"], Unit(symbol: "cm", dimension: .length, factor: 0.01))
        add(["m", "metre", "metres", "meter", "meters"], Unit(symbol: "m", dimension: .length, factor: 1))
        add(["km", "kms", "kilometre", "kilometres", "kilometer", "kilometers"], Unit(symbol: "km", dimension: .length, factor: 1000))
        add(["in", "inch", "inches"], Unit(symbol: "in", dimension: .length, factor: 0.0254))
        add(["ft", "foot", "feet"], Unit(symbol: "ft", dimension: .length, factor: 0.3048))
        add(["yd", "yard", "yards"], Unit(symbol: "yd", dimension: .length, factor: 0.9144))
        add(["mi", "mile", "miles"], Unit(symbol: "mi", dimension: .length, factor: 1609.344))
        // Mass (kilogram)
        add(["mg", "milligram", "milligrams"], Unit(symbol: "mg", dimension: .mass, factor: 0.000001))
        add(["g", "gram", "grams", "gm", "gms"], Unit(symbol: "g", dimension: .mass, factor: 0.001))
        add(["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"], Unit(symbol: "kg", dimension: .mass, factor: 1))
        add(["tonne", "tonnes"], Unit(symbol: "t", dimension: .mass, factor: 1000))
        add(["oz", "ounce", "ounces"], Unit(symbol: "oz", dimension: .mass, factor: 0.028349523125))
        add(["lb", "lbs", "pound", "pounds"], Unit(symbol: "lb", dimension: .mass, factor: 0.45359237))
        add(["st", "stone", "stones"], Unit(symbol: "st", dimension: .mass, factor: 6.35029318))
        // Volume (litre); gallons and pints are US
        add(["ml", "millilitre", "millilitres", "milliliter", "milliliters"], Unit(symbol: "ml", dimension: .volume, factor: 0.001))
        add(["l", "litre", "litres", "liter", "liters"], Unit(symbol: "l", dimension: .volume, factor: 1))
        add(["gallon", "gallons", "gal"], Unit(symbol: "US gal", dimension: .volume, factor: 3.785411784))
        add(["pint", "pints"], Unit(symbol: "US pt", dimension: .volume, factor: 0.473176473))
        add(["cup", "cups"], Unit(symbol: "US cup", dimension: .volume, factor: 0.2365882365))
        // Temperature (kelvin)
        add(["c", "celsius", "centigrade"], Unit(symbol: "°C", dimension: .temperature, factor: 1, offset: 273.15))
        add(["f", "fahrenheit"], Unit(symbol: "°F", dimension: .temperature, factor: 5.0 / 9.0, offset: 273.15 - 32 * 5.0 / 9.0))
        add(["kelvin"], Unit(symbol: "K", dimension: .temperature, factor: 1))
        // Speed (m/s)
        add(["kph", "kmph"], Unit(symbol: "km/h", dimension: .speed, factor: 1000.0 / 3600.0))
        add(["mph"], Unit(symbol: "mph", dimension: .speed, factor: 1609.344 / 3600.0))
        add(["mps"], Unit(symbol: "m/s", dimension: .speed, factor: 1))
        add(["knot", "knots", "kn"], Unit(symbol: "kn", dimension: .speed, factor: 1852.0 / 3600.0))
        // Time (second)
        add(["second", "seconds", "sec", "secs", "s"], Unit(symbol: "s", dimension: .time, factor: 1))
        add(["minute", "minutes", "min", "mins"], Unit(symbol: "min", dimension: .time, factor: 60))
        add(["hour", "hours", "hr", "hrs", "h"], Unit(symbol: "h", dimension: .time, factor: 3600))
        add(["day", "days"], Unit(symbol: "days", dimension: .time, factor: 86400))
        add(["week", "weeks"], Unit(symbol: "weeks", dimension: .time, factor: 604800))
        // Area (m²)
        add(["acre", "acres"], Unit(symbol: "acres", dimension: .area, factor: 4046.8564224))
        add(["hectare", "hectares", "ha"], Unit(symbol: "ha", dimension: .area, factor: 10000))
        // Data (byte; decimal prefixes, binary for KiB/MiB/GiB)
        add(["byte", "bytes"], Unit(symbol: "B", dimension: .data, factor: 1))
        add(["kb", "kilobyte", "kilobytes"], Unit(symbol: "KB", dimension: .data, factor: 1e3))
        add(["mb", "megabyte", "megabytes"], Unit(symbol: "MB", dimension: .data, factor: 1e6))
        add(["gb", "gigabyte", "gigabytes"], Unit(symbol: "GB", dimension: .data, factor: 1e9))
        add(["tb", "terabyte", "terabytes"], Unit(symbol: "TB", dimension: .data, factor: 1e12))
        add(["kib"], Unit(symbol: "KiB", dimension: .data, factor: 1024))
        add(["mib"], Unit(symbol: "MiB", dimension: .data, factor: 1_048_576))
        add(["gib"], Unit(symbol: "GiB", dimension: .data, factor: 1_073_741_824))
        return t
    }()

    /// Two-word unit names joined before lookup ("square feet", "fluid ounces").
    static let compounds: [String: Unit] = [
        "square feet": Unit(symbol: "sq ft", dimension: .area, factor: 0.09290304),
        "sq ft": Unit(symbol: "sq ft", dimension: .area, factor: 0.09290304),
        "square foot": Unit(symbol: "sq ft", dimension: .area, factor: 0.09290304),
        "square metres": Unit(symbol: "m²", dimension: .area, factor: 1),
        "square meters": Unit(symbol: "m²", dimension: .area, factor: 1),
        "sq m": Unit(symbol: "m²", dimension: .area, factor: 1),
        "square metre": Unit(symbol: "m²", dimension: .area, factor: 1),
        "square meter": Unit(symbol: "m²", dimension: .area, factor: 1),
        "fluid ounces": Unit(symbol: "US fl oz", dimension: .volume, factor: 0.0295735295625),
        "fl oz": Unit(symbol: "US fl oz", dimension: .volume, factor: 0.0295735295625),
        "degrees celsius": Unit(symbol: "°C", dimension: .temperature, factor: 1, offset: 273.15),
        "degrees fahrenheit": Unit(symbol: "°F", dimension: .temperature, factor: 5.0 / 9.0, offset: 273.15 - 32 * 5.0 / 9.0),
        "degrees centigrade": Unit(symbol: "°C", dimension: .temperature, factor: 1, offset: 273.15),
        "degrees c": Unit(symbol: "°C", dimension: .temperature, factor: 1, offset: 273.15),
        "degrees f": Unit(symbol: "°F", dimension: .temperature, factor: 5.0 / 9.0, offset: 273.15 - 32 * 5.0 / 9.0),
    ]

    /// Reads a unit starting at `index`; returns it and the number of tokens used.
    static func unit(in tokens: [Token], at index: Int) -> (Unit, Int)? {
        guard index < tokens.count, let first = tokens[index].word else { return nil }
        if index + 1 < tokens.count, let second = tokens[index + 1].word, let u = compounds["\(first) \(second)"] {
            return (u, 2)
        }
        if let u = table[first] { return (u, 1) }
        return nil
    }

    static func convert(_ value: Double, from: Unit, to: Unit) -> Double? {
        guard from.dimension == to.dimension else { return nil }
        let base = value * from.factor + from.offset
        return (base - to.offset) / to.factor
    }

    static let leading: Set<String> = ["convert", "what", "is", "how", "many", "much", "are", "in", "a", "an"]
    static let connectors: Set<String> = ["to", "in", "into", "as"]

    /// "[convert] 5 miles to km", "how many km in 5 miles", "5 miles in km".
    static func answer(_ tokens: [Token]) -> ComputeAnswer? {
        // Form 1: [filler] N unitA (to|in|into|as) unitB
        var i = 0
        while i < tokens.count, tokens[i].isWord(leading), tokens[i].number == nil { i += 1 }
        if i < tokens.count, let value = tokens[i].number {
            var j = i + 1
            if j < tokens.count, tokens[j].symbol == "-" { return nil }
            if let (from, used) = unit(in: tokens, at: j) {
                j += used
                if j < tokens.count, tokens[j].isWord(connectors) {
                    j += 1
                    if let (to, used2) = unit(in: tokens, at: j), j + used2 == tokens.count,
                       let result = convert(value, from: from, to: to) {
                        return make(value, from, result, to)
                    }
                }
            }
        }
        // Form 2: how many unitB (in|are in) N unitA
        if tokens.count >= 5, tokens[0].word == "how", tokens[1].isWord(["many", "much"]),
           let (to, used) = unit(in: tokens, at: 2) {
            var j = 2 + used
            while j < tokens.count, tokens[j].isWord(["in", "are", "is", "there", "a", "an"]) { j += 1 }
            if j < tokens.count, let value = tokens[j].number, let (from, used2) = unit(in: tokens, at: j + 1),
               j + 1 + used2 == tokens.count, let result = convert(value, from: from, to: to) {
                return make(value, from, result, to)
            }
        }
        return nil
    }

    static func make(_ value: Double, _ from: Units.Unit, _ result: Double, _ to: Units.Unit) -> ComputeAnswer {
        ComputeAnswer(kind: .unitConversion, value: result,
                      text: "\(Format.number(value)) \(from.symbol) = \(Format.number(result)) \(to.symbol)")
    }
}
