// Math macros: a small arithmetic parser that only ever produces a number. Deliberately not
// NSExpression, which can evaluate key paths and functions from the typed text. Pure.
import Foundation

public enum MacroMath {
    /// The value of `query`, or nil when it isn't a calculation. A bare number (no operator) is not
    /// one, so ordinary text like "/2" stays alone. A trailing "=" is allowed ("5+5=").
    /// `locale` decides what a lone comma means ("3,5" is 3.5 only where the decimal separator is ",").
    public static func evaluate(_ query: String, locale: Locale = .current) -> Double? {
        var text = query.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("=") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard !text.isEmpty, text.count <= 120 else { return nil }
        var parser = Parser(text, decimalSeparator: locale.decimalSeparator ?? ".")
        guard let value = parser.parse(), parser.sawOperator, value.isFinite else { return nil }
        return value
    }

    /// A result for inserting: whole numbers without a decimal point, others to about 10 significant
    /// digits (more when the integer part is long, so no integer digit is lost) with trailing zeros
    /// dropped. Fixed notation from 1e-6 up to 1e21, never an exponent in between. Always "." for
    /// decimals and no grouping, so it pastes anywhere.
    public static func format(_ value: Double) -> String {
        let magnitude = abs(value)
        if value == value.rounded(), magnitude < 1e15 {
            return String(Int64(value))
        }
        guard magnitude >= 1e-6, magnitude < 1e21 else { return String(format: "%.10g", value) }
        if value == value.rounded() { return String(format: "%.0f", value) }
        let exponent = Int(floor(log10(magnitude)))
        let significant = min(17, max(10, exponent + 5))
        let decimals = min(25, max(0, significant - 1 - exponent))
        var s = String(format: "%.\(decimals)f", value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    private struct Parser {
        private let chars: [Character]
        private var i = 0
        private(set) var sawOperator = false
        /// Guards deeply nested parentheses.
        private var depth = 0
        private let decimalSeparator: Character
        /// Set to b when the term just parsed is a bare "b%": "a+b%" means a + a*b/100.
        private var bareFraction: Double?

        init(_ text: String, decimalSeparator: String) {
            chars = Array(text.lowercased())
            self.decimalSeparator = decimalSeparator.first ?? "."
        }

        mutating func parse() -> Double? {
            guard let value = expression() else { return nil }
            skipSpaces()
            return i == chars.count ? value : nil
        }

        private mutating func skipSpaces() {
            while i < chars.count, chars[i] == " " { i += 1 }
        }

        private mutating func peek() -> Character? {
            skipSpaces()
            return i < chars.count ? chars[i] : nil
        }

        /// sum := product (("+" | "-") product)*
        private mutating func expression() -> Double? {
            guard var value = product() else { return nil }
            while let c = peek(), c == "+" || c == "-" || c == "−" {
                i += 1
                sawOperator = true
                guard let rhs = product() else { return nil }
                if let fraction = bareFraction {
                    let change = value * fraction / 100
                    value = c == "+" ? value + change : value - change
                    bareFraction = nil
                } else {
                    value = c == "+" ? value + rhs : value - rhs
                }
            }
            return value
        }

        /// product := unary (("*" | "x" | "×" | "/" | "÷") power)*
        private mutating func product() -> Double? {
            guard var value = unary() else { return nil }
            while let c = peek(), "*x×/÷(".contains(c) || atWord("mod") {
                if c == "(" {   // "2(3+4)"
                    sawOperator = true
                    bareFraction = nil
                    guard let rhs = power() else { return nil }
                    bareFraction = nil
                    value *= rhs
                    continue
                }
                if matchWord("mod") {
                    sawOperator = true
                    bareFraction = nil
                    guard let rhs = unary(), rhs != 0 else { return nil }
                    bareFraction = nil
                    value = value - rhs * (value / rhs).rounded(.down)
                    continue
                }
                i += 1
                sawOperator = true
                bareFraction = nil
                guard let rhs = unary() else { return nil }
                bareFraction = nil
                if c == "/" || c == "÷" {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                } else {
                    value *= rhs
                }
            }
            return value
        }

        /// unary := ("-" | "+") unary | power   — so "-2^2" is -(2^2) = -4.
        private mutating func unary() -> Double? {
            if let c = peek(), c == "-" || c == "+" || c == "−" {
                i += 1
                guard let value = unary() else { return nil }
                bareFraction = nil
                return c == "+" ? value : -value
            }
            return power()
        }

        /// power := percent ("^" unary)?   (right-associative; the exponent may carry a sign)
        private mutating func power() -> Double? {
            guard let base = percent() else { return nil }
            let stars = peek() == "*" && i + 1 < chars.count && chars[i + 1] == "*"   // "2**3"
            if peek() == "^" || stars {
                i += stars ? 2 : 1
                sawOperator = true
                guard let exponent = unary() else { return nil }
                bareFraction = nil
                return pow(base, exponent)
            }
            return base
        }

        /// percent := primary "%"? (("of" | "off") unary)?   — "15%" is 0.15, "15% of 80" is 12, "20% off 80" is 64.
        private mutating func percent() -> Double? {
            guard var value = primary() else { return nil }
            bareFraction = nil
            if peek() == "%" {
                i += 1
                sawOperator = true
                let percent = value
                value /= 100
                if matchWord("of") {
                    guard let rhs = unary() else { return nil }
                    value *= rhs
                } else if matchWord("off") {
                    guard let rhs = unary() else { return nil }
                    value = rhs * (1 - value)
                } else {
                    bareFraction = percent
                }
            }
            return value
        }

        private mutating func atWord(_ word: String) -> Bool {
            let start = i
            defer { i = start }
            return matchWord(word)
        }

        private mutating func matchWord(_ word: String) -> Bool {
            skipSpaces()
            let w = Array(word)
            guard i + w.count <= chars.count, Array(chars[i..<(i + w.count)]) == w else { return false }
            let after = i + w.count
            if after < chars.count, chars[after].isLetter { return false }
            i = after
            return true
        }

        /// primary := number | "(" sum ")" | "sqrt" primary | "pi". A currency sign before a number is
        /// skipped ("$80/4"), and "k" or "m" right after one is thousands or millions ("5k*3").
        private mutating func primary() -> Double? {
            if matchWord("sqrt") || matchWord("√") {
                sawOperator = true
                guard depth < 32 else { return nil }
                depth += 1
                defer { depth -= 1 }
                guard let value = primary(), value >= 0 else { return nil }
                return value.squareRoot()
            }
            if matchWord("pi") || matchWord("π") { return Double.pi }
            guard var c = peek() else { return nil }
            if "$€£¥".contains(c) {
                i += 1
                guard i < chars.count, chars[i].isASCII, chars[i].isNumber else { return nil }
                c = chars[i]
            }
            if c == "(" {
                guard depth < 32 else { return nil }
                depth += 1
                i += 1
                guard let value = expression(), peek() == ")" else { return nil }
                i += 1
                depth -= 1
                return value
            }
            guard let value = number() else { return nil }
            if i < chars.count, chars[i] == "k" || chars[i] == "m", i + 1 == chars.count || !chars[i + 1].isLetter {
                i += 1
                return value * (chars[i - 1] == "k" ? 1_000 : 1_000_000)
            }
            return value
        }

        /// Digits with "." or "," inside. A comma is a thousands separator when every group after it
        /// has exactly 3 digits (and the locale doesn't use "," for decimals); a decimal comma only
        /// where the locale's decimal separator is ",". Anything unclear is not a number.
        private mutating func number() -> Double? {
            let start = i
            while i < chars.count {
                let c = chars[i]
                if c.isASCII, c.isNumber {
                    i += 1
                } else if (c == "." || c == ","), i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isNumber, i > start {
                    i += 1
                } else {
                    break
                }
            }
            guard i > start else { return nil }
            return Self.value(of: String(chars[start..<i]), decimalSeparator: decimalSeparator)
        }

        static func value(of token: String, decimalSeparator: Character) -> Double? {
            let commaDecimal = decimalSeparator == ","
            let dots = token.filter { $0 == "." }.count, commas = token.filter { $0 == "," }.count
            func grouped(_ integer: Substring, by separator: Character) -> String? {
                let groups = integer.split(separator: separator, omittingEmptySubsequences: false)
                guard groups.count > 1, (1...3).contains(groups[0].count), groups[0].first != "0" || groups[0].count == 1,
                      groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
                return groups.joined()
            }
            if dots == 0, commas == 0 { return Double(token) }
            if dots > 0, commas > 0 {
                // The later one is the decimal mark, the other groups thousands.
                guard let last = token.lastIndex(where: { $0 == "." || $0 == "," }) else { return nil }
                let mark = token[last], group: Character = mark == "." ? "," : "."
                guard (mark == "." ? dots : commas) == 1, let integer = grouped(token[..<last], by: group) else { return nil }
                return Double(integer + "." + token[token.index(after: last)...])
            }
            let separator: Character = dots > 0 ? "." : ","
            let count = dots > 0 ? dots : commas
            let isDecimalHere = separator == decimalSeparator
            if count > 1 {
                guard let integer = grouped(Substring(token), by: separator) else { return nil }
                return Double(integer)
            }
            let parts = token.split(separator: separator, omittingEmptySubsequences: false)
            let looksGrouped = parts[1].count == 3 && (1...3).contains(parts[0].count) && parts[0].first != "0"
            if separator == "." {
                // "1.000" where "." groups thousands is unclear; otherwise a typed "." is a decimal point.
                if commaDecimal, looksGrouped { return nil }
                return Double(token)
            }
            if isDecimalHere { return looksGrouped ? nil : Double(parts[0] + "." + parts[1]) }
            return looksGrouped ? Double(parts[0] + parts[1]) : nil
        }
    }
}
