import Foundation

/// Text that arrives in a field while no key is pressed: dictation (macOS's or another app's), mostly.
/// Suggestions wait then: each new bit of speech put up a ghost for the one before, and of 181 shown that way
/// 5 were taken (live log, 2026-12-16 to 21; about 1 in 9 otherwise). The next key press brings them back.
/// Works from the text alone, in any app.
public struct KeylessText: Sendable {
    /// Text that grows this long after the last key wasn't typed. Autocorrect's own late fixes come sooner.
    public static let quietAfterKey: Duration = .seconds(5)

    private var lastKey: ContinuousClock.Instant?
    private var field: FieldID?
    private var before = ""
    private var after = ""
    private var arriving = false

    public init() {}

    /// A key press or an accepted suggestion.
    public mutating func noteKey(at now: ContinuousClock.Instant = .now) {
        lastKey = now
        arriving = false
    }

    /// Hunch itself is putting text in (its own dictation, a clicked reply, a draft): the same as a key press, so
    /// suggestions carry on after it.
    public mutating func noteOwnInsert(at now: ContinuousClock.Instant = .now) { noteKey(at: now) }

    /// The field's newest read. True while its text is arriving without key presses. Coming to a field, moving
    /// the caret back or text getting shorter (a message sent) isn't that.
    public mutating func isArriving(field: FieldID, before: String, after: String,
                                   at now: ContinuousClock.Instant = .now) -> Bool {
        defer { (self.field, self.before, self.after) = (field, before, after) }
        guard field == self.field else {
            arriving = false
            return false
        }
        guard before != self.before else { return arriving }
        let quiet = lastKey.map { now - $0 >= Self.quietAfterKey } ?? true
        // A click further along also makes the text before the caret longer: what was added then stood after it.
        let added = before.count - self.before.count
        let clicked = added > 0 && self.after.hasPrefix(before.suffix(added))
        arriving = quiet && !clicked && (added > 0 || arriving && !before.isEmpty)
        return arriving
    }
}
