import Foundation
import HunchCore

/// Text handling around dictation: what whisper hands back, what the cleanup model hands back, and
/// fitting the result into the field. Pure, so it is tested without audio or a model.
public enum DictationText {
    // MARK: Transcript

    /// Whisper's transcript without its non-speech markers ("[BLANK_AUDIO]", "(music)", "[Music]",
    /// "*laughs*") and the subtitle credits it invents on silence. Empty when nothing was said.
    /// `keepsPhantoms`: one phrase of a longer dictation, where speech was heard: a sentence that only
    /// looks like an invented credit ("Thanks for watching.") was really said.
    public static func scrubTranscript(_ raw: String, keepsPhantoms: Bool = false) -> String {
        var text = raw
        for pattern in [#"\[[^\]]{1,40}\]"#, #"\((?:music|applause|laughter|laughs|silence|noise|inaudible|blank_audio)\)"#,
                        #"\*[^*\n]{1,30}\*"#, #"（[^）]{1,20}）"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        let collapsed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !keepsPhantoms && isPhantom(collapsed) ? "" : collapsed
    }

    /// Lines whisper writes on silence, with case, spaces and punctuation taken out.
    static let phantomLines: Set<String> = [
        "thanksforwatching", "thankyouforwatching", "thankyousomuchforwatching", "thanksforwatchingeveryone",
        "pleasesubscribe", "likeandsubscribe", "pleaselikeandsubscribe", "pleasesubscribetomychannel",
    ]
    /// Subtitle credits whisper invents on silence: a line starting with one of these.
    static let phantomPrefixes = ["字幕由", "字幕by", "subtitlesby", "請不吝點贊", "请不吝点赞"]

    /// Every sentence is a phantom line or credit: a real sentence that merely holds the words
    /// ("Thanks for watching the kids", "我想訂閱這個頻道") stays.
    static func isPhantom(_ text: String) -> Bool {
        // A period ends a sentence only before a space or the end ("Amara.org" stays whole).
        let sentences = text.replacingOccurrences(of: #"[.!?](?=\s|$)|[。！？\n]"#, with: "\n",
                                                  options: .regularExpression)
            .split(separator: "\n")
            .map { line in
                String(String.UnicodeScalarView(line.lowercased().unicodeScalars.filter {
                    $0.properties.isAlphabetic || $0.properties.numericType != nil
                }))
            }
            .filter { !$0.isEmpty }
        guard !sentences.isEmpty else { return false }
        return sentences.allSatisfy { line in
            phantomLines.contains(line) || phantomPrefixes.contains(where: { line.hasPrefix($0) })
        }
    }

    /// Nothing but filler or punctuation: nothing to insert.
    public static func isEmptySpeech(_ text: String) -> Bool {
        let fillers: Set<String> = ["um", "uh", "er", "erm", "hmm", "mm", "ah", "oh", "嗯", "呃", "啊", "欸"]
        return tokens(text).allSatisfy { fillers.contains($0) }
    }

    /// Filler sounds (um, uh, erm, hmm) taken out before a chunk goes to the cleanup model. Phrase-by-phrase
    /// Whisper often writes them as their own capitalized, punctuated bits ("Um. So I think"), which the
    /// model tends to leave alone as finished text. A comma around the filler goes with it; a sentence
    /// end after it stays when words come before it. "Mm-hmm", "umbrella" and "er" (a word in German)
    /// stay, and so do "5 mm", "HMM" and, in German and Portuguese (`language`, Whisper's code), "um".
    /// Chinese fillers are left to the model.
    public static func droppingFillers(_ text: String, language: String? = nil) -> String {
        let ns = text as NSString
        let matches = fillerPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: out),
                  let wordRange = Range(match.range(withName: "word"), in: out) else { continue }
            let word = out[wordRange]
            if word.allSatisfy(\.isUppercase) { continue }
            if let language, umIsAWord.contains(language), word.lowercased() == "um" { continue }
            var keep = ""
            if let endRange = Range(match.range(withName: "end"), in: out), !endRange.isEmpty {
                let before = out[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if let last = before.last, !".!?。！？".contains(last) { keep = String(out[endRange]) }
            }
            out.replaceSubrange(range, with: keep)
        }
        out = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+([,.!?…])"#, with: "$1", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Languages where "um" is a word ("um drei Uhr", "um livro").
    private static let umIsAWord: Set<String> = ["de", "pt"]

    /// The layout command ("new line", "new paragraph") `raw` starts and ends with, as line breaks.
    /// A chunk's cleaned text is trimmed, so the break it made at an edge has to be put back
    /// (`keepingBreaks`).
    static func edgeBreaks(_ raw: String) -> (lead: String, trail: String) {
        func breaks(_ pattern: NSRegularExpression) -> String {
            guard let match = pattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return "" }
            return match.range(withName: "paragraph").location != NSNotFound ? "\n\n" : "\n"
        }
        return (breaks(leadingLayout), breaks(trailingLayout))
    }

