// The tone of the conversation on screen, read on the device (crunch job 77). Telling the model to
// "match the tone of my earlier messages" didn't hold up (gate 2026-12-03: it fixed formal chats and casual
// emails but lost where the writer's own register differs from the other side's), so Hunch reads the
// thread itself: simple signals (lowercase starts, slang, emoji, "!!", greetings, sign-offs, titles,
// contractions) per message, the writer's own messages weighing three times as much, and picks Casual or
// Formal. Nil when the screen holds no thread or the signals don't agree enough; the category's tone is
// used then.
import Foundation

public enum ThreadTone: String, Sendable, Equatable, Codable {
    case casual
    case formal

    /// One message on screen and whether the writer sent it.
    public struct Message: Sendable, Equatable {
        public var text: String
        public var mine: Bool
        public init(text: String, mine: Bool) {
            self.text = text
            self.mine = mine
        }
    }

    /// The tone note sent for this thread (in the tone's place, before the app's or site's notes).
    /// Drafts for the user (job 77), measured in eval/tone.
    public var instruction: String {
        switch self {
        case .casual: "This conversation is casual: write the way I write in it, relaxed and friendly, with contractions; lowercase and short replies are fine."
        case .formal: "This conversation is formal: write the way I write in it, polite and professional, in complete sentences with proper capitals and punctuation."
        }
    }

    /// The writer's own messages count this many times as much as the other side's.
    public static let ownWeight = 3.0
    /// The weighted score must reach this (casual) or its negative (formal) to pick a tone.
    public static let threshold = 1.5

    /// The tone of the thread in `screen`, nil when there's no thread or no clear tone. Only chat and email
    /// surfaces have threads; `writerName` marks the writer's own emails ("From: Alex Morgan").
    public static func of(screen: String?, surface: SurfaceKind, writerName: String?,
                          reader: Reader = .current) -> ThreadTone? {
        guard surface == .chat || surface == .email, let screen, !screen.isEmpty else { return nil }
        return pick(messages(in: screen, writerName: writerName), reader: reader)
    }

    /// Which set of signals reads a message. v1 = job 77's; v2 (job 82) also reads one-message threads:
    /// a single "!", greetings like "hey", pet names and "love you"/"xx", emoticons, several contractions;
    /// formal sign-off lines ("Thank you," / "Best," over a name) and a careful body above the signature.
    public enum Reader: Sendable {
        case v1, v2
        /// The reader the app uses.
        public static let current: Reader = .v2
    }

    /// The tone the messages add up to (nil = no clear tone).
    public static func pick(_ messages: [Message], reader: Reader = .current) -> ThreadTone? {
        guard !messages.isEmpty else { return nil }
        return pick(total: total(messages, reader: reader))
    }

    /// The weighted score of the messages (the writer's own count `ownWeight` times).
    public static func total(_ messages: [Message], reader: Reader = .current) -> Double {
        messages.reduce(0.0) { $0 + score($1.text, reader: reader) * ($1.mine ? ownWeight : 1) }
    }

    /// The tone a weighted score adds up to (nil = no clear tone).
    public static func pick(total: Double) -> ThreadTone? {
        if total >= threshold { return .casual }
        if total <= -threshold { return .formal }
        return nil
    }

