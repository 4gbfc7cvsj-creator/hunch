// Unit conversion macros: "10km to mi", "72 f in c", "3 cups -> ml". Foundation does the math;
// this file only maps what people type to Foundation's units. Pure.
import Foundation

public enum MacroUnits {
    /// The converted value with the target unit as typed ("6.21 mi"), or nil.
    public static func evaluate(_ query: String) -> String? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.count <= 60 else { return nil }
        // "10 in in cm": the separator may also be a unit, so try the last split first, then earlier ones.
        for (left, right) in splits(lower) {
            guard let (value, fromWord) = amount(left), let from = unit(fromWord),
                  let to = unit(right.trimmingCharacters(in: .whitespaces)),
                  ObjectIdentifier(type(of: from.unit)) == ObjectIdentifier(type(of: to.unit))
            else { continue }
            let converted = Measurement(value: value, unit: from.unit).converted(to: to.unit).value
            guard converted.isFinite else { return nil }
            let number = format(converted)
            return "\(number) \(number == "1" || number == "-1" ? to.singular : to.label)"
        }
        return nil
    }

    /// Every way to split on "->", "→", " to " or " in ", the last separator first.
    private static func splits(_ text: String) -> [(String, String)] {
        var found: [(Range<String.Index>, String, String)] = []
        for separator in ["->", "→", " to ", " in "] {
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

    /// "10km", "10 km", "-4.5 f" → (value, unit word).
    private static func amount(_ text: String) -> (Double, String)? {
        let t = text.trimmingCharacters(in: .whitespaces)
        var end = t.startIndex
        if end < t.endIndex, t[end] == "-" { end = t.index(after: end) }
        while end < t.endIndex, t[end].isASCII, t[end].isNumber || t[end] == "." { end = t.index(after: end) }
        guard let value = Double(t[..<end]) else { return nil }
        let word = t[end...].trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return nil }
        return (value, word)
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
        add(UnitMass.metricTons, "t", ["tonne", "metric ton"])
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
        add(UnitSpeed.milesPerHour, "mph", ["mph"])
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
        return t
    }()
}
