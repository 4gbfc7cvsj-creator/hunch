// `real-cases`: builds a fresh replay case set from everything collected (typing samples, eval
// captures, the encrypted history, plus the repo's own sets for surfaces personal data lacks),
// balanced by bucket, with the text of accepted suggestions cut off (the person did not write it),
// and split into a frozen dev half and test half. The output is personal: it goes under
// eval/local/real-world/ (git-ignored) and is never committed or pushed.
import CryptoKit
import Foundation
import HunchCore
import HunchHistory

// MARK: - Command

func runRealCasesCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--out", "--per-bucket", "--seed"])
    let out = parsed.value("--out") ?? "eval/local/real-world"
    let perBucket = parsed.value("--per-bucket").flatMap(Int.init) ?? 40
    let seed = parsed.value("--seed").flatMap(UInt64.init) ?? 7
    let refreeze = parsed.flags.contains("--refreeze")
    // --newest: take the most recent personal moments first (the current set), not a seeded sample.
    let newest = parsed.flags.contains("--newest")
    guard out.hasPrefix("eval/local/") else {
        printErr("real-cases writes personal text: --out must be under eval/local/ (git-ignored)")
        return ExitCode.usage
    }
    let manifestPath = out + "/manifest.json"
    // The dev/test split is frozen once written: results stay comparable across runs.
    if FileManager.default.fileExists(atPath: manifestPath) && !refreeze {
        printErr("real-cases: \(manifestPath) exists and the split is frozen; pass --refreeze to rebuild it")
        return ExitCode.usage
    }

    var dropped: [String: Int] = [:]
    var cutCounts: [String: Int] = [:]
    let logs = NSHomeDirectory() + "/Library/Logs/Hunch/"
    let acceptedTexts = loadAcceptedSuggestionTexts(logs + "live-outcomes.jsonl")
    let liveRows = loadLiveRows(logs + "live-outcomes.jsonl")

    // 1. Typing samples.
    var typing: [ReplayCase] = []
    let samples = loadTypingSamples(logs + "typing-samples.jsonl")
    for (i, sample) in samples.enumerated() {
        switch typingSampleCase(sample, index: i, live: liveRows) {
        case .kept(let c):
            typing.append(c)
            if (c.tags ?? []).contains("cutViaLiveLog") { cutCounts["typing(via live log)", default: 0] += 1 }
        case .dropped(let why): dropped["typing:" + why, default: 0] += 1
        }
    }

    // 2. Eval captures; one that repeats a typing sample is dropped and lends its screen to the sample.
    var captures: [ReplayCase] = (try? loadReplayCases(logs + "eval-captures.jsonl")) ?? []
    for i in typing.indices {
        guard let at = parseTime(typing[i].capturedAt) else { continue }
        let mine = typing[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Compare with the full final text, not the cut one, so a cut sample still matches.
        let full = samples.first(where: { typingID($0) == typing[i].id })?.final
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? mine
        if let j = captures.firstIndex(where: { cap in
            guard let t = parseTime(cap.capturedAt), abs(t.timeIntervalSince(at)) <= 600 else { return false }
            let other = cap.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !other.isEmpty && (full == other || full.contains(other) || other.contains(full))
        }) {
            let cap = captures.remove(at: j)
            typing[i].screen = typing[i].screen ?? cap.screen
            typing[i].domain = typing[i].domain ?? cap.domain
            typing[i].windowTitle = typing[i].windowTitle ?? cap.windowTitle
            dropped["capture:duplicateOfTyping", default: 0] += 1
        }
    }
    var captureCases: [ReplayCase] = []
    for var c in captures {
        c.id = "cap-" + c.id
        c.tags = (c.tags ?? []) + ["capture"]
        captureCases.append(c)
    }

    // 3. The encrypted history (read only).
    var history: [ReplayCase] = []
    if !parsed.flags.contains("--no-history") {
        let (model, state) = EncryptedHistoryStore().loadResult()
        if model.style.snippets.isEmpty {
            printErr("real-cases: no saved sentences in the history (load state: \(state)); continuing without")
        }
        for var c in historyCases(model.style.snippets, max: Int.max) {
            c.id = "hist-" + shortHash(c.text)
            history.append(c)
        }
    }

    // Accepted suggestions inside captures and history are cut off like those in typing samples.
    var personalOthers: [(ReplayCase, String)] = captureCases.map { ($0, "capture") } + history.map { ($0, "history") }
    for i in personalOthers.indices {
        var (c, source) = personalOthers[i]
        if let cut = cutBeforeAccepted(c.text, accepted: acceptedTexts) {
            guard keepsEnough(cut) else {
                dropped[source + ":tooShortAfterCut", default: 0] += 1
                personalOthers[i].0.text = ""
                continue
            }
            c.text = cut
            c.tags = (c.tags ?? []) + ["acceptedCut"]
            cutCounts[source, default: 0] += 1
        }
        personalOthers[i].0 = c
    }
    let keptOthers = personalOthers.filter { !$0.0.text.isEmpty }

    // 4. Repo sets.
    var repo: [ReplayCase] = []
    for file in ["cases", "noisy-cases", "two-sided-cases", "long-cases", "personal-cases"] {
        let name = file == "cases" ? "cases.jsonl" : file + ".jsonl"
        for var c in (try? loadReplayCases("eval/replay/" + name)) ?? [] {
            c.id = "repo-\(file)-\(c.id)"
            c.tags = (c.tags ?? []) + ["repo", name]
            repo.append(c)
        }
    }

    // Classify, tag and pool everything by (bucket, source).
    var pools: [String: [String: [ReplayCase]]] = [:]
    func add(_ c: ReplayCase, source: String) {
        var c = c
        var tags = c.tags ?? []
        guard let (bucket, extra) = bucketChoice(for: c) else {
            dropped[source + ":noBucket", default: 0] += 1
            return
        }
        tags += extra
        tags += ["bucket:" + bucket, "src:" + source]
        c.tags = Array(NSOrderedSet(array: tags)) as? [String] ?? tags
        pools[bucket, default: [:]][source, default: []].append(c)
    }
    for c in typing { add(c, source: "typing") }
    for (c, source) in keptOthers { add(c, source: source) }
    for c in repo { add(c, source: "repo") }
    for (_, cs) in typing.map({ ($0.id, $0) }) where (cs.tags ?? []).contains("acceptedCut") {
        cutCounts["typing", default: 0] += 1
    }

    // Fill each bucket: personal data first, then the repo sets.
    var rng = SeededRNG(seed: seed)
    var chosen: [(bucket: String, source: String, c: ReplayCase)] = []
    for bucket in realBuckets {
        var seen = Set<String>()
        var taken = 0
        for source in ["typing", "capture", "history", "repo"] where taken < perBucket {
            // Longest first among near-identical texts (a field captured while it grew); then a seeded shuffle.
            var pool = (pools[bucket]?[source] ?? []).sorted { ($0.text.count, $1.id) > ($1.text.count, $0.id) }
            var unique: [ReplayCase] = []
            var keys = Set<String>()
            for c in pool where keys.insert(dedupKey(c.text)).inserted { unique.append(c) }
            pool = unique.sorted { $0.id < $1.id }
            if newest && source != "repo" {
                pool.sort { ($0.capturedAt ?? "") > ($1.capturedAt ?? "") }
            } else {
                rng.shuffle(&pool)
            }
            for c in pool where taken < perBucket {
                guard seen.insert(dedupKey(c.text)).inserted else {
                    dropped[source + ":nearDuplicate", default: 0] += 1
                    continue
                }
                chosen.append((bucket, source, c))
                taken += 1
            }
        }
    }

    // Split per bucket, then write.
    var dev: [(String, String, ReplayCase)] = [], test: [(String, String, ReplayCase)] = []
    for bucket in realBuckets {
        let items = chosen.filter { $0.bucket == bucket }
        let halves = stratifiedSplit(ids: items.map(\.c.id))
        for item in items {
            if halves[item.c.id] == .dev { dev.append((item.bucket, item.source, item.c)) }
            else { test.append((item.bucket, item.source, item.c)) }
        }
    }
    let order = { (a: (String, String, ReplayCase), b: (String, String, ReplayCase)) in (a.0, a.2.id) < (b.0, b.2.id) }
    dev.sort(by: order); test.sort(by: order)

    do {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let devData = try encodeLines(dev.map(\.2)), testData = try encodeLines(test.map(\.2))
        try devData.write(to: URL(fileURLWithPath: out + "/cases-dev.jsonl"))
        try testData.write(to: URL(fileURLWithPath: out + "/cases-test.jsonl"))

        var counts: [String: [String: [String: Int]]] = [:]
        for (split, rows) in [("dev", dev), ("test", test)] {
            for (bucket, source, _) in rows { counts[bucket, default: [:]][split, default: [:]][source, default: 0] += 1 }
        }
        var manifest: [String: Any] = [
            "created": ISO8601DateFormatter().string(from: Date()),
            "seed": seed, "perBucket": perBucket,
            "counts": counts, "acceptedCut": cutCounts, "dropped": dropped,
            "sha256": ["cases-dev.jsonl": sha256Hex(devData), "cases-test.jsonl": sha256Hex(testData)],
        ]
        manifest["totals"] = ["dev": dev.count, "test": test.count]
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: URL(fileURLWithPath: manifestPath))

        printOut("bucket     source    dev  test")
        for bucket in realBuckets {
            for source in ["typing", "capture", "history", "repo"] {
                let d = counts[bucket]?["dev"]?[source] ?? 0, t = counts[bucket]?["test"]?[source] ?? 0
                if d + t > 0 {
                    printOut(bucket.padding(toLength: 10, withPad: " ", startingAt: 0) + " "
                             + source.padding(toLength: 9, withPad: " ", startingAt: 0)
                             + String(d).padding(toLength: 5, withPad: " ", startingAt: 0) + String(t))
                }
            }
        }
        printOut("total: dev \(dev.count), test \(test.count)")
        printOut("acceptedCut: " + cutCounts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        printOut("dropped: " + dropped.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        printOut("wrote \(out)/cases-dev.jsonl, \(out)/cases-test.jsonl, \(manifestPath)")
        return ExitCode.ok
    } catch {
        printErr("real-cases: \(error)")
        return ExitCode.failure
    }
}

// MARK: - Current case set

/// The frozen set (comparable across runs, but it ages) and the current one (rebuilt from the newest data).
let frozenCasesDir = "eval/local/real-world"
let currentCasesDir = "eval/local/real-world/current"

/// The case set an eval command should use: an explicit --cases-dir; the frozen set with --historical;
/// otherwise the current set, rebuilt first when any personal log changed after it was built.
func resolveCasesDir(_ parsed: ParsedArgs, command: String) async -> String? {
    if let dir = parsed.value("--cases-dir") { return dir }
    if parsed.flags.contains("--historical") { return frozenCasesDir }
    let logs = NSHomeDirectory() + "/Library/Logs/Hunch/"
    let fm = FileManager.default
    let newestLog = ["typing-samples.jsonl", "eval-captures.jsonl", "live-outcomes.jsonl"]
        .compactMap { try? fm.attributesOfItem(atPath: logs + $0)[.modificationDate] as? Date }.max()
    let manifest = currentCasesDir + "/manifest.json"
    let built = (try? fm.attributesOfItem(atPath: manifest)[.modificationDate] as? Date) ?? nil
    if let built, let newestLog, newestLog <= built {
        printErr("\(command): using the current case set \(currentCasesDir) (built \(ISO8601DateFormatter().string(from: built)))")
        return currentCasesDir
    }
    printErr("\(command): rebuilding the current case set from the newest data (pass --historical for the frozen set)")
    guard await runRealCasesCommand(["--out", currentCasesDir, "--refreeze", "--newest"]) == ExitCode.ok else { return nil }
    return currentCasesDir
}

// MARK: - Typing samples

struct RealTypingKey: Codable { var c: String; var d: Int? }

/// One line of typing-samples.jsonl (the fields this command needs).
struct RealTypingSample: Codable {
    var typed: String
    var final: String
    var app: String?
    var surface: String?
    var capturedAt: String?
    var keys: [RealTypingKey]?
}

func loadTypingSamples(_ path: String) -> [RealTypingSample] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(RealTypingSample.self, from: Data($0.utf8)) }
}

