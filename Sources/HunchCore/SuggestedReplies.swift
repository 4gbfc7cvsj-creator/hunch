import Foundation

// Suggested replies: in an empty field, a bubble above the caret offers up to three ways to answer
// the message on screen. The writing model writes them in one go, one per line; Tab moves the
// highlight, Return or a click inserts the highlighted one.

/// A suggested-replies job on the write path (`WriteRequest.replies`): the writers frame it with the
/// replies prompt instead of a draft prompt and give back the model's text as is.
public struct ReplyRequest: Sendable, Equatable {
    /// Words per reply, from the Length setting (`LengthPreset`).
    public var minWords: Int
    public var maxWords: Int
    /// Replies the user sent to messages like this one before (learned replies), best first: the
    /// prompt names them so the model offers them when they still fit.
    public var learned: [String] = []
    /// The soft length rule applied while writing (`ReplyLengthCurve`); nil writes to the prompt's length only.
    public var lengthCurve: ReplyLengthCurve? = ReplyLengthCurve.current
    /// The kind of message being answered (`ReplyKind`), when the model was sure of it: its instructions join the prompt.
    public var kind: ReplyKind?
    public init(minWords: Int, maxWords: Int) {
        self.minWords = minWords
        self.maxWords = max(minWords, maxWords)
    }

    public init(length: LengthPreset) {
        self.init(minWords: length.minWords, maxWords: length.maxWords)
    }

    /// Most replies offered.
    public static let maxReplies = 3
    /// What the model writes when there is nothing to reply to.
    public static let noneMarker = "NONE"
    /// Tokens a reply set may take: three replies of the longest length, with numbering, or CJK text.
    public var maxTokens: Int { min(400, 48 + maxWords * 3 * 4) }
}

/// Reads the model's reply list: one reply per line, numbered or bulleted or not. Quotes around a
/// reply, a heading line ("Replies:") and a marker for "nothing to reply to" are dropped.
public enum SuggestedReplies {
    /// Learned replies first (at most `learnedSlots`, so the model's own answers still get a place),
    /// then the model's, without repeats, at most `max`.
    public static func merge(learned: [String], model: [String], learnedSlots: Int = 2,
                             max: Int = ReplyRequest.maxReplies) -> [String] {
        func key(_ s: String) -> String {
            var t = s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            while let last = t.last, ".!,".contains(last) { t.removeLast() }
            return t
        }
        var out: [String] = []
        for r in learned.prefix(learnedSlots) + model where !out.contains(where: { key($0) == key(r) }) {
            out.append(r)
            if out.count == max { break }
        }
        return out
    }

    /// `labels`: speaker labels to take off the start of a reply ("Me: Sounds good" → "Sounds good"),
    /// usually `SpeakerLabel.labels(inScreen:)` of the screen the replies answer.
    public static func parse(_ raw: String, max: Int = ReplyRequest.maxReplies,
                             labels: Set<String> = SpeakerLabel.sideLabels) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for line in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            guard out.count < max, let reply = cleanLine(line, labels: labels) else { continue }
            let key = reply.lowercased()
            guard seen.insert(key).inserted else { continue }
            out.append(reply)
        }
        return out
    }

    /// Whether two screen reads show the same conversation: the words of their newest part mostly
    /// match. Text recognition misreads a few words differently on each read, so an exact compare
    /// would see a change every time.
    public static func sameScreen(_ a: String, _ b: String?, tail: Int = 600, threshold: Double = 0.75) -> Bool {
        guard let b else { return false }
        return screenSimilarity(a, b, tail: tail) >= threshold
    }

    /// How much the newest parts of two screen reads share their words (0–1; both empty: 1).
    public static func screenSimilarity(_ a: String, _ b: String, tail: Int = 600) -> Double {
        func words(_ s: String) -> Set<String> {
            Set(String(s.suffix(tail)).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        let x = words(a), y = words(b)
        if x.isEmpty && y.isEmpty { return 1 }
        let union = x.union(y).count
        return union > 0 ? Double(x.intersection(y).count) / Double(union) : 0
    }

    /// One line as a reply, or nil for a blank line, a heading, a fence or the "none" marker.
    static func cleanLine(_ line: String, labels: Set<String> = SpeakerLabel.sideLabels) -> String? {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("```") { return nil }
        text = text.replacingOccurrences(of: "**", with: "")
        text = stripListMarker(text)
        // "Me: Sounds good": the model copied the screen's speaker labels (2026-11-27, Claude desktop).
        text = SpeakerLabel.stripLeading(text, labels: labels)
        text = stripQuotes(text.trimmingCharacters(in: .whitespaces))
        text = SpeakerLabel.stripLeading(text, labels: labels)
        // "Sure, see you then. Them: Great!": the model wrote the next turn too; keep my part.
        if let turn = SpeakerLabel.nextTurnStart(in: text, labels: labels) {
            text = String(text[..<turn])
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ".:!。：").union(.whitespaces))
        if bare.uppercased() == ReplyRequest.noneMarker || bare.lowercased() == "none" { return nil }
        // "Replies:", "Here are three replies:", "回覆：": a heading, not a reply.
        if text.hasSuffix(":") || text.hasSuffix("：") { return nil }
        return text
    }

    /// "1. ", "1) ", "(1) ", "- ", "* ", "• ", "１．" at the start of a line.
    static func stripListMarker(_ text: String) -> String {
        var s = Substring(text)
        if let first = s.first, "-*•·".contains(first) {
            s = s.dropFirst()
            return String(s).trimmingCharacters(in: .whitespaces)
        }
        var probe = s
        let open = probe.first == "("
        if open { probe = probe.dropFirst() }
        let digits = probe.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2 else { return text }
        probe = probe.dropFirst(digits.count)
        guard let mark = probe.first, ".)．、:".contains(mark) || (open && mark == ")") else { return text }
        probe = probe.dropFirst()
        if open, probe.first == ")" { probe = probe.dropFirst() }
        return String(probe).trimmingCharacters(in: .whitespaces)
    }

    static func stripQuotes(_ text: String) -> String {
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("「", "」"), ("『", "』"), ("'", "'")]
        for (open, close) in pairs where text.count >= 2 && text.first == open && text.last == close {
            return String(text.dropFirst().dropLast())
        }
        return text
    }
}

