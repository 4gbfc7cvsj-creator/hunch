// Date and time macros: today, tomorrow, weekdays, offsets like +3d or "in 3 days", days like "dec 25". English keywords; the output
// follows the user's locale. Pure given the clock, calendar and locale passed in.
import Foundation

public enum MacroDates {
    enum Style: Equatable { case date, time, dateTime }
    enum Format: String { case standard, short, long, iso, h24 = "24h" }
    /// "2 weeks from now" plus a format word.
    private static let maxWords = 5

    /// The text for `query`, or nil when it isn't a date or time.
    public static func evaluate(_ query: String, now: Date, calendar: Calendar, locale: Locale) -> String? {
        // Spaces separate words; so does "-" inside a word ("next-fri"), but not a leading sign ("-2w").
        var words = query.lowercased().split(separator: " ").flatMap { word -> [String] in
            word.first?.isLetter == true && !DateCodes.isCodeWord(String(word)) ? word.split(separator: "-").map(String.init) : [String(word)]
        }
        guard !words.isEmpty else { return nil }
        // Custom codes after the date words: "today mmdd", "tmrw mmmd hhmm", "today dd.mm.yyyy 24h".
        var force24 = false
        var codeWords: [String] = []
        while words.count > 1, codeWords.count < 4 {
            if !force24, words.last == "24h" {
                force24 = true
            } else if DateCodes.isCodeWord(words.last!) {
                codeWords.insert(words.last!, at: 0)
            } else {
                break
            }
            words.removeLast()
        }
        if !codeWords.isEmpty {
            guard words.count <= maxWords, let (date, _) = resolve(words, now: now, calendar: calendar),
                  let pattern = DateCodes.pattern(codeWords, force24: force24, locale: locale) else { return nil }
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = locale
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            return f.string(from: date)
        }
        if force24 { words.append("24h") }
        guard words.count <= maxWords else { return nil }
        var format = Format.standard
        if words.count > 1, let f = Format(rawValue: words.last!) {
            format = f
            words.removeLast()
        }
        guard let (date, style) = resolve(words, now: now, calendar: calendar) else { return nil }
        return render(date, style: style, format: format, calendar: calendar, locale: locale)
    }

    private static func resolve(_ words: [String], now: Date, calendar: Calendar) -> (Date, Style)? {
        let joined = words.joined(separator: " ")
        switch joined {
        case "today", "date", "tdy": return (now, .date)
        case "tomorrow", "tmrw", "tmr": return pair(calendar.date(byAdding: .day, value: 1, to: now), .date)
        case "yesterday", "yday": return pair(calendar.date(byAdding: .day, value: -1, to: now), .date)
        case "now", "time": return (now, .time)
        case "datetime", "date time": return (now, .dateTime)
        case "day after tomorrow", "the day after tomorrow", "overmorrow":
            return pair(calendar.date(byAdding: .day, value: 2, to: now), .date)
        case "day before yesterday", "the day before yesterday":
            return pair(calendar.date(byAdding: .day, value: -2, to: now), .date)
        case "next week": return pair(calendar.date(byAdding: .weekOfYear, value: 1, to: now), .date)
        case "last week": return pair(calendar.date(byAdding: .weekOfYear, value: -1, to: now), .date)
        case "next month": return pair(calendar.date(byAdding: .month, value: 1, to: now), .date)
        case "last month": return pair(calendar.date(byAdding: .month, value: -1, to: now), .date)
        case "next year": return pair(calendar.date(byAdding: .year, value: 1, to: now), .date)
        case "last year": return pair(calendar.date(byAdding: .year, value: -1, to: now), .date)
        case "end of month", "eom": return pair(lastDay(of: .month, now: now, calendar: calendar), .date)
        case "end of year", "eoy": return pair(lastDay(of: .year, now: now, calendar: calendar), .date)
        default: break
        }
        if words.count == 1, let found = offset(words[0], now: now, calendar: calendar) { return found }
        if let found = spelledOffset(words, now: now, calendar: calendar) { return found }
        if let day = monthDay(words, now: now, calendar: calendar) { return (day, .date) }
        // "fri", "next fri", "last monday", "this sat"
        var which = "this"
        var dayWord = words[0]
        if words.count == 2, ["next", "last", "this"].contains(words[0]) {
            which = words[0]
            dayWord = words[1]
        } else if words.count != 1 {
            return nil
        }
        guard let weekday = weekday(dayWord) else { return nil }
        return pair(weekdayDate(weekday, which: which, now: now, calendar: calendar), .date)
    }

