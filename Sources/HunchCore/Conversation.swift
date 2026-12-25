import Foundation

// EXPERIMENTAL voice conversation mode (docs/features/voice-conversation.md): in the chat in front,
// Hunch reads each new reply aloud, listens for the answer, puts it in the box and sends it.
// Everything here is pure; the chat's messages come from `ChatTranscript` (ChatTranscript.swift).

/// Settings → Dictation → Voice conversation. Off by default.
public struct ConversationSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Turns the mode on and off for the chat in front. ⌃⌘` by default (dictation has ⌘⇧`).
    public var shortcut: KeyChord?
    /// Your answer ends when you press the dictation shortcut (the user's idea, 2026-12-18); off, it
    /// ends after `silenceSeconds` of quiet. Short commands ("send it") always end on a pause.
    public var endTurnWithShortcut: Bool
    /// How long a quiet mic ends your turn.
    public var silenceSeconds: Double
    /// Confirm before send off: how long Hunch listens for "wait" or "cancel" before sending; 0 sends at once.
    public var sendDelaySeconds: Double
    /// The voice replies are read in (`AVSpeechSynthesisVoice.identifier`); nil = the System Voice
    /// from Spoken Content (a Siri voice there works too).
    public var voiceIdentifier: String?
    /// Speaking rate, 0...1 (`AVSpeechUtterance.rate`; 0.5 is the system's normal pace).
    public var speechRate: Double
    /// Long replies are summarized by the on-device model before they're read (the user's ask, 2026-12-18).
    public var summarize: Bool
    /// A reply that would take longer than this to read is summarized.
    public var summarizeAfterSeconds: Double
    /// Read the message back and wait for "send it"; off sends after a short pause unless you say "wait".
    public var confirmBeforeSend: Bool

    public static let defaultShortcut = KeyChord(keyCode: 50, modifiers: 0x100000 | 0x40000)
    public static let silenceRange: ClosedRange<Double> = 0.5...5
    public static let sendDelayRange: ClosedRange<Double> = 0...5
    public static let rateRange: ClosedRange<Double> = 0.3...0.7
    public static let summarizeRange: ClosedRange<Double> = 10...120

    public init(enabled: Bool = false, shortcut: KeyChord? = ConversationSettings.defaultShortcut,
                endTurnWithShortcut: Bool = true,
                silenceSeconds: Double = 1.5, sendDelaySeconds: Double = 2, voiceIdentifier: String? = nil, speechRate: Double = 0.5,
                summarize: Bool = true, summarizeAfterSeconds: Double = 30,
                confirmBeforeSend: Bool = true) {
        self.enabled = enabled
        self.shortcut = shortcut
        self.endTurnWithShortcut = endTurnWithShortcut
        self.silenceSeconds = silenceSeconds
        self.sendDelaySeconds = sendDelaySeconds
        self.voiceIdentifier = voiceIdentifier
        self.speechRate = speechRate
        self.summarize = summarize
        self.summarizeAfterSeconds = summarizeAfterSeconds
        self.confirmBeforeSend = confirmBeforeSend
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, shortcut, endTurnWithShortcut, silenceSeconds, sendDelaySeconds, voiceIdentifier, speechRate, summarize, summarizeAfterSeconds, confirmBeforeSend
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ConversationSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        // Saved as null when cleared, so a cleared shortcut stays cleared.
        shortcut = c.contains(.shortcut) ? try c.decodeIfPresent(KeyChord.self, forKey: .shortcut) : d.shortcut
        endTurnWithShortcut = try c.decodeIfPresent(Bool.self, forKey: .endTurnWithShortcut) ?? d.endTurnWithShortcut
        silenceSeconds = try c.decodeIfPresent(Double.self, forKey: .silenceSeconds) ?? d.silenceSeconds
        sendDelaySeconds = try c.decodeIfPresent(Double.self, forKey: .sendDelaySeconds) ?? d.sendDelaySeconds
        voiceIdentifier = try c.decodeIfPresent(String.self, forKey: .voiceIdentifier)
        speechRate = try c.decodeIfPresent(Double.self, forKey: .speechRate) ?? d.speechRate
        summarize = try c.decodeIfPresent(Bool.self, forKey: .summarize) ?? d.summarize
        summarizeAfterSeconds = try c.decodeIfPresent(Double.self, forKey: .summarizeAfterSeconds) ?? d.summarizeAfterSeconds
        confirmBeforeSend = try c.decodeIfPresent(Bool.self, forKey: .confirmBeforeSend) ?? d.confirmBeforeSend
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(shortcut, forKey: .shortcut)
        try c.encode(endTurnWithShortcut, forKey: .endTurnWithShortcut)
        try c.encode(silenceSeconds, forKey: .silenceSeconds)
        try c.encode(sendDelaySeconds, forKey: .sendDelaySeconds)
        try c.encodeIfPresent(voiceIdentifier, forKey: .voiceIdentifier)
        try c.encode(speechRate, forKey: .speechRate)
        try c.encode(summarize, forKey: .summarize)
        try c.encode(summarizeAfterSeconds, forKey: .summarizeAfterSeconds)
        try c.encode(confirmBeforeSend, forKey: .confirmBeforeSend)
    }

    /// The silence length actually used (a hand-edited file can hold anything).
    public var silence: Double { min(max(silenceSeconds, Self.silenceRange.lowerBound), Self.silenceRange.upperBound) }
    public var sendDelay: Double { min(max(sendDelaySeconds, Self.sendDelayRange.lowerBound), Self.sendDelayRange.upperBound) }
    public var rate: Double { min(max(speechRate, Self.rateRange.lowerBound), Self.rateRange.upperBound) }
    public var summarizeAfter: Double {
        min(max(summarizeAfterSeconds, Self.summarizeRange.lowerBound), Self.summarizeRange.upperBound)
    }

    /// Whether `text` is long enough to summarize first.
    public func wantsSummary(_ text: String) -> Bool {
        summarize && ReadingTime.seconds(text, rate: rate) > summarizeAfter
    }
}

