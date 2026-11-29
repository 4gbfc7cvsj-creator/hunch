import Foundation

/// Per-request prompt sizes, on while debug logging is on in Settings (the app sets `isEnabled`).
/// Appends to `~/Library/Logs/Hunch/prompt.log`. Records token counts and timings only, never
/// text.
public enum PromptDebugLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var enabled = false

    public static var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }

    /// One line per request: total prompt tokens, tokens decoded and reused, prompt-processing
    /// and framing time, then each block's tokens in prompt order (blocks the budget dropped are
    /// absent).
    public static func line(promptTokens: Int, budget: Int, decoded: Int, reused: Int, syncMilliseconds: Double,
                            framingMilliseconds: Double, prewarm: Bool, blocks: [(label: String, tokens: Int)]) -> String {
        let parts = blocks.map { "\($0.label)=\($0.tokens)" }.joined(separator: " | ")
        return String(format: "%@tokens=%d/%d decoded=%d reused=%d syncMs=%.1f framingMs=%.1f blocks: ",
                      prewarm ? "prewarm " : "", promptTokens, budget, decoded, reused, syncMilliseconds,
                      framingMilliseconds) + parts
    }

    /// How the screen block changed since the previous request's (counts only, never text):
    /// `screen=same`, `screen=new`, or `screen=line K/N (was M) char C/L` with K the first changed
    /// line (0-based), C the first changed character, and `scroll=D` when the new lines start with
    /// the old ones minus their first D lines (a scroll), else `scroll=-`.
    public static func screenChange(old: String?, new: String?) -> String {
        guard let new else { return "screen=none" }
        guard let old else { return "screen=new" }
        if old == new { return "screen=same" }
        let o = old.split(separator: "\n", omittingEmptySubsequences: false)
        let n = new.split(separator: "\n", omittingEmptySubsequences: false)
        var k = 0
        while k < min(o.count, n.count), o[k] == n[k] { k += 1 }
        let c = zip(old.unicodeScalars, new.unicodeScalars).prefix { $0 == $1 }.count
        var scroll = "-"
        if o.count > 2 {
            for d in 1..<(o.count - 1) where n.count >= o.count - d && Array(n[0..<(o.count - d)]) == Array(o[d...]) {
                scroll = String(d)
                break
            }
        }
        return "screen=line \(k)/\(n.count) (was \(o.count)) char \(c)/\(new.unicodeScalars.count) scroll=\(scroll)"
    }

    /// What the kept field prompts did before the sync: empty, ` kept=swap gain=N`, or ` kept=saved`.
    public static func keptNote(_ change: KeptPromptChange) -> String {
        switch change {
        case .none: return ""
        case .swapped(let gain): return " kept=swap gain=\(gain)"
        case .saved: return " kept=saved"
        }
    }

    /// The reuse plan in one token: `append`, `trim`, `cold`, or `shift(drop,matched,skip)`.
    public static func planNote(_ plan: ReusePlan) -> String {
        switch plan.action {
        case .appendOnly(let k): return "plan=append keep=\(k)"
        case .trimAndAppend(let k): return "plan=trim keep=\(k)"
        case .coldPrefill: return "plan=cold"
        case .removeAndShift(let k, let drop, let matched, let skip):
            return "plan=shift keep=\(k) drop=\(drop) matched=\(matched) skip=\(skip)"
        }
    }

    /// Appends one line to `file` in the Hunch log folder while debug logging is on. Also used
    /// for `perf.log` (request fates, decode cost, GPU busy %, memory: counts only).
    public static func note(_ text: String, file: String = "prompt.log") {
        guard isEnabled else { return }
        let url = DrawDebugLog.logDirectory.appendingPathComponent(file)
        try? FileManager.default.createDirectory(at: DrawDebugLog.logDirectory, withIntermediateDirectories: true)
        let entry = Data((ISO8601DateFormatter().string(from: Date()) + " " + text + "\n").utf8)
        lock.withLock {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(entry)
                try? handle.close()
            } else {
                try? entry.write(to: url)
            }
        }
    }
}