    /// "+3d", "-2w", "+1m", "+1y", "+2h", "+30min" (also spelled out: "+3days", "+2weeks").
    private static func offset(_ word: String, now: Date, calendar: Calendar) -> (Date, Style)? {
        guard let sign = word.first, sign == "+" || sign == "-" else { return nil }
        let rest = word.dropFirst()
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty, digits.count <= 4, let n = Int(digits) else { return nil }
        return moved(by: sign == "+" ? n : -n, unit: String(rest.dropFirst(digits.count)), now: now, calendar: calendar)
    }

    /// "in 3 days", "in a week", "in 2 hours"; "3 days ago", "an hour ago"; "2 weeks from now", "a week from today".
    private static func spelledOffset(_ words: [String], now: Date, calendar: Calendar) -> (Date, Style)? {
        var amount: String, unit: String, sign = 1
        switch words.count {
        case 3 where words[0] == "in": (amount, unit) = (words[1], words[2])
        case 3 where words[2] == "ago": (amount, unit, sign) = (words[0], words[1], -1)
        case 4 where words[2] == "from" && (words[3] == "now" || words[3] == "today"): (amount, unit) = (words[0], words[1])
        default: return nil
        }
        if amount == "a" || amount == "an" { amount = "1" }
        // Spelled out here: a lone "m" or "d" after a space is a format code.
        guard (1...4).contains(amount.count), amount.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(amount), unit.count > 1
        else { return nil }
        return moved(by: sign * n, unit: unit, now: now, calendar: calendar)
    }

    /// `now` moved by `n` units. Hours and minutes give a time, with the date when it lands on another day.
    private static func moved(by n: Int, unit: String, now: Date, calendar: Calendar) -> (Date, Style)? {
        let component: Calendar.Component
        switch unit {
        case "d", "day", "days": component = .day
        case "w", "wk", "wks", "week", "weeks": component = .weekOfYear
        case "m", "mo", "month", "months": component = .month
        case "y", "yr", "yrs", "year", "years": component = .year
        case "h", "hr", "hrs", "hour", "hours": component = .hour
        case "min", "mins", "minute", "minutes": component = .minute
        default: return nil
        }
        guard let date = calendar.date(byAdding: component, value: n, to: now) else { return nil }
        guard component == .hour || component == .minute else { return (date, .date) }
        return (date, calendar.isDate(date, inSameDayAs: now) ? .time : .dateTime)
    }

    private static func lastDay(of unit: Calendar.Component, now: Date, calendar: Calendar) -> Date? {
        calendar.dateInterval(of: unit, for: now).flatMap { calendar.date(byAdding: .day, value: -1, to: $0.end) }
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                                 "september", "october", "november", "december"]

    /// "dec 25", "25 december", "jan 5th 2028": without a year, today or the next time that day comes.
    private static func monthDay(_ words: [String], now: Date, calendar: Calendar) -> Date? {
        guard words.count == 2 || words.count == 3 else { return nil }
        func month(_ w: String) -> Int? {
            if w == "sept" { return 9 }
            return w.count >= 3 ? months.firstIndex { $0.hasPrefix(w) }.map { $0 + 1 } : nil
        }
        func day(_ w: String) -> Int? {
            var d = w.hasSuffix(",") ? String(w.dropLast()) : w
            for suffix in ["st", "nd", "rd", "th"] where d.hasSuffix(suffix) { d = String(d.dropLast(2)); break }
            return (1...2).contains(d.count) && d.allSatisfy { $0.isASCII && $0.isNumber } ? Int(d) : nil
        }
        guard let (m, d) = month(words[0]).flatMap({ m in day(words[1]).map { (m, $0) } })
                ?? month(words[1]).flatMap({ m in day(words[0]).map { (m, $0) } }) else { return nil }
        var years = [calendar.component(.year, from: now)]
        if words.count == 3 {
            guard words[2].count == 4, let y = Int(words[2]), y > 0 else { return nil }
            years = [y]
        } else {
            years += (1...8).map { years[0] + $0 }   // feb 29 waits for a leap year
        }
        for y in years {
            guard let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
                  calendar.component(.month, from: date) == m, calendar.component(.day, from: date) == d else { continue }
            if words.count == 3 || calendar.startOfDay(for: date) >= calendar.startOfDay(for: now) { return date }
        }
        return nil
    }

