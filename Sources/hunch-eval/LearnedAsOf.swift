// Learned words and phrases as of each message (profile `learnedAsOf`). The real history already
// holds the messages being tested, so today's learned state would hand the model their answers.
// Instead, for each case: the sentences Hunch saved before the case was written (each saved sentence
// has its own date), minus any that share a five-word run with the case, go into a throwaway store
// and through the app's own learning path (`HistoryService`, its rules: a word turns active once
// typed often enough on enough days). Then the case's requests get learned words, learned phrases
// and vocabulary notes from that store, as the app adds them (`LearningController`), at the case's
// own time. Words added by hand in Settings count at any time.
//
// The real store is read only; the throwaway stores live in a temp folder and are deleted after.
// Nothing from it is written outside eval/local/ (the check report goes there).
import CryptoKit
import AppKit
import Foundation
import HunchCore
import HunchHistory

final class LearnedAsOf: @unchecked Sendable {
    struct Sentence { var text: String; var at: Date; var appKey: String? }

    /// Per case: its store and the time its learned state is read at.
    private struct Snapshot { var service: HistoryService; var samples: HistoryService?; var at: Date; var sentences: Int; var excluded: Int; var later: Int }

    private let sentences: [Sentence]
    /// Sentences the writing samples leave out (`ReplayProfile.styleEchoBelow`), by text. Set before `prepare`.
    private var echoes: Set<String> = []
    private let snippets: [HunchHistory.StyleSnippet]
    private let manualWords: [String]
    private let blockedWords: [String]
    private let directory: URL
    private let keys = InMemoryKeyProvider(key: SymmetricKey(size: .bits256))
    private let lock = NSLock()
    private var snapshots: [String: Snapshot] = [:]
    /// Display name ("Claude") → app key ("com.anthropic.claudefordesktop"), from the history's own keys.
    private let appKeysByName: [String: String]
    /// Slider value 0–3 (Settings → Personalize); the app scales word bias by 2.
    let strength: Float

    /// Sentences saved within this long before a case's time don't count: the case's own message is
    /// saved when it is sent or the field is left, a little after typing.
    static let margin: TimeInterval = 120

    nonisolated(unsafe) private static var shared: LearnedAsOf?   // guarded by sharedLock
    private static let sharedLock = NSLock()
    static var current: LearnedAsOf? { sharedLock.withLock { shared } }

    /// Loads the history once per process. `storePath`: a history file to read instead of the real one
    /// (tests); its key must be the real store's (the app's keychain key).
    static func load(strength: Float, storePath: String? = nil) throws -> LearnedAsOf {
        if let s = sharedLock.withLock({ shared }) { return s }
        let store = storePath.map { EncryptedHistoryStore(url: URL(fileURLWithPath: $0)) } ?? EncryptedHistoryStore()
        let (model, state) = store.loadResult()
        guard !model.style.snippets.isEmpty || !model.entries.isEmpty else {
            throw EvalError("learnedAsOf: the history is empty or unreadable (load state: \(state))")
        }
        let s = try LearnedAsOf(model: model, strength: strength)
        sharedLock.withLock { shared = s }
        return s
    }

    /// Active learned words in the real store today, for comparison with the rebuilt ones.
    let realActiveWords: Int