/// How long text takes to read aloud. The System voice is told its speed in words per minute, so
/// words over that rate is a close estimate: 79 words measured 24.7 s at 175 wpm (estimate 27 s)
/// and 18.6 s at 245 wpm (estimate 19.3 s), 2026-12-18.
public enum ReadingTime {
    /// The speed slider (0.3...0.7, 0.5 normal) as words per minute for `/usr/bin/say -r`.
    public static func wordsPerMinute(_ rate: Double) -> Double { 175 + (rate - 0.5) * 350 }

    public static func seconds(_ text: String, rate: Double) -> Double {
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        // Han text has no spaces: count about two characters a word.
        let han = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        return Double(words + han / 2) / wordsPerMinute(rate) * 60
    }
}

/// The spoken summary of a long reply.
public enum SpokenSummary {
    /// What the on-device model is asked (a voice instruction on the reply's text).
    public static let instruction = """
        Summarize this reply in two to four short sentences that will be read aloud to me. Keep the main \
        point, any question it asks me, and any decision or step it needs from me. Leave out code, tables, \
        file paths and links. Plain sentences only: no lists, no headings.
        """

    /// The model's answer, ready to speak: nil when it is empty or not shorter than the reply.
    public static func spoken(_ summary: String, reply: String) -> String? {
        let text = SpokenText.clean(summary.replacingOccurrences(of: "\n", with: " "))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < reply.count else { return nil }
        let lead = text.lowercased().hasPrefix("in short") ? "" : "In short: "
        return lead + text
    }
}

// MARK: - Replies (the chat is read by `ChatTranscript`)

/// Spots each new reply once it is finished: the newest messages after the user's last one, once
/// none of them has changed for `settle` seconds. While the app shows a Stop button the reply may
/// still be growing, so it must stay the same for `respondingSettle`; text added to a message after
/// it was read is read on its own later.
public struct ReplyWatch: Sendable {
    public var settle: Double
    public var respondingSettle: Double
    /// What was read (or was there from the start) of each message, by `ChatMessage.key`.
    private var read: [String: (text: String, spoken: String, at: Int)] = [:]
    /// Every message seen in this conversation (`isSameChat`), the read at which it first showed.
    private var known: [String: (text: String, at: Int)] = [:]
    /// Counts the reads of this chat, for telling a repeated text ("ok") from one already handled.
    private var reads = 0
    /// How many messages this chat showed at the last read.
    private var lastCount = 0
    private var pending: (fresh: [ChatMessage], since: Double)?

