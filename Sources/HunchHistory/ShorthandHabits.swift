import Foundation
import HunchCore

/// How often the user types each chat shorthand against its spelled-out form ("rn" vs "right now"), and
/// how many shorthand words their messages hold: counts only, never text. Counted from what the user typed
/// in places where chat shorthand is allowed (Chats by default), never from accepted suggestions, so swaps
/// Hunch made can't feed themselves. Seeded once from the saved chat sentences. Decays with a 30-day
/// half-life like learned words, so a habit can fade. Read as a `ShorthandProfile` for `ShorthandSwap`.
public struct ShorthandHabits: Codable, Sendable, Equatable {
    /// A shorthand qualifies once used this much (decayed: about three recent uses, a little under 3 so
    /// three uses in the last few days count)...
    public static let minUses = 2.75
    /// ...and at least this share of the time against its long forms.
    public static let minShare = 0.5
    /// Two swaps per suggestion once this many (decayed) messages held shorthand...
    public static let multiMinMessages = 5.0
    /// ...and at least this share of them held two or more.
    public static let multiShare = 0.3
    public static let halfLife: TimeInterval = 30 * 86_400
    /// Every built-in shorthand (`ShorthandSwap.pairs`, all on autocorrect's leave-alone list) starts at
    /// this many uses against as many spelled out: just under the bar, so one use of the user's own puts it
    /// in use, while shorthand they never type stays out of suggestions. A fixed starting point added when
    /// read, never decayed.
    public static let starterUses = 2.0

