import Foundation

/// After a "delete back, then type" edit at the caret was refused partway (focus or Secure Input
/// changed, a key event couldn't be posted): what puts the text back as it was, so a fix, undo or
/// reread that failed never leaves a word deleted. Pure.
public enum TailReplaceRecovery {
    /// `original`: the text before the caret before the edit. The edit deleted its last `deleted`
    /// characters and was to type `typed`. `now`: the text before the caret read after the failure.
    /// Returns the Backspaces and text that restore `original`, or nil when nothing was lost (the
    /// field shows `original`, or the whole edit went in) or the field changed some other way (the
    /// user typed, the caret moved): then nothing is touched.
    public static func restore(original: String, deleted: String, typed: String,
                               now: String) -> (deleteCount: Int, text: String)? {
        guard original.hasSuffix(deleted), now != original else { return nil }
        let base = String(original.dropLast(deleted.count))
        if now == base + typed { return nil }
        // Only some of the Backspaces went through: type the rest of the deleted text back.
        if now.count >= base.count, original.hasPrefix(now) {
            return (0, String(original.dropFirst(now.count)))
        }
        // All deleted, part (or none) of the new text typed: take that part out, then the old text.
        if now.hasPrefix(base) {
            let extra = String(now.dropFirst(base.count))
            guard typed.hasPrefix(extra) else { return nil }
            return (extra.count, deleted)
        }
        return nil
    }

    /// What one fresh read decides when the field didn't show an edit in time.
    public enum Timeout: Sendable, Equatable {
        /// The edit is there after all (a slow host): carry on as if it had been seen.
        case landed
        /// Half done: these Backspaces and this text put `original` back.
        case putBack(deleteCount: Int, text: String)
        /// Nothing to do: the field shows `original`, or changed some other way.
        case leave
    }

    /// Whether a half-done edit has stopped, or is still going in on a slow host: only a text that stayed
    /// the same for `wait` seconds is put back, or the rest of the edit would land after it, twice.
    public struct Settling: Sendable {
        public static let wait = 0.4
        private var text: String?
        private var since = 0.0

        public init() {}

        /// The read at `time` (seconds) showed `now`: true once it hasn't changed for `wait`.
        public mutating func isSettled(_ now: String, at time: Double) -> Bool {
            if text != now {
                text = now
                since = time
            }
            return time - since >= Self.wait
        }
    }

    /// After waiting for `expected` before the caret timed out, `now` is one more read: the edit landed
    /// late (the field ends with `expected`), it stopped partway (`restore`), or it's left alone.
    public static func afterTimeout(original: String, deleted: String, typed: String, expected: String,
                                    now: String) -> Timeout {
        if CatchUpPlan.unchanged(before: now, originalBefore: expected) { return .landed }
        guard let fix = restore(original: original, deleted: deleted, typed: typed, now: now) else { return .leave }
        return .putBack(deleteCount: fix.deleteCount, text: fix.text)
    }
}
