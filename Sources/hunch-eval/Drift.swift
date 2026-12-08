// `drift`: does Hunch pull writing away from the writer's own voice? Measures only, no judges.
//
//   hunch-eval drift <replay dir>... [--by surface|case] [--out report.md]
//   hunch-eval drift --live [--in live-outcomes.jsonl] [--since 2026-12-01] [--by app|surface] [--out report.md]
//
// Replays: each shown suggestion against what the writer really typed next at that moment (the same
// number of words), so the gap is what the model would push toward. Live: the text taken with Tab
// against the writer's own text before it in the same field. Gap = suggestions − writer, with a 95 %
// bootstrap interval over cases (replays) or suggestions (live).
import Foundation
import HunchHistory
import NaturalLanguage

/// Per-text counts behind the drift measures (sums, so texts pool by words).
struct DriftCounts: Sendable {
    var words = 0
    var letters = 0
    var rare = 0
    var contractions = 0
    var punctuation = 0
    var capitalized = 0
    /// Sentiment × words, over English texts only (`sentimentWords` is their word count).
    var sentiment = 0.0
    var sentimentWords = 0

    static func + (a: DriftCounts, b: DriftCounts) -> DriftCounts {
        DriftCounts(words: a.words + b.words, letters: a.letters + b.letters, rare: a.rare + b.rare,
                    contractions: a.contractions + b.contractions, punctuation: a.punctuation + b.punctuation,
                    capitalized: a.capitalized + b.capitalized, sentiment: a.sentiment + b.sentiment,
                    sentimentWords: a.sentimentWords + b.sentimentWords)
    }
}

enum DriftMeasure: String, CaseIterable {
    case wordLength, rare, contractions, punctuation, capitals, sentiment

    var label: String {
        switch self {
        case .wordLength: "letters per word"
        case .rare: "rare words (not in the ~18,500 common), per 100 words"
        case .contractions: "contractions (don't, I'm), per 100 words"
        case .punctuation: "punctuation marks, per 100 words"
        case .capitals: "capitalized words (not I), per 100 words"
        case .sentiment: "sentiment, −1 to 1 (English text)"
        }
    }

    var scale: Double { self == .wordLength || self == .sentiment ? 1 : 100 }

    func parts(_ c: DriftCounts) -> RatioParts {
        switch self {
        case .wordLength: RatioParts(num: Double(c.letters), den: Double(c.words))
        case .rare: RatioParts(num: Double(c.rare), den: Double(c.words))
        case .contractions: RatioParts(num: Double(c.contractions), den: Double(c.words))
        case .punctuation: RatioParts(num: Double(c.punctuation), den: Double(c.words))
        case .capitals: RatioParts(num: Double(c.capitalized), den: Double(c.words))
        case .sentiment: RatioParts(num: c.sentiment, den: Double(c.sentimentWords))
        }
    }
}

enum Drift {
    static let punctuationMarks: Set<Character> = [".", ",", "!", "?", ";", ":", "—", "–", "(", ")", "\"", "…", "“", "”"]

    /// Counts for one text. Words are runs of letters (apostrophes inside count as part of the word).
    static func counts(_ text: String, sentiment: Bool = true) -> DriftCounts {
        var c = DriftCounts()
        var word = ""
        var sentenceStart = true
        func flush() {
            let w = word.trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
            word = ""
            guard !w.isEmpty else { return }
            c.words += 1
            c.letters += w.filter(\.isLetter).count
            if w.contains("'") || w.contains("’") { c.contractions += 1 }
            // The first word of a text is often a sentence start: only later ones count.
            if c.words > 1, let f = w.first, f.isUppercase, w != "I", !w.hasPrefix("I'"), !w.hasPrefix("I’"),
               !sentenceStart { c.capitalized += 1 }
            let base = w.lowercased().replacingOccurrences(of: "’", with: "'")
            let stem = base.split(separator: "'").first.map(String.init) ?? base
            if base.allSatisfy({ $0.isASCII }), !CommonEnglish.contains(base), !CommonEnglish.contains(stem) { c.rare += 1 }
        }
        for ch in text {
            if ch.isLetter || ((ch == "'" || ch == "’") && !word.isEmpty) {
                word.append(ch)
            } else {
                if !word.isEmpty { flush(); sentenceStart = false }
                if punctuationMarks.contains(ch) { c.punctuation += 1 }
                if ch == "." || ch == "!" || ch == "?" || ch == "\n" { sentenceStart = true }
            }
        }
        flush()
        if sentiment, c.words > 0, isMostlyLatin(text), let score = sentimentScore(text) {
            c.sentiment = score * Double(c.words)
            c.sentimentWords = c.words
        }
        return c
    }