/// The bubble's state: the replies and which one Tab has highlighted (none until the first Tab, so
/// Return keeps its meaning until the user picks).
public struct ReplyPicker: Sendable, Equatable {
    public private(set) var replies: [String]
    public private(set) var highlighted: Int?

    public init(replies: [String]) {
        self.replies = replies
        highlighted = nil
    }

    /// Tab: the first reply, then the next, wrapping around.
    public mutating func next() {
        guard !replies.isEmpty else { return }
        highlighted = highlighted.map { ($0 + 1) % replies.count } ?? 0
    }

    /// An arrow key: the next or previous reply, stopping at the ends (only once one is highlighted).
    public mutating func step(forward: Bool) {
        guard let h = highlighted, !replies.isEmpty else { return }
        highlighted = min(max(h + (forward ? 1 : -1), 0), replies.count - 1)
    }

    /// Only the first `count` replies stay (the rest didn't fit on screen); a highlight past them moves
    /// to the last one kept.
    public mutating func keepFirst(_ count: Int) {
        guard count < replies.count else { return }
        replies = Array(replies.prefix(max(0, count)))
        if let h = highlighted { highlighted = replies.isEmpty ? nil : min(h, replies.count - 1) }
    }

    /// The reply Return inserts, nil while none is highlighted.
    public var chosen: String? { highlighted.map { replies[$0] } }
}

/// When suggested replies may be asked for in a field: everything that must hold besides the pause.
public enum SuggestedRepliesGate {
    public static func mayOffer(featureOn: Bool, suggestionsOn: Bool, screenGlobally: Bool,
                                context: TextContext, policy: AppPolicy) -> Bool {
        guard featureOn, suggestionsOn, policy.enabled, policy.suggestedRepliesAllowed, !policy.secureExcluded,
              policy.screenContextOn(globally: screenGlobally) else {
            return false
        }
        // A shell prompt, a selection or an input method's marked text: not a reply.
        guard context.metadata.surface != .shell, context.selectionLength == 0, !context.hasMarkedText else {
            return false
        }
        return isEmpty(context)
    }

    /// Why replies may not be offered (`mayOffer` is false), for perf.log: never the field's text,
    /// only which gate, and for a field that looks empty but holds characters, their code points
    /// when none is a letter or digit (an editor's invisible placeholder).
    public static func whyNot(featureOn: Bool, suggestionsOn: Bool, screenGlobally: Bool,
                              context: TextContext, policy: AppPolicy) -> String {
        if !featureOn { return "feature off" }
        if !suggestionsOn { return "suggestions off here" }
        if !policy.enabled { return "app off" }
        if !policy.suggestedRepliesAllowed { return "replies off for this app" }
        if policy.secureExcluded { return "secure field" }
        if !policy.screenContextOn(globally: screenGlobally) { return "screen context off here" }
        if context.metadata.surface == .shell { return "shell prompt" }
        if context.selectionLength > 0 { return "selection" }
        if context.hasMarkedText { return "marked text" }
        let text = context.before + context.after
        if text.contains(where: { $0.isLetter || $0.isNumber }) {
            let placeholder = context.metadata.placeholder == nil ? "no placeholder" : "placeholder differs"
            let label = context.metadata.label == nil ? "no label" : "label differs"
            return "field has text (\(text.count) characters, \(placeholder), \(label))"
        }
        let codes = text.unicodeScalars.prefix(8).map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
        return "field holds \(text.unicodeScalars.count) non-letter characters: \(codes)"
    }

