import Foundation
import HunchCore
import HunchScreen

/// `reply-moments --log screen.log --events events.jsonl --out moments.jsonl`: rebuilds the screen behind
/// each quick-replies bubble the app showed (job 57, reply-confidence). Each event line is
/// `{"id", "at" (ISO time the bubble showed), "app" (bundle id), "surface"}`; the screen is the newest
/// screen.log read at or before `at` (within `--max-age` seconds, default 20), run through the app's
/// pipeline with that app's chat sides. Events without a read are left out (counted on stderr).
/// Output lines are `replies-check` moments (`source: "live"`), so the eval can run them as is.
func runReplyMomentsCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--log", "--events", "--out", "--max-age"])
    guard let logPath = parsed.value("--log"), let eventsPath = parsed.value("--events"), let out = parsed.value("--out"),
          let logData = FileManager.default.contents(atPath: logPath), let log = String(data: logData, encoding: .utf8),
          let eventData = FileManager.default.contents(atPath: eventsPath),
          let eventText = String(data: eventData, encoding: .utf8) else {
        printErr("usage: hunch-eval reply-moments --log <screen.log> --events <events.jsonl> --out <moments.jsonl> [--max-age 20]")
        return ExitCode.usage
    }
    struct Event: Decodable { var id: String; var at: String; var app: String; var surface: String? }
    let maxAge = Double(parsed.value("--max-age") ?? "") ?? 20
    let reads = ScreenLogRead.parse(log).sorted { $0.stamp < $1.stamp }
    let iso = ISO8601DateFormatter()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var lines: [String] = []
    var missing = 0
    for raw in eventText.split(separator: "\n") where !raw.isEmpty {
        guard let event = try? JSONDecoder().decode(Event.self, from: Data(raw.utf8)), let at = iso.date(from: event.at) else {
            missing += 1; continue
        }
        // Binary search: the last read stamped at or before the event.
        var lo = 0, hi = reads.count
        while lo < hi { let mid = (lo + hi) / 2; if reads[mid].stamp <= event.at { lo = mid + 1 } else { hi = mid } }
        guard lo > 0, let readAt = iso.date(from: reads[lo - 1].stamp), at.timeIntervalSince(readAt) <= maxAge,
              let screen = reads[lo - 1].pipelineText(bundleID: event.app, sides: true), !screen.isEmpty else {
            missing += 1; continue
        }
        let moment = Moment(id: event.id, source: "live", app: event.app, surface: event.surface ?? "chat", screen: screen, expect: MomentExpect(), framed: true)
        if let data = try? encoder.encode(moment), let line = String(data: data, encoding: .utf8) { lines.append(line) }
    }
    do {
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    } catch {
        printErr("\(error)"); return ExitCode.failure
    }
    printErr("reply-moments: \(lines.count) moments, \(missing) events without a usable read")
    return ExitCode.ok
}
