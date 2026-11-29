// Statistics for the real-world suite: every rate is a ratio of sums over cases (accepted characters
// over typed characters, say), and every comparison is a paired bootstrap over cases: resample the
// cases, recompute both arms' ratios on the same resample, keep the difference. Runs of the same
// config are summed per case first, so a case counts once however many runs it had.
import Foundation

/// One case's numerator and denominator for a ratio metric.
struct RatioParts: Sendable { var num: Double; var den: Double }

struct Interval: Sendable {
    var estimate: Double
    var low: Double
    var high: Double
    var coversZero: Bool { low <= 0 && high >= 0 }
    func format(_ scale: Double = 1, digits: Int = 2) -> String {
        String(format: "%+.\(digits)f [%+.\(digits)f, %+.\(digits)f]", estimate * scale, low * scale, high * scale)
    }
    func plain(_ scale: Double = 1, digits: Int = 2) -> String {
        String(format: "%.\(digits)f [%.\(digits)f, %.\(digits)f]", estimate * scale, low * scale, high * scale)
    }
}

enum Bootstrap {
    static let resamples = 2000

    static func ratio(_ parts: [RatioParts]) -> Double {
        let den = parts.reduce(0) { $0 + $1.den }
        return den > 0 ? parts.reduce(0) { $0 + $1.num } / den : 0
    }

    /// 95 % percentile interval of one arm's ratio, resampling cases.
    static func interval(_ parts: [RatioParts], seed: UInt64 = 5) -> Interval {
        guard !parts.isEmpty else { return Interval(estimate: 0, low: 0, high: 0) }
        var rng = SplitMix64(seed: seed)
        var stats: [Double] = []
        stats.reserveCapacity(resamples)
        for _ in 0..<resamples {
            var num = 0.0, den = 0.0
            for _ in parts.indices {
                let p = parts[Int(rng.next() % UInt64(parts.count))]
                num += p.num; den += p.den
            }
            stats.append(den > 0 ? num / den : 0)
        }
        stats.sort()
        return Interval(estimate: ratio(parts), low: quantile(stats, 0.025), high: quantile(stats, 0.975))
    }

    /// 95 % interval of candidate − baseline on the cases both have, resampling cases (paired).
    static func paired(baseline: [String: RatioParts], candidate: [String: RatioParts], seed: UInt64 = 5) -> Interval {
        let ids = baseline.keys.filter { candidate[$0] != nil }.sorted()
        guard !ids.isEmpty else { return Interval(estimate: 0, low: 0, high: 0) }
        let a = ids.map { baseline[$0]! }, b = ids.map { candidate[$0]! }
        var rng = SplitMix64(seed: seed)
        var stats: [Double] = []
        stats.reserveCapacity(resamples)
        for _ in 0..<resamples {
            var an = 0.0, ad = 0.0, bn = 0.0, bd = 0.0
            for _ in ids.indices {
                let i = Int(rng.next() % UInt64(ids.count))
                an += a[i].num; ad += a[i].den; bn += b[i].num; bd += b[i].den
            }
            stats.append((bd > 0 ? bn / bd : 0) - (ad > 0 ? an / ad : 0))
        }
        stats.sort()
        return Interval(estimate: ratio(b) - ratio(a), low: quantile(stats, 0.025), high: quantile(stats, 0.975))
    }

    /// Sums parts of the same id (runs of one config).
    static func byCase(_ rows: [(id: String, parts: RatioParts)]) -> [String: RatioParts] {
        var out: [String: RatioParts] = [:]
        for row in rows {
            out[row.id, default: RatioParts(num: 0, den: 0)].num += row.parts.num
            out[row.id, default: RatioParts(num: 0, den: 0)].den += row.parts.den
        }
        return out
    }
}

/// Net time saved by suggestions, in seconds per 100 characters of text: the keys not pressed times
/// the time of one key, minus a reading cost for every suggestion shown (taken or not). A suggestion
/// that shows and is wrong costs a glance; this is what makes wrong suggestions not free.
func netTimeSavedParts(characters: Int, keys: Int, shown: Int, keyMs: Double, readCostMs: Double) -> RatioParts {
    let saved = Double(characters - keys) * keyMs - Double(shown) * readCostMs
    return RatioParts(num: saved / 1000 * 100, den: Double(characters))
}