    /// Nothing typed (`TextContext.looksEmpty`: invisible characters, or the placeholder or label a
    /// web editor reports as its value).
    public static func isEmpty(_ context: TextContext) -> Bool { context.looksEmpty }
}

/// One token the writer chose for a reply list: its bytes, its log-probability, and the
/// log-probability the model gave to ending its turn instead at that step.
public struct ReplyStep: Sendable, Equatable {
    public var bytes: [UInt8]
    public var logProb: Float
    public var stopLogProb: Float
    /// First step only: the log-probability the model gave to starting `ReplyRequest.noneMarker`
    /// ("nothing to reply to") instead (job 57, reply-confidence).
    public var noneLogProb: Float?
    public init(bytes: [UInt8], logProb: Float, stopLogProb: Float, noneLogProb: Float? = nil) {
        self.bytes = bytes
        self.logProb = logProb
        self.stopLogProb = stopLogProb
        self.noneLogProb = noneLogProb
    }
}

/// How sure the model was of one reply: `confidence` is its words' average token probability
/// (geometric mean, 0–1), `stopChance` the chance it gave to ending its answer right before this
/// reply instead of writing it (nil for the first). A reply the model nearly didn't write, or wrote
/// unsurely, is a candidate to drop.
public struct ReplyScore: Sendable, Equatable {
    public var reply: String
    public var confidence: Double
    public var stopChance: Double?
    public init(reply: String, confidence: Double, stopChance: Double?) {
        self.reply = reply
        self.confidence = confidence
        self.stopChance = stopChance
    }
}

public enum ReplyScoring {
    /// A last (third) reply the model nearly didn't write: it gave at least this chance to ending
    /// its answer right before it.
    public static let dropStopChance = 0.2
    /// …or it was much less sure of it than of its first reply (its confidence below this share
    /// of the first's).
    public static let dropConfidenceShare = 0.55
    /// Never fewer than this many replies are kept by the drop.
    public static let keepAtLeast = 2

    /// The replies to show: `replies` minus a weak last one (see `dropStopChance`,
    /// `dropConfidenceShare`), and the score of the one dropped, if any. Without scores (an
    /// endpoint), everything is kept.
    public static func keep(_ replies: [String], scores: [ReplyScore]) -> (replies: [String], dropped: ReplyScore?) {
        guard replies.count > keepAtLeast, let last = replies.last,
              let score = scores.first(where: { $0.reply == last }),
              let first = scores.first(where: { $0.reply == replies[0] }) else { return (replies, nil) }
        let unsure = (score.stopChance ?? 0) >= dropStopChance
            || score.confidence < dropConfidenceShare * first.confidence
        return unsure ? (Array(replies.dropLast()), score) : (replies, nil)
    }

    /// "confidence 82%, 4% chance it stopped before this one", for the console and the eval.
    public static func describe(_ score: ReplyScore) -> String {
        let confidence = "confidence \(Int((score.confidence * 100).rounded()))%"
        guard let stop = score.stopChance else { return confidence }
        return confidence + ", \(Int((stop * 100).rounded()))% chance it stopped before this one"
    }

    /// The replies `SuggestedReplies.parse` would read from these steps, each with its score.
    public static func score(_ steps: [ReplyStep], max: Int = ReplyRequest.maxReplies) -> [ReplyScore] {
        struct Line { var bytes: [UInt8] = []; var logProbs: [Float] = []; var stopBefore: Float? }
        var lines: [Line] = [Line()]
        let newline = UInt8(ascii: "\n")
        for step in steps {
            guard let cut = step.bytes.firstIndex(of: newline) else {
                lines[lines.count - 1].bytes += step.bytes
                lines[lines.count - 1].logProbs.append(step.logProb)
                continue
            }
            // The token ends the line: what comes before the newline is the line's last piece, and
            // this step is where the model chose to go on rather than stop.
            let head = step.bytes[..<cut]
            if !head.isEmpty {
                lines[lines.count - 1].bytes += head
                lines[lines.count - 1].logProbs.append(step.logProb)
            }
            var next = Line()
            next.stopBefore = step.stopLogProb
            let tail = step.bytes[step.bytes.index(after: cut)...].filter { $0 != newline }
            if !tail.isEmpty {
                next.bytes = Array(tail)
                next.logProbs = [step.logProb]
            }
            lines.append(next)
        }
        var out: [ReplyScore] = []
        var seen = Set<String>()
        var sawReply = false
        for line in lines {
            guard out.count < max, let reply = SuggestedReplies.cleanLine(String(decoding: line.bytes, as: UTF8.self)),
                  seen.insert(reply.lowercased()).inserted else { continue }
            let mean = line.logProbs.isEmpty ? 0 : line.logProbs.reduce(0, +) / Float(line.logProbs.count)
            out.append(ReplyScore(reply: reply, confidence: Double(exp(mean)),
                                  stopChance: sawReply ? line.stopBefore.map { Double(exp($0)) } : nil))
            sawReply = true
        }
        return out
    }
}

