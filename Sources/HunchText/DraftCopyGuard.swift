// A Write for me reply draft that copies a long run of the conversation on screen (crunch job 96). Pure.
import Foundation
import HunchCore

/// Small models (Qwen3 1.7B) often "reply" by copying the other side's message, or repeat the writer's own last one. On job
/// 88's and 94's drafts, every draft sharing 10+ consecutive words with the screen was judged unusable (Qwen 42 drafts,
/// mean quality ~1.1/5, none 4+); gemma E4B produced one such draft (judged 3/5) in 100.
public enum DraftCopyGuard {
    /// Consecutive words a draft may share with the screen before it counts as a copy.
    public static let maxSharedRun = 9

    /// True when `draft` repeats more than `maxSharedRun` consecutive words of `screen` (case and punctuation ignored).
    public static func copiesScreen(_ draft: String, screen: String?) -> Bool {
        guard let screen, !screen.isEmpty else { return false }
        let d = TextMeasure.normalizedWords(draft), s = TextMeasure.normalizedWords(screen)
        let n = maxSharedRun + 1
        guard d.count >= n, s.count >= n else { return false }
        var grams = Set<[String]>()
        for i in 0...(s.count - n) { grams.insert(Array(s[i..<(i + n)])) }
        for i in 0...(d.count - n) where grams.contains(Array(d[i..<(i + n)])) { return true }
        return false
    }
}
