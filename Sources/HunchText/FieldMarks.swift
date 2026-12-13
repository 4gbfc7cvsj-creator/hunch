import Foundation

/// The field's own style of apostrophes, double quotes and dashes. Many hosts turn what is typed
/// into typographic marks (TextEdit's Smart Quotes: `'` → `’`, `"` → `“`/`”`; Smart Dashes: `--` → `—`),
/// and the model writes whichever it likes. A difference of style alone is no change: the reread
/// compares words in `plain` form and writes its real fixes in the field's style (`matched`), so it
/// never retypes a word only to put its marks back the way the host just turned them.
public struct FieldMarks: Sendable, Equatable {
    /// `’` or `'`.
    public var apostrophe: Character
    /// Double quotes as `“…”` rather than `"…"`.
    public var curlyDoubles: Bool
    /// Dashes as `—` rather than `--`.
    public var emDash: Bool

    public init(apostrophe: Character = "'", curlyDoubles: Bool = false, emDash: Bool = false) {
        self.apostrophe = apostrophe
        self.curlyDoubles = curlyDoubles
        self.emDash = emDash
    }

    /// The style of `text` (the paragraph's typed text and the text before it): each mark by what
    /// the text uses more of; straight when it uses neither.
    public static func of(_ text: String) -> FieldMarks {
        let tail = text.suffix(1000)
        var curly = 0, straight = 0, curlyQ = 0, straightQ = 0
        for c in tail {
            switch c {
            case "’", "‘": curly += 1
            case "'": straight += 1
            case "“", "”": curlyQ += 1
            case "\"": straightQ += 1
            default: break
            }
        }
        let em = tail.contains("—"), doubleHyphen = tail.contains("--")
        return FieldMarks(apostrophe: curly > straight ? "’" : "'", curlyDoubles: curlyQ > straightQ,
                          emDash: em && !doubleHyphen)
    }

    /// `s` with every style variant in one form, for comparing: `’ ‘ ʼ` → `'`, `“ ” „` → `"`,
    /// `— –` → `--`, `…` → `...`.
    public static func plain(_ s: String) -> String {
        guard s.contains(where: { "’‘ʼ“”„—–…".contains($0) }) else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "’", "‘", "ʼ": out.append("'")
            case "“", "”", "„": out.append("\"")
            case "—", "–": out += "--"
            case "…": out += "..."
            default: out.append(c)
            }
        }
        return out
    }

    /// Whether `a` and `b` differ in mark style only (or not at all).
    public static func sameButStyle(_ a: String, _ b: String) -> Bool { a == b || plain(a) == plain(b) }

    /// One word (no whitespace) with its marks in this style.
    public func restyled(_ word: String) -> String {
        let chars = Array(word)
        guard chars.contains(where: { "'’‘\"“”-—".contains($0) }) else { return word }
        var out = ""
        var i = 0
        // Opening: nothing but opening marks before it in the word.
        func opens(_ k: Int) -> Bool { chars[..<k].allSatisfy { "([{\"“'‘".contains($0) } }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "'", "’", "‘":
                if apostrophe == "'" { out.append("'") }
                else {
                    let nextIsLetter = i + 1 < chars.count && chars[i + 1].isLetter
                    // A quote opened before a word ('so' → ‘so’); everything else is an apostrophe or a closer.
                    out.append(c != "’" && opens(i) && nextIsLetter ? "‘" : "’")
                }
            case "\"", "“", "”":
                if !curlyDoubles { out.append("\"") }
                else if c == "\"" { out.append(opens(i) ? "“" : "”") }
                else { out.append(c) }
            case "-" where i + 1 < chars.count && chars[i + 1] == "-" && emDash:
                out.append("—")
                i += 1
            case "—" where !emDash:
                out += "--"
            default:
                out.append(c)
            }
            i += 1
        }
        return out
    }

    /// The model's `revised` text in the field's style: a word that matches a word of `typed` but for
    /// its marks takes the typed form exactly; any other word gets its marks in `style`.
    /// Whitespace is kept as it is.
    public static func matched(_ revised: String, typed: String, style: FieldMarks) -> String {
        var typedForms: [String: String] = [:]
        for w in typed.split(whereSeparator: \.isWhitespace) {
            let p = plain(String(w))
            if typedForms[p] == nil { typedForms[p] = String(w) }
        }
        var out = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            out += typedForms[plain(word)] ?? style.restyled(word)
            word = ""
        }
        for c in revised {
            if c.isWhitespace { flush(); out.append(c) } else { word.append(c) }
        }
        flush()
        return out
    }
}
