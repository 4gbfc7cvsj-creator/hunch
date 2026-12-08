// The conversation's tone kept per conversation (crunch job 83). It used to be read once and kept forever, so
// a thread that turned casual (or formal) kept its first tone. Now the tone is read again whenever the number
// of messages on screen changes; a screen with no clear tone, or no messages read, keeps the last tone.
// Job 107: each answer also says how it was reached (`ThreadToneReading`), for the diagnostics console.
import Foundation

/// A conversation's tone and how the cache got it.
public struct ThreadToneReading: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// Scored from the messages on screen for this request; `signals` are the main ones behind the tone.
        case readNow(messages: Int, signals: [String])
        /// The same messages as last time: the tone read when the screen had `readAt` messages, reused.
        case remembered(readAt: Int, messages: Int)
        /// New messages gave no clear tone; the tone read at `readAt` messages was kept.
        case unclearKeptRemembered(readAt: Int, messages: Int)
        /// Messages on screen, but no clear tone and nothing remembered.
        case unclear(messages: Int)
        /// A chat or email with no messages read off the screen (or no screen text); `rememberedAt` when an
        /// earlier tone was kept.
        case noMessages(rememberedAt: Int?)
        /// Not a chat or an email; `rememberedAt` when the conversation's earlier tone was kept.
        case notAThread(rememberedAt: Int?)
    }

    public var tone: ThreadTone?
    public var source: Source
    /// The signals in the writer's draft (the field's own text) when it counted toward the tone; nil when
    /// there was no draft, it gave no signal, or this isn't a chat or email.
    public var draftSignals: [String]?
    public init(tone: ThreadTone?, source: Source, draftSignals: [String]? = nil) {
        self.tone = tone
        self.source = source
        self.draftSignals = draftSignals
    }

    /// The console's tone line ("Casual (read from this conversation: 6 messages; slang: lol, haha)").
    /// - Parameters:
    ///   - style: a style picked with the style keys, which replaces the tone note.
    ///   - placeTone: the app's, site's or category's tone text, used when no conversation tone is found.
    ///   - category: the category the place belongs to, if any.
    public func consoleLine(style: String?, placeTone: String?, category: String?) -> String {
        let fallback: String = {
            let tone = (placeTone ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let place = category.map { "\($0) category" } ?? "this app or site"
            if tone.isEmpty { return "no tone note (\(place) sets none)" }
            return "default tone (\(place)): \"\(tone)\""
        }()
        var why: String
        switch source {
        case .readNow(let n, let signals):
            why = "read from this conversation: \(Self.messages(n))" + (signals.isEmpty ? "" : "; " + signals.joined(separator: "; "))
        case .remembered(let at, let n):
            why = at == n ? "remembered for this conversation, read at \(Self.messages(at)); no new messages since"
                : "remembered for this conversation, read at \(Self.messages(at)); \(n) on screen now"
        case .unclearKeptRemembered(let at, let n):
            why = "no clear tone in the \(Self.messages(n)) on screen now; kept the tone read at \(Self.messages(at))"
        case .unclear(let n):
            why = "no clear tone in the \(Self.messages(n)) on screen"
        case .noMessages(let at):
            why = at.map { "no messages read on screen; kept the tone read at \(Self.messages($0))" }
                ?? "no conversation read on screen"
        case .notAThread(let at):
            why = at.map { "not a chat or email field; kept the tone read at \(Self.messages($0))" }
                ?? "not a chat or email field"
        }
        if let draftSignals {
            why += "; with your draft: " + (draftSignals.isEmpty ? "no clear signal" : draftSignals.joined(separator: "; "))
        }
        let base: String = {
            if let tone { return "\(tone == .casual ? "Casual" : "Formal") (\(why))" }
            return "\(fallback) (\(why))"
        }()
        guard let style else { return base }
        return "\(style) style picked with the style keys; it replaces the tone note. Without it: \(base)"
    }

    private static func messages(_ n: Int) -> String { n == 1 ? "1 message" : "\(n) messages" }
}

public struct ThreadToneCache: Sendable {
    struct Entry: Sendable {
        var tone: ThreadTone
        /// Messages on screen when last looked at (unclear screens update it so they aren't re-scored).
        var messageCount: Int
        /// Messages on screen when the tone was read.
        var readAt: Int
        /// Their weighted score then (`ThreadTone.total`), for adding a draft to.
        var total: Double
    }

    private var entries: [String: Entry] = [:]
    /// Above this many conversations the cache starts over.
    public static let limit = 200
    /// At most this many signals in a console line.
    public static let signalLimit = 4

    public init() {}

    /// The tone for the conversation `key`, reading `screen` again only when its message count changed.
    public mutating func tone(key: String, screen: String?, surface: SurfaceKind, writerName: String?) -> ThreadTone? {
        reading(key: key, screen: screen, surface: surface, writerName: writerName).tone
    }