    /// Masses are as of this date (nil: nothing counted yet).
    public var asOf: Date?
    public var short: [String: Double] = [:]
    public var written: [String: String] = [:]
    public var long: [String: Double] = [:]
    /// Messages holding at least one shorthand word, and those holding two or more.
    public var messages = 0.0
    public var multiMessages = 0.0
    /// The saved sentences were counted once.
    public var seeded = false
    /// The user's own shorthand → what it stands for (Learned data → Chat shorthand). A built-in shorthand
    /// can get more meanings here.
    public var custom: [String: [String]] = [:]
    /// Shorthand the user added or made theirs ("Yours"): autocorrect leaves it alone where shorthand is
    /// allowed.
    public var mine: Set<String> = []
    /// Shorthand never swapped into suggestions ("Never use"); still counted.
    public var blocked: Set<String> = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case asOf, short, written, long, messages, multiMessages, seeded, custom, mine, blocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asOf = try c.decodeIfPresent(Date.self, forKey: .asOf)
        short = try c.decodeIfPresent([String: Double].self, forKey: .short) ?? [:]
        written = try c.decodeIfPresent([String: String].self, forKey: .written) ?? [:]
        long = try c.decodeIfPresent([String: Double].self, forKey: .long) ?? [:]
        messages = try c.decodeIfPresent(Double.self, forKey: .messages) ?? 0
        multiMessages = try c.decodeIfPresent(Double.self, forKey: .multiMessages) ?? 0
        seeded = try c.decodeIfPresent(Bool.self, forKey: .seeded) ?? false
        custom = try c.decodeIfPresent([String: [String]].self, forKey: .custom) ?? [:]
        mine = try c.decodeIfPresent(Set<String>.self, forKey: .mine) ?? []
        blocked = try c.decodeIfPresent(Set<String>.self, forKey: .blocked) ?? []
    }

    public var isEmpty: Bool { asOf == nil && !seeded && custom.isEmpty && mine.isEmpty && blocked.isEmpty }

    /// The starting point of `short`: `starterUses` for a built-in one, 0 for one only the user knows.
    static func starter(_ k: String) -> Double { ShorthandSwap.byShort[k] != nil ? starterUses : 0 }

    static func factor(from a: Date, to b: Date) -> Double {
        pow(0.5, max(0, b.timeIntervalSince(a)) / halfLife)
    }

    /// What `short` stands for: the table's long forms, then the user's.
    public func longs(of short: String) -> [String] {
        var out = ShorthandSwap.byShort[short]?.longs ?? []
        for l in custom[short] ?? [] where !out.contains(l) { out.append(l) }
        return out
    }

    /// Adds one message (or sentence) the user typed, at `date`. An older date than the counts' adds less.
    public mutating func add(_ counts: ShorthandSwap.Counts, at date: Date) {
        guard !counts.isEmpty else { return }
        var weight = 1.0
        if let asOf {
            if date > asOf { scale(Self.factor(from: asOf, to: date)); self.asOf = date }
            else { weight = Self.factor(from: date, to: asOf) }
        } else {
            asOf = date
        }
        for (k, n) in counts.short { short[k, default: 0] += Double(n) * weight }
        for (k, w) in counts.written where weight == 1 || written[k] == nil { written[k] = w }
        for (k, n) in counts.long { long[k, default: 0] += Double(n) * weight }
        if counts.shorthandWords >= 1 { messages += weight }
        if counts.shorthandWords >= 2 { multiMessages += weight }
    }

    /// Brings the counts up to `now`.
    private mutating func catchUp(to now: Date) {
        if let asOf, now > asOf { scale(Self.factor(from: asOf, to: now)) }
        if asOf.map({ now > $0 }) ?? true { asOf = now }
    }

    private mutating func scale(_ f: Double) {
        short = short.mapValues { $0 * f }.filter { $0.value >= 0.01 }
        long = long.mapValues { $0 * f }.filter { $0.value >= 0.01 }
        written = written.filter { short[$0.key] != nil || mine.contains($0.key) }
        messages *= f
        multiMessages *= f
    }

    /// The shorthand that qualifies now, and the per-suggestion cap.
    public func profile(now: Date = Date()) -> ShorthandProfile {
        let f = asOf.map { Self.factor(from: $0, to: now) } ?? 1
        var forms: [String: ShorthandProfile.Form] = [:]
        for k in Set(short.keys).union(custom.keys) where !blocked.contains(k) {
            let (uses, longUses) = counts(k, factor: f)
            let longs = longs(of: k)
            guard uses >= Self.minUses, !longs.isEmpty else { continue }
            guard uses / (uses + longUses) >= Self.minShare else { continue }
            forms[k] = .init(written: written[k] ?? k, uses: uses, longs: custom[k] == nil ? nil : longs)
        }
        let m = messages * f
        let cap = m >= Self.multiMinMessages && multiMessages / max(messages, 1e-9) >= Self.multiShare ? 2 : 1
        return ShorthandProfile(forms: forms, cap: cap)
    }

    /// Uses of `short` and of its long forms now, starting point included.
    func counts(_ k: String, factor f: Double) -> (short: Double, long: Double) {
        let start = Self.starter(k)
        return ((short[k] ?? 0) * f + start, longs(of: k).reduce(0.0) { $0 + (long[$1] ?? 0) } * f + start)
    }

    // MARK: Editing (Learned data → Chat shorthand)

    /// A shorthand as the user may type it: one word (letters, digits, apostrophes), lowercased; nil if not.
    public static func cleanShort(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let toks = ShorthandSwap.tokens(t)
        guard toks.count == 1, toks[0].range == t.startIndex..<t.endIndex else { return nil }
        return toks[0].word
    }

    /// A full phrase as matched: 1–6 words, lowercased, punctuation dropped; nil if not.
    public static func cleanLong(_ text: String) -> String? {
        let words = ShorthandSwap.tokens(text).map(\.word)
        guard (1...6).contains(words.count) else { return nil }
        return words.joined(separator: " ")
    }

    /// Adds the user's own shorthand for `longForm` (a new pair, or one more meaning of a built-in
    /// shorthand), starting it at the bar. Returns the shorthand as stored; nil when either side isn't valid
    /// or both are the same.
    @discardableResult
    public mutating func addCustom(short typed: String, long longForm: String, now: Date) -> String? {
        guard let k = Self.cleanShort(typed), let l = Self.cleanLong(longForm), k != l else { return nil }
        if !longs(of: k).contains(l) { custom[k, default: []].append(l) }
        written[k] = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        makeMine(k, now: now)
        return k
    }

    /// Removes the user's own meanings of `short` and its "Yours" mark. A shorthand only the user knew
    /// loses its counts too; a built-in one keeps them.
    public mutating func removeCustom(_ k: String) {
        custom[k] = nil
        mine.remove(k)
        if ShorthandSwap.byShort[k] == nil { short[k] = nil; written[k] = nil; blocked.remove(k) }
    }

    /// Sets `short` to the bar (3 uses against 3 spelled out, a 50% mix, starting point included) and marks
    /// it as the user's; from there it decays like any learned one.
    public mutating func makeMine(_ k: String, now: Date) {
        let longs = longs(of: k)
        guard !longs.isEmpty else { return }
        catchUp(to: now)
        let target = 3 - Self.starter(k)
        short[k] = target
        let spelled = longs.reduce(0.0) { $0 + (long[$1] ?? 0) }
        if spelled > 0 { for l in longs { if let v = long[l] { long[l] = v * target / spelled } } }
        else if target > 0 { long[longs[0]] = target }
        mine.insert(k)
        blocked.remove(k)
    }

    /// Forgets the counts of `short`, back to its starting point (its long forms are shared, so they stay).
    public mutating func resetCounts(_ k: String) {
        short[k] = nil
        if !mine.contains(k) { written[k] = nil }
    }

    public mutating func setBlocked(_ k: String, _ on: Bool) {
        if on { blocked.insert(k) } else { blocked.remove(k) }
    }

    /// One row of the Chat shorthand list.
    public struct Row: Sendable, Equatable, Identifiable {
        public var short: String
        public var written: String
        public var longs: [String]
        /// The user's own meanings (editable), a subset of `longs`.
        public var customLongs: [String]
        public var typed: Double
        public var spelledOut: Double
        public var inUse: Bool
        public var mine: Bool
        public var blocked: Bool
        public var id: String { short }
    }

    /// Every built-in shorthand, and every one typed, added or blocked, most used first.
    public func rows(now: Date = Date()) -> [Row] {
        let f = asOf.map { Self.factor(from: $0, to: now) } ?? 1
        let inUse = profile(now: now).forms
        let keys = Set(ShorthandSwap.byShort.keys).union(short.filter { $0.value * f >= 0.05 }.keys)
            .union(mine).union(blocked).union(custom.keys)
        return keys.compactMap { k -> Row? in
            let longs = longs(of: k)
            guard !longs.isEmpty else { return nil }
            let (typed, spelled) = counts(k, factor: f)
            return Row(short: k, written: written[k] ?? k, longs: longs, customLongs: custom[k] ?? [],
                       typed: typed, spelledOut: spelled,
                       inUse: inUse[k] != nil, mine: mine.contains(k), blocked: blocked.contains(k))
        }
        .sorted { $0.typed != $1.typed ? $0.typed > $1.typed : $0.short < $1.short }
    }
}