func typingID(_ s: RealTypingSample) -> String { "ty-" + shortHash((s.capturedAt ?? "") + "|" + String(s.final.prefix(40))) }

enum TypingOutcome { case kept(ReplayCase), dropped(String) }

func typingSampleCase(_ s: RealTypingSample, index: Int, live: [LiveRow] = []) -> TypingOutcome {
    guard let keys = s.keys else { return .dropped("noKeys") }
    let rows = liveRowsFor(sample: s, in: live)
    let site = mostCommonSite(rows)
    var text = s.final
    var tags = ["typing"]
    // Key replay first; when it cannot be aligned, the live log's accepted suggestions say what to cut.
    var cut: String?
    var failure: String?
    if let spans = acceptedSpans(keys: keys.map(\.c), typed: s.typed) {
        if let first = spans.first {
            cut = cutFinal(typed: s.typed, final: s.final, firstSpan: first)
            if cut == nil { failure = "cutUnmapped" }
        }
    } else {
        failure = "alignmentFailed"
    }
    if failure != nil {
        let accepted = rows.filter { $0.accepts > 0 }.compactMap { $0.acceptedText }
        guard let viaLog = cutBeforeAccepted(s.final, accepted: accepted, minLength: 3) else { return .dropped(failure!) }
        cut = viaLog
        tags.append("cutViaLiveLog")
    }
    if let cut {
        text = cut
        tags.append("acceptedCut")
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard keepsEnough(text) else { return .dropped("tooShort") }
    let app = s.app ?? ""
    let surface = personalSurface(original: SurfaceKind(rawValue: s.surface ?? "") ?? .unknown, app: app, domain: site, title: nil)
    return .kept(ReplayCase(id: typingID(s), surface: surface, tags: tags, app: s.app, domain: site, text: text, capturedAt: s.capturedAt))
}

// MARK: - Pure helpers

/// Typed text in a typing sample that came from accepted suggestions, as character ranges of `typed`.
/// `keys` are the key characters: "\b" deletes the last one, "\t" is an accept key whose text is in
/// `typed` but not in the keys. The keys are replayed onto a buffer with a marker at every accept, the
/// segments between markers are found in `typed` in order, and what lies between the end of one
/// segment and the start of the next (after an accept) is the accepted text. Nil when the keys do not
/// line up with `typed` (edits in the middle, a truncated key log); empty when nothing was accepted.
func acceptedSpans(keys: [String], typed: String) -> [Range<Int>]? {
    var buffer: [Character?] = []   // nil is the accept marker
    var anyAccept = false
    for k in keys {
        if k == "\t" { buffer.append(nil); anyAccept = true }
        else if k == "\u{8}" { _ = buffer.popLast() }
        else if let ch = k.first, k.count == 1 { buffer.append(ch) }
        // Anything else (arrows, modifiers) has no text; a mismatch below catches the cases it matters.
    }
    guard anyAccept else { return [] }
    var segments: [[Character]] = [[]]
    for item in buffer {
        if let ch = item { segments[segments.count - 1].append(ch) } else { segments.append([]) }
    }
    let t = Array(typed)
    var cursor = 0
    var pendingStart: Int?
    var spans: [Range<Int>] = []
    for (i, seg) in segments.enumerated() {
        if i > 0 && pendingStart == nil { pendingStart = cursor }
        if seg.isEmpty { continue }
        guard let at = findSub(seg, in: t, from: cursor) else { return nil }
        if let start = pendingStart {
            // The first segment may start anywhere (the key log can begin mid-text); later ones follow an accept.
            if at > start { spans.append(start..<at) }
            pendingStart = nil
        }
        cursor = at + seg.count
    }
    if let start = pendingStart, t.count > start { spans.append(start..<t.count) }
    return spans
}

func findSub(_ sub: [Character], in text: [Character], from: Int) -> Int? {
    guard !sub.isEmpty, text.count >= sub.count, from <= text.count - sub.count else { return nil }
    for i in from...(text.count - sub.count) where text[i] == sub[0] && Array(text[i..<(i + sub.count)]) == sub { return i }
    return nil
}

/// `final` cut where the first accepted span of `typed` began. Autocorrect may have changed words,
/// so the position is found by the shared prefix, else by finding the accepted text in `final`.
func cutFinal(typed: String, final: String, firstSpan: Range<Int>) -> String? {
    let t = Array(typed), f = Array(final)
    let pre = Array(t[..<min(firstSpan.lowerBound, t.count)])
    if f.starts(with: pre) { return backOffToWordStart(f, at: pre.count) }
    let span = Array(t[firstSpan.lowerBound..<min(firstSpan.upperBound, t.count)])
    if span.count >= 4, let at = findSub(span, in: f, from: max(0, firstSpan.lowerBound - 40)) ?? findSub(span, in: f, from: 0) {
        return backOffToWordStart(f, at: at)
    }
    return nil
}

/// The text before `at`, without a half-typed word at its end (the rest of that word was accepted).
func backOffToWordStart(_ text: [Character], at: Int) -> String {
    var end = min(at, text.count)
    func isWord(_ c: Character) -> Bool { (c.isLetter || c.isNumber) && !isHanOrKana(c) }
    if end > 0, end < text.count, isWord(text[end - 1]), isWord(text[end]) {
        while end > 0, isWord(text[end - 1]) { end -= 1 }
    }
    return String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
}

func isHanOrKana(_ c: Character) -> Bool { c.unicodeScalars.contains { isHanScalar($0) || isKanaScalar($0) } }
func isHanScalar(_ s: Unicode.Scalar) -> Bool {
    switch s.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
    default: false
    }
}
func isKanaScalar(_ s: Unicode.Scalar) -> Bool { (0x3040...0x30FF).contains(s.value) }

