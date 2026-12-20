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
    /// `hostForms` oldest first, to forget the oldest past `limit`.
    private var hostOrder: [Pair] = []
    /// The last pass's typed stretch, not compared with the field yet: the text before it and itself.
    private var pending: (head: String, typed: String)?

    /// Most changes, and most host forms, remembered; past it the oldest half is forgotten (a field rarely
    /// gets near it).
    static let limit = 200

    public init() {}

    public static func == (a: RewriteEchoGuard, b: RewriteEchoGuard) -> Bool {
        a.made == b.made && a.hostForms == b.hostForms && a.pending?.head == b.pending?.head
            && a.pending?.typed == b.pending?.typed
    }

    /// A pass went in: `edits` (UTF-16 field offsets on the text as it was, applied left to right), and the
    /// field before the caret is now meant to read `head + typed`. Each change is kept at the place it has in
    /// the field after the pass, where the next pass reads it: an earlier change in the same pass that
    /// changed the length moves the later ones.
    public mutating func noteApplied(_ edits: [RewriteEdit], head: String, typed: String) {
        if made.count + edits.count > Self.limit { made = Set(made.sorted { $0.at > $1.at }.prefix(Self.limit / 2)) }
        var shift = 0
        for e in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            made.insert(Change(at: e.range.lowerBound + shift, original: e.original, replacement: e.replacement))
            shift += e.replacement.utf16.count - e.range.count
        }
        pending = (head, typed)
    }

    /// The field before the caret at the start of a pass. Where it still starts with the last pass's
    /// head, the words after it are paired with what Hunch typed, in order: a word the field shows a little
    /// differently (case, punctuation, a slip or two) was turned by the host. A host that split or joined
    /// words throws the order off, so a pair far apart is believed only when the counts match exactly, and
    /// otherwise ends the pairing there.
    public mutating func noteRead(_ before: String) {
        guard let (head, typed) = pending else { return }
        pending = nil
        guard before.hasPrefix(head) else { return }
        let typedWords = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        let seenWords = before.dropFirst(head.count).split(whereSeparator: \.isWhitespace).map(String.init)
        // Words typed after the pass come after the stretch; the stretch itself must still be all there.
        guard seenWords.count >= typedWords.count else { return }
        let aligned = seenWords.count == typedWords.count
        for (t, s) in zip(typedWords, seenWords) where t != s {
            guard aligned || Self.close(t, s) else { break }
            noteHostForm(Pair(seen: s, typed: t))
        }
    }

    private mutating func noteHostForm(_ pair: Pair) {
        guard hostForms.insert(pair).inserted else { return }
        hostOrder.append(pair)
        if hostOrder.count > Self.limit {
            let dropped = hostOrder.prefix(hostOrder.count - Self.limit / 2)
            hostForms.subtract(dropped)
            hostOrder.removeFirst(dropped.count)
        }
    }

    /// The same word give or take case, punctuation and quote style, or one slip away (two for long words).
    static func close(_ a: String, _ b: String) -> Bool {
        func bare(_ w: String) -> [Character] {
            Array(w.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let x = bare(a), y = bare(b)
        if x == y { return true }
        guard !x.isEmpty, !y.isEmpty, abs(x.count - y.count) <= 2 else { return false }
        let allowed = min(x.count, y.count) >= 6 ? 2 : 1
        return distance(x, y) <= allowed
    }

    /// Edit distance with a swap of neighbors as one step.
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in stride(from: 1, through: a.count, by: 1) {
            for j in stride(from: 1, through: b.count, by: 1) {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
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