/// What one field holds of the user's own typing since it was focused, for `ShorthandHabits`: typed runs,
/// with accepted suggestion text, pastes and other non-typed changes left out (a line break stands in for
/// them, so no phrase is counted across one).
struct ShorthandFieldState {
    var latest: String
    var typed = ""
    /// The typing began with the field empty, so its first letter starts the message (`ChatHabits`).
    var fromStart: Bool
    /// The last change was typed, so the typing's end is the message's (no accepted text or paste after).
    var endsTyped = true

    static let typedChunkLimit = 8

    init(latest: String) {
        self.latest = latest
        fromStart = latest.isEmpty
    }

    /// Folds in a new observed text. `accepted` is the not-yet-consumed rest of a just-accepted suggestion;
    /// returns what remains of it. Returns `sent` true when the field was cleared or replaced from its start
    /// (a message went out, or the text was swapped for other text): the typing so far is then a finished
    /// message. An edit inside the text (Hunch's own fix, say) is not a send.
    mutating func observe(_ text: String, accepted: String?) -> (rest: String?, sent: Bool) {
        var rest = accepted
        defer { latest = text }
        if text == latest { return (rest, false) }
        if text.hasPrefix(latest) {
            let delta = String(text.dropFirst(latest.count))
            if let a = rest, !a.isEmpty, a.hasPrefix(delta) || delta.hasPrefix(a) {
                breakRun()
                rest = a.hasPrefix(delta) ? String(a.dropFirst(delta.count)) : nil
                return (rest, false)
            }
            // Typed past the accepted text: what's left of it was not taken.
            if delta.count <= Self.typedChunkLimit { typed += delta; endsTyped = true } else { breakRun() }
            return (nil, false)
        }
        if latest.hasPrefix(text) {
            let removed = latest.count - text.count
            if text.isEmpty { return (rest, true) }
            typed = removed >= typed.count ? "" : String(typed.dropLast(removed))
            return (rest, false)
        }
        // Changed inside the text (an autocorrect fix, a caret click and an edit, a pasted word): the same
        // message, but what follows is no longer one typed run. Only text swapped for something else from
        // its first character on counts as a message going out.
        if text.commonPrefix(with: latest).isEmpty { return (rest, true) }
        breakRun()
        return (rest, false)
    }

    private mutating func breakRun() {
        endsTyped = false
        if !typed.isEmpty, typed.last != "\n" { typed += "\n" }
    }

    /// Takes the typing so far (and starts over from the field as it is now): the text, whether it began
    /// the message, and whether it ran to its end.
    mutating func take() -> (text: String, fromStart: Bool, endsTyped: Bool) {
        defer {
            typed = ""
            fromStart = latest.isEmpty
            endsTyped = true
        }
        return (typed, fromStart, endsTyped)
    }
}
