import Foundation

/// Keeps Strong's reread from fighting the host. Some hosts rewrite what Hunch types (smart quotes,
/// smart dashes, auto-capitals, their own autocorrect); the next reread then sees the host's form,
/// "fixes" it back, the host turns it again, and so on at every pause. One guard per field
/// (the app drops it when focus moves to another field):
///
/// - After a pass goes in, `noteApplied` keeps its changes and the stretch it typed.
/// - At the next pass, `noteRead` compares the field with that stretch: words the host turned into
///   something else become host forms, and a change that would turn a host form back into what
///   Hunch typed is never made again (caught on the first repeat).
/// - Whatever the host did, a change the field already got once (the same words at the same place)
///   is never made a second time in that field, so no substitution can loop, even one nothing here
///   foresaw. (The same fix of the same word elsewhere is a different place and still goes in.)
public struct RewriteEchoGuard: Sendable, Equatable {
    struct Change: Hashable, Sendable {
        var at: Int
        var original: String
        var replacement: String
    }
    struct Pair: Hashable, Sendable {
        /// What the field shows.
        var seen: String
        /// What Hunch typed there.
        var typed: String
    }

    private(set) var made: Set<Change> = []
    private(set) var hostForms: Set<Pair> = []
    /// The last pass's typed stretch, not compared with the field yet: the text before it and itself.
    private var pending: (head: String, typed: String)?

    /// Most changes remembered; past it the oldest half is forgotten (a field rarely gets near it).
    static let limit = 200

    public init() {}

    public static func == (a: RewriteEchoGuard, b: RewriteEchoGuard) -> Bool {
        a.made == b.made && a.hostForms == b.hostForms && a.pending?.head == b.pending?.head
            && a.pending?.typed == b.pending?.typed
    }

    /// A pass went in: `edits` (field offsets, on the text as it was), and the field before the caret
    /// is now meant to read `head + typed`.
    public mutating func noteApplied(_ edits: [RewriteEdit], head: String, typed: String) {
        if made.count + edits.count > Self.limit { made = Set(made.sorted { $0.at > $1.at }.prefix(Self.limit / 2)) }
        for e in edits { made.insert(Change(at: e.range.lowerBound, original: e.original, replacement: e.replacement)) }
        pending = (head, typed)
    }

    /// The field before the caret at the start of a pass. Where it still starts with the last pass's
    /// head and the words after it line up one for one with what Hunch typed, every word the field
    /// shows differently was turned by the host.
    public mutating func noteRead(_ before: String) {
        guard let (head, typed) = pending else { return }
        pending = nil
        guard before.hasPrefix(head) else { return }
        let typedWords = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        let seenWords = before.dropFirst(head.count).split(whereSeparator: \.isWhitespace).map(String.init)
        // Words typed after the pass come after the stretch; the stretch itself must still be all there.
        guard seenWords.count >= typedWords.count else { return }
        for (t, s) in zip(typedWords, seenWords) where t != s {
            hostForms.insert(Pair(seen: s, typed: t))
        }
    }

    /// Whether `edit` may go in: not a change the field already got, and not the host's form of a
    /// word turned back into what Hunch typed.
    public func allows(_ edit: RewriteEdit) -> Bool {
        if made.contains(Change(at: edit.range.lowerBound, original: edit.original, replacement: edit.replacement)) {
            return false
        }
        guard !hostForms.isEmpty else { return true }
        let o = edit.original.split(whereSeparator: \.isWhitespace).map(String.init)
        let r = edit.replacement.split(whereSeparator: \.isWhitespace).map(String.init)
        guard o.count == r.count, !o.isEmpty else { return true }
        let differing = zip(o, r).filter { $0 != $1 }
        // Every word it changes is only a host form put back.
        return differing.isEmpty || !differing.allSatisfy { hostForms.contains(Pair(seen: $0.0, typed: $0.1)) }
    }
}
