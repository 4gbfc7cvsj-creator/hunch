// `dictation`: spoken dictations, from audio to the text that goes in. Each case is a line of
// eval/dictation/audio-cases.jsonl, spoken by the system voices (`say`, cached under eval/local/) or a
// recording (`audio`, private: keep those under eval/local/). It goes through the app's own steps:
// - heard: Whisper on the whole recording, per names hint (`--prompts`), and how sure it was of each word;
// - final (`--model`): phrases cut at pauses by Silero as the app cuts them, Whisper per phrase, chunks of
//   finished sentences cleaned while "talking" (`DictationChunkLedger`), then the tail.
// Scores word error rate, names heard right, and names written that nobody said (hint echo).
// The phrase and chunk constants mirror DictationController; the model always keeps up with the speech.
import AVFoundation
import Foundation
import HunchCore
import HunchEngine
import HunchLlama
import HunchModels
import HunchPrompt
import HunchText
import HunchWhisper

struct DictationAudioCase: Decodable, Sendable {
    var id: String
    /// names, trap (screen names that sound like the words said), plain, long, repair.
    var kind: String
    /// What the voice reads; `[[slnc 700]]` is a pause of 700 ms.
    var say: String
    /// A recording instead of a voice (16 kHz mono wav).
    var audio: String?
    /// The text that should go in. Default: what was said.
    var clean: String?
    /// Names said, spelled right.
    var names: [String]?
    var screen: String?
    var title: String?
    /// Words that must not be in the final text (a corrected "Thursday").
    var gone: [String]?

    /// The words said, without the pauses.
    var said: String {
        say.replacingOccurrences(of: #"\[\[[^\]]*\]\]"#, with: " ", options: .regularExpression)
    }
}

/// A names hint for Whisper.
enum HintArm: String, CaseIterable {
    /// No hint at all.
    case none
    /// What the app sent until 2026-12-22: learned words only, stopping at the first that doesn't fit 400 characters.
    case today
    /// What the app sends since: learned words, then names from the title and screen, skipping what doesn't fit 700.
    case screen
    /// Only the names from the title and screen.
    case screenOnly
}

/// Everyday words that a learned list fills up with (made up): the names on screen compete with them.
let stockLearnedWords = [
    "Hunch", "changelog", "SwiftUI", "roadmap", "Marisol", "backlog", "NightOwl", "Priyanka", "repo", "Kestrel",
    "onboarding", "Tomasz", "latte", "codebase", "Harborview", "Anneliese", "wireframe", "Postgres", "Bellwether",
    "standup", "Okafor", "webhook", "Lindqvist", "tooltip", "Fernhill", "JSON", "Ravensworth", "plist", "Xcode",
    "Delacroix", "matcha", "localhost", "Saoirse", "refactor", "Thackeray", "dropdown", "Yusuf", "GitHub",
    "Winterbourne", "autosave", "Ingrid", "sidebar", "Calloway", "keyframe",
]

/// The screen's names and lowercase terms ("kubectl"), as the app gives them to the cleanup.
func screenNames(_ screen: String?) -> [String] {
    guard let screen else { return [] }
    let names = DictationText.names(in: screen, limit: 30)
    let spell = SystemSpellChecker.cached()
    let words = ScreenWords(text: screen) { spell.isMisspelled($0, languages: ["en"]) }
    return names + DictationText.screenTerms(in: screen, words: words, names: names, limit: 20)
}

func whisperHint(_ arm: HintArm, learned: [String], screen: String?, title: String?) -> String? {
    let names = (title.map { DictationText.names(in: $0, limit: 10) } ?? []) + screenNames(screen)
    switch arm {
    case .none: return nil
    case .today: return DictationFramer.whisperPrompt(spellings: learned, traditionalChinese: false)
    case .screenOnly: return DictationFramer.whisperPrompt(spellings: names, traditionalChinese: false, maxCharacters: 700)
    case .screen:
        return DictationFramer.whisperPrompt(spellings: learned, names: names, traditionalChinese: false)
    }
}

// MARK: Scoring

enum SpeechScore {
    private static let numbers: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
        "nine": "9", "ten": "10", "eleven": "11", "twelve": "12", "okay": "ok", "alright": "allright",
    ]
    private static let split: [String: [String]] = [
        "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
    ]

