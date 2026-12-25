// Currency conversion in the units macro: "100 usd to twd", "$20 in eur", "100 美金 -> 台幣".
// Rates come from the app (Frankfurter, cached for a day); this file only reads the query, converts
// with given rates and formats the result in symbol style ("NT$3,215"). Pure.
import Foundation

/// Exchange rates against one base currency, as fetched on `date`.
public struct CurrencyRates: Codable, Sendable, Equatable {
    /// ISO code → units of that currency per one `base` (the base itself is 1).
    public var rates: [String: Double]
    public var base: String
    /// The rates' own date ("2026-12-10"), as the source gives it.
    public var date: String
    /// When Hunch fetched them.
    public var fetchedAt: Date

    public init(base: String, rates: [String: Double], date: String, fetchedAt: Date) {
        self.base = base
        var all = rates
        all[base] = 1
        self.rates = all
        self.date = date
        self.fetchedAt = fetchedAt
    }

    /// `amount` of `from` in `to`, or nil when either rate is missing.
    public func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let f = rates[from], let t = rates[to], f > 0, t > 0 else { return nil }
        return amount / f * t
    }

    /// Fetched long enough ago to fetch again.
    public func isStale(now: Date, maxAge: TimeInterval = MacroCurrency.maxAge) -> Bool {
        now.timeIntervalSince(fetchedAt) >= maxAge || now < fetchedAt
    }
}

public enum MacroCurrency {
    /// Rates are fetched at most this often.
    public static let maxAge: TimeInterval = 86_400

    /// A currency query: the amount and both ISO codes.
    public struct Query: Equatable, Sendable {
        public var amount: Double
        public var from: String
        public var to: String
    }

    /// Reads "100 usd to twd" (also `in`, `into`, `as`, `=`, `->`, `→`; "10k usd"; "usd to eur" for one; codes, symbols, English and Chinese names).
    /// nil when it isn't one, or both sides are the same currency.
    public static func parse(_ query: String) -> Query? {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 60 else { return nil }
        for (left, right) in splits(text) {
            guard let (amount, from) = amount(left), let to = currency(right) else { continue }
            guard from != to else { return nil }
            return Query(amount: amount, from: from, to: to)
        }
        return nil
    }

    /// The converted amount in symbol style, or nil when a rate is missing.
    public static func evaluate(_ query: Query, rates: CurrencyRates) -> String? {
        guard let value = rates.convert(query.amount, from: query.from, to: query.to), value.isFinite else { return nil }
        return format(value, code: query.to)
    }

    /// "NT$3,215", "$3.11", "€46.06", "¥15,520". From 1,000 up no decimals; below 1, enough decimals
    /// for two significant digits.
    public static func format(_ value: Double, code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        // en_US names currencies most plainly: NT$, HK$, CA$, A$, ¥, € (a Taiwan locale writes TWD as plain $).
        formatter.locale = Locale(identifier: "en_US")
        formatter.currencyCode = code
        // Decide the digits on the amount as it will show: 999.999 rounds to 1,000 and is shown as one.
        let cents = (abs(value) * 100).rounded() / 100
        let magnitude = cents >= 1000 ? cents.rounded() : abs(value)
        if magnitude >= 1000 {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 0
        } else if magnitude > 0, magnitude < 1 {
            let digits = max(formatter.maximumFractionDigits, 1 - Int(floor(log10(magnitude))))
            formatter.maximumFractionDigits = min(digits, 10)
            formatter.minimumFractionDigits = min(formatter.minimumFractionDigits, formatter.maximumFractionDigits)
        }
        // The sign goes in front of everything (formatted without it, put back after).
        var out = formatter.string(from: NSNumber(value: abs(value))) ?? "\(abs(value)) \(code)"
        // A plain code (SGD 12.50) reads better after the number, like the unit macro's results.
        if out.hasPrefix(code), let range = out.range(of: code) {
            out = out[range.upperBound...].trimmingCharacters(in: .whitespaces) + " " + code
        }
        out = out.replacingOccurrences(of: "\u{00A0}", with: " ")
        let shownZero = !out.contains(where: { $0.isNumber && $0 != "0" })
        return value < 0 && !shownZero ? "-" + out : out
    }