/// Long enough to type: 12+ characters and 3+ words, or 6+ CJK characters.
func keepsEnough(_ text: String) -> Bool {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let cjk = t.unicodeScalars.filter(isHanScalar).count
    if cjk >= 6 { return true }
    return t.count >= 12 && t.split(whereSeparator: { $0.isWhitespace }).count >= 3
}

/// What the person accepted from shown suggestions (live-outcomes.jsonl), 8+ characters each.
func loadAcceptedSuggestionTexts(_ path: String) -> [String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    var out = Set<String>()
    for line in text.split(separator: "\n") {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              o["kind"] as? String == "suggestion", (o["accepts"] as? Int ?? 0) > 0,
              let suggestion = o["suggestion"] as? String, let n = o["acceptedChars"] as? Int, n > 0 else { continue }
        let accepted = String(suggestion.prefix(n)).trimmingCharacters(in: .whitespacesAndNewlines)
        if accepted.count >= 8 { out.insert(accepted) }
    }
    return out.sorted()
}

/// `text` cut before the earliest accepted suggestion it contains; nil when it contains none.
func cutBeforeAccepted(_ text: String, accepted: [String], minLength: Int = 0) -> String? {
    var earliest: String.Index?
    for a in accepted where a.count >= minLength {
        if let r = text.range(of: a), earliest == nil || r.lowerBound < earliest! { earliest = r.lowerBound }
    }
    guard let at = earliest else { return nil }
    let chars = Array(text)
    return backOffToWordStart(chars, at: text.distance(from: text.startIndex, to: at))
}