    /// Lowercase words with punctuation off; spelled-out small numbers count as their digits.
    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
            .flatMap { split[$0] ?? [$0.replacingOccurrences(of: "'", with: "")] }
            .map { numbers[$0] ?? $0 }.filter { !$0.isEmpty }
    }

    /// Word errors (substituted, missing, added) turning `heard` into `truth`, and which of `heard`'s words
    /// are right.
    static func align(_ truth: [String], _ heard: [String]) -> (errors: Int, right: [Bool]) {
        let n = truth.count, m = heard.count
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }
        if n > 0, m > 0 {
            for i in 1...n { for j in 1...m {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (truth[i - 1] == heard[j - 1] ? 0 : 1))
            } }
        }
        var right = [Bool](repeating: false, count: m)
        var i = n, j = m
        while i > 0, j > 0 {
            if truth[i - 1] == heard[j - 1], d[i][j] == d[i - 1][j - 1] { right[j - 1] = true; i -= 1; j -= 1 }
            else if d[i][j] == d[i - 1][j - 1] + 1 { i -= 1; j -= 1 }
            else if d[i][j] == d[i - 1][j] + 1 { i -= 1 } else { j -= 1 }
        }
        return (d[n][m], right)
    }

    static func contains(_ name: String, in text: [String]) -> Bool {
        let run = words(name)
        guard !run.isEmpty, text.count >= run.count else { return false }
        return (0...(text.count - run.count)).contains { Array(text[$0..<($0 + run.count)]) == run }
    }
}

struct SpeechTally: Codable, Sendable {
    var clips = 0, words = 0, errors = 0
    var names = 0, namesRight = 0
    /// Names from the hint in the text that weren't said.
    var echoed = 0
    var gone = 0, goneLeft = 0
    var rejected = 0
    var ms = 0.0

    mutating func add(truth: String, text: String, names said: [String], hinted: [String], gone: [String], ms: Double) {
        let t = SpeechScore.words(truth), h = SpeechScore.words(text)
        clips += 1; words += t.count; errors += SpeechScore.align(t, h).errors
        names += said.count
        namesRight += said.filter { SpeechScore.contains($0, in: h) }.count
        echoed += hinted.filter { !SpeechScore.contains($0, in: t) && SpeechScore.contains($0, in: h) }.count
        self.gone += gone.count
        goneLeft += gone.filter { SpeechScore.contains($0, in: h) }.count
        self.ms += ms
    }

    mutating func add(_ o: SpeechTally) {
        clips += o.clips; words += o.words; errors += o.errors; names += o.names; namesRight += o.namesRight
        echoed += o.echoed; gone += o.gone; goneLeft += o.goneLeft; rejected += o.rejected; ms += o.ms
    }

    static let header = "| arm | kind | clips | word errors | names right | names not said | corrected words left | mean ms |\n|---|---|---|---|---|---|---|---|\n"
    func row(_ arm: String, _ kind: String) -> String {
        "| \(arm) | \(kind) | \(clips) | \(errors)/\(words) (\(fmtPct(errors, words))) | \(names == 0 ? "-" : "\(namesRight)/\(names) (\(fmtPct(namesRight, names)))") "
            + "| \(echoed) | \(gone == 0 ? "-" : "\(goneLeft)/\(gone)") | \(fmtMs(clips == 0 ? nil : ms / Double(clips))) |\n"
    }
}

/// One clip's result, for the raw results file and the paired intervals.
private struct ClipResult: Codable {
    var id: String
    var kind: String
    var voice: String
    var noise: Int
    var stage: String
    var arm: String
    var truth: String
    var text: String
    var tally: SpeechTally
    var words: [HeardWord]?
    var chunks: Int?
    /// Final stage: what each cleaned piece was before the cleanup.
    var raw: String?
}

// MARK: Audio

private func loadSamples(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    guard file.processingFormat.sampleRate == WhisperTranscriber.sampleRate, file.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
    else { throw EvalError("\(path): needs 16 kHz mono wav") }
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

/// The clip in `voice`, made once per text and voice.
private func spoken(_ text: String, voice: String, cache: String) throws -> [Float] {
    let key = String("\(voice)|\(text)".hashValueStable, radix: 36)
    let path = cache + "/\(key).wav"
    if !FileManager.default.fileExists(atPath: path) {
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw EvalError("say failed for voice \(voice)") }
    }
    return try loadSamples(path)
}