    /// Every way to split on a separator (`MacroUnits.separators`), the last one first.
    private static func splits(_ text: String) -> [(String, String)] {
        let lower = text.lowercased()
        guard lower.count == text.count else { return [] }
        var found: [(Int, String, String)] = []
        for separator in MacroUnits.separators {
            var from = lower.startIndex
            while let range = lower.range(of: separator, range: from..<lower.endIndex) {
                let left = String(lower[..<range.lowerBound]), right = String(lower[range.upperBound...])
                if !left.trimmingCharacters(in: .whitespaces).isEmpty,
                   !right.trimmingCharacters(in: .whitespaces).isEmpty {
                    found.append((lower.distance(from: lower.startIndex, to: range.lowerBound), left, right))
                }
                from = lower.index(after: range.lowerBound)
            }
        }
        return found.sorted { $0.0 > $1.0 }.map { ($0.1, $0.2) }
    }

    /// "100 usd", "100usd", "$100", "us$ 100", "1,000.50 歐元" → (amount, code).
    private static func amount(_ text: String) -> (Double, String)? {
        let t = text.trimmingCharacters(in: .whitespaces)
        // A symbol or name first, then the number.
        if let start = t.firstIndex(where: { $0.isASCII && $0.isNumber }), start > t.startIndex {
            let word = String(t[..<start]).trimmingCharacters(in: .whitespaces)
            let rest = String(t[start...])
            if let code = currency(word), let (value, after) = number(rest),
               after.trimmingCharacters(in: .whitespaces).isEmpty {
                return (value, code)
            }
        }
        // The number, then the currency.
        if let (value, after) = number(t) { return currency(after).map { (value, $0) } }
        // No number: one of it ("usd to eur"). Only well-known ones; many codes are English words (ALL, TOP, TRY).
        guard let code = currency(t), t.count > 1, plainCodes.contains(code) else { return nil }
        return (1, code)
    }

    static let plainCodes: Set<String> = ["USD", "EUR", "GBP", "JPY", "CNY", "TWD", "HKD", "KRW", "AUD", "CAD", "SGD",
                                          "NZD", "INR", "THB", "CHF", "MXN", "BRL"]

    /// A leading number ("1,000.5", "-3", "10k", "1.5m") and what follows it.
    private static func number(_ text: String) -> (Double, String)? {
        var end = text.startIndex
        if end < text.endIndex, text[end] == "-" { end = text.index(after: end) }
        var raw = ""
        while end < text.endIndex, text[end].isASCII, text[end].isNumber || text[end] == "." || text[end] == "," {
            raw.append(text[end])
            end = text.index(after: end)
        }
        let sign = text.hasPrefix("-") ? "-" : ""
        guard let digits = plainNumber(raw), var value = Double(sign + digits), value.isFinite else { return nil }
        if end < text.endIndex, let scale = ["k": 1_000.0, "m": 1_000_000][String(text[end])] {
            let next = text.index(after: end)
            if next == text.endIndex || text[next].isWhitespace {
                value *= scale
                end = next
            }
        }
        return (value, String(text[end...]))
    }