    init(model: VocabularyModel, strength: Float) throws {
        realActiveWords = model.entries.values.filter { $0.active && !$0.blocked }.count
        sentences = model.style.snippets.map { Sentence(text: $0.text, at: $0.createdAt, appKey: $0.appKey) }
            .sorted { $0.at < $1.at }
        snippets = model.style.snippets
        manualWords = model.entries.values.filter { $0.origin != .learned && !$0.blocked }.map(\.text).sorted()
        blockedWords = model.entries.values.filter(\.blocked).map(\.text).sorted()
        self.strength = strength
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hunch-eval-asof-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        appKeysByName = Self.names(for: Set(sentences.compactMap(\.appKey)))
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// The app key a case's text was written under: the site's host, else the app's bundle ID found
    /// from its display name.
    func appKey(_ c: ReplayCase) -> String? {
        if let key = AppKey.make(bundleID: nil, urlHost: c.domain) { return key }
        guard let app = c.app else { return nil }
        if app.contains(".") { return AppKey.make(bundleID: nil, urlHost: app).flatMap { appKeysByName[$0] ?? $0 } }
        return appKeysByName[app.lowercased()]
    }

    /// The case's time; cases without one (the repo's own sets) see the whole history, as today's app.
    static func time(_ c: ReplayCase) -> Date? {
        c.capturedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// Writing samples only from sentences with less than `bar` of accepted suggestion text.
    func leaveOutEchoes(below bar: Double) throws {
        let echo = try StyleEcho(log: StyleEcho.liveLog)
        echoes = Set(snippets.filter { $0.createdAt >= echo.since && echo.share($0) >= bar }.map(\.text))
        printErr("learnedAsOf: writing samples leave out \(echoes.count) of \(snippets.count) sentences (accepted text ≥ \(bar))")
    }

    /// Builds every case's store, oldest case first. Call before replaying.
    func prepare(_ cases: [ReplayCase]) async throws {
        let ordered = cases.sorted { (Self.time($0) ?? .distantFuture) < (Self.time($1) ?? .distantFuture) }
        for c in ordered where lock.withLock({ snapshots[c.id] == nil }) {
            let at = Self.time(c) ?? Date()
            let cut = at.addingTimeInterval(-Self.margin)
            let own = Self.runs(c.text)
            var kept: [Sentence] = []
            var excluded = 0
            var later = 0
            for s in sentences {
                let shares = !own.isDisjoint(with: Self.runs(s.text))
                guard s.at < cut else { if shares { later += 1 }; continue }
                if shares { excluded += 1; continue }
                kept.append(s)
            }
            let service = try await build(kept, id: c.id, now: at)
            let samples = echoes.isEmpty ? nil : try await sampleStore(kept.filter { !echoes.contains($0.text) })
            lock.withLock { snapshots[c.id] = Snapshot(service: service, samples: samples, at: at, sentences: kept.count, excluded: excluded, later: later) }
        }
        printErr("learnedAsOf: \(ordered.count) cases, \(sentences.count) saved sentences, \(manualWords.count) words added by hand")
    }

    /// A throwaway store with `kept` as saved sentences, learned through the app's learning path.
    private func build(_ kept: [Sentence], id: String, now: Date) async throws -> HistoryService {
        let url = directory.appendingPathComponent("\(UUID().uuidString).bin")
        let store = EncryptedHistoryStore(url: url, keys: keys)
        let categories = AppCategories(patches: [:])
        var model = VocabularyModel()
        for s in kept {
            _ = model.style.add(text: s.text, at: s.at, appKey: s.appKey, categoryOf: { categories.category(of: $0) })
        }
        try store.save(model)
        let service = HistoryService(store: store, saveDelay: .seconds(3600))
        await service.setAppCategories { categories }
        for w in manualWords { _ = try? await service.add(text: w, now: now) }
        for w in blockedWords { _ = try? await service.block(text: w, now: now) }
        await Self.type(kept, into: service)
        _ = await service.consolidateIfDue(idle: true, now: now)
        return service
    }

    /// A store that only has saved sentences, for the writing samples.
    private func sampleStore(_ kept: [Sentence]) async throws -> HistoryService {
        let store = EncryptedHistoryStore(url: directory.appendingPathComponent("\(UUID().uuidString).bin"), keys: keys)
        let categories = AppCategories(patches: [:])
        var model = VocabularyModel()
        for s in kept { _ = model.style.add(text: s.text, at: s.at, appKey: s.appKey, categoryOf: { categories.category(of: $0) }) }
        try store.save(model)
        let service = HistoryService(store: store, saveDelay: .seconds(3600))
        await service.setAppCategories { categories }
        return service
    }

    /// Plays each sentence through the learning path on its own date, as `Persona.typeSentences`: at
    /// each word a placeholder suggestion shows and the writer types over it with their own word.
    private static func type(_ sentences: [Sentence], into service: HistoryService) async {
        let placeholder = " qqzx"
        for (n, s) in sentences.enumerated() {
            let field = FieldID(pid: 4, elementHash: n + 1, generation: 1)
            var t = s.at
            var typed = ""
            for (i, w) in s.text.split(separator: " ", omittingEmptySubsequences: true).enumerated() {
                let before = typed
                await service.record(.suggestionShown(field: field, before: before,
                                                      suggestion: before.isEmpty ? String(placeholder.dropFirst()) : placeholder,
                                                      scores: [], boosted: []), at: t)
                typed += (i == 0 ? "" : " ") + w
                t = t.addingTimeInterval(1.5)
                await service.record(.textChanged(field: field, before: typed + " ", appKey: s.appKey), at: t)
            }
            await service.record(.focusLeft(field: field), at: t.addingTimeInterval(2))
            // Consolidate as the app does when idle, about daily, so words activate on the right dates.
            if n % 25 == 24 { _ = await service.consolidateIfDue(idle: true, now: t) }
        }
    }

    /// Learned words, phrases and vocabulary notes for this request, as the app adds them with
    /// learning on (`LearningController.bias` / `vocabulary`), read at the case's time.
    /// With `samples`, the writing samples too, picked from the sentences saved before the case the way
    /// the app picks them (`HistoryService.styleExamples`: same app or category, pinned per field), instead
    /// of the replay's pool of other cases.
    func personalize(_ request: inout CompletionRequest, case c: ReplayCase, before: String, samples: Bool = false) async {
        if samples, c.surface != .code, let snap = lock.withLock({ snapshots[c.id] }) {
            request.input.styleExamples = await (snap.samples ?? snap.service).styleExamples(for: before, field: request.context.field,
                                                                           appKey: appKey(c), k: 2)
        }
        guard let got = await learned(case: c, before: before, screen: request.input.screenContext) else { return }
        request.input.vocabulary = got.vocabulary
        var bias = got.bias
        // Keep phrases another source already set (the `--phrases` option) when this has none.
        if bias.phrases.isEmpty, !request.bias.phrases.isEmpty {
            bias.phrases = request.bias.phrases
            bias.phraseStrength = request.bias.phraseStrength
        }
        request.bias = bias
    }

    /// The learned context for one request, nil when the case gets none (code, strength off, no store).
    func learned(case c: ReplayCase, before: String, screen: String?) async -> (vocabulary: [String], bias: LearnedBias)? {
        guard c.surface != .code, strength > 0, let snap = lock.withLock({ snapshots[c.id] }) else { return nil }
        let key = appKey(c)
        let vocabulary = await snap.service.gatedVocabulary(before: before, screen: screen, appKey: key, now: snap.at).map(\.text)
        var bias = await snap.service.bias(for: before, strength: strength * 2, appKey: key, now: snap.at)
        let phraseStrength = LearnedBias.phraseStrength(personalize: strength)
        if phraseStrength > 0 {
            bias.phrases = await snap.service.phrases(for: before, appKey: key).map { .init(text: $0.text, weight: $0.weight) }
            bias.phraseStrength = bias.phrases.isEmpty ? 0 : phraseStrength
        }
        if debug {
            printErr("ASOF [\(c.id)] at \(ISO8601DateFormatter().string(from: snap.at)) key \(key ?? "-") | sentences \(snap.sentences) "
                     + "(excluded \(snap.excluded)) | vocab \(vocabulary) | words \(bias.entries.prefix(6).map(\.text)) "
                     + "| phrases \(bias.phrases.prefix(3).map(\.text))")
        }
        return (vocabulary, bias)
    }

    private let debug = ProcessInfo.processInfo.environment["GT_PERSONA_DEBUG"] != nil

    // MARK: Check

    struct CaseCheck: Codable {
        var id: String
        var at: String
        var appKey: String?
        var sentences: Int
        var excluded: Int
        /// Saved sentences after the cut that share a five-word run with the case (its own message,
        /// saved when sent): what the time cut keeps out.
        var laterCopies: Int
        var activeWords: Int
        /// Requests at each word of the case: how many got any learned word, phrase or note.
        var requests: Int
        var withWords: Int
        var withPhrases: Int
        var withNotes: Int
        /// Learned phrases or bias words whose five-word runs come from the case's own text.
        var leaks: [String]
        /// Requests that got writing samples from the sentence library as of the case.
        var withSamples: Int = 0
        /// Samples sharing a five-word run with the case's own text, or saved after the case's cut.
        var sampleLeaks: [String] = []
    }

    /// What each case's requests would carry, at every word of its text, and whether any learned phrase
    /// repeats a five-word run of the case's own text (a leak).
    func check(_ c: ReplayCase) async -> CaseCheck? {
        guard let snap = lock.withLock({ snapshots[c.id] }) else { return nil }
        let key = appKey(c)
        let own = Self.runs(c.text)
        var requests = 0, words = 0, phrases = 0, notes = 0
        var leaks: Set<String> = []
        var samples = 0
        var sampleLeaks: Set<String> = []
        let cut = snap.at.addingTimeInterval(-Self.margin)
        let savedAt = Dictionary(sentences.map { ($0.text, $0.at) }, uniquingKeysWith: { a, _ in a })
        let field = FieldID(pid: 9, elementHash: c.id.hashValue, generation: 1)
        let tokens = c.text.split(separator: " ", omittingEmptySubsequences: false)
        for n in 2..<max(3, tokens.count) where n <= tokens.count {
            let before = (c.prefix ?? "") + tokens.prefix(n).joined(separator: " ") + " "
            guard let got = await learned(case: c, before: before, screen: c.screen) else { continue }
            requests += 1
            if !got.bias.entries.isEmpty { words += 1 }
            if !got.bias.phrases.isEmpty { phrases += 1 }
            if !got.vocabulary.isEmpty { notes += 1 }
            // A phrase holding a five-word run of the case's own text came from the case itself.
            for p in got.bias.phrases where !Self.runs(p.text).isDisjoint(with: own) { leaks.insert(p.text) }
            let picked = c.surface == .code ? [] : await snap.service.styleExamples(for: before, field: field, appKey: key, k: 2)
            if !picked.isEmpty { samples += 1 }
            for t in picked where !Self.runs(t).isDisjoint(with: own) || (savedAt[t].map { $0 >= cut } ?? false) {
                sampleLeaks.insert(t)
            }
        }
        return CaseCheck(id: c.id, at: ISO8601DateFormatter().string(from: snap.at), appKey: key, sentences: snap.sentences,
                         excluded: snap.excluded, laterCopies: snap.later, activeWords: await snap.service.activeWords().count, requests: requests,
                         withWords: words, withPhrases: phrases, withNotes: notes, leaks: leaks.sorted(),
                         withSamples: samples, sampleLeaks: sampleLeaks.sorted())
    }

    // MARK: Helpers

    /// Lowercased five-word runs (letters and digits only).
    static func runs(_ text: String, length: Int = 5) -> Set<String> {
        let w = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        guard w.count >= length else { return [] }
        return Set((0...(w.count - length)).map { w[$0..<($0 + length)].joined(separator: " ") })
    }

    /// Display names for bundle IDs (lowercased), from the installed apps.
    private static func names(for keys: Set<String>) -> [String: String] {
        var out: [String: String] = [:]
        for key in keys where key.split(separator: ".").count >= 3 {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) else { continue }
            let info = Bundle(url: url)?.infoDictionary
            for name in [info?["CFBundleDisplayName"] as? String, info?["CFBundleName"] as? String,
                         url.deletingPathExtension().lastPathComponent].compactMap({ $0 }) {
                out[name.lowercased()] = out[name.lowercased()] ?? key
            }
        }
        return out
    }
}

// MARK: - `learned-check`

/// `learned-check --cases <file> [--max 20] [--strength 1.5] [--out eval/local/learned-check]`: builds the
/// learned-as-of stores for the first cases with a time, and reports what their requests would carry and
/// any leak (a learned phrase holding a five-word run of the case's own text). Personal: --out must be
/// under eval/local/.
func runLearnedCheckCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--cases", "--max", "--strength", "--out"])
    guard let casesPath = parsed.value("--cases") else {
        printErr("usage: hunch-eval learned-check --cases <file> [--max 20] [--strength 1.5] [--out eval/local/learned-check]")
        return ExitCode.usage
    }
    let out = parsed.value("--out") ?? "eval/local/learned-check"
    guard out.hasPrefix("eval/local/") else {
        printErr("learned-check writes personal text: --out must be under eval/local/ (git-ignored)")
        return ExitCode.usage
    }
    do {
        let all = try loadReplayCases(casesPath)
        let timed = all.filter { LearnedAsOf.time($0) != nil }
        let cases = Array(timed.prefix(parsed.value("--max").flatMap(Int.init) ?? 20))
        let asOf = try LearnedAsOf.load(strength: parsed.value("--strength").flatMap(Float.init) ?? 1.5)
        let start = ContinuousClock.now
        try await asOf.prepare(cases)
        let built = ContinuousClock.now - start
        var rows: [LearnedAsOf.CaseCheck] = []
        for c in cases { if let r = await asOf.check(c) { rows.append(r) } }
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try rows.map { String(decoding: try enc.encode($0), as: UTF8.self) }.joined(separator: "\n")
            .write(toFile: out + "/learned-check.jsonl", atomically: true, encoding: .utf8)
        var md = "# learned-check: \(cases.count) cases with a time (of \(all.count)), built in \(built)\n\n"
        md += "| case | at | app key | sentences | excluded | later copies | active words | requests | words | phrases | notes | samples | leaks | sample leaks |\n"
        md += "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
        for r in rows {
            md += "| \(r.id) | \(r.at) | \(r.appKey ?? "-") | \(r.sentences) | \(r.excluded) | \(r.laterCopies) | \(r.activeWords) | \(r.requests) | "
                + "\(r.withWords) | \(r.withPhrases) | \(r.withNotes) | \(r.withSamples) | \(r.leaks.count) | \(r.sampleLeaks.count) |\n"
        }
        let leaky = rows.filter { !$0.leaks.isEmpty || !$0.sampleLeaks.isEmpty }
        md += "\nLeaks: \(leaky.count) of \(rows.count) cases. Active learned words in the real store today: "
            + "\(asOf.realActiveWords).\n"
        try md.write(toFile: out + "/learned-check.md", atomically: true, encoding: .utf8)
        printOut(md)
        return leaky.isEmpty ? ExitCode.ok : ExitCode.failure
    } catch {
        printErr("learned-check: \(error)")
        return ExitCode.failure
    }
}