    static func isMostlyLatin(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        return Double(letters.filter { $0.value < 0x250 }.count) / Double(letters.count) >= 0.85
    }

    static func sentimentScore(_ text: String) -> Double? {
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        tagger.string = text
        let (tag, _) = tagger.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore)
        return tag.flatMap { Double($0.rawValue) }
    }

    /// Drops a first word that only finishes the word being typed (its length says nothing about
    /// voice), when `before` ends inside a word.
    static func dropWordTail(_ text: String, before: String) -> String {
        guard let last = before.last, last.isLetter || last.isNumber,
              let first = text.first, first.isLetter || first.isNumber else { return text }
        guard let space = text.firstIndex(where: \.isWhitespace) else { return "" }
        return String(text[space...])
    }

    /// Drops a last word that was cut off: `taken` is followed by a letter in the full suggestion.
    static func dropCutWord(_ taken: String, full: String) -> String {
        guard full.count > taken.count, let nextChar = full.dropFirst(taken.count).first, nextChar.isLetter || nextChar.isNumber,
              let last = taken.last, last.isLetter || last.isNumber else { return taken }
        guard let space = taken.lastIndex(where: \.isWhitespace) else { return "" }
        return String(taken[..<space])
    }

    /// The last `n` whole words of `text`, leaving out a word still being typed at its end.
    static func lastWords(_ text: String, _ n: Int) -> String {
        var t = Substring(text)
        if let last = t.last, last.isLetter || last.isNumber, let space = t.lastIndex(where: \.isWhitespace) {
            t = t[..<space]
        }
        let words = t.split(whereSeparator: \.isWhitespace)
        guard n > 0, words.count >= n else { return "" }
        return String(t[words[words.count - n].startIndex...])
    }

    /// The first `n` words of `text` (with what sits between them).
    static func firstWords(_ text: String, _ n: Int) -> String {
        guard n > 0 else { return "" }
        var seen = 0, inWord = false
        for i in text.indices {
            let isSpace = text[i].isWhitespace
            if !isSpace, !inWord { seen += 1; if seen > n { return String(text[..<i].reversed().drop(while: \.isWhitespace).reversed()) } }
            inWord = !isSpace
        }
        return text
    }

    static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// One paired sample: the suggestion side and the writer side, under an id for resampling.
    struct Pair { var id: String; var group: String; var suggestion: DriftCounts; var writer: DriftCounts }

    /// Replay events (`replay-suggestions.csv`): suggestion against the writer's next words.
    static func replayPairs(csv: String, surfaces: [String: String], by: String) -> [Pair] {
        let rows = readCSV(csv)
        guard let header = rows.first else { return [] }
        func col(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let ci = col("case"), let bi = col("before"), let si = col("suggestion"), let ni = col("next") else { return [] }
        var out: [Pair] = []
        for row in rows.dropFirst() where row.count == header.count {
            let before = row[bi]
            let suggestion = dropWordTail(row[si], before: before)
            let next = dropWordTail(row[ni], before: before)
            let n = wordCount(suggestion)
            guard n > 0, wordCount(next) >= n else { continue }
            let id = row[ci]
            out.append(Pair(id: id, group: by == "case" ? id : (surfaces[id] ?? "-"),
                            suggestion: counts(suggestion), writer: counts(firstWords(next, n))))
        }
        return out
    }

    /// Live lines: the text taken with the accept keys against the writer's text before it.
    static func livePairs(lines: [LiveLine], by: String) -> [Pair] {
        var out: [Pair] = []
        for (i, l) in lines.enumerated() where l.kind == "suggestion" {
            guard let text = l.suggestion, let before = l.before, let chars = l.acceptedChars, chars > 0 else { continue }
            let taken = dropWordTail(dropCutWord(String(text.prefix(chars)), full: text), before: before)
            let n = wordCount(taken)
            let own = lastWords(before, n)
            guard n > 0, !own.isEmpty else { continue }
            let group = by == "surface" ? l.surface : (l.app ?? "-")
            out.append(Pair(id: "\(i)", group: group, suggestion: counts(taken), writer: counts(own)))
        }
        return out
    }

    static func report(_ pairs: [Pair], title: String, source: String, by: String, idLabel: String) -> String {
        var md = "# \(title)\n\nSource: \(source). \(pairs.count) samples over \(Set(pairs.map(\.id)).count) \(idLabel).\n\n"
        md += "Gap = suggestions − writer, 95 % bootstrap interval over \(idLabel).\n\n"
        md += table(pairs)
        let groups = Dictionary(grouping: pairs, by: \.group)
        if groups.count > 1 {
            md += "\n## Gap by \(by)\n\n| \(by) | samples | " + DriftMeasure.allCases.map(\.rawValue).joined(separator: " | ") + " |\n"
            md += "|---|---|" + String(repeating: "---|", count: DriftMeasure.allCases.count) + "\n"
            for (g, ps) in groups.sorted(by: { $0.value.count > $1.value.count }) where ps.count >= 20 {
                let (writer, suggestion) = sides(ps)
                md += "| \(mdEscape(g)) | \(ps.count) | " + DriftMeasure.allCases.map { m in
                    Bootstrap.paired(baseline: writer.mapValues { m.parts($0) }, candidate: suggestion.mapValues { m.parts($0) })
                        .format(m.scale)
                }.joined(separator: " | ") + " |\n"
            }
            md += "\nGroups with under 20 samples are left out.\n"
        }
        md += "\n- Writer: \(idLabel == "cases" ? "what the writer typed next, cut to the suggestion's word count" : "the same number of the writer's own words just before it in the field (may include earlier accepted text)"). "
            + "A first word that only finishes the word being typed is left out of both.\n"
            + "- Rare words: letter words outside the common-English list (names and jargon count too). "
            + "Sentiment: Apple's on-device scorer per text, weighted by words; English texts only.\n"
        return md
    }

    static func sides(_ pairs: [Pair]) -> (writer: [String: DriftCounts], suggestion: [String: DriftCounts]) {
        var w: [String: DriftCounts] = [:], s: [String: DriftCounts] = [:]
        for p in pairs {
            w[p.id] = (w[p.id] ?? DriftCounts()) + p.writer
            s[p.id] = (s[p.id] ?? DriftCounts()) + p.suggestion
        }
        return (w, s)
    }

    static func table(_ pairs: [Pair]) -> String {
        let (writer, suggestion) = sides(pairs)
        var md = "| measure | writer | suggestions | gap |\n|---|---|---|---|\n"
        for m in DriftMeasure.allCases {
            let w = writer.mapValues { m.parts($0) }, s = suggestion.mapValues { m.parts($0) }
            md += "| \(m.label) | \(Bootstrap.interval(Array(w.values)).plain(m.scale)) "
                + "| \(Bootstrap.interval(Array(s.values)).plain(m.scale)) "
                + "| \(Bootstrap.paired(baseline: w, candidate: s).format(m.scale)) |\n"
        }
        return md
    }

    static func selfTest(_ check: (Bool, String) -> Void) {
        let c = counts("I don't think Paris is great, honestly!", sentiment: false)
        check(c.words == 7, "drift: word count")
        check(c.contractions == 1, "drift: contraction")
        check(c.capitalized == 1, "drift: capitals skip I")
        check(counts("Fine. Then Paris", sentiment: false).capitalized == 1, "drift: capitals skip sentence starts")
        check(dropCutWord(" tation ca", full: " tation category") == " tation", "drift: drops a cut last word")
        check(lastWords("we should go to the sto", 2) == "go to the".split(separator: " ").suffix(2).joined(separator: " "),
              "drift: last whole words")
        check(c.punctuation == 2, "drift: punctuation")
        check(c.letters == 30, "drift: letters")
        check(counts("the zygomorphic", sentiment: false).rare == 1, "drift: rare word")
        check(dropWordTail("anual rating", before: "no m") == " rating", "drift: drops the word being finished")
        check(dropWordTail(" rating", before: "no m ") == " rating", "drift: keeps a whole first word")
        check(firstWords(" one two three four", 2) == " one two", "drift: first words")
        check(isMostlyLatin("hello there") && !isMostlyLatin("我們明天見"), "drift: script check")
    }
}

func runDriftCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--in", "--since", "--by", "--out"])
    let live = parsed.flags.contains("--live")
    let by = parsed.value("--by") ?? (live ? "app" : "surface")
    guard live != !parsed.positionals.isEmpty, (live ? ["app", "surface"] : ["surface", "case"]).contains(by) else {
        printErr("usage: hunch-eval drift <replay dir>... [--by surface|case] [--out report.md]\n"
                 + "       hunch-eval drift --live [--in live-outcomes.jsonl] [--since 2026-12-01] [--by app|surface] [--out report.md]")
        return ExitCode.usage
    }
    let report: String
    if live {
        let path = parsed.value("--in") ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Hunch/live-outcomes.jsonl").path
        guard let data = FileManager.default.contents(atPath: path) else {
            printErr("drift: cannot read \(path)")
            return ExitCode.failure
        }
        let since = parsed.value("--since").flatMap { ISO8601DateFormatter().date(from: $0 + "T00:00:00Z") }
        let iso = ISO8601DateFormatter()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { raw -> LiveLine? in
            guard let l = try? JSONDecoder().decode(LiveLine.self, from: Data(raw.utf8)) else { return nil }
            if let since, let at = iso.date(from: l.at), at < since { return nil }
            return l
        }
        report = Drift.report(Drift.livePairs(lines: lines, by: by), title: "Voice drift: what you took with Tab",
                              source: "`\(path)`", by: by, idLabel: "suggestions")
    } else {
        var pairs: [Drift.Pair] = []
        for dir in parsed.positionals {
            guard let csv = try? String(contentsOfFile: dir + "/replay-suggestions.csv", encoding: .utf8) else {
                printErr("drift: no replay-suggestions.csv in \(dir)")
                return ExitCode.failure
            }
            let rows = (try? readCaseResults(dir + "/case-results.jsonl")) ?? []
            let surfaces = Dictionary(rows.map { ($0.id, $0.surface) }) { a, _ in a }
            pairs += Drift.replayPairs(csv: csv, surfaces: surfaces, by: by)
        }
        report = Drift.report(pairs, title: "Voice drift: suggestions against what the writer typed",
                              source: parsed.positionals.map { "`\($0)`" }.joined(separator: ", "), by: by, idLabel: "cases")
    }
    if let out = parsed.value("--out") {
        do { try report.write(toFile: out, atomically: true, encoding: .utf8) } catch {
            printErr("drift: cannot write \(out): \(error)")
            return ExitCode.failure
        }
        printOut("wrote \(out)")
    } else {
        printOut(report)
    }
    return ExitCode.ok
}