/// Replies never worth showing, dropped after parsing (2026-11-27, quality-1): the model talking about
/// its task ("Okay, I'll check the reference material…", "请提供参考材料") instead of replying, and a
/// reply that just repeats one of their newest lines ("Distinguished gentleman cat" back to that
/// photo caption). Dropping all of them shows no bubble, which beats a wrong one.
public enum ReplyGuard {
    /// Words only the task uses, never a reply to a friend.
    static let taskTalk: [String] = [
        #"\breference material\b"#, #"\bsuggest(ed|ion)?s?\s+repl"#, #"\bhere are\b.*\brepl"#,
        #"\b(the )?(last|newest|latest) message (from|in|on)\b"#, #"\bin my voice\b"#, #"\bup to (three|3) repl"#,
        #"参考材料|參考(資料|材料)|请提供|請提供|根[据據][您你]的指示|建议(的)?回[复覆]|建議(的)?回[復覆]|最新的(消息|訊息|讯息)|生成.{0,6}回[复覆復]|目[标標](消息|訊息|讯息)|^要求[:：]|[这這]个任[务務]|這個任務"#,
    ]

    /// Which of their lines a parrot is checked against (job 59, reply-parrot).
    public enum ParrotCheck: String, Sendable {
        /// The newest speaker's last three lines (before 2026-12-01): misses the question when an app's
        /// status lines sit below it (Claude desktop's "cache / Idle / 283k tokens").
        case newestLines
        /// Their whole newest message: up to `messageLines` lines back to my last message or a change of speaker.
        case newestMessage
        /// `newestMessage`, and also a reply of 5+ words copied out of one longer line.
        case newestMessageContained
    }

    /// Lines kept for `newestMessage`: room for a message's last paragraph plus an app's footer.
    static let messageLines = 12

    /// `replies` without task talk and without parrots of their newest message. `mine`: what the writer
    /// last said (their last "Me:" line, the last message Hunch saw them send): a reply that says it again
    /// is dropped too. `kind`: with `.choice` the replies were asked to start with an option's own words, so
    /// copying one is the answer.
    public static func filter(_ replies: [String], screen: String?, mine: [String] = [],
                              parrot check: ParrotCheck = .newestMessage, kind: ReplyKind? = nil) -> (kept: [String], dropped: [String]) {
        let recent = newestLines(screen ?? "")
        // Further up their newest message, only sentence-length lines count: the short lines there are
        // usually options, buttons or list items a reply may well copy ("Sheet over grid (Recommended)").
        let older = check == .newestLines ? [] : newestMessage(screen ?? "").filter {
            !recent.contains($0) && words($0) >= 8
        }
        // Earlier messages of theirs that start with a speaker label, for exact copies (option lines of a
        // question card carry no label, and copying one is a fine reply).
        let earlier = labeledLines(screen ?? "").dropFirst()
        let choice = kind == .choice || recent.contains { ($0.contains("?") || $0.contains("？"))
            && ($0.lowercased().contains(" or ") || $0.contains("還是") || $0.contains("还是")) }
        // Their newest message's sentences of four words or more, for `lifted`.
        let sentences = check == .newestLines ? [] : (recent + newestMessage(screen ?? ""))
            .flatMap(ReplyQuestion.sentences).filter { words($0) >= 4 }
        var kept: [String] = [], dropped: [String] = []
        for r in replies {
            let lower = r.lowercased()
            let talk = taskTalk.contains { lower.range(of: $0, options: .regularExpression) != nil }
            let asks = r.hasSuffix("?") || r.hasSuffix("？")
            // A yes/no question restated without the question mark is an answer ("Turn both on by default?"
            // → "Turn both on by default."), not a parrot.
            let echoes: (String) -> Bool = { line in
                words(line) >= 3 && (check == .newestLines || asks || !isQuestion(line))
                    && (jaccard(r, line) >= 0.6 || (check == .newestMessageContained && copied(r, from: line)))
            }
            // An exact copy of an earlier short line of theirs ("gottt ittty" back, under their newer question):
            // a stale echo. Echoing their newest line ("hahaha" → "hahaha") stays a fine reply.
            let stale = bigrams(r).count >= 3 && earlier.contains { letters($0) == letters(r) }
            // A sentence lifted out of a longer line of theirs ("Want me to add it as a setting so you can
            // compare?" back from the end of their answer, 2026-12-19): the line as a whole is too unlike it.
            // Short option lines ("Sheet over grid (Recommended)") are choices a reply may copy: a plain
            // sentence counts from six words, a question copied back as a question from four.
            let lifted = sentences.contains { s in
                (asks ? isQuestion(s) : !isQuestion(s) && words(s) >= 6) && jaccard(r, s) >= 0.7
            }
            let parrot = !choice && bigrams(r).count >= 3
                && (recent.contains(where: echoes) || older.contains(where: echoes) || lifted)
                || stale
            // Saying again what the writer just said ("Sounds good, see you at 6" twice).
            let repeatsMine = bigrams(r).count >= 3 && mine.contains { words($0) >= 3 && jaccard(r, $0) >= 0.6 }
            if talk || parrot || repeatsMine { dropped.append(r) } else { kept.append(r) }
        }
        return (kept, dropped)
    }

