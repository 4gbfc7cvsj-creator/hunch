import Foundation
import HunchCore

/// How often the user puts each emoji in (typed or picked from the ":" search), decayed so
/// old habits fade. Counts only: no text, no app, no time of day. Keys are `EmojiKey.key`.
public struct EmojiUsage: Codable, Sendable, Equatable {
    struct Score: Codable, Sendable, Equatable {
        var value: Double
        var at: Date
    }

    var scores: [String: Score] = [:]

    /// A use counts half after this long.
    public static let halfLife: TimeInterval = 30 * 86_400
    /// Most emoji kept (the weakest go first).
    public static let capacity = 300

    public init() {}

    public var isEmpty: Bool { scores.isEmpty }

    static func decayed(_ s: Score, to now: Date) -> Double {
        let dt = max(0, now.timeIntervalSince(s.at))
        return s.value * pow(0.5, dt / halfLife)
    }

    /// Counts one use of each key (repeats count again).
    public mutating func add(_ keys: [String], at now: Date) {
        guard !keys.isEmpty else { return }
        for k in keys where !k.isEmpty {
            let old = scores[k].map { Self.decayed($0, to: now) } ?? 0
            scores[k] = Score(value: old + 1, at: now)
        }
        if scores.count > Self.capacity {
            let keep = scores.sorted { Self.decayed($0.value, to: now) > Self.decayed($1.value, to: now) }
                .prefix(Self.capacity)
            scores = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    /// Decayed score per key, uses that faded below `minimum` left out.
    public func snapshot(now: Date, minimum: Double = 0.05) -> [String: Double] {
        var out: [String: Double] = [:]
        for (k, s) in scores {
            let v = Self.decayed(s, to: now)
            if v >= minimum { out[k] = v }
        }
        return out
    }
}
