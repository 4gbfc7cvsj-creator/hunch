// `style-echo`: how much of the saved writing samples is Hunch's own wording. The style library saves
// sentences with accepted suggestions in them, so the model can be shown its own text as "how I write".
// Matches each saved sentence with the suggestions taken in the same app shortly before it was saved
// (the live acceptance log), and says how often leaving such sentences out would change which samples a
// request gets. Reads the encrypted history (read only); prints counts, never text.
import CryptoKit
import Foundation
import HunchCore
import HunchHistory

struct StyleEcho {
    struct Taken { var at: Date; var key: String?; var tail: String; var text: String }
    let taken: [Taken]
    let since: Date
    static let liveLog = NSHomeDirectory() + "/Library/Logs/Hunch/live-outcomes.jsonl"

    init(log: String) throws {
        let iso = ISO8601DateFormatter()
        var out: [Taken] = []
        var first = Date.distantFuture
        for line in try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n") {
            guard let l = try? JSONDecoder().decode(LiveLine.self, from: Data(line.utf8)), l.kind == "suggestion",
                  let at = iso.date(from: l.at) else { continue }
            first = min(first, at)
            guard let n = l.acceptedChars, n > 0, let s = l.suggestion else { continue }
            out.append(Taken(at: at, key: AppKey.make(bundleID: l.app, urlHost: l.site), tail: String((l.before ?? "").suffix(6)),
                             text: String(s.prefix(n))))
        }
        taken = out
        since = first
    }

    /// Share of `s`'s characters that came in with suggestions taken up to 30 minutes before it was saved.
    func share(_ s: HunchHistory.StyleSnippet) -> Double {
        let text = Array(s.text)
        guard !text.isEmpty else { return 0 }
        var mark = [Bool](repeating: false, count: text.count)
        for t in taken where t.key == s.appKey && t.at <= s.createdAt.addingTimeInterval(60)
            && t.at > s.createdAt.addingTimeInterval(-1800) {
            // The text it was taken after has to match too (as much of it as the sentence holds).
            let tail = Array(t.tail), body = Array(t.text.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !body.isEmpty else { continue }
            let gap = t.text.first?.isWhitespace == true && tail.last?.isWhitespace != true ? [Character(" ")] : []
            let whole = tail + gap + body
            for i in text.indices where i + body.count <= text.count && Array(text[i..<(i + body.count)]) == body {
                let lead = whole.count - body.count
                let have = min(i, lead)
                guard Array(text[(i - have)..<i]) == Array(whole[(lead - have)..<lead]) else { continue }
                for k in i..<(i + body.count) { mark[k] = true }
                break
            }
        }
        return Double(mark.filter { $0 }.count) / Double(text.count)
    }
}

func runStyleEchoCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--log", "--cases", "--changed-out"])
    do {
        let echo = try StyleEcho(log: parsed.value("--log") ?? StyleEcho.liveLog)
        let (model, state) = EncryptedHistoryStore().loadResult()
        let covered = model.style.snippets.filter { $0.createdAt >= echo.since }
        guard !covered.isEmpty else { throw EvalError("no saved sentences since the log starts (history: \(state))") }
        let shares = covered.map(echo.share)
        printOut("saved sentences: \(model.style.snippets.count), \(covered.count) since the acceptance log starts; "
            + "suggestions taken in that time: \(echo.taken.count)")
        for bar in [0.001, 0.1, 0.25, 0.5, 0.75] {
            let n = shares.filter { $0 >= bar }.count
            printOut("  taken text is at least \(bar == 0.001 ? "some" : fmtPct(Int(bar * 100), 100)) of the sentence: \(n) (\(fmtPct(n, covered.count)))")
        }
        let chars = zip(covered, shares).reduce(0.0) { $0 + Double($1.0.text.count) * $1.1 }
        printOut("  taken characters: \(String(format: "%.1f%%", 100 * chars / Double(covered.reduce(0) { $0 + $1.text.count })))")

        // Which samples do requests get, with and without those sentences?
        var cases: [ReplayCase] = []
        for path in parsed.values("--cases") {
            for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
                cases.append(try JSONDecoder().decode(ReplayCase.self, from: Data(line.utf8)))
            }
        }
        guard !cases.isEmpty else { return ExitCode.ok }
        let categories = loadAppCategories()
        let asOf = try LearnedAsOf(model: model, strength: 1.5)
        let shareByText = Dictionary(zip(covered.map(\.text), shares), uniquingKeysWith: max)
        // `--changed-out f`: the cases where leaving out every sentence with taken text changes a request's samples.
        var changedCases: [ReplayCase] = []
        for bar in [0.001, 0.25, 0.5] {
            var requests = 0, withSamples = 0, holding = 0, changed = 0, lost = 0
            for c in cases {
                guard let at = LearnedAsOf.time(c), let key = asOf.appKey(c) else { continue }
                let before = model.style.snippets.filter {
                    $0.createdAt < at.addingTimeInterval(-LearnedAsOf.margin) && !$0.text.contains(c.text) && !c.text.contains($0.text)
                }
                func service(_ list: [HunchHistory.StyleSnippet]) async throws -> HistoryService {
                    var m = VocabularyModel()
                    for s in list { _ = m.style.add(text: s.text, at: s.createdAt, appKey: s.appKey, categoryOf: { categories.category(of: $0) }) }
                    let store = EncryptedHistoryStore(url: FileManager.default.temporaryDirectory
                        .appendingPathComponent("style-echo-\(UUID().uuidString).bin"), keys: InMemoryKeyProvider(key: .init(size: .bits256)))
                    try store.save(m)
                    let s = HistoryService(store: store, saveDelay: .seconds(3600))
                    await s.setAppCategories { categories }
                    return s
                }
                let today = try await service(before)
                let without = try await service(before.filter { (shareByText[$0.text] ?? 0) < bar })
                let tokens = c.text.split(separator: " ")
                var differs = false
                defer { if differs, bar == 0.001 { changedCases.append(c) } }
                for (i, n) in [3, 6, 10].enumerated() where tokens.count > n {
                    let field = FieldID(pid: 1, elementHash: i, generation: 1)
                    let typed = tokens.prefix(n).joined(separator: " ") + " "
                    let a = await today.styleExamples(for: typed, field: field, appKey: key)
                    let b = await without.styleExamples(for: typed, field: field, appKey: key)
                    requests += 1
                    if !a.isEmpty { withSamples += 1 }
                    if a.contains(where: { (shareByText[$0] ?? 0) >= bar }) { holding += 1 }
                    if a != b { changed += 1; differs = true }
                    if !a.isEmpty, b.isEmpty { lost += 1 }
                }
            }
            printOut("leaving out sentences with \(bar == 0.001 ? "any" : "≥ \(Int(bar * 100))%") taken text: \(requests) requests, "
                + "\(withSamples) with samples, \(holding) of those hold such a sentence, samples change in \(changed) "
                + "(\(fmtPct(changed, requests))), none left in \(lost)")
        }
        if let path = parsed.value("--changed-out") {
            guard path.hasPrefix("eval/local/") else { throw EvalError("--changed-out must be under eval/local/") }
            try changedCases.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
                .appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
            printOut("cases with changed samples: \(changedCases.count) of \(cases.count), written to \(path)")
        }
        return ExitCode.ok
    } catch {
        printErr("style-echo: \(error)")
        return ExitCode.failure
    }
}
