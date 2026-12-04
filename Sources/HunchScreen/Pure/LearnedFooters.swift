import Foundation
import HunchCore

/// Learned footers (crunch job 28, off by default): interface text an app keeps showing next to the
/// text field across chats ("Sam has notifications silenced", a model picker row "Opus 5.5 · Medium ·
/// Auto") that `InterfaceLines` reads as writing. Lines in the field's zone (the few nearest it, up to and
/// including the first line of writing) are candidates; a unit of one (the whole line, or its end or start
/// with the varying words cut off) seen in `chatsToLearn` different chats of one app is learned, and from
/// then on a zone line matching it is dropped like interface text. Pure.
///
/// Units keep digits masked (`#`), so counts, times and versions vary freely and no number is stored.
/// Matching ignores everything but letters, so OCR's `Opus.Medium.Auto` or `Opus 5.5 Medium Auto O`
/// still matches `Opus #.# • Medium • Auto`.
public enum LearnedFooters {
    /// Different chats a unit must be seen in before it is learned.
    public static let chatsToLearn = 3
    /// Fewest words with letters a unit needs (a quick "ok" or "sounds good" is never learned).
    static let minWords = 3
    /// Fewest letters a unit's match key needs.
    static let minLetters = 10
    /// Zone lines per side (above / below the field) that can be candidates.
    public static let zoneLines = 3
    /// Character similarity for an OCR-tolerant match.
    static let similarity = 0.85

    public enum Anchor: String, Codable, Sendable { case whole, end, start }

    /// A learnable piece of a zone line.
    public struct Unit: Codable, Hashable, Sendable {
        /// The text as shown in Settings: digits masked, whitespace collapsed.
        public var text: String
        public var anchor: Anchor
        public init(text: String, anchor: Anchor) { self.text = text; self.anchor = anchor }
        /// Letters only, lowercased: what matching compares.
        public var key: String { LearnedFooters.key(text) }
    }