    /// The writer's newest messages on screen (label taken off), or none. A run of one speaker says "Me:"
    /// once, so the lines after it up to the next label are theirs too.
    public static func myNewestLine(_ screen: String) -> [String] {
        var after: [String] = []
        for raw in screen.split(separator: "\n").reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Me:") else {
                if startsWithName(line) { after = [] } else if !line.isEmpty { after.insert(line, at: 0) }
                continue
            }
            return ([line.dropFirst(3).trimmingCharacters(in: .whitespaces)] + after).filter { !$0.isEmpty }
        }
        return []
    }

    /// Whether the line starts with a label shaped like a sender's name ("Alex Morgan: …").
    private static func startsWithName(_ line: String) -> Bool {
        guard let colon = line.firstIndex(of: ":") else { return false }
        return line.distance(from: line.startIndex, to: colon) <= 30 && line[..<colon].first?.isUppercase == true
            && !line[..<colon].contains(where: \.isNumber)
    }

    /// Closers that end an exchange: nothing waits for a reply after them.
    static let closers: Set<String> = [
        "ok", "okay", "k", "kk", "ok thanks", "ok thank you", "okay thanks", "okay thank you", "thanks", "thank you",
        "thx", "ty", "tysm", "thanks so much", "thank you so much", "cool", "cool thanks", "great thanks",
        "perfect thanks", "sounds good", "sounds good thanks", "got it", "got it thanks", "will do", "np",
        "no problem", "no worries", "you too", "same to you", "see you", "see ya", "see you then", "see you soon",
        "bye", "bye bye", "goodnight", "good night", "night", "nite", "ttyl", "talk soon", "talk later",
        "later", "cheers", "noted", "done", "great", "perfect", "awesome", "nice", "lol", "haha",
    ]

    /// A finished exchange in a labeled chat (job: 47 of 200 "no reply" moments): the writer spoke,
    /// then the newest message from the other side only closes it ("ok thanks!", "see you then", a lone
    /// emoji). Unlabeled screens are never judged.
    public static func finishedExchange(_ screen: String) -> Bool {
        var theirs: String?
        for raw in screen.split(separator: "\n").reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("Me:") { return theirs.map(isCloser) ?? false }
            guard let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30,
                  line[..<colon].first?.isUppercase == true, !line[..<colon].contains(where: \.isNumber) else {
                // A line without a label is a time or a status line, or their next message (a run of one
                // speaker is labeled once): with words in it, there is more than a closer to answer.
                if theirs == nil, isStatusOrTime(line) || isCloser(line) { continue } else { return false }
            }
            // Only one message of theirs after mine: several are more than a closer.
            if theirs != nil { return false }
            theirs = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return false
    }

    /// A sent time or a delivery status under a message.
    private static func isStatusOrTime(_ line: String) -> Bool {
        if ChatTranscript.isSentTime(line) || !line.contains(where: \.isLetter) && !line.contains("?") { return true }
        return line.range(of: #"^(read|delivered|sent|seen|edited|today|yesterday)\b[\s\d:,./]*([ap]m)?$"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isCloser(_ message: String) -> Bool {
        // "ok?", "done?", "5:30 ok": something is asked or proposed.
        if message.contains(where: { $0 == "?" || $0 == "\u{FF1F}" }) { return false }
        if message.contains(where: { $0.isNumber && $0.isASCII }) { return false }
        let letters = message.lowercased().unicodeScalars.filter {
            CharacterSet.letters.contains($0) || $0 == " " || $0 == "'"
        }
        let text = String(String.UnicodeScalarView(letters)).split(separator: " ").joined(separator: " ")
        // A lone emoji or reaction ("👍", "❤️"): closes it too.
        if text.isEmpty { return message.unicodeScalars.contains { $0.properties.isEmoji && $0.value > 0x238C } }
        // Stretched closers: "okk", "thanksss", "byeee".
        let squeezed = String(text.reduce(into: [Character]()) { out, c in if out.last != c || c == " " { out.append(c) } })
        return closers.contains(text) || closers.contains(squeezed)
    }

    /// The newest speaker's last three lines with text: not mine ("Me: …"), speaker label taken off.
    /// In a group chat only the newest speaker counts: agreeing with what someone else said earlier
    /// ("Sunday works for me" after Nora's "Sunday works for me") is a fine reply (sp-g16).
    static func newestLines(_ screen: String) -> [String] {
        var out: [String] = []
        var speaker: String?
        for raw in screen.split(separator: "\n").reversed() where out.count < 3 {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Me:") || line.hasPrefix("»") { continue }
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30,
               line[..<colon].first?.isUppercase == true, !line[..<colon].contains(where: \.isNumber) {
                let name = String(line[..<colon])
                if let speaker, speaker != name, !out.isEmpty { break }
                speaker = speaker ?? name
                line = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            if line.contains(where: \.isLetter) { out.append(line) }
        }
        return out
    }

    /// Their newest message, newest line first, speaker label taken off: lines back to my last message
    /// (my own lines at the very end are skipped, like `newestLines`) or to a different speaker, at most
    /// `messageLines`. Status lines under the message (an app's footer) come along and never match a reply.
    static func newestMessage(_ screen: String) -> [String] {
        var out: [String] = []
        var speaker: String?
        for raw in screen.split(separator: "\n").reversed() where out.count < messageLines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Me:") || line.hasPrefix("»") {
                if out.isEmpty { continue } else { break }
            }
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30,
               line[..<colon].first?.isUppercase == true, !line[..<colon].contains(where: \.isNumber) {
                let name = String(line[..<colon])
                if let speaker, speaker != name, !out.isEmpty { break }
                speaker = speaker ?? name
                line = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            if line.contains(where: \.isLetter) { out.append(line) }
        }
        return out
    }

    /// The newest speaker's lines that start a message with a speaker label ("Them: …", "Alex: …"), label taken
    /// off, newest first, back to my last message or another speaker, skipping my own lines at the very end. The newest line on screen comes first
    /// whether or not it carries a label, so it is never treated as an earlier message.
    static func labeledLines(_ screen: String) -> [String] {
        var out: [String] = []
        var speaker: String?
        for raw in screen.split(separator: "\n").reversed() where out.count < messageLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Me:") || line.hasPrefix("»") {
                if out.isEmpty { continue } else { break }
            }
            guard line.contains(where: \.isLetter) else { continue }
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30,
               line[..<colon].first?.isUppercase == true, !line[..<colon].contains(where: \.isNumber) {
                // Only the newest speaker's own messages: agreeing with someone else's is fine.
                let name = String(line[..<colon])
                if let speaker, speaker != name { break }
                speaker = name
                out.append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            } else if out.isEmpty {
                out.append(line)
            }
        }
        return out
    }

    /// Lowercased letters and digits only.
    static func letters(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// Words in a line, list bullets ("•", "*", "-", "O") not counted.
    static func words(_ line: String) -> Int {
        let w = line.split(whereSeparator: \.isWhitespace)
        let bullets: Set<String> = ["•", "*", "-", "–", "O", "o", "\"", ":", "C", "›"]
        return w.count - (w.first.map { bullets.contains(String($0)) } == true ? 1 : 0)
    }

    /// A line ending in a question mark (a trailing "›" or "v" of a chip or menu ignored).
    static func isQuestion(_ line: String) -> Bool {
        var t = line.trimmingCharacters(in: .whitespaces)
        for tail in ["›", " v", ">"] where t.hasSuffix(tail) { t = String(t.dropLast(tail.count)).trimmingCharacters(in: .whitespaces) }
        return t.hasSuffix("?") || t.hasSuffix("？")
    }

    /// A reply of 5+ words nearly all of whose letter pairs come from `line` (a sentence lifted out of it).
    static func copied(_ reply: String, from line: String) -> Bool {
        guard reply.split(whereSeparator: \.isWhitespace).count >= 5 else { return false }
        let x = bigrams(reply)
        return !x.isEmpty && Double(x.intersection(bigrams(line)).count) / Double(x.count) >= 0.9
    }

    static func bigrams(_ s: String) -> Set<String> {
        let c = Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
        guard c.count >= 2 else { return [] }
        return Set((0..<(c.count - 1)).map { String(c[$0...($0 + 1)]) })
    }

    static func jaccard(_ a: String, _ b: String) -> Double {
        let x = bigrams(a), y = bigrams(b)
        let union = x.union(y).count
        return union == 0 ? 0 : Double(x.intersection(y).count) / Double(union)
    }
}