/// A live-log row for a shown suggestion (kind "suggestion").
struct LiveRow {
    var app: String
    var site: String?
    var at: Date
    var accepts: Int
    /// The part of the suggestion that was taken, trimmed; nil when too short to search for.
    var acceptedText: String?
}

func loadLiveRows(_ path: String) -> [LiveRow] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    var rows: [LiveRow] = []
    for line in text.split(separator: "\n") {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              o["kind"] as? String == "suggestion", let at = parseTime(o["at"] as? String) else { continue }
        let n = o["acceptedChars"] as? Int ?? 0
        let accepted = (o["suggestion"] as? String).map { String($0.prefix(n)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let site = (o["site"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        rows.append(LiveRow(app: o["app"] as? String ?? "", site: site, at: at, accepts: o["accepts"] as? Int ?? 0,
                            acceptedText: accepted))
    }
    return rows
}

/// Whether a live row's bundle id belongs to a display name ("Messages" is com.apple.MobileSMS).
func liveAppMatches(display: String, bundle: String) -> Bool {
    let known = ["messages": "com.apple.mobilesms", "chatgpt": "com.openai.chat", "google chrome": "com.google.chrome"]
    let d = display.lowercased()
    if let id = known[d] { return bundle.lowercased() == id }
    return bundle.lowercased().contains(d.replacingOccurrences(of: " ", with: ""))
}

/// Rows for the sample's app inside its typing window: from the time the first key went down
/// (3 s early) to 2 s after it was captured.
func liveRowsFor(sample s: RealTypingSample, in rows: [LiveRow]) -> [LiveRow] {
    guard let end = parseTime(s.capturedAt), let app = s.app else { return [] }
    let ds = (s.keys ?? []).compactMap(\.d)
    let span = Double((ds.max() ?? 0) - (ds.min() ?? 0)) / 1000
    let lo = end.addingTimeInterval(-span - 3), hi = end.addingTimeInterval(2)
    return rows.filter { $0.at >= lo && $0.at <= hi && liveAppMatches(display: app, bundle: $0.app) }
}

func mostCommonSite(_ rows: [LiveRow]) -> String? {
    var counts: [String: Int] = [:]
    for r in rows { if let site = r.site { counts[site, default: 0] += 1 } }
    return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
}

let realBuckets = ["chat", "email", "document", "aiPrompt", "zhTrad", "code"]

/// The surface of personal data: the recorded one when it names a place, else guessed from the app
/// and site (typing samples mostly say "unknown").
func personalSurface(original: SurfaceKind, app: String, domain: String?, title: String?) -> SurfaceKind {
    switch original {
    case .email, .chat, .document, .note, .code, .terminal, .shell, .agentPrompt: return original
    default: break
    }
    let a = app.lowercased(), d = (domain ?? "").lowercased()
    func host(_ names: [String]) -> Bool { names.contains { d.contains($0) } }
    if ["claude", "chatgpt", "gemini", "perplexity"].contains(a) || host(["claude.ai", "chatgpt.com", "openai.com", "gemini.google", "perplexity.ai"]) { return .agentPrompt }
    if host(["google.", "amazon."]) && !host(["mail.google", "docs.google", "gemini.google"]) { return .search }
    if ["messages", "discord", "whatsapp", "slack", "line", "telegram", "signal", "wechat", "messenger"].contains(a)
        || host(["discord.com", "reddit.com", "youtube.com", "slack.com", "whatsapp.com", "messenger.com", "web.telegram"]) { return .chat }
    if ["mail", "outlook", "spark", "superhuman"].contains(a) || host(["mail.google.com", "outlook."]) { return .email }
    if ["textedit", "notes", "pages", "word", "notion", "obsidian", "bear", "google docs"].contains(a) || host(["docs.google.com", "notion.so"]) { return .document }
    if ["xcode", "terminal", "iterm2", "iterm", "cursor", "zed", "visual studio code", "code", "warp", "ghostty"].contains(a) { return .code }
    return original
}

/// The bucket for a case and extra tags (nil when it fits none): Han text is always the zh bucket.
func bucketChoice(for c: ReplayCase) -> (String, [String])? {
    let surface = personalSurface(original: c.surface, app: c.app ?? "", domain: c.domain, title: c.windowTitle)
    var extra: [String] = []
    let hasHan = c.text.unicodeScalars.contains(where: isHanScalar)
    if hasHan {
        extra.append(HanScript.usesTraditional(c.text) ? "zhTrad" : "zhSimp")
        if c.text.unicodeScalars.contains(where: isKanaScalar) { extra.append("kana") }
        return ("zhTrad", extra)
    }
    let reddit = (c.domain ?? "").lowercased().contains("reddit.com") || (c.windowTitle ?? "").lowercased().contains("reddit")
    if reddit { return ("chat", ["reddit"]) }
    switch surface {
    case .agentPrompt: return ("aiPrompt", extra)
    case .chat: return ("chat", extra)
    case .email: return ("email", extra)
    case .document, .note: return ("document", extra)
    case .code, .terminal, .shell: return ("code", extra)
    default: return nil
    }
}

/// Near-identical texts share their first 40 characters.
func dedupKey(_ text: String) -> String {
    String(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(40))
}

enum SplitHalf { case dev, test }

/// 64-bit FNV-1a: stable across runs and machines (Swift's hashValue is not).
func fnv1a(_ s: String) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return h
}

func shortHash(_ s: String) -> String { String(String(fnv1a(s), radix: 16).prefix(8)) }

/// 50/50 by the hash of the id; when a bucket of two or more ends up all in one half, its case with
/// the hash closest to the other side moves over so both halves exist.
func stratifiedSplit(ids: [String]) -> [String: SplitHalf] {
    var out: [String: SplitHalf] = [:]
    for id in ids { out[id] = fnv1a(id) % 2 == 0 ? .dev : .test }
    guard ids.count >= 2 else { return out }
    let devCount = out.values.filter { $0 == .dev }.count
    if devCount == 0 || devCount == ids.count {
        let moving = ids.min { (fnv1a($0) >> 1, $0) < (fnv1a($1) >> 1, $1) }!
        out[moving] = devCount == 0 ? .dev : .test
    }
    return out
}

func parseTime(_ s: String?) -> Date? { s.flatMap { ISO8601DateFormatter().date(from: $0) } }

func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

func encodeLines(_ cases: [ReplayCase]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    var out = Data()
    for c in cases { out.append(try encoder.encode(c)); out.append(0x0A) }
    return out
}

/// SplitMix64: a small seeded generator, so a seed always picks the same cases.
struct SeededRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func shuffle<T>(_ a: inout [T]) {
        guard a.count > 1 else { return }
        for i in stride(from: a.count - 1, to: 0, by: -1) { a.swapAt(i, Int(next() % UInt64(i + 1))) }
    }
}
