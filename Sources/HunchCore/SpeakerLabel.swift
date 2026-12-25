import Foundation

/// Speaker labels ("Me:", "Them:", a sender's name and a colon) in model output. The screen text
/// marks who wrote each chat line that way (`ChatSides` in HunchScreen), and a small model copies
/// the format: a reply came back as "Me: The app sends learned…", and a completion went on with
/// "one? Me: Yes, it's a new suite." Nobody types those labels into a message box.
public enum SpeakerLabel {
    /// The labels the screen pipeline writes for the two sides (`ChatSides.meLabel` / `themLabel`).
    public static let sideLabels: Set<String> = ["Me", "Them"]

    /// Sender names used as labels in the screen text: "Alex: …" at a line start, at most 30
    /// characters, no digits, starting uppercase, seen on at least two lines (one "Note: …" line in a
    /// document is not a chat label) or on one line of a screen that also has "Me:"/"Them:" lines.
    /// The side labels always count.
    public static func labels(inScreen screen: String?) -> Set<String> {
        var counts: [String: Int] = [:]
        for line in (screen ?? "").split(separator: "\n") {
            guard let label = lineLabel(line) else { continue }
            counts[label, default: 0] += 1
        }
        // With a "Me:" or "Them:" line on screen it is a labeled chat: one line is enough for a name. So is a
        // screen of name-labeled lines from two or more people (Slack, Teams: "Jordan Lee: …"), where the
        // writer's own name may show only once (crunch job 101).
        // Email headers ("From:", "To:", "Subject:") are not people (code-review-3 P2-4).
        let nameLines = counts.filter { !sideLabels.contains($0.key) && !headerWords.contains($0.key.lowercased()) }
        let chat = counts.keys.contains { sideLabels.contains($0) }
            || (nameLines.count >= 2 && nameLines.values.reduce(0, +) >= 3)
        // A name seen on one line only must read as a name: "One additional thought: you could…" or "Note: …" inside
        // someone's message is not a new speaker (the user, 2026-12-19).
        let names = counts.filter {
            (chat || $0.value >= 2) && !headerWords.contains($0.key.lowercased()) && ($0.value >= 2 || readsAsName($0.key))
        }.map(\.key)
        return sideLabels.union(names)
    }

    /// Every word starts with a capital ("Jordan Lee", not "One additional thought"), and a single word is not a
    /// common heading ("Note", "Update", "Pros").
    static func readsAsName(_ label: String) -> Bool {
        let words = label.split(separator: " ")
        guard words.allSatisfy({ $0.first?.isUppercase == true || nameParticles.contains($0.lowercased()) }) else { return false }
        return !(words.count == 1 && headingWords.contains(label.lowercased()))
    }

    /// Lowercase words inside a name ("Maria de Souza", "Ludwig van Beek").
    static let nameParticles: Set<String> = [
        "de", "da", "do", "dos", "das", "del", "della", "der", "den", "di", "du", "la", "le", "van", "von", "ter",
        "ten", "bin", "bint", "ibn", "al", "el", "y", "e",
    ]

    /// One-word headings that start lines inside a message, never a sender.
    static let headingWords: Set<String> = [
        "note", "notes", "update", "edit", "ps", "pss", "tip", "tips", "warning", "important", "summary",
        "example", "examples", "question", "questions", "answer", "answers", "pros", "cons", "step", "steps",
        "result", "results", "option", "options", "reason", "reasons", "problem", "solution", "fix", "issue",
        "todo", "done", "next", "status", "goal", "goals", "context", "idea", "ideas", "plan", "why", "how",
        "what", "when", "where", "who", "recommendation", "verdict", "conclusion", "background", "source",
        "sources", "caveat", "bonus", "also", "however", "translation", "output", "input", "error",
    ]