    /// Calendar weekday (Sunday = 1) for a name or its first three letters.
    private static func weekday(_ word: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        guard word.count >= 3 else { return nil }
        for (index, name) in names.enumerated() where name.hasPrefix(word) { return index + 1 }
        return nil
    }

    /// "this": today or the coming one; "next": strictly after today; "last": strictly before today.
    private static func weekdayDate(_ weekday: Int, which: String, now: Date, calendar: Calendar) -> Date? {
        let today = calendar.component(.weekday, from: now)
        var delta = (weekday - today + 7) % 7
        switch which {
        case "next": if delta == 0 { delta = 7 }
        case "last": delta = delta == 0 ? -7 : delta - 7
        default: break
        }
        return calendar.date(byAdding: .day, value: delta, to: now)
    }

    private static func pair(_ date: Date?, _ style: Style) -> (Date, Style)? {
        date.map { ($0, style) }
    }

    private static func render(_ date: Date, style: Style, format: Format, calendar: Calendar, locale: Locale) -> String {
        if format == .iso {
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = style == .date ? "yyyy-MM-dd" : style == .time ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
            return f.string(from: date)
        }
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = locale
        f.timeZone = calendar.timeZone
        let dateStyle: DateFormatter.Style = format == .short ? .short : format == .long ? .full : .medium
        switch style {
        case .date:
            f.dateStyle = dateStyle
            f.timeStyle = .none
        case .time:
            f.dateStyle = .none
            f.timeStyle = .short
        case .dateTime:
            f.dateStyle = dateStyle
            f.timeStyle = .short
        }
        if format == .h24, style != .date {
            let datePart = style == .dateTime ? (DateFormatter.dateFormat(fromTemplate: "yMMMd", options: 0, locale: locale) ?? "") + " " : ""
            f.dateFormat = datePart + "HH:mm"
        }
        return f.string(from: date)
    }
}

/// Custom date and time codes, agreed with the user 2026-12-04: `yyyy`/`yy` year, `m`/`mm` month number,
/// `mmm` Dec, `mmmm` December, `d`/`dd` day, `ddd` Fri, `dddd` Friday, `h`/`hh` hour, `mm` minutes,
/// `ss` seconds. `mm` (or `m`) is minutes right after an hour code or right before `ss`, the month
/// anywhere else. Codes written together or with spaces only (`mmdd`, `mmmd hhmm`) go through the
/// locale's template, so order and separators follow the user's region; with punctuation between them
/// (`mm-dd`, `dd.mm.yyyy`, `mmm d, yyyy`, `h:mm`) they're used as written. Hours follow the locale's
/// 12/24-hour clock (AM/PM added on its own) unless `24h` is given.
enum DateCodes {
    static let codeLetters: Set<Character> = ["y", "m", "d", "h", "s"]
    static let separators: Set<Character> = ["-", ".", "/", ":", ","]

    enum Token: Equatable {
        case code(Character, Int)
        case separator(Character)
    }

    /// Letters and punctuation only, at least one code, every run a valid length.
    static func isCodeWord(_ word: String) -> Bool {
        guard let tokens = tokens(word) else { return false }
        return tokens.contains { if case .code = $0 { true } else { false } }
    }

    static func tokens(_ word: String) -> [Token]? {
        var out: [Token] = []
        for c in word {
            if codeLetters.contains(c) {
                if case .code(let letter, let n)? = out.last, letter == c {
                    out[out.count - 1] = .code(c, n + 1)
                } else {
                    out.append(.code(c, 1))
                }
            } else if separators.contains(c) {
                out.append(.separator(c))
            } else {
                return nil
            }
        }
        for token in out {
            guard case .code(let c, let n) = token else { continue }
            switch c {
            case "y": guard n == 2 || n == 4 else { return nil }
            case "m", "d": guard n <= 4 else { return nil }
            case "h", "s": guard n <= 2 else { return nil }
            default: return nil
            }
        }
        return out
    }

