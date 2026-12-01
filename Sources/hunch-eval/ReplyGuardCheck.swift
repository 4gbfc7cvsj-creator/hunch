import Foundation
import HunchCore

/// `reply-guard --moments moments.jsonl --meta meta.jsonl [--out drops.jsonl]` (job 59, reply-parrot): runs the
/// shown replies of logged bubbles (`meta` lines `{"id", "replies"}`) through `ReplyGuard.filter` against the
/// rebuilt screen (`moments` lines `{"id", "screen"}`) under each parrot check, and writes one line per reply that
/// any check drops, with which checks drop it. No model: the replies are the ones the app showed.
func runReplyGuardCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--moments", "--meta", "--out"])
    guard let mPath = parsed.value("--moments"), let metaPath = parsed.value("--meta"),
          let mText = try? String(contentsOfFile: mPath, encoding: .utf8),
          let metaText = try? String(contentsOfFile: metaPath, encoding: .utf8) else {
        printErr("usage: hunch-eval reply-guard --moments <moments.jsonl> --meta <meta.jsonl> [--out <drops.jsonl>]")
        return ExitCode.usage
    }
    struct M: Decodable { var id: String; var screen: String }
    struct Meta: Decodable { var id: String; var replies: [String]? }
    var screens: [String: String] = [:]
    for raw in mText.split(separator: "\n") {
        if let m = try? JSONDecoder().decode(M.self, from: Data(raw.utf8)) { screens[m.id] = m.screen }
    }
    let checks: [ReplyGuard.ParrotCheck] = [.newestLines, .newestMessage, .newestMessageContained]
    var dropCount = [String: Int](), bubbleDrop = [String: Int](), bubbles = 0, replies = 0
    var out: [String] = []
    for raw in metaText.split(separator: "\n") {
        guard let meta = try? JSONDecoder().decode(Meta.self, from: Data(raw.utf8)), let shown = meta.replies,
              !shown.isEmpty, let screen = screens[meta.id] else { continue }
        bubbles += 1; replies += shown.count
        var by: [String: [String]] = [:]
        for c in checks {
            let dropped = ReplyGuard.filter(shown, screen: screen, parrot: c).dropped
            dropCount[c.rawValue, default: 0] += dropped.count
            if !dropped.isEmpty { bubbleDrop[c.rawValue, default: 0] += 1 }
            for d in dropped { by[d, default: []].append(c.rawValue) }
        }
        for (reply, cs) in by.sorted(by: { $0.key < $1.key }) {
            let row: [String: Any] = ["id": meta.id, "reply": reply, "checks": cs,
                                      "screenTail": screen.split(separator: "\n").suffix(14).joined(separator: "\n")]
            if let d = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
               let s = String(data: d, encoding: .utf8) { out.append(s) }
        }
    }
    print("reply-guard: \(bubbles) bubbles, \(replies) shown replies")
    for c in checks {
        print("  \(c.rawValue): \(dropCount[c.rawValue] ?? 0) replies dropped, \(bubbleDrop[c.rawValue] ?? 0) bubbles touched")
    }
    if let o = parsed.value("--out") {
        try? (out.joined(separator: "\n") + "\n").write(toFile: o, atomically: true, encoding: .utf8)
    }
    return ExitCode.ok
}
