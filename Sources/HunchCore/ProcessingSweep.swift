import Foundation

/// Dictation's "cleaning up" pulse over the live words (ghost or box) while the recording is
/// transcribed and cleaned up: a soft band of full brightness moving through dimmed text, line by
/// line in reading order. The lines count as one strip (their widths end to end), and the band's
/// center moves along it at one constant speed, so it leaves the end of a line as it enters the start
/// of the next with no jump; after each sweep a short pause, then it starts again.
///
/// The drawing runs on one clock: every line's band moves linearly in time (`lineTravel`) over the
/// same `sweepDuration`, all from the same start time, so nothing restarts per line or per piece.
/// Spec: `docs/features/dictation-live-words.md`.
public struct ProcessingSweep: Equatable, Sendable {
    /// Width of each soft edge of the band (points): brightness falls from full at the center to the
    /// dimmed text over this distance on each side.
    public static let edge: Double = 70
    /// The text's alpha outside the band.
    public static let dimAlpha: Double = 0.4
    /// With Reduce Motion: the text held at this alpha, no band.
    public static let steadyAlpha: Double = 0.6
    /// The band's speed (points per second), sped up for long text so one sweep never takes longer
    /// than `longestSweep`.
    public static let speed: Double = 320
    public static let longestSweep: Double = 2.6
    /// Rest between sweeps (seconds).
    public static let pause: Double = 0.35

    /// Each line's width (points), in reading order.
    public let widths: [Double]

    public init(lineWidths: [Double]) {
        widths = lineWidths.map { max(0, $0) }
    }

    /// The strip's length: all lines end to end.
    public var total: Double { widths.reduce(0, +) }

    /// Where each line starts along the strip.
    public var offsets: [Double] {
        var out: [Double] = []
        var at = 0.0
        for w in widths {
            out.append(at)
            at += w
        }
        return out
    }

    /// Nothing to sweep.
    public var isEmpty: Bool { total <= 0 }

    /// How far the band's center travels in one sweep: from one edge before the strip (the band
    /// wholly off its start) to one edge past its end (wholly off its end).
    public var travel: Double { total + 2 * Self.edge }

    /// The speed this text sweeps at (constant for the whole sweep).
    public var effectiveSpeed: Double { max(Self.speed, travel / Self.longestSweep) }

    public var sweepDuration: Double { isEmpty ? 0 : travel / effectiveSpeed }

    /// One sweep and its pause.
    public var cycle: Double { sweepDuration + Self.pause }

    /// The band's center along the strip `t` seconds after the sweeps started; nil in the pause
    /// between sweeps (the band is off the text then).
    public func center(at t: Double) -> Double? {
        guard !isEmpty, t >= 0 else { return nil }
        let into = t.truncatingRemainder(dividingBy: cycle)
        guard into < sweepDuration else { return nil }
        return -Self.edge + into * effectiveSpeed
    }

    /// The line and the x within it (from the line's left) of strip position `s`; nil off the strip.
    /// A position on a line's end is the start of the next line.
    public func locate(_ s: Double) -> (line: Int, x: Double)? {
        guard s >= 0, s < total else { return nil }
        var at = 0.0
        for (i, w) in widths.enumerated() {
            if s < at + w { return (i, s - at) }
            at += w
        }
        return nil
    }

    /// Strip position of `x` on `line`.
    public func stripPosition(line: Int, x: Double) -> Double { offsets[line] + x }

    /// The band's brightness at `distance` from its center: 1 at the center, easing to 0 at `edge`
    /// (a raised cosine, so both its ends are flat and the band has no visible rim).
    public static func band(distance: Double) -> Double {
        let d = abs(distance)
        guard d < edge else { return 0 }
        return 0.5 * (1 + cos(Double.pi * d / edge))
    }

    /// The text's alpha at `x` on `line`, `t` seconds after the sweeps started.
    public func alpha(line: Int, x: Double, at t: Double) -> Double {
        guard let c = center(at: t) else { return Self.dimAlpha }
        let b = Self.band(distance: stripPosition(line: line, x: x) - c)
        return Self.dimAlpha + (1 - Self.dimAlpha) * b
    }

    /// The band's center in `line`'s own x (from its left) at the start and the end of a sweep; it
    /// moves linearly between them over `sweepDuration`, so every line's band is one straight move on
    /// the shared clock. Both ends put the band wholly off the line.
    public func lineTravel(_ line: Int) -> (from: Double, to: Double) {
        let o = offsets[line]
        return (-Self.edge - o, total + Self.edge - o)
    }

    /// The band's profile as gradient stops across its full width (0 = left end, 1 = right end), with
    /// alpha from `band`: enough stops that the linear blend between them reads as the curve.
    public static func gradientStops(count: Int = 13) -> [(location: Double, alpha: Double)] {
        let n = max(3, count)
        return (0..<n).map { i in
            let location = Double(i) / Double(n - 1)
            return (location, band(distance: (location - 0.5) * 2 * edge))
        }
    }
}
