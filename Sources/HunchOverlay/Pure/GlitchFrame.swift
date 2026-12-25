import CoreGraphics
import Foundation
import HunchCore

/// One frame of the Glitch effect, as colored copies of the whole line cut into sideways-torn slices,
/// plus loose streaks. Pure, so the overlay and the Settings preview draw the same thing.
///
/// The order follows a game title's reveal: a few streaks; a thin strip through the middle of the
/// letters; a burst of white-hot slices in the glitch color; then the text's color sliding together
/// over a dying halo. Later, one small tear.
public struct GlitchFrame: Equatable, Sendable {
    public enum Ink: Equatable, Sendable {
        case text
        case glitch
        /// The glitch color, near white.
        case hot
    }

    /// A band across the line, as fractions of its box from the top, moved `dx` points (at 13 pt text).
    public struct Slice: Equatable, Sendable {
        public var from, to, dx: Double
    }

    public struct Layer: Equatable, Sendable {
        public var ink: Ink
        public var alpha = 1.0
        /// The halo's blur radius (points at 13 pt text) and color.
        public var glow = 0.0
        public var halo = Ink.glitch
        public var slices: [Slice]
    }

    /// A thin horizontal dash: its start and height as fractions of the line's box, its length in points.
    public struct Streak: Equatable, Sendable {
        public var x, y, length, alpha: Double
        public var ink: Ink
    }

    /// Bottom layer first.
    public var layers: [Layer] = []
    public var streaks: [Streak] = []
    /// How far the text's color is from the settled one (1 = the effect's own, at full strength).
    public var vivid = 1.0

    /// The line's box around the baseline, in font sizes: its top above the baseline, and its height.
    public static let boxTop: CGFloat = 1.08
    public static let boxHeight: CGFloat = 1.45

    /// The frame `elapsed` seconds in, or nil when the text stands still.
    public static func at(_ elapsed: TimeInterval, _ r: PopInRecipe) -> GlitchFrame? {
        guard r.glitchOn, elapsed >= 0 else { return nil }
        let ms = elapsed * 1000, length = max(1, r.glitchMs)
        if ms < length { return arrival(ms / length, r) }
        guard let later = laterTear(r), ms >= later.lowerBound, ms < later.upperBound else { return nil }
        let step = 200 + Int((ms - later.lowerBound) / 45)
        var f = GlitchFrame()
        f.vivid = 0.4
        f.layers = [Layer(ink: .glitch, alpha: 0.5, glow: r.glitchGlow * 0.85, slices: whole),
                    Layer(ink: .text, slices: slices(r, step: step, salt: 3, reach: r.glitchLaterTear))]
        f.streaks = streaks(1, step: step, alpha: 0.6)
        return f
    }

    /// Seconds until the next frame is due: ~60 a second while something moves, one wait until the
    /// later tear, nil when nothing is left to draw.
    public static func nextDraw(after elapsed: TimeInterval, _ r: PopInRecipe) -> TimeInterval? {
        guard r.glitchOn else { return nil }
        if at(max(0, elapsed), r) != nil { return 1.0 / 60 }
        guard let later = laterTear(r), elapsed * 1000 < later.lowerBound else { return nil }
        return later.lowerBound / 1000 - elapsed + 0.001
    }

    /// When the later tear runs, in ms from the start; nil when it's off.
    static func laterTear(_ r: PopInRecipe) -> Range<Double>? {
        guard r.glitchLaterMs > 0, r.glitchLaterLengthMs > 0 else { return nil }
        let start = max(1, r.glitchMs) + r.glitchLaterMs
        return start..<(start + r.glitchLaterLengthMs)
    }

    private static func arrival(_ p: Double, _ r: PopInRecipe) -> GlitchFrame {
        // The slices jump 16 times on the way in rather than gliding.
        let step = Int(p * 16)
        let reach = r.glitchTear, glow = max(0, r.glitchGlow)
        var f = GlitchFrame()
        if p < 0.06 {
            f.streaks = streaks(5, step: step, alpha: 0.7)
        } else if p < 0.18 {
            f.layers = [Layer(ink: .text, glow: glow * 0.7, halo: .text, slices: [Slice(from: 0.455, to: 0.62, dx: 0)])]
            f.streaks = streaks(3, step: step, alpha: 0.6)
        } else if p < 0.42 {
            let k = (p - 0.18) / 0.24
            f.layers = [Layer(ink: .hot, glow: glow, slices: slices(r, step: step, salt: 1, reach: reach * (1 - 0.375 * k),
                                                                   keep: 0.6 + 0.3 * k))]
            if k > 0.3 {
                f.layers.append(Layer(ink: .text, slices: slices(r, step: step, salt: 2, reach: reach * 0.56, keep: 0.45)))
            }
            f.streaks = streaks(8, step: step, alpha: 0.85)
        } else {
            let k = (p - 0.42) / 0.58
            let rest = pow(1 - k, 1.6)
            f.vivid = min(1, (1 - k) / 0.4)
            f.layers = [Layer(ink: .glitch, alpha: rest, glow: glow * rest, slices: slices(r, step: step, salt: 1, reach: reach * 0.7 * rest)),
                        Layer(ink: .text, glow: glow * 0.57 * rest,
                              slices: slices(r, step: step, salt: 2, reach: reach * 0.375 * rest, keep: 0.8 + 0.2 * min(1, k * 2.5)))]
            f.streaks = streaks(Int((7 * rest).rounded()), step: step, alpha: 0.8)
        }
        return f
    }

    private static let whole = [Slice(from: 0, to: 1, dx: 0)]

    /// The line cut into even bands, about two thirds of them moved up to `reach` either way; each is
    /// there with a chance of `keep`.
    private static func slices(_ r: PopInRecipe, step: Int, salt: Int, reach: Double, keep: Double = 1) -> [Slice] {
        let n = max(1, min(60, Int(r.glitchSlices.rounded())))
        return (0..<n).compactMap { i in
            func random(_ what: Int) -> Double { PopIn.letterRandom(step * 64 + i, salt * 10 + what) }
            guard keep >= 1 || random(0) < keep else { return nil }
            let dx = random(1) > 0.3 ? (random(2) * 2 - 1) * reach : 0
            return Slice(from: Double(i) / Double(n), to: Double(i + 1) / Double(n), dx: dx)
        }
    }

    private static func streaks(_ count: Int, step: Int, alpha: Double) -> [Streak] {
        (0..<max(0, count)).map { i in
            func random(_ what: Int) -> Double { PopIn.letterRandom(step * 64 + i, 500 + what) }
            return Streak(x: random(0) * 0.95, y: random(1) * 1.3 - 0.15, length: 4 + 22 * random(2), alpha: alpha,
                          ink: random(3) > 0.35 ? .glitch : .text)
        }
    }

    /// A bright color darkened until it shows on a light background; as it is on a dark one.
    public static func readable(_ c: StoredColor, onLight: Bool) -> StoredColor {
        let luma = 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue, most = 0.5
        guard onLight, luma > most else { return c }
        let keep = most / luma
        return StoredColor(red: c.red * keep, green: c.green * keep, blue: c.blue * keep)
    }
}