    /// The label a screen line starts with, if it has one shaped like a speaker label.
    public static func lineLabel(_ line: Substring) -> String? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let label = line[..<colon].trimmingCharacters(in: .whitespaces)
        let rest = line[line.index(after: colon)...]
        guard !label.isEmpty, label.count <= 30, label.first?.isUppercase == true,
              !label.contains(where: { $0.isNumber || ".•·-*#/\\[]()<>\"'".contains($0) }),
              label.split(separator: " ").count <= 3,
              rest.first.map({ $0 == " " || $0 == "\u{3000}" }) ?? false else { return nil }
        return label
    }

    /// `text` without a leading speaker label: "Me: Sounds good" → "Sounds good". Unchanged when it
    /// starts with anything else, or when the label is all there is.
    /// `ignoringCase`: also "me: sounds good" (a small model copying a lowercase thread writes the label in
    /// lowercase too; crunch job 99). Only for a leading label: mid-text, "tell them: no" is real writing.
    public static func stripLeading(_ text: String, labels: Set<String> = sideLabels,
                                    ignoringCase: Bool = false) -> String {
        guard let end = labelEnd(in: Substring(text), labels: labels, ignoringCase: ignoringCase) else { return text }
        let rest = text[end...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? text : rest
    }

    /// Whether `text` is just a window-chrome line copied from the screen, which a small model sometimes offers
    /// as the reply at an empty field. Only a whole screen line counts, and only these shapes:
    /// - a contact header: the other person's name with a chevron ("Riley ›", crunch job 99), or as OCR reads
    ///   the chevron ("Morgan )", "Morgan >", crunch job 115);
    /// - the initials avatar above it ("SL"): 1–3 capital letters on one of the screen's first two lines, not a
    ///   word people write on their own ("OK", "NO", "LOL");
    /// - a day-and-time stamp between messages ("Today 10:27 PM", "Saturday 2:14 PM", "Yesterday 7:21 PM");
    /// - a list-chat sender header ("Alex Morgan 9:40 AM", Slack) whose name heads a header line on the screen, even
    ///   with another time or spacing (crunch job 118).
    public static func isHeaderLine(_ text: String, screen: String?) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 40, let screen else { return false }
        let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if isSenderHeader(t, lines: lines) { return true }
        guard let at = lines.firstIndex(of: t) else { return false }
        if t.hasSuffix("›") { return true }
        if t.range(of: #"^\p{L}[\p{L}.' -]{0,30} [)>]$"#, options: .regularExpression) != nil, !t.contains("(") {
            return true
        }
        if t.range(of: #"^[A-Z]{1,3}$"#, options: .regularExpression) != nil, !initialsWords.contains(t) {
            return at < 2
        }
        return t.range(of: stampPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "Name 9:40 AM" where some screen line is "Name" + spaces + a time (crunch job 118).
    static func isSenderHeader(_ t: String, lines: [String]) -> Bool {
        let time = #"\s+\d{1,2}:\d{2}(\s?[AaPp]\.?[Mm]\.?)?$"#
        guard let r = t.range(of: time, options: .regularExpression) else { return false }
        let name = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 32, name.first?.isLetter == true,
              !name.contains(where: { ".,!?;:".contains($0) }) else { return false }
        // Only on a list-chat screen (two or more header lines, as `ThreadTone.listMessages` asks): one
        // "Dinner 7:00 PM" line is a message, and "Dinner 7:30" a reply to it (code-review-3 P2-1).
        guard lines.filter({ ThreadTone.listHeaderName($0) != nil }).count >= 2 else { return false }
        return lines.contains { line in
            guard line.hasPrefix(name), let lr = line.range(of: time, options: .regularExpression) else { return false }
            return line[..<lr.lowerBound].trimmingCharacters(in: .whitespaces) == name
        }
    }

    /// Email and form header words: never speaker labels.
    static let headerWords: Set<String> = ["from", "to", "cc", "bcc", "subject", "date", "sent", "reply-to"]

    /// Capital-letter words people send on their own, never taken for an initials avatar.
    static let initialsWords: Set<String> = ["OK", "K", "NO", "YES", "YA", "YO", "HI", "LOL", "OMG", "TY", "IDK",
                                             "BRB", "ILY", "NP", "NVM", "IMO", "TBH", "FYI", "WTF", "OMW", "THX",
                                             "Y", "N", "I", "A", "US", "UK", "AM", "PM", "OH", "AH", "HA", "OOF",
                                             "GG", "JK", "ETA", "PTO", "EOD", "TBD", "SG", "WFH", "OOO", "ASAP"]
    /// A message time stamp with its day: "Today 10:27 PM", "Yesterday 7:21 PM", "Saturday 2:14 PM",
    /// "Mon, Nov 3 at 9:15 AM", "12/3/26, 4:11 PM". A bare time ("5:00 PM") is not enough: it could be a reply.
    static let stampPattern = #"^(today|yesterday|(mon|tues|wednes|thurs|fri|satur|sun)day|(mon|tue|wed|thu|fri|sat|sun),? (jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d{1,2}|(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d{1,2}(, \d{4})?|\d{1,2}/\d{1,2}/\d{2,4}),? (at )?\d{1,2}:\d{2}( ?[ap]m)?$"#

    /// Where a completion turns into the next chat line: the index of the first speaker label after
    /// the start ("one? Me: Yes" → the index of "Me"). Nil when there is none. A label counts only
    /// after a space or line break, not inside a word ("Theme: …" has none).
    public static func nextTurnStart(in text: String, labels: Set<String> = sideLabels) -> String.Index? {
        var i = text.startIndex
        while i < text.endIndex {
            if i != text.startIndex, text[text.index(before: i)].isWhitespace,
               labelEnd(in: text[i...], labels: labels) != nil {
                return i
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// End of a label at the very start of `text` (just past the colon), or nil.
    static func labelEnd(in text: Substring, labels: Set<String>, ignoringCase: Bool = false) -> String.Index? {
        for label in labels where text.hasPrefix(label)
            || (ignoringCase && text.prefix(label.count).lowercased() == label.lowercased()) {
            var j = text.index(text.startIndex, offsetBy: label.count)
            while j < text.endIndex, text[j] == " " { j = text.index(after: j) }
            guard j < text.endIndex, text[j] == ":" || text[j] == "：" else { continue }
            let after = text.index(after: j)
            // "Me:" then a space (or the end): "Me:30" is not a label.
            if after == text.endIndex || text[after].isWhitespace { return after }
        }
        return nil
    }
}