    /// The part of a chat or email field that is the writer's own draft: an email reply's quoted
    /// original (from an "On … wrote:", "-----Original Message-----" or "From:" line, or ">" lines) is cut
    /// off, so the other side's words don't count as the writer's. Nil when nothing is left.
    public static func draft(_ text: String) -> String? {
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") { continue }
            if (t.hasPrefix("On ") && t.hasSuffix("wrote:")) || t.hasPrefix("-----Original Message")
                || t.hasPrefix("From:") { break }
            kept.append(line)
        }
        let draft = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.isEmpty ? nil : String(draft.suffix(draftLimit))
    }

    /// At most this many characters of a draft are read (the end, nearest the caret's usual place).
    public static let draftLimit = 2000

    // MARK: Reading messages off the screen

    /// Chat lines labeled "Me:"/"Them:"/"Name:" (the screen pipeline's speaker labels), or email blocks
    /// starting at "From:" headers. Unlabeled lines continue the message above them.
    public static func messages(in screen: String, writerName: String?) -> [Message] {
        let me = (writerName ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let firstName = me.split(separator: " ").first.map(String.init) ?? ""
        func isMe(_ name: String) -> Bool {
            let n = name.lowercased()
            if n == "me" || n == "you" { return true }
            guard !me.isEmpty else { return false }
            // "Alex Morgan", "Alex Morgan <alex@…>", "Alex"
            return n == me || n.hasPrefix(me + " ") || n.hasPrefix(me + "<") || n == firstName
        }
        var out: [Message] = []
        var current: Message?
        var inHeader = false
        let rawLines = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if listHeaders, let list = listMessages(rawLines, isMe: isMe) { return list }
        func flush() {
            if let c = current, !c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(c) }
            current = nil
        }
        for raw in screen.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("From:") {
                flush()
                let name = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                current = Message(text: "", mine: isMe(name))
                inHeader = true
                continue
            }
            if inHeader, ["To:", "Cc:", "Date:", "Subject:", "Sent:"].contains(where: line.hasPrefix) { continue }
            if inHeader && line.isEmpty { inHeader = false; continue }
            inHeader = false
            if let label = SpeakerLabel.lineLabel(Substring(line)), label != "Subject" {
                flush()
                let rest = line[line.index(after: line.firstIndex(where: { $0 == ":" || $0 == "：" })!)...]
                current = Message(text: rest.trimmingCharacters(in: .whitespaces), mine: isMe(label))
                continue
            }
            if current != nil {
                current!.text += (current!.text.isEmpty ? "" : "\n") + line
            }
        }
        flush()
        return out
    }

    /// Reads list-chat sender headers (crunch job 117). On by default; `HUNCH_LIST_HEADERS=0` turns it off (A/B).
    public static let listHeaders: Bool = ProcessInfo.processInfo.environment["HUNCH_LIST_HEADERS"] != "0"

    /// Slack, and Discord before its avatar matching knows the writer, keep each message group under a sender
    /// header ("Jamie Fox  9:40 AM", "v 10:13 AM") instead of "Me:"/"Them:" labels (crunch job 117). When the screen
    /// has no speaker labels or email headers and at least two such header lines, each header starts a message by
    /// that name (mine when it is the writer's name). Nil when the screen isn't shaped like that.
    static func listMessages(_ lines: [String], isMe: (String) -> Bool) -> [Message]? {
        guard !lines.contains(where: { $0.hasPrefix("From:") || SpeakerLabel.lineLabel(Substring($0)) != nil })
        else { return nil }
        var headers = lines.map(listHeaderName)
        // Where the headers carry AM/PM, a line ending in a bare time ("Lunch 12:30") is a message, not a header
        // (code-review-3 P2-2).
        if zip(lines, headers).contains(where: { $1 != nil && hasDayHalf($0) }) {
            headers = zip(lines, headers).map { line, header in header != nil && !hasDayHalf(line) ? nil : header }
        }
        guard headers.filter({ $0 != nil }).count >= 2 else { return nil }
        var out: [Message] = []
        var current: Message?
        for (line, header) in zip(lines, headers) {
            if let name = header {
                if let c = current, !c.text.isEmpty { out.append(c) }
                current = Message(text: "", mine: !name.isEmpty && isMe(name))
            } else if current != nil, !line.isEmpty {
                current!.text += (current!.text.isEmpty ? "" : "\n") + line
            }
        }
        if let c = current, !c.text.isEmpty { out.append(c) }
        return out.isEmpty ? nil : out
    }

    static func hasDayHalf(_ line: String) -> Bool {
        line.range(of: #"(?i)\d:\d{2} ?[ap]\.?m\.?$"#, options: .regularExpression) != nil
    }

    /// The sender name of a list-chat header line ("" when only the time is there), nil for any other line.
    static func listHeaderName(_ line: String) -> String? {
        guard let m = line.range(of: #"(?i)(?:(?:today|yesterday) at |\d{1,2}/\d{1,2}/\d{2,4},? )?\d{1,2}:\d{2}(?: ?[ap]\.?m\.?)?$"#,
                                 options: .regularExpression) else { return nil }
        let name = line[..<m.lowerBound].trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "" }
        guard name.count <= 32, !name.contains(where: { ".,!?;:\"".contains($0) }) else { return nil }
        let words = name.split(separator: " ")
        guard words.count <= 4, let last = words.last?.lowercased(), !notNameEndings.contains(last),
              let first = words.first?.lowercased(), !dayWords.contains(first) else { return nil }
        return name
    }

    /// Words a sentence ending in a time often ends with ("see you at 10:30 AM"): not a sender name.
    static let notNameEndings: Set<String> = ["at", "by", "until", "till", "before", "after", "around", "from", "to",
                                              "for", "since", "about", "is", "was", "the", "@", "on"]
    /// A date divider ("Today 2:14 PM", "Saturday 10:37 AM", "Nov 3, 9:15 AM") is not a sender header.
    static let dayWords: Set<String> = ["today", "yesterday", "monday", "tuesday", "wednesday", "thursday", "friday",
                                        "saturday", "sunday", "mon", "tue", "wed", "thu", "fri", "sat", "sun",
                                        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct",
                                        "nov", "dec", "january", "february", "march", "april", "june", "july",
                                        "august", "september", "october", "november", "december"]

    /// The other side's messages after my last one, joined (oldest first), at most `limit` characters from the
    /// end. Nil when my message is the last one or there is no labeled thread (crunch job 98).
    public static func latestIncoming(in screen: String, writerName: String?, limit: Int = 500) -> String? {
        let all = messages(in: screen, writerName: writerName)
        let tail = all.reversed().prefix { !$0.mine }.reversed()
        guard !tail.isEmpty, tail.count < all.count else { return nil }
        let text = tail.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.suffix(limit)) : text
    }

    // MARK: Scoring one message

    public static let slang: Set<String> = [
        "lol", "lmao", "lmfao", "haha", "hahaha", "omg", "idk", "tbh", "ngl", "u", "ur", "gonna", "wanna", "gotta",
        "kinda", "sorta", "yeah", "yep", "yup", "nah", "dude", "yo", "btw", "rn", "thx", "pls", "plz", "np", "def",
        "ya", "ok", "okay", "cool", "sick", "bet", "lemme", "cuz", "tho", "omw", "brb", "ikr", "imo", "smh", "heyy",
        "heyyy", "hiii", "yesss", "sooo", "wanna", "guys", "awesome", "super", "totally",
    ]
    static let formalOpeners = ["dear ", "good morning", "good afternoon", "good evening", "hello mr", "hello ms",
                                "hello dr", "greetings"]
    static let formalMarkers = ["regards", "sincerely", "kind regards", "best regards", "respectfully",
                                "please find", "i would like", "i would be", "thank you for", "we would appreciate",
                                "please let me know", "at your earliest convenience", "mr.", "ms.", "mrs.", "dr.",
                                "professor"]

    static let casualGreetings = ["hey", "heya", "hiya", "hii", "yo", "morning sunshine", "hi honey", "hi sweetie",
                                  "hey you", "hey stranger", "howdy", "sup"]
    static let affection = ["love you", "love ya", "luv", "xx", "xxx", "xo", "xoxo", "sweetie", "honey", "hun",
                            "babe", "kiddo", "sunshine", "hugs"]
    /// Sign-off words that read formal on their own line; "thanks,", "cheers," and "love," are neutral or casual.
    static let formalSignOffs: Set<String> = ["thank you", "best", "best regards", "kind regards", "warm regards",
                                              "regards", "sincerely", "respectfully", "with thanks", "all the best",
                                              "yours sincerely", "yours truly", "many thanks"]
    static func isSignOff(_ line: String) -> Bool {
        guard line.hasSuffix(","), line.split(separator: " ").count <= 4 else { return false }
        let l = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))
        return formalSignOffs.contains(l) || ["thanks", "cheers", "love", "love you", "talk soon", "take care",
                                              "see you", "xo", "best wishes", "warmly", "love you lots"].contains(l)
    }

    /// Positive = casual, negative = formal, about −3…3 per message.
    public static func score(_ text: String, reader: Reader = .current) -> Double {
        scored(text, reader: reader).score
    }

    /// The signals that fired in one message, as short labels for the diagnostics console ("lowercase start",
    /// "slang: lol, haha", "sign-off"). Only words from the signal lists, never other text from the message.
    public static func signals(_ text: String, reader: Reader = .current) -> [String] {
        scored(text, reader: reader).signals
    }

    static func scored(_ text: String, reader: Reader) -> (score: Double, signals: [String]) {
        var signals: [String] = []
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return (0, signals) }
        let lower = t.lowercased()
        let words = lower.split { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" }.map(String.init)
        var s = 0.0
        // Casual signals.
        if let first = t.first(where: { $0.isLetter }), first.isLowercase { s += 1; signals.append("lowercase start") }
        if words.contains("i") && t.range(of: #"(^|\s)i(\s|'|’|$)"#, options: .regularExpression) != nil {
            s += 1; signals.append("lowercase i")
        }
        let slangWords = words.filter(slang.contains)
        let slangCount = slangWords.count
        s += min(Double(slangCount), 2)
        if slangCount > 0 { signals.append("slang: " + unique(slangWords).joined(separator: ", ")) }
        if t.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { s += 1; signals.append("emoji") }
        if t.contains("!!") || t.contains("??") || t.range(of: #"(.)\1\1"#, options: .regularExpression) != nil {
            s += 1; signals.append("!! / ?? / repeated letters")
        }
        // Formal signals.
        if let opener = formalOpeners.first(where: lower.hasPrefix) {
            s -= 2; signals.append("formal opener: " + opener.trimmingCharacters(in: .whitespaces))
        }
        let markerWords = formalMarkers.filter { lower.contains($0) }
        let markers = markerWords.count
        s -= min(Double(markers), 2)
        if markers > 0 { signals.append("formal: " + markerWords.joined(separator: ", ")) }
        // Long, punctuated, no contractions: a careful writer.
        let contractions = words.filter { $0.contains("'") || $0.contains("\u{2019}") }.count
        if reader == .v1 {
            if words.count >= 12 && contractions == 0 && slangCount == 0 && (t.hasSuffix(".") || t.hasSuffix("?")) {
                s -= 1; signals.append("long careful sentences")
            }
            return (max(-3, min(3, s)), signals)
        }
        // v2 (job 82).
        let lines = t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let greeting = lines.first.map { $0.lowercased() } ?? ""
        if let hello = casualGreetings.first(where: { greeting == $0 || greeting.hasPrefix($0 + " ") || greeting.hasPrefix($0 + "!")
            || greeting.hasPrefix($0 + ",") }) { s += 1; signals.append("casual greeting: " + hello) }
        if let warm = affection.first(where: { lower.range(of: #"\b"# + $0 + #"\b"#, options: .regularExpression) != nil }) {
            s += 1; signals.append("affection: " + warm)
        }
        if !(t.contains("!!")) && t.contains("!") { s += 0.5; signals.append("!") }
        if [":)", ":D", ";)", ":-)", ":P", "<3"].contains(where: t.contains) { s += 1; signals.append("emoticon") }
        if contractions >= 2 { s += 0.5; signals.append("contractions") }
        // A sign-off line ("Thank you," / "Best,") with only a name or title lines under it.
        var bodyEnd = lines.count
        if let i = lines.lastIndex(where: { isSignOff($0) }), lines.count - i <= 4 {
            bodyEnd = i
            if formalSignOffs.contains(lines[i].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))) {
                s -= 1; signals.append("formal sign-off")
            }
        }
        var bodyLines = Array(lines[..<bodyEnd])
        if let first = bodyLines.first, first.hasSuffix(","), first.split(separator: " ").count <= 4 { bodyLines.removeFirst() }
        let body = bodyLines.joined(separator: " ")
        let bodyWords = body.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" }
        if bodyWords.count >= 12 && contractions == 0 && slangCount == 0 && !body.contains("!")
            && (body.hasSuffix(".") || body.hasSuffix("?")) { s -= 1; signals.append("long careful sentences") }
        return (max(-3, min(3, s)), signals)
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