    /// `baseline`: the messages on screen when the conversation started; none of them is read.
    public init(baseline: [ChatMessage], settle: Double = 1.5, respondingSettle: Double = 6) {
        self.settle = settle
        self.respondingSettle = respondingSettle
        markSeen(baseline)
    }

    /// Marks messages as handled without reading them (the user's own, just sent).
    public mutating func markSeen(_ messages: [ChatMessage]) {
        for m in messages { read[m.key] = (m.text, m.spoken, reads) }
        note(messages)
    }

    private mutating func note(_ messages: [ChatMessage]) {
        for m in messages where known[m.key] == nil { known[m.key] = (m.text, reads) }
        lastCount = messages.count
    }

    /// Whether `messages` are still the conversation this watch follows, not another chat opened in the
    /// same window: they share a message that is unlikely to be in two chats (the app's id, or a text of
    /// some length, grown or not), or half of them (or of
    /// what showed last time) are known. Nothing known yet (the mode
    /// started in an empty chat): only a few messages can be its start.
    public func isSameChat(_ messages: [ChatMessage]) -> Bool {
        guard !messages.isEmpty else { return true }
        guard !known.isEmpty else { return messages.count <= Self.maxFirstMessages }
        var shared = 0
        for m in messages {
            if known[m.key] != nil {
                if !m.id.isEmpty || m.text.count >= Self.minContinued { return true }
                shared += 1
            } else if m.id.isEmpty, known.values.contains(where: {
                $0.text.count >= Self.minContinued && m.text.hasPrefix($0.text)
            }) {
                return true
            }
        }
        return shared > 0 && shared * 2 >= min(messages.count, lastCount)
    }

    static let maxFirstMessages = 4