    /// `cleaned` with the line breaks the user asked for at the edges of `raw`. Only when the cleanup took
    /// the words as a command: a text that still has them there ("I need a new line.") gets none.
    public static func keepingBreaks(_ cleaned: String, raw: String) -> String {
        let said = edgeBreaks(raw)
        let body = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return body }
        func stillSaid(_ part: Substring) -> Bool {
            anyLayout.firstMatch(in: String(part), range: NSRange(location: 0, length: String(part).utf16.count)) != nil
        }
        return (stillSaid(body.prefix(40)) ? "" : said.lead) + body + (stillSaid(body.suffix(40)) ? "" : said.trail)
    }

    /// Nothing but a layout command: no words to clean up or insert.
    public static func isOnlyLayout(_ text: String) -> Bool {
        onlyLayout.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let layoutCommand = #"(?:(?<paragraph>new paragraph|另起一段|新段落)|new ?line|換行|换行)"#
    // swiftlint:disable force_try
    private static let leadingLayout = try! NSRegularExpression(
        pattern: #"^[^\p{L}\p{N}]*"# + layoutCommand + #"(?![a-z])"#, options: [.caseInsensitive])
    private static let trailingLayout = try! NSRegularExpression(
        pattern: #"(?<![a-z])"# + layoutCommand + #"[^\p{L}\p{N}]*$"#, options: [.caseInsensitive])
    private static let anyLayout = try! NSRegularExpression(pattern: layoutCommand, options: [.caseInsensitive])
    private static let onlyLayout = try! NSRegularExpression(
        pattern: #"^[^\p{L}\p{N}]*"# + layoutCommand + #"[^\p{L}\p{N}]*$"#, options: [.caseInsensitive])
    // swiftlint:enable force_try

    // A filler word on its own, with a comma before it and the punctuation after it.
    // swiftlint:disable:next force_try
    private static let fillerPattern = try! NSRegularExpression(
        pattern: #"(?:[,，][ \t]*)?(?<![\p{L}\p{N}'’\-])(?<word>u+m+|u+h+m*|erm+|h+m+|(?<![\p{N}][ \u00A0]?)m{2,})(?![\p{L}\p{N}'’\-])"#
            + #"[,，…]*(?<end>[.!?](?![\p{L}\p{N}.]))?\.*"#,
        options: [.caseInsensitive])

    // MARK: Cleanup output

    public enum Rejection: String, Sendable, Equatable {
        case empty, doubled, copiedContext, tooLong, tooShort
    }

    public enum Verdict: Sendable, Equatable {
        case accept(String)
        case reject(Rejection)
    }

    /// Checks the cleanup's reply against the transcript; on any rejection the raw transcript goes in.
    /// - tooLong: it added a lot (an answer, an explanation, a continuation).
    /// - tooShort: it lost most of what was said (cut off, or it summarised).
    /// - doubled: the cleaned text twice in a row.
    /// - copiedContext: a run of the field's text that wasn't said.
    public static func check(_ reply: String, transcript: String, textBefore: String?) -> Verdict {
        let text = stripWrappers(reply, transcript: transcript)
        guard !text.isEmpty else { return .reject(.empty) }
        let said = tokens(transcript)
        let out = tokens(text)
        if isDoubled(out, said: said) { return .reject(.doubled) }
        if let before = textBefore, copiesContext(out, context: tokens(before), said: said) {
            return .reject(.copiedContext)
        }
        if Double(out.count) > Double(said.count) * 1.6 + 8 { return .reject(.tooLong) }
        if said.count >= 12, Double(out.count) < Double(said.count) * 0.35 { return .reject(.tooShort) }
        return .accept(text)
    }

    /// Removes tags and labels a model may wrap its reply in. A label the user said ("Output: the results
    /// look fine") stays.
    public static func stripWrappers(_ reply: String, transcript: String) -> String {
        var text = reply.replacingOccurrences(of: "</?transcript>", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = ["cleaned transcript:", "cleaned text:", "written:", "output:", "cleaned:"]
        let opening = tokens(String(transcript.prefix(80))).prefix(5)
        if let label = labels.first(where: { text.lowercased().hasPrefix($0) }),
           !tokens(label).allSatisfy(opening.contains) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// The same run of at least six words twice, back to back, that wasn't said twice.
    static func isDoubled(_ out: [String], said: [String]) -> Bool {
        guard out.count >= 12, out.count % 2 == 0 else { return false }
        let half = out.count / 2
        guard Array(out[..<half]) == Array(out[half...]) else { return false }
        // Said twice for real: the transcript holds (nearly) every word of the half twice.
        var counts: [String: Int] = [:]
        for t in said { counts[t, default: 0] += 1 }
        let twice = out[..<half].filter { (counts[$0] ?? 0) >= 2 }.count
        return Double(twice) < Double(half) * 0.8
    }

    /// Eight or more words in a row from the field's text that the transcript doesn't have.
    static func copiesContext(_ out: [String], context: [String], said: [String], run: Int = 8) -> Bool {
        guard out.count >= run, context.count >= run else { return false }
        func grams(_ t: [String]) -> Set<[String]> {
            guard t.count >= run else { return [] }
            return Set((0...(t.count - run)).map { Array(t[$0..<($0 + run)]) })
        }
        let fromContext = grams(context).subtracting(grams(said))
        guard !fromContext.isEmpty else { return false }
        return !grams(out).isDisjoint(with: fromContext)
    }

    /// Lowercased words for comparing texts; Chinese and Japanese split into words by the system.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
            .replacingOccurrences(of: "’", with: "'")
        folded.enumerateSubstrings(in: folded.startIndex..., options: [.byWords, .localized]) { word, _, _, _ in
            // With `.localized` the system also hands back the spaces between Chinese words.
            if let word, word.contains(where: { $0.isLetter || $0.isNumber }) {
                out.append(word.replacingOccurrences(of: "'", with: ""))
            }
        }
        return out
    }

    // MARK: Fitting into the field

    /// `text` as it should go in after `before`: a space in front when both sides are words written
    /// with spaces (not Chinese or Japanese, not after a space, a line break or an opening bracket).
    ///
    /// Mid-sentence (the caret before a word, `following`): a space after it too, and no sentence
    /// period at its end when the sentence carries on in lowercase. `raw` (the transcript, not the
    /// cleanup's text): after an unfinished sentence, Whisper's sentence-start capital comes off the
    /// first word, unless it's "I", an acronym, a name in `names` or a word with inner capitals.
    public static func fitted(_ text: String, after before: String, following: String = "", raw: Bool = false,
                              names: Set<String> = []) -> String {
        guard let first = text.first else { return text }
        var body = text
        if raw, continuesSentence(before), !isCJK(first) { body = lowercasedStart(body, names: names) }
        if let next = following.first, next.isLetter || next.isNumber, !isCJK(next),
           let end = body.last, !end.isWhitespace, !isCJK(end) {
            if next.isLowercase, body.hasSuffix("."), !body.hasSuffix("..") { body.removeLast() }
            body += " "
        } else if let next = following.drop(while: { $0 == " " }).first, next.isLowercase,
                  body.hasSuffix("."), !body.hasSuffix("..") {
            body.removeLast()
        }
        guard let last = before.last, let head = body.first else { return body }
        if last.isWhitespace || "([{“‘\"'/-".contains(last) { return body }
        if isCJK(last) || isCJK(head) { return body }
        if head.isLetter || head.isNumber || "(“\"'".contains(head) { return " " + body }
        return body
    }

    /// The text before the caret stops inside a sentence: its last mark is a word or a comma-like
    /// mark, not a sentence end or a line break.
    static func continuesSentence(_ before: String) -> Bool {
        guard let last = before.last(where: { $0 != " " && $0 != "\t" }) else { return false }
        if isCJK(last) { return false }
        return last.isLetter || last.isNumber || ",;:".contains(last)
    }

    /// `text` with its first word lowercased when that word only carries a sentence-start capital.
    static func lowercasedStart(_ text: String, names: Set<String>) -> String {
        let word = text.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
        guard let head = word.first, head.isUppercase, word.count > 1 else { return text }
        let letters = word.dropFirst().filter(\.isLetter)
        guard !letters.isEmpty, letters.allSatisfy(\.isLowercase) else { return text }  // "iOS", "NASA"
        if word.hasPrefix("I'") || word.hasPrefix("I’") { return text }               // "I'm", "I'll"
        let bare = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
        if names.contains(bare) || names.contains(where: { $0.hasPrefix(bare + " ") }) { return text }
        return head.lowercased() + text.dropFirst()
    }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains {
            switch $0.value {
            case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
                true
            default: false
            }
        }
    }

    // MARK: Names from the screen and the window title

    /// Words that look like names or terms, most frequent first: capitalized words that don't start
    /// a sentence (and runs of them, "Alex Morgan"), words with inner capitals or digits ("iOS",
    /// "GPT-5", "McKinsey"). Chinese has no capitals to go by, so none is taken from it.
    public static func names(in text: String, limit: Int = 30) -> [String] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        func add(_ name: String) {
            guard name.count >= 2, name.count <= 40 else { return }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        let pattern = #"[\p{L}\p{N}][\p{L}\p{N}'’._\-]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        var run: [String] = []
        var previousEnd = 0
        func flush() {
            if !run.isEmpty { add(run.joined(separator: " ")) }
            run = []
        }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var word = ns.substring(with: match.range)
            while let tail = word.last, ".-_'’".contains(tail) { word.removeLast() }
            let gap = ns.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
            let isFirst = previousEnd == 0
            previousEnd = match.range.location + match.range.length
            let sentenceStart = isFirst || gap.contains(where: { ".!?。！？\n:|•·—–".contains($0) })
            // A run of capitalized words continues only across plain spaces.
            if !gap.allSatisfy({ $0 == " " }) { flush() }
            guard isNameLike(word, sentenceStart: sentenceStart) else { flush(); continue }
            if run.count < 3 { run.append(word) } else { flush(); run = [word] }
        }
        flush()
        // Most frequent first; ties keep the order they appeared in.
        return order.enumerated().sorted { a, b in
            let (ca, cb) = (counts[a.element]!, counts[b.element]!)
            return ca != cb ? ca > cb : a.offset < b.offset
        }.prefix(limit).map(\.element)
    }

    /// Lowercase terms on screen that `names(in:)` can't see ("kubectl", "csv", "nginx"): the screen's
    /// distinctive words (`ScreenWords`) written in lowercase there, that no name already covers. In the
    /// order they first appear, at most `limit`.
    public static func screenTerms(in screen: String, words: ScreenWords, names: [String], limit: Int = 20) -> [String] {
        guard !words.isEmpty else { return [] }
        let covered = Set(names.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
        var out: [String] = []
        var seen = Set<String>()
        let pattern = #"[\p{Ll}\p{N}][\p{Ll}\p{N}'’_\-]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = screen as NSString
        for match in regex.matches(in: screen, range: NSRange(location: 0, length: ns.length)) {
            // A whole word only: not the tail of a capitalized one ("ubernetes" in "Kubernetes").
            if match.range.location > 0 {
                let previous = ns.substring(with: NSRange(location: match.range.location - 1, length: 1))
                if previous.first.map({ $0.isLetter || $0.isNumber }) == true { continue }
            }
            var word = ns.substring(with: match.range)
            while let tail = word.last, "-_'’".contains(tail) { word.removeLast() }
            guard word.contains(where: \.isLetter), words.contains(word), !covered.contains(word),
                  seen.insert(word).inserted else { continue }
            out.append(word)
            if out.count >= limit { break }
        }
        return out
    }

    static func isNameLike(_ word: String, sentenceStart: Bool) -> Bool {
        guard let first = word.first, first.isLetter, !word.contains(where: isCJK) else { return false }
        if commonCapitalized.contains(word.lowercased()) { return false }
        let rest = word.dropFirst()
        // "Hunch", "McKinsey", and "iOS", "eBay".
        let innerCapital = rest.contains { $0.isUppercase } && (first.isLowercase || rest.contains { $0.isLowercase })
        let lettersAndDigits = word.contains { $0.isNumber }
        if innerCapital || lettersAndDigits { return true }
        if word.count >= 2, word.allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "-" }) { return true }  // NASA
        return first.isUppercase && !sentenceStart
    }

    /// Capitalized for grammar, not because they name anything.
    static let commonCapitalized: Set<String> = [
        "i", "i'm", "i've", "i'll", "i'd", "the", "a", "an", "and", "or", "but", "if", "this", "that", "it", "we",
        "you", "he", "she", "they", "my", "our", "your", "ok", "okay", "yes", "no", "hi", "hello", "thanks",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february",
        "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "re", "fw", "fwd", "new", "edit", "view", "file", "window", "help", "untitled", "inbox", "draft",
    ]
}