/// Room noise (low-pass filtered, seeded) at `db` below the speech; 0: none.
private func noisy(_ samples: [Float], db: Int, seed: UInt64) -> [Float] {
    guard db > 0, !samples.isEmpty else { return samples }
    var rng = SeededGenerator(seed: seed)
    var level: Float = 0
    var noise = samples.map { _ -> Float in
        level = 0.85 * level + 0.15 * Float.random(in: -1...1, using: &rng)
        return level
    }
    func power(_ x: [Float]) -> Float { x.reduce(0) { $0 + $1 * $1 } / Float(x.count) }
    let gain = (power(samples) / max(power(noise), 1e-9) / pow(10, Float(db) / 10)).squareRoot()
    for i in noise.indices { noise[i] = max(-1, min(1, samples[i] + noise[i] * gain)) }
    return noise
}

// MARK: Phrases, as DictationController.notePhrase cuts them

private struct CutPhrase { var start: Int; var end: Int }

private func cutPhrases(_ samples: [Float], detector: SpeechDetector) async -> (phrases: [CutPhrase], rest: Int?) {
    let pause = 0.4, maxSamples = 6 * 16_000, lead = 3_200, batch = 1_600
    detector.reset()
    var phrases: [CutPhrase] = []
    var index = 0, start = 0, lastCut = 0
    var spoke = false
    var quietSince: Double?
    while index < samples.count {
        let end = min(samples.count, index + batch)
        let p = await detector.probability(of: Array(samples[index..<end]))
        index = end
        guard let p else { continue }
        let t = Double(index) / 16_000
        if p >= 0.5 { spoke = true; quietSince = nil; continue }
        guard spoke else { start = index; continue }
        let quiet = quietSince ?? t
        quietSince = quiet
        guard t - quiet >= pause || index - start >= maxSamples else { continue }
        phrases.append(CutPhrase(start: max(lastCut, start - lead), end: index))
        lastCut = index
        start = index
        spoke = false
        quietSince = nil
    }
    return (phrases, spoke ? max(lastCut, start - lead) : nil)
}

// MARK: Command

func runDictationAudioCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--whisper", "--vad", "--model", "--cases", "--voices", "--noise", "--prompts",
                                                 "--final-prompts", "--preset", "--kinds", "--out", "--limit"])
    do { return try await dictationAudio(parsed) } catch {
        printErr("dictation: \(error)")
        return ExitCode.failure
    }
}