    /// The DateFormatter pattern for `words`, or nil.
    static func pattern(_ words: [String], force24: Bool, locale: Locale) -> String? {
        var tokens: [Token] = []
        for (index, word) in words.enumerated() {
            guard let t = Self.tokens(word) else { return nil }
            if index > 0 { tokens.append(.separator(" ")) }
            tokens += t
        }
        let codes = tokens.compactMap { token -> (Character, Int)? in
            if case .code(let c, let n) = token { return (c, n) } else { return nil }
        }
        let asWritten = tokens.contains { if case .separator(let c) = $0 { c != " " } else { false } }
        let uses24 = force24 || (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)
            .map { $0.contains("H") || $0.contains("k") } ?? false)
        // Which m runs are minutes: right after an hour code or right before seconds.
        var minutes = Set<Int>()
        for (i, code) in codes.enumerated() where code.0 == "m" && code.1 <= 2 {
            if (i > 0 && codes[i - 1].0 == "h") || (i + 1 < codes.count && codes[i + 1].0 == "s") { minutes.insert(i) }
        }
        func field(_ index: Int, template: Bool) -> String {
            let (c, n) = codes[index]
            switch c {
            case "y": return n == 2 ? "yy" : (template ? "y" : "yyyy")
            case "m": return minutes.contains(index) ? "mm" : String(repeating: "M", count: n)
            case "d": return n <= 2 ? String(repeating: "d", count: n) : String(repeating: "E", count: n == 3 ? 3 : 4)
            case "h":
                if uses24 { return String(repeating: "H", count: n) }
                return String(repeating: template ? "j" : "h", count: n)
            default: return "ss"
            }
        }
        if !asWritten {
            // Each word through the template on its own, joined by a space: "mmmd hhmm" → Dec 5 2:30 PM.
            var parts: [String] = []
            var index = 0
            for word in words {
                let count = Self.tokens(word)?.count ?? 0
                let template = (index..<index + count).map { field($0, template: true) }.joined()
                index += count
                guard let part = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) else {
                    return nil
                }
                // The locale's pattern pads the hour its own way; h is unpadded, hh padded, always.
                let hourWidth = Self.tokens(word)?.compactMap { token -> Int? in
                    if case .code("h", let n) = token { n } else { nil }
                }.first
                parts.append(hourWidth.map { setHourWidth(part, $0) } ?? part)
            }
            return parts.joined(separator: " ")
        }
        // Where the locale puts AM/PM relative to the hour (en: after, ja/zh: before).
        let clockPattern = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: locale) ?? "h:mm a"
        // "a" is AM/PM; some locales (zh) use "B", the flexible day period, in the same place.
        let ampmLetter = clockPattern.firstIndex(where: { $0 == "a" || $0 == "B" })
        let ampmFirst = {
            guard let a = ampmLetter,
                  let h = clockPattern.firstIndex(where: { "hHkK".contains($0) }) else { return false }
            return a < h
        }()
        let gap = ampmFirst ? String(clockPattern[(ampmLetter.map { clockPattern.index(after: $0) } ?? clockPattern.startIndex)..<(clockPattern.firstIndex(where: { "hHkK".contains($0) }) ?? clockPattern.startIndex)]) : " "
        // The time run: the hour, then ":" + minutes/seconds pairs after it.
        var hourToken: Int?
        var runEnd = 0
        for (index, token) in tokens.enumerated() {
            if hourToken == nil, case .code("h", _) = token { hourToken = index; runEnd = index; continue }
            if hourToken != nil, index == runEnd + 2, case .separator(":") = tokens[index - 1],
               case .code(let c, _) = token, c == "m" || c == "s" { runEnd = index }
        }
        var out = ""
        var codeIndex = 0
        for (index, token) in tokens.enumerated() {
            switch token {
            case .code:
                if !uses24, ampmFirst, index == hourToken { out += "a" + gap }
                out += field(codeIndex, template: false)
                codeIndex += 1
                if !uses24, !ampmFirst, hourToken != nil, index == runEnd { out += " a" }
            case .separator(let c):
                out += c == " " ? " " : "'\(c)'"
            }
        }
        return out
    }

    /// `pattern` with its hour field (h, H, k or K) set to `width` letters.
    static func setHourWidth(_ pattern: String, _ width: Int) -> String {
        var out = ""
        var quoted = false
        var done = false
        var run: Character?
        for c in pattern {
            if c == "'" { quoted.toggle() }
            if !quoted, !done, "hHkK".contains(c) {
                if run == nil { out += String(repeating: c, count: width); run = c }
                continue
            }
            if run != nil { done = true }
            out.append(c)
        }
        return out
    }
}