    /// The part of `m` not read yet: all of it, the words added since it was read, or nil.
    /// `after`: the user's message it answers. Without ids a text said before ("ok") counts as new when
    /// that message came after it was last handled.
    func unread(_ m: ChatMessage, after mine: ChatMessage? = nil) -> ChatMessage? {
        guard let old = read[m.key] ?? earlierRead(of: m) else { return m }
        if m.id.isEmpty, m.text == old.text, let mine, let since = known[mine.key]?.at, since > old.at { return m }
        guard m.text != old.text, m.text.hasPrefix(old.text) else { return nil }
        let added = m.text.dropFirst(old.text.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard added.count > 1 else { return nil }
        var out = m
        out.spoken = m.spoken.hasPrefix(old.spoken)
            ? String(m.spoken.dropFirst(old.spoken.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : SpokenText.clean(added)
        return out
    }

    /// A message with no id is keyed by its text, so one that grew has a new key: find what was read
    /// of it as the longest earlier text it continues (a reply that paused, or one still being written
    /// when the mode started, whose rest is then read). Short texts don't count ("OK" starts many).
    private func earlierRead(of m: ChatMessage) -> (text: String, spoken: String, at: Int)? {
        guard m.id.isEmpty else { return nil }
        var best: (text: String, spoken: String, at: Int)?
        for (key, old) in read where key.hasPrefix("text:") && old.text.count >= Self.minContinued
            && old.text.count < m.text.count && m.text.hasPrefix(old.text) {
            if old.text.count > best?.text.count ?? 0 { best = old }
        }
        return best
    }

    static let minContinued = 20

    /// A read of the chat at `now`. Returns the new reply's messages (oldest first, `spoken` holding
    /// only what is new) once, when it is finished; nil while there is none or it is still being written.
    public mutating func observe(_ messages: [ChatMessage], responding: Bool, now: Double) -> [ChatMessage]? {
        // Another chat is open in the window: nothing there is read; this one goes on when it's back.
        guard isSameChat(messages) else {
            pending = nil
            return nil
        }
        reads += 1
        note(messages)
        // The newest run of the other side's messages, after the user's last one.
        var tail: [ChatMessage] = []
        var mine: ChatMessage?
        for m in messages.reversed() {
            if m.author == .me { mine = m; break }
            tail.insert(m, at: 0)
        }
        let fresh = tail.compactMap { unread($0, after: mine) }
        guard !fresh.isEmpty else {
            pending = nil
            return nil
        }
        guard let p = pending, p.fresh == fresh else {
            pending = (fresh, now)
            return nil
        }
        guard now - p.since >= (responding ? respondingSettle : settle) else { return nil }
        pending = nil
        markSeen(tail)
        let spoken = fresh.filter { !$0.spoken.isEmpty }
        return spoken.isEmpty ? nil : spoken
    }
}

// MARK: - Listening

/// Ends the user's turn: once they have spoken, `seconds` of quiet; before they speak, a longer wait.
public struct SilenceGate: Sendable {
    public enum Verdict: Equatable, Sendable {
        case listening
        /// They spoke and then went quiet.
        case finished
        /// Nothing was said.
        case nothingSaid
    }

    /// Lowest mic level (0...1, `MicRecorder`'s scale) that counts as speech; a noisy room raises it
    /// to `margin` above the quietest level heard in the first moments.
    /// Built-in mics at arm's length peak around 0.1–0.25 for normal speech, a silent room about
    /// 0.01–0.03 (perf.log, 2026-12-18), so the bar sits low.
    public var threshold: Float = 0.08
    public var margin: Float = 0.08
    /// Speech must add up to this long to count (a cough or a click doesn't). Words have gaps, so it
    /// is the total time above the threshold, not one unbroken stretch.
    public var minSpeech: Double = 0.25
    public var silence: Double
    public var noSpeechTimeout: Double
    /// How long the room's quietest level is learned for.
    public static let floorWindow = 0.5

    private var startedAt: Double?
    private var last: Double?
    private var floor: Float?
    private var voiced = 0.0
    private var quietSince: Double?
    /// Last time anything near the bar was heard: soft speech that never counted yet keeps the turn open.
    private var lastNear: Double?
    /// The loudest level heard (for the log, and to transcribe a turn that never quite counted).
    public private(set) var peak: Float = 0

    public init(silence: Double, noSpeechTimeout: Double = 8) {
        self.silence = silence
        self.noSpeechTimeout = noSpeechTimeout
    }

    /// Fed speech probabilities (0...1, Silero VAD) instead of mic levels: a fixed bar, no room learning.
    public static func probabilities(silence: Double, noSpeechTimeout: Double = 8) -> SilenceGate {
        var gate = SilenceGate(silence: silence, noSpeechTimeout: noSpeechTimeout)
        gate.threshold = 0.5
        gate.margin = 0
        return gate
    }

    public var heardSpeech: Bool { voiced >= minSpeech }

    /// No audio has come in for `stallAfter` seconds (a mic route change stops the recorder's engine,
    /// and nothing is fed again): what ends the turn, or nil while audio still arrives. `turnStart`
    /// counts when nothing was ever fed. Speech, or something near it, goes to Whisper.
    public func stalled(at now: Double, turnStart: Double, stallAfter: Double = Self.stallAfter) -> Verdict? {
        guard now - (last ?? turnStart) >= stallAfter else { return nil }
        return heardSpeech || peak >= effectiveThreshold * 0.6 ? .finished : .nothingSaid
    }

    /// Mic levels come every 50 ms and speech probabilities about as often: this long without either
    /// means the audio stopped.
    public static let stallAfter = 3.0
    /// The level that counts as speech now.
    public var effectiveThreshold: Float { max(threshold, (floor ?? 0) + margin) }

    public mutating func feed(level: Float, at now: Double) -> Verdict {
        let start = startedAt ?? now
        startedAt = start
        let step = min(0.1, max(0, now - (last ?? now)))
        last = now
        peak = max(peak, level)
        if margin > 0, now - start <= Self.floorWindow { floor = min(floor ?? level, level) }
        if level >= effectiveThreshold * 0.5 { lastNear = now }
        if level >= effectiveThreshold {
            voiced += step
            quietSince = nil
            return .listening
        }
        if !heardSpeech {
            guard now - start >= noSpeechTimeout else { return .listening }
            // Still murmuring at the timeout: give it until a real pause, up to twice as long.
            let stillNear = lastNear.map { now - $0 < silence } ?? false
            return stillNear && now - start < noSpeechTimeout * 2 ? .listening : .nothingSaid
        }
        let quiet = quietSince ?? now
        quietSince = quiet
        return now - quiet >= silence ? .finished : .listening
    }
}

/// What the user said, when it is a command rather than a message.
public enum ConversationCommand: Equatable, Sendable {
    /// End the conversation mode.
    case stop
    /// Send the message in the box.
    case send
    /// Clear the message and listen again.
    case cancel
    /// Hold off sending (confirm before send off): read it back and wait for a command.
    case wait
    /// Replace the message with these words.
    case change(String)
    /// Read the whole reply after its summary.
    case readAll

    /// Where in the loop the words were heard.
    public enum Phase: Sendable {
        /// Answering a reply: only "stop" is a command, anything else is the message.
        case answering
        /// The message was read back: send, cancel, change or stop.
        case confirming
        /// The short pause before an automatic send: wait, cancel, stop, or send now.
        case autoSendPause
    }

    public static func parse(_ raw: String, phase: Phase) -> ConversationCommand? {
        let words = raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
        let phrase = words.joined(separator: " ")
        let stops: Set<String> = ["stop", "stop conversation", "end conversation", "stop listening",
                                  "stop conversation mode", "end conversation mode", "exit conversation mode"]
        if stops.contains(phrase) { return .stop }
        if phase == .answering {
            let readAll: Set<String> = ["read it all", "read all of it", "read the whole thing", "read the whole reply",
                                        "read the full reply", "read the whole message", "read the full thing",
                                        "read everything", "read me the whole thing", "read it all please"]
            return readAll.contains(phrase) ? .readAll : nil
        }
        // "Okay, send it, please": a filler in front or "please" at the end doesn't change the command.
        let fillers: Set<String> = ["okay", "ok", "oh", "um", "uh", "so"]
        var trimmed = words
        if trimmed.count > 1, trimmed.last == "please" { trimmed.removeLast() }
        if trimmed.count > 1, fillers.contains(trimmed[0]) { trimmed.removeFirst() }
        let candidates = [phrase, trimmed.joined(separator: " ")]
        func said(_ set: Set<String>) -> Bool { candidates.contains(where: set.contains) }
        // "Sent it" is how Whisper often writes a short "send it".
        let sends: Set<String> = ["send", "send it", "yes send it", "send it now", "okay send it", "ok send it",
                                  "send that", "yes send", "go ahead and send it", "send now", "yes", "yep", "go ahead",
                                  "okay", "ok", "yeah", "yeah send it", "sure", "sure send it", "yup", "do it",
                                  "sent it", "sent", "yes sent it", "send the message", "send message"]
        // Clear the box outright.
        let clears: Set<String> = ["scratch that", "delete it", "delete that", "clear it", "start over"]
        // Cancel or "no": in the pause before an automatic send it means "don't send yet" (the text is
        // kept and read back); once confirming, clear it.
        let softCancels: Set<String> = ["cancel", "cancel it", "never mind", "nevermind", "no"]
        let waits: Set<String> = ["wait", "hold on", "wait a second", "wait a sec", "wait a minute", "hang on",
                                  "hang on a second", "hold on a second", "hold on a sec", "one second", "one sec",
                                  "just a second", "just a sec", "wait wait", "no wait", "don't send",
                                  "don't send it", "do not send", "do not send it", "wait don't send",
                                  "wait don't send it", "hold it"]
        if said(sends) { return .send }
        if said(waits) { return .wait }
        if said(clears) { return .cancel }
        if said(softCancels) { return phase == .autoSendPause ? .wait : .cancel }
        // "change it to …", "make it …", "no, say …"
        for lead in ["change it to ", "change that to ", "change to ", "make it say ", "replace it with ",
                     "no say ", "say instead ", "instead say "] where phrase.hasPrefix(lead) {
            let rest = Self.tail(of: raw, afterWords: lead.split(separator: " ").count)
            return rest.isEmpty ? nil : .change(rest)
        }
        return nil
    }

    /// The original words after the first `count` words, with their capitals and punctuation.
    static func tail(of raw: String, afterWords count: Int) -> String {
        var remaining = count
        var index = raw.startIndex
        var inWord = false
        while index < raw.endIndex {
            let c = raw[index]
            let wordChar = c.isLetter || c.isNumber || c == "'"
            if wordChar, !inWord { inWord = true }
            if !wordChar, inWord {
                inWord = false
                remaining -= 1
                if remaining == 0 { break }
            }
            index = raw.index(after: index)
        }
        if remaining > 0 { return "" }
        return raw[index...].trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(.punctuationCharacters))
            .trimmingCharacters(in: CharacterSet(charactersIn: ",:;- ").union(.whitespaces))
    }

    /// Said back when a confirm-phase answer isn't a command.
    public static let confirmHelp = "Say send it, change it to, or cancel."
}
