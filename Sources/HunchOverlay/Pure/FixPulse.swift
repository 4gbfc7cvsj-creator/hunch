import CoreGraphics
import Foundation

/// The mark under a word autocorrect just changed. The line under the word is on at full strength
/// on the first frame, 1 pt thicker than the resting underline, then thins and fades out over
/// `duration`. Where the fix can still be undone, the faint resting underline (`FixUnderlinePresenter`)
/// sits under it in the same place and is what stays. Nothing is drawn over the letters.
public enum FixPulse {
    /// A fix went in (accent colour), or a word was put back as typed (grey).
    public enum Tone: Sendable, Equatable {
        case fixed, putBack
    }

    public static let duration: TimeInterval = 0.3
    /// Strength on the first frame; the pulse fades from it to nothing.
    public static let startStrength: Double = 0.85
    /// How much thicker than the resting underline the pulse starts, in points.
    public static let startExtra: CGFloat = 1
    /// Samples handed to the animation (start and end included).
    public static let samples = 12

    /// The resting underline's strength. Increase Contrast makes it stronger.
    public static func restStrength(increaseContrast: Bool) -> Double { increaseContrast ? 0.6 : 0.45 }

    /// The dotted line under a word not fixed yet: stronger than the resting one, since dots cover less.
    public static func openStrength(increaseContrast: Bool) -> Double { increaseContrast ? 1 : 0.85 }

    /// Where the dotted line goes: 2 pt tall, just below the word, on whole points.
    public static func openRect(under word: CGRect) -> CGRect {
        CGRect(x: word.minX.rounded(.down), y: (word.minY - 2).rounded(), width: word.width.rounded(.up), height: 2)
    }

    /// The resting underline under a word's bounds (AppKit coordinates, y up): 1.5 pt tall, 1 pt below
    /// the word, on whole points.
    public static func restingRect(under word: CGRect) -> CGRect {
        CGRect(x: word.minX, y: word.minY - 1, width: word.width, height: 1.5).integral
    }

    /// The pulse's window: the resting underline grown by `startExtra`, centred on it.
    public static func pulseRect(under word: CGRect) -> CGRect {
        restingRect(under: word).insetBy(dx: 0, dy: -startExtra / 2)
    }

    /// Ease-out (cubic) progress at `t` seconds into the pulse, 0 at the start, 1 from `duration` on.
    public static func progress(at t: TimeInterval) -> Double {
        let p = min(max(t / duration, 0), 1)
        return 1 - pow(1 - p, 3)
    }

    /// One moment of the pulse: its height as a share of `pulseRect` and its strength.
    public struct Frame: Sendable, Equatable {
        public var scale: CGFloat
        public var strength: Double

        public init(scale: CGFloat, strength: Double) {
            self.scale = scale
            self.strength = strength
        }
    }

    /// The pulse at `t`, over a resting underline `restHeight` points tall. Reduce Motion: the height
    /// stays at the resting line's and only the strength fades.
    public static func frame(at t: TimeInterval, restHeight: CGFloat, reduceMotion: Bool) -> Frame {
        let p = progress(at: t)
        let full = restHeight + startExtra
        let height = reduceMotion ? restHeight : full - startExtra * CGFloat(p)
        return Frame(scale: full > 0 ? height / full : 1, strength: startStrength * (1 - p))
    }

    /// `samples` frames evenly spread from the start to `duration`, for a keyframe animation.
    public static func frames(restHeight: CGFloat, reduceMotion: Bool) -> [Frame] {
        (0..<samples).map { i in
            frame(at: duration * Double(i) / Double(samples - 1), restHeight: restHeight, reduceMotion: reduceMotion)
        }
    }
}