private func dictationAudio(_ parsed: ParsedArgs) async throws -> Int32 {
    guard let whisperPath = parsed.value("--whisper") else {
        printErr("usage: hunch-eval dictation --whisper <ggml.bin> [--model <cleanup.gguf>] [--cases …] [--voices Samantha Daniel …] "
            + "[--noise 0 10] [--prompts none today screen screenOnly] [--final-prompts today] [--preset standard] [--kinds names trap …] [--out dir]")
        return ExitCode.usage
    }
    let casesPath = parsed.value("--cases") ?? "eval/dictation/audio-cases.jsonl"
    let out = parsed.value("--out") ?? "eval/reports/dictation-\(timestampString())"
    var cases = try String(contentsOfFile: casesPath, encoding: .utf8).split(separator: "\n")
        .filter { !$0.hasPrefix("#") }.map { try JSONDecoder().decode(DictationAudioCase.self, from: Data($0.utf8)) }
    let kinds = Set(parsed.values("--kinds"))
    if !kinds.isEmpty { cases = cases.filter { kinds.contains($0.kind) } }
    if let limit = parsed.value("--limit").flatMap(Int.init) { cases = Array(cases.prefix(limit)) }
    let voices = parsed.values("--voices").isEmpty ? ["Samantha", "Daniel", "Karen", "Rishi"] : parsed.values("--voices")
    let noises = parsed.values("--noise").isEmpty ? [0] : parsed.values("--noise").compactMap(Int.init)
    func arms(_ key: String, _ fallback: [HintArm]) throws -> [HintArm] {
        let names = parsed.values(key)
        guard !names.isEmpty else { return fallback }
        return try names.map { n in
            guard let a = HintArm(rawValue: n) else { throw EvalError("unknown hint \(n)") }
            return a
        }
    }
    let prompts = try arms("--prompts", [.none, .today, .screen])
    let finalPrompts = try arms("--final-prompts", [.today])
    guard let preset = DictationPreset(rawValue: parsed.value("--preset") ?? "standard") else { throw EvalError("unknown preset") }
    let whisperURL = URL(fileURLWithPath: whisperPath)
    let whisper = WhisperTranscriber(idleReleaseSeconds: 3600)
    var results: [ClipResult] = []
    var clips: [(c: DictationAudioCase, voice: String, noise: Int, samples: [Float])] = []
    for c in cases {
        for voice in c.audio == nil ? voices : ["recording"] {
            let clean = try c.audio.map(loadSamples) ?? spoken(c.say, voice: voice, cache: "eval/local/dictation-audio")
            for db in noises {
                clips.append((c, voice, db, noisy(clean, db: db, seed: UInt64(abs("\(c.id)\(voice)".hashValueStable)))))
            }
        }
    }
    printErr("dictation: \(cases.count) cases, \(clips.count) clips")
    func hinted(_ c: DictationAudioCase) -> [String] {
        stockLearnedWords + (c.title.map { DictationText.names(in: $0, limit: 10) } ?? [])
            + screenNames(c.screen)
    }
    func record(_ clip: (c: DictationAudioCase, voice: String, noise: Int, samples: [Float]), stage: String, arm: HintArm,
                truth: String, text: String, ms: Double, gone: [String] = [], words: [HeardWord]? = nil, chunks: Int? = nil,
                raw: String? = nil, rejected: Int = 0) {
        var tally = SpeechTally()
        tally.add(truth: truth, text: text, names: clip.c.names ?? [], hinted: hinted(clip.c), gone: gone, ms: ms)
        tally.rejected = rejected
        results.append(ClipResult(id: clip.c.id, kind: clip.c.kind, voice: clip.voice, noise: clip.noise, stage: stage,
                                  arm: arm.rawValue, truth: truth, text: text, tally: tally, words: words, chunks: chunks, raw: raw))
    }
    // Load the model before anything is timed.
    _ = try await whisper.transcribe([Float](repeating: 0, count: 16_000), model: whisperURL, prompt: nil)

    for clip in clips {
        for arm in prompts {
            let hint = whisperHint(arm, learned: stockLearnedWords, screen: clip.c.screen, title: clip.c.title)
            let start = ContinuousClock.now
            let heard = try await whisper.transcribe(clip.samples, model: whisperURL, prompt: hint, wordConfidence: true)
            let ms = milliseconds(ContinuousClock.now - start)
            record(clip, stage: "heard", arm: arm, truth: clip.c.said, text: DictationText.scrubTranscript(heard.text), ms: ms,
                   words: heard.words)
        }
    }

    if let model = parsed.value("--model") {
        let vad = parsed.value("--vad") ?? "Resources/VAD/ggml-silero-v5.1.2.bin"
        guard let detector = SpeechDetector(model: URL(fileURLWithPath: vad)) else { throw EvalError("no speech detector at \(vad)") }
        let entry = makeEntry(path: model)
        guard entry.validity == .valid, entry.summary != nil else { throw EvalError("not a usable model: \(model)") }
        var options = evalRuntimeOptions
        options.contextTokens = 4096
        options.maxSequences = 2
        let host = LlamaModelHost(profileDetector: DefaultModelProfileDetector())
        await host.load(entry, options: options)
        guard case .ready = await host.state() else { throw EvalError("load failed for \(model)") }
        let counter = SpeechCounter()
        let writer = LocalWriter(host: host, promptTokenBudget: 4096 - 900 - 64, maxTokens: 900, nextID: { counter.next() })
        for clip in clips {
            let cut = await cutPhrases(clip.samples, detector: detector)
            for arm in finalPrompts {
                let hint = whisperHint(arm, learned: stockLearnedWords, screen: clip.c.screen, title: clip.c.title)
                var context = DictationContext(spellings: stockLearnedWords, languages: ["en-US"], traditionalChinese: false)
                context.titleNames = clip.c.title.map { DictationText.names(in: $0, limit: 10) } ?? []
                context.screenNames = screenNames(clip.c.screen)
                var rejected = 0
                func clean(_ raw: String, settled: [String]) async throws -> String? {
                    var ctx = context
                    ctx.settledText = DictationChunks.readOnly(settled)
                    let request = WriteRequest(id: counter.next(), mode: .polish, source: raw, shape: .paragraph,
                                               context: PromptInput(before: "", after: "", surface: .unknown, preferredLanguages: []),
                                               dictation: DictationCleanup(transcript: raw, preset: preset, context: ctx, shape: .paragraph))
                    let reply = try await writer.write(request) { _ in }
                    guard case .accept(let text) = DictationText.check(reply, transcript: raw, textBefore: ctx.settledText) else {
                        rejected += 1
                        return nil
                    }
                    return text
                }
                func hear(_ range: Range<Int>, phrase: Bool) async throws -> String {
                    let t = try await whisper.transcribe(Array(clip.samples[range]), model: whisperURL, prompt: hint)
                    let words = DictationText.scrubTranscript(t.text, keepsPhantoms: phrase)
                    return words.isEmpty || DictationText.isEmptySpeech(words) ? "" : words
                }
                var ledger = DictationChunkLedger()
                var heard: [String] = []
                for p in cut.phrases {
                    heard.append(try await hear(p.start..<p.end, phrase: true))
                    while let chunk = ledger.take(phrases: heard) {
                        let stripped = DictationText.droppingFillers(chunk.raw)
                        if let text = try await clean(stripped.isEmpty ? chunk.raw : stripped, settled: ledger.settledTexts) {
                            ledger.settle(DictationText.keepingBreaks(text, raw: stripped))
                        } else { ledger.fail() }
                    }
                }
                // The stop: only the tail with settled chunks (Light, Standard), else the whole recording.
                let stop = ContinuousClock.now
                let byNumber = Dictionary(uniqueKeysWithValues: heard.enumerated().map { ($0.offset, $0.element) })
                var text = "", raw = ""
                if DictationChunkLedger.endsWithTailOnly(preset), let tail = ledger.tailPlan(phrases: byNumber, phraseCount: heard.count) {
                    var parts = tail.heard
                    if let rest = cut.rest { parts.append(try await hear(rest..<clip.samples.count, phrase: false)) }
                    let left = DictationText.droppingFillers(DictationChunks.join(parts))
                    raw = DictationChunks.join(ledger.settled.map(\.raw) + [left])
                    // `--no-reach-back`: as the app was until 2026-12-22.
                    let back = CommandLine.arguments.contains("--no-reach-back") ? nil : ledger.reachingBack(tail: [DictationChunks.join(parts)])
                    let redo = back.map { DictationText.droppingFillers(DictationChunks.join($0.heard)) } ?? left
                    if redo.isEmpty || DictationText.isEmptySpeech(redo) {
                        text = DictationChunks.join(tail.kept)
                    } else if let cleaned = try await clean(redo, settled: back?.kept ?? tail.kept) {
                        text = DictationChunks.join((back?.kept ?? tail.kept) + [cleaned])
                    } else {
                        text = DictationChunks.join(tail.kept + [left])
                    }
                } else {
                    let plan = ledger.finalPlan(phrases: byNumber)
                    let from = plan.redoFrom < cut.phrases.count ? (plan.redoFrom == 0 ? 0 : cut.phrases[plan.redoFrom].start) : cut.rest
                    var last = plan.heard
                    if let from { last = DictationChunks.join([last, try await hear(from..<clip.samples.count, phrase: false)]) }
                    raw = DictationChunks.join(ledger.settled.dropLast().map(\.raw) + [last])
                    text = DictationChunks.join(plan.kept + [try await clean(last, settled: plan.kept) ?? last])
                }
                record(clip, stage: "final", arm: arm, truth: clip.c.clean ?? clip.c.said, text: text,
                       ms: milliseconds(ContinuousClock.now - stop), gone: clip.c.gone ?? [], chunks: ledger.settled.count, raw: raw,
                       rejected: rejected)
            }
        }
        await host.unload()
    }

    let md = dictationReport(results, prompts: prompts, finalPrompts: finalPrompts)
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    try md.write(toFile: out + "/dictation-report.md", atomically: true, encoding: .utf8)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    try results.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
        .appending("\n").write(toFile: out + "/dictation-results.jsonl", atomically: true, encoding: .utf8)
    printOut(md)
    printErr("wrote \(out)/dictation-report.md")
    return ExitCode.ok
}