/// Job 57 (reply-confidence): before writing replies, one short yes/no question to the same model, "is a
/// message on this screen waiting for my reply?", read as the chance of "yes" at the answer's first token
/// (nothing is generated). Below `floor`, no bubble. On by default since 2026-12-01 (`HunchReplyGate`); the floor is
/// `HunchReplyGateFloor` (default 0.1). Results: docs/features/reply-confidence-results-20261201.md.
public enum ReplyGate {
    /// On unless `HunchReplyGate` is set to false (the user, 2026-12-01).
    public static var enabled: Bool { UserDefaults.standard.object(forKey: "HunchReplyGate") as? Bool ?? true }
    public static var floor: Double {
        let v = UserDefaults.standard.double(forKey: "HunchReplyGateFloor")
        return v > 0 ? v : defaultFloor
    }
    public static let defaultFloor = 0.1

    /// Whether the bottom of the screen shows the other side still going (2026-12-21): an activity line
    /// such as "••• Whirring 23s", "Thinking…", "Accomplishing 1m 47s" or "14s • 1.4K tokens" in an AI app,
    /// or "Alex is typing…" in a chat. Their message isn't finished, so no bubble yet. Works from the text
    /// alone, in any app. A bare "Morning" or "Nothing" is a message, not activity, and so is a list item
    /// ("- Testing the build"): a gerund counts only as the one word after a spinner glyph, with an ellipsis or with
    /// a timer.
    public static func otherSideInProgress(_ screen: String, lines: Int = 5) -> Bool {
        let tail = screen.split(separator: "\n").suffix(lines)
        return tail.contains { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("Me:") else { return false }
            return progressPatterns.contains { line.range(of: $0, options: .regularExpression) != nil }
        }
    }