    /// `raw` (digits with "." and ",") as a plain decimal ("1234.5"), or nil when it can't be read
    /// for sure. Groups of three are thousands ("1,000", "1.000.000"); with both marks the last one is
    /// the decimal point ("1,234.50", "1.234,50"); a lone comma before one or two digits is a decimal
    /// comma ("1,5", "12,50").
    static func plainNumber(_ raw: String) -> String? {
        guard raw.contains(where: \.isNumber), raw.first?.isNumber == true else { return nil }
        func grouped(_ s: Substring, by mark: Character) -> String? {
            let parts = s.split(separator: mark, omittingEmptySubsequences: false)
            guard parts.count > 1, let first = parts.first, (1...3).contains(first.count),
                  parts.dropFirst().allSatisfy({ $0.count == 3 }) else { return parts.count == 1 ? String(s) : nil }
            return parts.joined()
        }
        let commas = raw.filter { $0 == "," }.count, dots = raw.filter { $0 == "." }.count
        switch (commas, dots) {
        case (0, 0), (0, 1):
            return raw
        case (0, _):
            return grouped(Substring(raw), by: ".")
        case (_, 0):
            if let whole = grouped(Substring(raw), by: ",") { return whole }
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[1].count) else { return nil }
            return parts[0] + "." + parts[1]
        default:
            let decimal: Character = raw.lastIndex(of: ",")! > raw.lastIndex(of: ".")! ? "," : "."
            let group: Character = decimal == "," ? "." : ","
            guard raw.filter({ $0 == decimal }).count == 1, let at = raw.lastIndex(of: decimal),
                  let whole = grouped(raw[..<at], by: group) else { return nil }
            let fraction = raw[raw.index(after: at)...]
            guard !fraction.isEmpty, fraction.allSatisfy(\.isNumber) else { return nil }
            return whole + "." + fraction
        }
    }

    /// An ISO code, symbol or name → ISO code.
    static func currency(_ word: String) -> String? {
        let key = word.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        if let code = names[key] { return code }
        // Plurals: "dollars", "euros", "pesos".
        if key.count >= 4, key.hasSuffix("s"), let code = names[String(key.dropLast())] { return code }
        if key.count == 3, key.allSatisfy({ $0.isASCII && $0.isLetter }) {
            let code = key.uppercased()
            if isoCodes.contains(code) { return code }
        }
        return nil
    }

    /// ISO 4217 codes the system knows (crypto isn't among them).
    static let isoCodes: Set<String> = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    /// Symbols and common names (lowercased) → ISO code.
    static let names: [String: String] = {
        var t: [String: String] = [:]
        func add(_ code: String, _ words: [String]) { for w in words { t[w] = code } }
        add("USD", ["$", "us$", "dollar", "buck", "us dollar", "american dollar", "美金", "美元"])
        add("EUR", ["€", "euro", "歐元", "欧元"])
        add("GBP", ["£", "pound", "pound sterling", "sterling", "quid", "英鎊", "英镑"])
        add("JPY", ["¥", "円", "yen", "日圓", "日元", "日幣", "日币"])
        add("CNY", ["cn¥", "rmb", "yuan", "renminbi", "人民幣", "人民币"])
        add("TWD", ["nt$", "nt", "ntd", "taiwan dollar", "new taiwan dollar", "nt dollar",
                    "台幣", "臺幣", "新台幣", "新臺幣", "台币", "新台币"])
        add("HKD", ["hk$", "hong kong dollar", "hk dollar", "港幣", "港元", "港币"])
        add("KRW", ["₩", "won", "韓元", "韓圜", "韩元"])
        add("AUD", ["a$", "au$", "australian dollar", "aussie dollar", "澳幣", "澳元", "澳币"])
        add("CAD", ["c$", "ca$", "canadian dollar", "加幣", "加元", "加币"])
        add("SGD", ["s$", "singapore dollar", "新幣", "新加坡幣", "新币"])
        add("NZD", ["nz$", "new zealand dollar", "紐幣", "纽币"])
        add("INR", ["₹", "rupee", "indian rupee", "盧比", "卢比"])
        add("THB", ["฿", "baht", "泰銖", "泰铢"])
        add("CHF", ["swiss franc", "franc", "瑞士法郎"])
        add("MXN", ["mx$", "peso", "mexican peso"])
        add("BRL", ["r$", "real", "reais", "brazilian real"])
        add("VND", ["₫", "dong", "越南盾"])
        add("PHP", ["₱", "philippine peso"])
        add("TRY", ["₺", "lira", "turkish lira"])
        add("RUB", ["₽", "ruble", "rouble"])
        add("MYR", ["rm", "ringgit", "馬幣", "马币"])
        add("IDR", ["rupiah"])
        add("ILS", ["₪", "shekel"])
        add("PLN", ["zł", "zloty", "złoty"])
        add("ZAR", ["rand"])
        add("MOP", ["mop$", "澳門幣", "澳门币"])
        return t
    }()
}