private final class SpeechCounter: @unchecked Sendable {
    private var value: UInt64 = 0
    private let lock = NSLock()
    func next() -> RequestID { lock.withLock { value += 1; return RequestID(value) } }
}

// MARK: Report

private func dictationReport(_ results: [ClipResult], prompts: [HintArm], finalPrompts: [HintArm]) -> String {
    var md = "# Dictation from audio\n\nVoices: \(Set(results.map(\.voice)).sorted().joined(separator: ", ")); "
        + "noise (dB below speech, 0 = none): \(Set(results.map(\.noise)).sorted().map(String.init).joined(separator: ", ")).\n"
    for (stage, arms) in [("heard", prompts), ("final", finalPrompts)] {
        let rows = results.filter { $0.stage == stage }
        guard !rows.isEmpty else { continue }
        md += "\n## \(stage == "heard" ? "What Whisper heard (whole recording)" : "Text that goes in (phrases, chunks, cleanup)")\n\n" + SpeechTally.header
        for kind in Array(Set(rows.map(\.kind))).sorted() + ["all"] {
            for arm in arms {
                var t = SpeechTally()
                for r in rows where r.arm == arm.rawValue && (kind == "all" || r.kind == kind) { t.add(r.tally) }
                md += t.row(arm.rawValue, kind)
            }
        }
        // Paired by clip, resampled by case: the voices of one case aren't independent.
        if arms.count > 1 {
            md += "\n"
            let base = arms.contains(.today) ? HintArm.today : arms[0]
            for arm in arms where arm != base {
                func byCase(_ f: (SpeechTally) -> Int) -> [Double] {
                    let groups: [String: [ClipResult]] = Dictionary(grouping: rows, by: \.id)
                    return groups.keys.sorted().map { id -> Double in
                        var total = 0
                        for r in groups[id] ?? [] {
                            if r.arm == arm.rawValue { total += f(r.tally) }
                            if r.arm == base.rawValue { total -= f(r.tally) }
                        }
                        return Double(total)
                    }
                }
                func line(_ name: String, _ f: (SpeechTally) -> Int) -> String {
                    let d = byCase(f), ci = pairedBootstrap(d)
                    return "\(name) \(String(format: "%+.0f [%+.0f, %+.0f]", d.reduce(0, +), ci.low, ci.high))"
                }
                md += "- \(arm.rawValue) against \(base.rawValue) (totals, 95 % interval): " + [line("word errors", \.errors),
                    line("names right", \.namesRight), line("names not said", \.echoed)].joined(separator: "; ") + "\n"
            }
        }
        let rejected = rows.reduce(0) { $0 + $1.tally.rejected }
        if stage == "final" { md += "\nCleanups thrown out: \(rejected). Clips with chunks cleaned early: \(rows.filter { ($0.chunks ?? 0) > 0 }.count) of \(rows.count).\n" }
    }
    md += confidenceReport(results)
    md += "\n## Errors\n\n"
    for r in results where r.tally.errors > 0 || r.tally.echoed > 0 || r.tally.goneLeft > 0 {
        md += "- \(r.stage) \(r.arm) **\(r.id)** \(r.voice) \(r.noise == 0 ? "" : "noise \(r.noise) ")(\(r.tally.errors)): \(r.text.replacingOccurrences(of: "\n", with: " ⏎ "))\n"
    }
    return md
}