    /// Words in "-ing" that open ordinary messages.
    private static let notActivity = #"(?!(?:Morning|Evening|Nothing|Something|Anything|Everything|Interesting|Amazing|During)\b)"#

    static let progressPatterns: [String] = [
        // "••• Whirring", "• Osmosing": one word after a spinner glyph (often read as a bullet), not after a dash,
        // a quote mark or a bracket.
        #"^(?![-–—"'“‘(\[#>])[^\w\s]+\s*"# + notActivity + #"[A-Z][a-z]+ing$"#,
        // "• Running a command 1m 54s"
        #"^(?![-–—"'“‘(\[#>])[^\w\s]+\s*"# + notActivity + #"[A-Z][a-z]+ing\b.{0,25}\s\d+[hms](\s?\d+\w?)?\W*$"#,
        // "Thinking…", "Working...", "* Whirring… (esc to interrupt)", "Thinking… 23s"
        #"^[^\w]*"# + notActivity + #"[A-Z][a-z]+ing\s?(\.\.\.|…)\s*($|[(•·]|\d)"#,
        #"^[^\w]*"# + notActivity + #"[A-Z][a-z]+ing(\.\.\.|…)?\s+\d+[hms](\s?\d+s)?\b"#, // "Effecting 5m 16s", "* Accomplishing 1m 47s"
        #"\b\d+[ms](\s?\d+s)?\s*[•·]\s*[\d.]+[Kk]?\s*tokens\b"#,     // "14s • 1.4K tokens"
        #"\b(is|are) typing[^\w?]*$"#,                              // "Alex is typing…"
        #"^\W*typing(\.\.\.|…)"#,
    ]
    /// The screen's newest part the question sees (characters).
    public static let screenCharacters = 3000

    public static let question = """
        Below is text read off my screen by text recognition, ending at the empty box where I am about to type. \
        In a chat, lines starting with "Me:" are messages I sent and lines starting with "Them:" or a person's \
        name are the other side's. In an AI assistant app, the assistant's newest message is near the bottom, \
        above the app's status text.
        Is a message on this screen waiting for me to reply right now: a question or a choice put to me, a \
        request, or news or an invitation that calls for a quick answer? It is not when my own message is the \
        newest one, when the exchange is already finished (thanks, ok, bye, a reaction), when the newest thing \
        is a status line, a progress report or a notification that asks nothing, when the assistant is still \
        working, or when the screen is not a conversation.
        Answer with one word: yes or no.
        """

