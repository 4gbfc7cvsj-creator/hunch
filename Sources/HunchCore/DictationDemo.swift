import Foundation

/// The welcome tour's Dictation demo as a pure function of time: what is in the box, which live words
/// show, how loud the voice is, and when the cleaned-up text replaces them. Loops every `length` seconds.
public enum DictationDemo {
    /// Already in the box when dictation starts.
    public static let typed = "Hi Sam, "
    /// The live words, phrase by phrase as each pause ends, with the filler and the change of mind.
    public static let phrases = ["um, can we meet Thursday,", " no wait, Friday", " after lunch?"]
    /// What Hunch puts in the box.
    public static let cleaned = "can we meet Friday after lunch?"

    /// When each phrase is spoken; its words show `lag` later.
    static let spoken: [ClosedRange<Double>] = [0.9...2.4, 2.8...3.9, 4.3...5.1]
    static let lag = 0.3
    public static let start = 0.6
    public static let stop = 5.7
    /// The cleaned text is in the box; the live words fade off it over `fade`.
    public static let inserted = 7.9
    public static let fade = 0.18
    static let clear = 10.9
    static let clearFade = 0.3
    public static let length = 11.5

    public enum Phase: Equatable, Sendable { case idle, listening, processing, inserted }

    public struct Frame: Equatable, Sendable {
        public var phase: Phase
        /// The live words so far, and how strongly they show (fading once the text is in).
        public var live: String
        public var liveOpacity: Double
        /// The voice, 0...1.
        public var level: Double
        /// Seconds into the clean-up, for the sweep; nil outside it.
        public var processingTime: Double?
        /// The whole box's text, for the fade before the loop starts again.
        public var textOpacity: Double
    }

    public static func frame(at time: Double) -> Frame {
        let t = max(0, time).truncatingRemainder(dividingBy: length)
        let phase: Phase = t < start ? .idle : t < stop ? .listening : t < inserted ? .processing : .inserted
        let live = zip(phrases, spoken).filter { t >= $0.1.upperBound + lag }.map(\.0).joined()
        let liveOpacity = phase == .inserted ? max(0, 1 - (t - inserted) / fade) : 1
        let textOpacity = t < clear ? 1 : max(0, 1 - (t - clear) / clearFade)
        return Frame(phase: phase, live: live, liveOpacity: liveOpacity, level: phase == .listening ? level(at: t) : 0,
                     processingTime: phase == .processing ? t - stop : nil, textOpacity: textOpacity)
    }

    /// Syllables at an uneven pace while a phrase is spoken, eased in and out; silent between phrases.
    static func level(at t: Double) -> Double {
        guard let phrase = spoken.first(where: { $0.contains(t) }) else { return 0 }
        let edge = min(1, min(t - phrase.lowerBound, phrase.upperBound - t) / 0.2)
        return edge * (0.6 + 0.25 * sin(t * 13) + 0.15 * sin(t * 7.3 + 1))
    }
}