    /// Same as `tone`, and how the answer was reached.
    /// `draft`: the field's own text in a chat or email (`ThreadTone.draft`). It counts as one more of the
    /// writer's messages, scored fresh on every call and never kept: in an empty chat it sets the tone alone,
    /// in a thread it adds to the screen's score. When the sum gives no clear tone, the screen's tone stands.
    public mutating func reading(key: String, screen: String?, surface: SurfaceKind, writerName: String?,
                                 draft: String? = nil) -> ThreadToneReading {
        let (screenReading, screenTotal) = self.screenReading(key: key, screen: screen, surface: surface,
                                                              writerName: writerName)
        guard surface == .chat || surface == .email, let draft = draft.flatMap(ThreadTone.draft) else {
            return screenReading
        }
        let scored = ThreadTone.scored(draft, reader: .current)
        guard scored.score != 0 else { return screenReading }
        var reading = screenReading
        reading.tone = ThreadTone.pick(total: screenTotal + scored.score * ThreadTone.ownWeight) ?? screenReading.tone
        reading.draftSignals = Array(scored.signals.prefix(Self.signalLimit))
        return reading
    }

    /// The tone from the screen alone, and the weighted score behind it (0 with no messages and nothing kept).
    private mutating func screenReading(key: String, screen: String?, surface: SurfaceKind,
                                        writerName: String?) -> (ThreadToneReading, Double) {
        let known = entries[key]
        let knownTotal = known?.total ?? 0
        guard surface == .chat || surface == .email else {
            return (ThreadToneReading(tone: known?.tone, source: .notAThread(rememberedAt: known?.readAt)), knownTotal)
        }
        guard let screen, !screen.isEmpty else {
            return (ThreadToneReading(tone: known?.tone, source: .noMessages(rememberedAt: known?.readAt)), knownTotal)
        }
        let messages = ThreadTone.messages(in: screen, writerName: writerName)
        if messages.isEmpty {
            return (ThreadToneReading(tone: known?.tone, source: .noMessages(rememberedAt: known?.readAt)), knownTotal)
        }
        if let known, known.messageCount == messages.count {
            return (ThreadToneReading(tone: known.tone, source: known.readAt == messages.count
                                      ? .remembered(readAt: known.readAt, messages: messages.count)
                                      : .unclearKeptRemembered(readAt: known.readAt, messages: messages.count)),
                    knownTotal)
        }
        let total = ThreadTone.total(messages)
        guard let tone = ThreadTone.pick(total: total) else {
            // No clear tone now: keep the last one, but remember this count so the screen isn't re-scored.
            if var known {
                known.messageCount = messages.count
                entries[key] = known
                return (ThreadToneReading(tone: known.tone,
                                          source: .unclearKeptRemembered(readAt: known.readAt, messages: messages.count)),
                        knownTotal)
            }
            return (ThreadToneReading(tone: nil, source: .unclear(messages: messages.count)), total)
        }
        if entries.count >= Self.limit && known == nil { entries.removeAll() }
        entries[key] = Entry(tone: tone, messageCount: messages.count, readAt: messages.count, total: total)
        return (ThreadToneReading(tone: tone, source: .readNow(messages: messages.count,
                                                               signals: Self.mainSignals(messages, tone: tone))),
                total)
    }

    /// The signals pointing the way the thread was read, most frequent first (the writer's own messages
    /// count `ThreadTone.ownWeight` times), at most `signalLimit`.
    static func mainSignals(_ messages: [ThreadTone.Message], tone: ThreadTone) -> [String] {
        var weight: [String: Double] = [:]
        var words: [String: [String]] = [:]
        var order: [String] = []
        for message in messages {
            let w = message.mine ? ThreadTone.ownWeight : 1
            for signal in ThreadTone.signals(message.text) where Self.isCasual(signal) == (tone == .casual) {
                // "slang: lol, haha" differs per message: count it under its label, words merged.
                let parts = signal.components(separatedBy: ": ")
                let label = parts[0]
                if weight[label] == nil { order.append(label) }
                weight[label, default: 0] += w
                if parts.count > 1 {
                    for word in parts[1].components(separatedBy: ", ") where !(words[label] ?? []).contains(word) {
                        words[label, default: []].append(word)
                    }
                }
            }
        }
        let ranked = order.enumerated().sorted { a, b in
            let wa = weight[a.element]!, wb = weight[b.element]!
            return wa != wb ? wa > wb : a.offset < b.offset
        }.map(\.element)
        return ranked.prefix(signalLimit).map { label in
            words[label].map { label + ": " + $0.prefix(5).joined(separator: ", ") } ?? label
        }
    }

    static func isCasual(_ signal: String) -> Bool {
        !(signal.hasPrefix("formal") || signal == "long careful sentences")
    }
}