    /// The prompt for an instruct model with these chat markers.
    public static func segments(screen: String, markers: ChatMarkers) -> [PromptSegment] {
        var out = [PromptSegment(text: markers.userOpen + question + "\n\nScreen:\n", kind: .control, stability: .stable),
                   PromptSegment(text: String(screen.suffix(screenCharacters)), kind: .content, stability: .perKeystroke),
                   PromptSegment(text: markers.turnClose + markers.assistantOpen, kind: .control, stability: .perKeystroke)]
        if let off = markers.reasoningOff { out.append(PromptSegment(text: off, kind: .control, stability: .perKeystroke)) }
        return out
    }

    /// P(yes) / (P(yes) + P(no)) from first-token log-probabilities; `tokenText` gives each token's text.
    /// 0.5 when neither word is in the vocabulary.
    public static func yesChance(logProbs: [Float], tokenText: (Int) -> String) -> Double {
        var yes = -Float.infinity, no = -Float.infinity
        func add(_ a: Float, _ b: Float) -> Float { a == -.infinity ? b : max(a, b) + log(1 + exp(-abs(a - b))) }
        for i in logProbs.indices {
            let t = tokenText(i).trimmingCharacters(in: .whitespaces).lowercased()
            if t == "yes" { yes = add(yes, logProbs[i]) } else if t == "no" { no = add(no, logProbs[i]) }
        }
        let y = Double(exp(yes)), n = Double(exp(no))
        return y + n > 0 ? y / (y + n) : 0.5
    }
}

/// Quick replies' own length rule (2026-12-19): no fixed word count, but past `freeWords` each further
/// word makes ending the reply there (a line break or a sentence end) more likely, so most replies land
/// at 3–5 words and a long one gets through only when the model is very sure of it. Applied while the
/// reply is written (`LocalWriter.decode`), as a log-probability bonus on the tokens that end a reply.
/// Spec: docs/features/quick-replies-polish-results-20261219.md.
public struct ReplyLengthCurve: Sendable, Equatable {
    /// Words written with no pressure to stop.
    public var freeWords: Int
    /// Bonus (nats) to ending the reply after the first word past `freeWords`…
    public var perWord: Float
    /// …growing as (words past `freeWords`) ^ `power`.
    public var power: Float

    public init(freeWords: Int, perWord: Float, power: Float) {
        self.freeWords = freeWords
        self.perWord = perWord
        self.power = power
    }

    public static let standard = ReplyLengthCurve(freeWords: 4, perWord: 0.6, power: 1.5)

    /// `HUNCH_REPLY_LENGTH`: "off", or "free,perWord,power" (for the eval); else `standard`.
    public static var current: ReplyLengthCurve? {
        guard let raw = ProcessInfo.processInfo.environment["HUNCH_REPLY_LENGTH"] else { return standard }
        if raw == "off" { return nil }
        let parts = raw.split(separator: ",").compactMap { Float($0) }
        guard parts.count == 3 else { return standard }
        return ReplyLengthCurve(freeWords: Int(parts[0]), perWord: parts[1], power: parts[2])
    }

    /// The curve for replies to this kind of message: picking a listed option copies its words, so a
    /// long option isn't cut ("a) Every known browser automatically on every install").
    public func forKind(_ kind: ReplyKind?) -> ReplyLengthCurve {
        guard kind == .choice else { return self }
        return ReplyLengthCurve(freeWords: max(freeWords, 10), perWord: perWord, power: power)
    }

    /// The bonus to ending the reply after `words` words.
    public func endBonus(words: Int) -> Float {
        let over = words - freeWords
        return over <= 0 ? 0 : perWord * pow(Float(over), power)
    }

    /// Words in the reply being written: the text after the last line break. Han, kana and hangul
    /// characters count as half a word each (a Chinese reply of 8 characters reads like 4 words).
    public static func words(inLastLine text: Substring) -> Int {
        let line = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        var spaced = 0, wide = 0, inWord = false
        for scalar in line.unicodeScalars {
            if isWide(scalar) { wide += 1; inWord = false; continue }
            if CharacterSet.whitespaces.contains(scalar) { inWord = false; continue }
            if !inWord, CharacterSet.alphanumerics.contains(scalar) { spaced += 1; inWord = true }
        }
        return spaced + wide / 2
    }

    static func isWide(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
        default: return false
        }
    }

    /// Whether a token's text ends a reply: it holds a line break, or it is only sentence-end
    /// punctuation (".", "!", "?", "…", "。", "！", "？", optionally with a space).
    public static func endsReply(_ bytes: ArraySlice<UInt8>) -> Bool {
        if bytes.contains(UInt8(ascii: "\n")) { return true }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && text.allSatisfy { ".!?…。！？".contains($0) }
    }
}