    /// `line` with digits masked and whitespace collapsed.
    public static func template(_ line: String) -> String {
        var out = ""
        var lastHash = false
        for ch in line {
            if ch.isNumber { if !lastHash { out.append("#") }; lastHash = true; continue }
            lastHash = false
            out.append(ch)
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Letters only, lowercased.
    public static func key(_ text: String) -> String {
        String(text.lowercased().filter(\.isLetter))
    }

    static func letterWords(_ words: ArraySlice<Substring>) -> Int {
        words.filter { $0.filter(\.isLetter).count >= 2 }.count
    }

    /// The units a zone line offers: the whole line, and each end and start that drops at least one
    /// leading or trailing word, all with at least `minWords` words and `minLetters` letters.
    public static func units(of line: String) -> [Unit] {
        let t = template(line)
        let words = t.split(separator: " ")
        guard letterWords(words[...]) >= minWords else { return [] }
        var out: [Unit] = []
        func add(_ slice: ArraySlice<Substring>, _ anchor: Anchor) {
            guard letterWords(slice) >= minWords else { return }
            let text = slice.joined(separator: " ")
            guard key(text).count >= minLetters else { return }
            out.append(Unit(text: text, anchor: anchor))
        }
        add(words[...], .whole)
        if words.count > 1 {
            for drop in 1..<words.count { add(words[drop...], .end) }
            for drop in 1..<words.count { add(words[..<(words.count - drop)], .start) }
        }
        return out
    }

    /// Whether a zone line matches a learned unit: the line is the unit, ends with it or starts with it
    /// (by letters), exactly or with OCR-sized differences.
    public static func matches(_ line: String, _ unit: Unit) -> Bool {
        let u = unit.key
        let l = key(template(line))
        guard u.count >= minLetters, !l.isEmpty else { return false }
        switch unit.anchor {
        case .whole: return l == u || similar(l, u)
        case .end: return l.hasSuffix(u) || piece(of: l, around: u.count, fromEnd: true).contains { similar($0, u) }
        case .start: return l.hasPrefix(u) || piece(of: l, around: u.count, fromEnd: false).contains { similar($0, u) }
        }
    }

    public static func matchesAny(_ line: String, _ units: [Unit]) -> Bool {
        units.contains { matches(line, $0) }
    }

    /// The line's end (or start) at about `n` letters: a few lengths around it, since OCR drops or adds
    /// a letter or two.
    static func piece(of l: String, around n: Int, fromEnd: Bool) -> [String] {
        let slack = max(1, n / 8)
        return (max(1, n - slack)...(n + slack)).compactMap { len in
            guard len <= l.count else { return nil }
            return fromEnd ? String(l.suffix(len)) : String(l.prefix(len))
        }
    }

    /// Levenshtein similarity (1 − distance / longer length) at or above `similarity`.
    static func similar(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        let longer = max(x.count, y.count)
        guard longer > 0 else { return true }
        // Fast reject: the length gap alone already costs too much.
        if Double(abs(x.count - y.count)) / Double(longer) > 1 - similarity { return false }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...max(1, x.count) where !x.isEmpty {
            cur[0] = i
            for j in 1...max(1, y.count) where !y.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        let distance = x.isEmpty ? y.count : prev[y.count]
        return 1 - Double(distance) / Double(longer) >= similarity
    }

    /// The chat a read belongs to, for counting: the window title, or the day when the title says
    /// nothing about the chat (it is empty or the app's own name, like Claude desktop's "Claude").
    public static func chatKey(windowTitle: String?, appName: String?, day: Date,
                               calendar: Calendar = .current) -> String {
        // Digits masked: an unread count ("(3) Inbox" → "(4) Inbox") is still the same chat.
        let title = template((windowTitle ?? "").trimmingCharacters(in: .whitespaces))
        let bare = title.replacingOccurrences(of: #"^[(\[]#[)\]]\s*|\s*[(\[]#[)\]]$"#, with: "", options: .regularExpression)
        if !bare.isEmpty, bare.lowercased() != (appName ?? "").lowercased() { return "title:" + title }
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return "day:\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// A hash that stays the same across launches (FNV-1a, 64 bits); Swift's `hashValue` is seeded
    /// per launch, so it can't be saved.
    public static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return h
    }

    /// A candidate unit's saved name: a hash of its anchor and letters, never its text.
    public static func countKey(_ unit: Unit) -> String {
        String(stableHash(unit.anchor.rawValue + ":" + unit.key), radix: 16)
    }

    /// Counting state for one app: candidate units with the chats they were seen in (their text kept in
    /// memory only: a candidate can be message text), and the learned units (saved). The counts can be
    /// saved as hashes (`counts`, `init(learned:counts:)`), so a relaunch doesn't start them over.
    public struct Learner: Sendable, Equatable {
        public private(set) var learned: [Unit] = []
        /// Candidate unit → hashed chat keys it was seen in, oldest first.
        private(set) var pending: [Unit: [UInt64]] = [:]
        /// Counts saved by an earlier launch, by `countKey`, not seen again yet in this one.
        private var restored: [String: [UInt64]] = [:]
        /// Times a candidate was seen in a chat it hadn't been seen in before (the counts to save changed).
        public private(set) var chatsAdded = 0
        /// Candidates in the order last seen, for the cap.
        private var order: [Unit] = []
        /// Most candidate units kept per app.
        public static let maxPending = 600

        public init(learned: [Unit] = [], counts: [String: [UInt64]] = [:]) {
            self.learned = learned
            restored = counts.count <= Self.maxPending ? counts
                : Dictionary(uniqueKeysWithValues: counts.sorted { $0.key < $1.key }.prefix(Self.maxPending).map { ($0.key, $0.value) })
        }

        /// The counts to save: each candidate's `countKey` and hashed chats (no text), newest candidates
        /// first in the cap.
        public var counts: [String: [UInt64]] {
            var out = restored
            for unit in order.suffix(Self.maxPending) { if let chats = pending[unit] { out[LearnedFooters.countKey(unit)] = chats } }
            return out
        }

        /// The last read of each recent chat: its writing lines and what was beyond each (match keys),
        /// for the stays-put rule. In memory only, bounded like `pending`.
        private var lastRead: [UInt64: [Sighting]] = [:]
        private var chatOrder: [UInt64] = []
        /// Most chats whose last read is kept per app.
        public static let maxChats = 100

        struct Sighting: Sendable, Equatable {
            var line: String
            var beyond: String?
        }

        /// Counts one read's zone for `chat`. Returns the units learned by this read.
        ///
        /// Lines that read as interface or other count on every read, as before. The zone's line of
        /// writing ("stays put", crunch job 46) counts only when the previous read of the same chat had
        /// it too, unchanged, and the line beyond it (the newest message above it) changed since: a
        /// status line under the newest message passes on each new message, a sign-off the writer sent
        /// is pushed out of the zone by the next message and never passes.
        @discardableResult
        public mutating func observe(zone: [FooterZoneLine], chat: String) -> [Unit] {
            let chatHash = LearnedFooters.stableHash(chat)
            let previous = lastRead[chatHash] ?? []
            var counted: [String] = []
            var sightings: [Sighting] = []
            for line in zone {
                guard line.writing else { counted.append(line.text); continue }
                let sighting = Sighting(line: LearnedFooters.key(LearnedFooters.template(line.text)),
                                        beyond: line.beyond.map { LearnedFooters.key(LearnedFooters.template($0)) })
                sightings.append(sighting)
                if previous.contains(where: { Self.staysPut(sighting, after: $0) }) { counted.append(line.text) }
            }
            remember(sightings, chat: chatHash)
            return count(lines: counted, chatHash: chatHash)
        }

        /// The writing line is `before`'s (same or OCR-close) and the line beyond it isn't.
        static func staysPut(_ now: Sighting, after before: Sighting) -> Bool {
            guard !now.line.isEmpty, now.line == before.line || LearnedFooters.similar(now.line, before.line)
            else { return false }
            switch (now.beyond, before.beyond) {
            case (nil, nil): return false
            case let (a?, b?): return !(a == b || LearnedFooters.similar(a, b))
            default: return true
            }
        }

        private mutating func remember(_ sightings: [Sighting], chat: UInt64) {
            lastRead[chat] = sightings
            chatOrder.removeAll { $0 == chat }
            chatOrder.append(chat)
            while chatOrder.count > Self.maxChats { lastRead[chatOrder.removeFirst()] = nil }
        }

        /// Counts zone lines for `chat` with no stays-put check (every line counts). Tests of the
        /// unit logic.
        @discardableResult
        mutating func observe(zoneLines: [String], chat: String) -> [Unit] {
            count(lines: zoneLines, chatHash: LearnedFooters.stableHash(chat))
        }

        private mutating func count(lines zoneLines: [String], chatHash: UInt64) -> [Unit] {
            var newly: [Unit] = []
            for line in zoneLines where !LearnedFooters.matchesAny(line, learned) {
                // Longest first, so a longer unit is learned before the shorter ones it covers.
                let units = LearnedFooters.units(of: line).sorted { $0.text.count > $1.text.count }
                for unit in units {
                    var chats = pending[unit] ?? restored.removeValue(forKey: LearnedFooters.countKey(unit)) ?? []
                    if !chats.contains(chatHash) { chats.append(chatHash); chatsAdded += 1 }
                    chats = Array(chats.suffix(LearnedFooters.chatsToLearn))
                    pending[unit] = chats
                    touch(unit)
                    guard chats.count >= LearnedFooters.chatsToLearn else { continue }
                    // Learn the longest piece that recurs: a shorter one inside it (or one it already
                    // drops) is not learned too, since it would match more lines.
                    let covered = (learned + newly).contains { covers($0, unit) || inside(unit, $0) }
                    if !covered { newly.append(unit) }
                    pending[unit] = nil
                    order.removeAll { $0 == unit }
                }
            }
            learned += newly
            return newly
        }

        /// Forgets a learned unit (Settings); it can be learned again.
        public mutating func forget(_ unit: Unit) { learned.removeAll { $0 == unit } }

        private mutating func touch(_ unit: Unit) {
            if let i = order.firstIndex(of: unit) { order.remove(at: i) }
            order.append(unit)
            // Saved counts not seen again this launch give way first.
            while order.count + restored.count > Self.maxPending, let key = restored.keys.min() { restored[key] = nil }
            while order.count > Self.maxPending { pending[order.removeFirst()] = nil }
        }

        /// `b` is a piece of the learned `a` at the same end ("Medium • Auto" inside "Opus #.# • Medium • Auto").
        private func inside(_ b: Unit, _ a: Unit) -> Bool {
            let ka = a.key, kb = b.key
            switch (a.anchor, b.anchor) {
            case (.end, .end), (.whole, .end): return ka.hasSuffix(kb)
            case (.start, .start), (.whole, .start): return ka.hasPrefix(kb)
            default: return false
            }
        }

        /// `a` already drops every line `b` would: same text, or a whole/end/start unit containing it
        /// at the same end.
        private func covers(_ a: Unit, _ b: Unit) -> Bool {
            let ka = a.key, kb = b.key
            if ka == kb { return true }
            switch (a.anchor, b.anchor) {
            case (.end, .end): return kb.hasSuffix(ka)
            case (.start, .start): return kb.hasPrefix(ka)
            case (.end, .whole): return kb.hasSuffix(ka)
            case (.start, .whole): return kb.hasPrefix(ka)
            default: return false
            }
        }
    }
}
