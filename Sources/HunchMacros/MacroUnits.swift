// Unit conversion macros: "10km to mi", "72 f in c", "1 1/2 cups -> ml", "5'10\" to cm". Foundation does the math;
// this file only maps what people type to Foundation's units. Pure.
import Foundation

public enum MacroUnits {
    /// The converted value with the target unit as typed ("6.21 mi"), or nil.
    public static func evaluate(_ query: String) -> String? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.count <= 60 else { return nil }
        // "10 in in cm": the separator may also be a unit, so try the last split first, then earlier ones.
        for (left, right) in splits(lower) {
            guard let to = unit(right.trimmingCharacters(in: .whitespaces)), let parts = amounts(left),
                  parts.allSatisfy({ sameKind($0.unit.unit, to.unit) })
            else { continue }
            let converted = parts.reduce(0) { $0 + Measurement(value: $1.value, unit: $1.unit.unit).converted(to: to.unit).value }
            guard converted.isFinite else { return nil }
            let number = format(converted)
            return "\(number) \(number == "1" || number == "-1" ? to.singular : to.label)"
        }
        return nil
    }

    /// What may stand between the amount and the target unit.
    static let separators = ["->", "→", "=", " to ", " in ", " into ", " as "]

    /// Both lengths, both weights and so on. By base unit, not class: Foundation's own units and ones made
    /// here can have different classes.
    private static func sameKind(_ a: Dimension, _ b: Dimension) -> Bool {
        type(of: a).baseUnit().symbol == type(of: b).baseUnit().symbol
    }

    /// Every way to split on a separator, the last one first.
    private static func splits(_ text: String) -> [(String, String)] {
        var found: [(Range<String.Index>, String, String)] = []
        for separator in separators {
            var from = text.startIndex
            while let range = text.range(of: separator, range: from..<text.endIndex) {
                let left = String(text[..<range.lowerBound]), right = String(text[range.upperBound...])
                if !left.trimmingCharacters(in: .whitespaces).isEmpty,
                   !right.trimmingCharacters(in: .whitespaces).isEmpty {
                    found.append((range, left, right))
                }
                from = text.index(after: range.lowerBound)
            }
        }
        return found.sorted { $0.0.lowerBound > $1.0.lowerBound }.map { ($0.1, $0.2) }
    }

    /// "10km", "-4.5 f", "1,000 km", "1 1/2 cups"; also two amounts that add up: "5 ft 10 in", "5'10\"",
    /// "5 lb 3 oz". A bare number after feet is inches ("5'10", "5ft10").
    private static func amounts(_ text: String) -> [(value: Double, unit: Found)]? {
        var t = text.trimmingCharacters(in: .whitespaces)
        for (curly, plain) in [("’", "'"), ("′", "'"), ("”", "\""), ("″", "\""), ("''", "\"")] {
            t = t.replacingOccurrences(of: curly, with: plain)
        }
        guard let (value, rest) = number(Substring(t)) else { return nil }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        guard !tail.isEmpty else { return nil }
        if let only = unit(tail) { return [(value, only)] }
        // A second, smaller amount after the first unit.
        guard value >= 0, let digit = tail.firstIndex(where: { $0.isASCII && $0.isNumber }),
              let first = unit(tail[..<digit].trimmingCharacters(in: .whitespaces)),
              let (secondValue, secondRest) = number(tail[digit...]) else { return nil }
        let word = secondRest.trimmingCharacters(in: .whitespaces)
        let second = word.isEmpty && first.label == "ft" ? unit("in") : unit(word)
        guard let second, sameKind(first.unit, second.unit),
              !(first.unit is UnitTemperature),
              Measurement(value: 1, unit: second.unit).converted(to: first.unit).value < 1 else { return nil }
        return [(value, first), (secondValue, second)]
    }

    private static let fractions: [Character: Double] = ["½": 0.5, "⅓": 1.0 / 3, "⅔": 2.0 / 3, "¼": 0.25, "¾": 0.75, "⅛": 0.125]

    /// A leading number and what follows it: "1,000.5", "-3", "1/2", "1 1/2", "1½".
    private static func number(_ text: Substring) -> (Double, Substring)? {
        func digits(_ from: Substring, marks: Bool) -> Substring {
            from.prefix { $0.isASCII && ($0.isNumber || (marks && ($0 == "." || $0 == ","))) }
        }
        func fraction(_ from: Substring) -> (Double, Substring)? {
            if let c = from.first, let value = fractions[c] { return (value, from.dropFirst()) }
            let top = digits(from, marks: false), after = from.dropFirst(top.count)
            guard after.first == "/", let n = Double(top) else { return nil }
            let bottom = digits(after.dropFirst(), marks: false)
            guard let d = Double(bottom), d > 0 else { return nil }
            return (n / d, after.dropFirst(1 + bottom.count))
        }
        let negative = text.first == "-"
        let body = negative ? text.dropFirst() : text
        let sign = negative ? -1.0 : 1.0
        if let (value, rest) = fraction(body) { return (sign * value, rest) }
        let raw = digits(body, marks: true)
        // ".5 mi": plainNumber wants a digit first.
        guard let plain = MacroCurrency.plainNumber((raw.first == "." ? "0" : "") + raw), let value = Double(plain) else { return nil }
        let rest = body.dropFirst(raw.count)
        if let (part, after) = fraction(rest.drop(while: { $0 == " " })), part < 1 { return (sign * (value + part), after) }
        return (sign * value, rest)
    }

    /// 2 decimals from 1 up; below 1, 6 significant digits so a small result is never shown as 0.
    /// Trailing zeros dropped.
    static func format(_ value: Double) -> String {
        guard value != 0 else { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1 {
            let s = trimmed(String(format: "%.2f", value))
            return s == "-0" ? "0" : s
        }
        guard magnitude >= 1e-12 else { return String(format: "%.6g", value) }
        let decimals = min(20, 5 - Int(floor(log10(magnitude))))
        let s = trimmed(String(format: "%.\(decimals)f", value))
        return s == "-0" || s == "0" ? String(format: "%.6g", value) : s
    }

    private static func trimmed(_ text: String) -> String {
        var s = text
        while s.contains("."), s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    struct Found {
        let unit: Dimension
        /// How the result names it.
        let label: String
        /// The label when the amount is exactly one ("1 cup").
        let singular: String
    }

    private static func unit(_ word: String) -> Found? {
        let key = word.replacingOccurrences(of: "°", with: "").replacingOccurrences(of: "degrees ", with: "")
        // A plural "s" is dropped only from a name of 3+ letters, so "ms" never reads as metres.
        let singular = key.count >= 3 && key.hasSuffix("s") ? table[String(key.dropLast())] : nil
        guard let entry = table[key] ?? singular else { return nil }
        return Found(unit: entry.unit, label: entry.label, singular: entry.singular)
    }

    private struct Entry {
        let unit: Dimension
        let label: String
        let singular: String
    }

    /// Typed names → unit. Plurals ending in "s" are found by dropping the "s".
    private static let table: [String: Entry] = {
        var t: [String: Entry] = [:]
        func add(_ unit: Dimension, _ label: String, _ names: [String], singular: String? = nil) {
            for name in names { t[name] = Entry(unit: unit, label: label, singular: singular ?? label) }
        }
        // Length
        add(UnitLength.millimeters, "mm", ["mm", "millimeter", "millimetre"])
        add(UnitLength.centimeters, "cm", ["cm", "centimeter", "centimetre"])
        add(UnitLength.meters, "m", ["m", "meter", "metre"])
        add(UnitLength.kilometers, "km", ["km", "kilometer", "kilometre", "kms"])
        add(UnitLength.inches, "in", ["in", "inch", "inches", "\""])
        add(UnitLength.feet, "ft", ["ft", "foot", "feet", "'"])
        add(UnitLength.yards, "yd", ["yd", "yard"])
        add(UnitLength.miles, "mi", ["mi", "mile"])
        add(UnitLength.nauticalMiles, "nmi", ["nmi", "nautical mile"])
        // Mass
        add(UnitMass.milligrams, "mg", ["mg", "milligram"])
        add(UnitMass.grams, "g", ["g", "gram", "gramme"])
        add(UnitMass.kilograms, "kg", ["kg", "kilo", "kilogram", "kgs"])
        add(UnitMass.ounces, "oz", ["oz", "ounce"])
        add(UnitMass.pounds, "lb", ["lb", "lbs", "pound"])
        add(UnitMass.stones, "st", ["st", "stone"])
        add(UnitMass.metricTons, "t", ["t", "tonne", "metric ton"])
        // Temperature
        add(UnitTemperature.celsius, "°C", ["c", "celsius", "centigrade"])
        add(UnitTemperature.fahrenheit, "°F", ["f", "fahrenheit"])
        add(UnitTemperature.kelvin, "K", ["k", "kelvin"])
        // Volume
        add(UnitVolume.milliliters, "ml", ["ml", "milliliter", "millilitre"])
        add(UnitVolume.liters, "l", ["l", "liter", "litre"])
        add(UnitVolume.teaspoons, "tsp", ["tsp", "teaspoon"])
        add(UnitVolume.tablespoons, "tbsp", ["tbsp", "tablespoon"])
        add(UnitVolume.cups, "cups", ["cup"], singular: "cup")
        add(UnitVolume.fluidOunces, "fl oz", ["floz", "fl oz", "fluid ounce"])
        add(UnitVolume.pints, "pt", ["pt", "pint"])
        add(UnitVolume.quarts, "qt", ["qt", "quart"])
        add(UnitVolume.gallons, "gal", ["gal", "gallon"])
        // Speed
        add(UnitSpeed.kilometersPerHour, "km/h", ["kmh", "km/h", "kph"])
        add(UnitSpeed.milesPerHour, "mph", ["mph", "mi/h"])
        add(UnitSpeed.metersPerSecond, "m/s", ["m/s", "mps"])
        add(UnitSpeed.knots, "kn", ["kn", "knot", "kt"])
        // Area
        add(UnitArea.squareMeters, "m²", ["m2", "sqm", "square meter", "square metre"])
        add(UnitArea.squareFeet, "sq ft", ["ft2", "sqft", "sq ft", "square foot", "square feet"])
        add(UnitArea.acres, "acres", ["acre", "ac"], singular: "acre")
        add(UnitArea.hectares, "ha", ["ha", "hectare"])
        // Data
        add(UnitInformationStorage.kilobytes, "KB", ["kb", "kilobyte"])
        add(UnitInformationStorage.megabytes, "MB", ["mb", "megabyte"])
        add(UnitInformationStorage.gigabytes, "GB", ["gb", "gigabyte"])
        add(UnitInformationStorage.terabytes, "TB", ["tb", "terabyte"])
        // Time
        add(UnitDuration.seconds, "s", ["sec", "second"])
        add(UnitDuration.minutes, "min", ["min", "minute"])
        add(UnitDuration.hours, "h", ["h", "hr", "hour"])
        add(UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400)), "days", ["day"], singular: "day")
        add(UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800)), "weeks", ["week", "wk"],
            singular: "week")
        // Energy
        add(UnitEnergy.kilocalories, "kcal", ["kcal"])
        add(UnitEnergy.kilojoules, "kJ", ["kj", "kilojoule"])
        add(UnitEnergy(symbol: "MJ", converter: UnitConverterLinear(coefficient: 1_000_000)), "MJ", ["mj", "megajoule"])
        add(UnitEnergy.kilowattHours, "kWh", ["kwh", "kilowatt hour"])
        // Pressure
        add(UnitPressure.poundsForcePerSquareInch, "psi", ["psi"])
        add(UnitPressure.bars, "bar", ["bar"])
        add(UnitPressure.kilopascals, "kPa", ["kpa"])
        // Fuel
        add(UnitFuelEfficiency.milesPerGallon, "mpg", ["mpg"])
        add(UnitFuelEfficiency.litersPer100Kilometers, "L/100 km", ["l/100km", "l/100 km"])
        return t
    }()
}