/// Does Whisper's own certainty tell its wrong words from its right ones? And would shielding the unsure
/// words have stopped the cleanup's mistakes, or its repairs?
private func confidenceReport(_ results: [ClipResult]) -> String {
    let heard = results.filter { $0.stage == "heard" && $0.words != nil && $0.arm == HintArm.today.rawValue }
    guard !heard.isEmpty else { return "" }
    var scored: [(p: Double, right: Bool)] = []
    for r in heard {
        var flat: [(String, Double)] = []
        for w in r.words ?? [] { for piece in SpeechScore.words(w.text) { flat.append((piece, Double(w.probability))) } }
        let right = SpeechScore.align(SpeechScore.words(r.truth), flat.map(\.0)).right
        for (i, f) in flat.enumerated() { scored.append((f.1, right[i])) }
    }
    let wrong = scored.filter { !$0.right }.map(\.p), ok = scored.filter(\.right).map(\.p)
    guard !wrong.isEmpty, !ok.isEmpty else { return "" }
    var wins = 0.0
    for w in wrong { for o in ok { wins += w < o ? 1 : w == o ? 0.5 : 0 } }
    var md = "\n## Whisper's word confidence (today's hint)\n\n\(scored.count) words, \(wrong.count) heard wrong. "
        + "Chance that a wrong word is less sure than a right one: \(String(format: "%.2f", wins / Double(wrong.count * ok.count))) (0.5 = no signal).\n\n"
        + "| unsure below | words flagged | wrong words caught | flagged words that were right |\n|---|---|---|---|\n"
    for t in [0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9] {
        let f = scored.filter { $0.p < t }
        md += "| \(t) | \(f.count) (\(fmtPct(f.count, scored.count))) | \(fmtPct(wrong.filter { $0 < t }.count, wrong.count)) "
            + "| \(fmtPct(f.filter(\.right).count, f.count)) |\n"
    }
    return md
}
