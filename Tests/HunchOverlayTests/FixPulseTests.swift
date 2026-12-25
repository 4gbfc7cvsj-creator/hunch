import CoreGraphics
import Testing
@testable import HunchOverlay

// The pulse under a word autocorrect changed: on at once, thins and fades in 0.3 s, never over the word.

private let word = CGRect(x: 40.25, y: 100.3, width: 36.5, height: 16)

@Test func pulseSitsUnderTheWordOnTheRestingLine() {
    let rest = FixPulse.restingRect(under: word)
    let pulse = FixPulse.pulseRect(under: word)
    #expect(rest.maxY <= word.minY + 1)
    #expect(pulse.maxY <= word.minY + 1.5)
    #expect(pulse.midY == rest.midY)
    #expect(pulse.height == rest.height + FixPulse.startExtra)
    #expect(pulse.minX == rest.minX && pulse.width == rest.width)
}

@Test func restingLineIsOnWholePoints() {
    let rest = FixPulse.restingRect(under: word)
    #expect(rest == CGRect(x: 40.25, y: 99.3, width: 36.5, height: 1.5).integral)
}

@Test func pulseStartsFullAndEndsGone() {
    let first = FixPulse.frame(at: 0, restHeight: 2, reduceMotion: false)
    #expect(first.scale == 1)
    #expect(first.strength == FixPulse.startStrength)
    let last = FixPulse.frame(at: FixPulse.duration, restHeight: 2, reduceMotion: false)
    #expect(abs(last.scale - 2.0 / 3.0) < 1e-9)
    #expect(last.strength == 0)
    #expect(FixPulse.frame(at: 5, restHeight: 2, reduceMotion: false) == last)
}

@Test func pulseEasesOut() {
    let mid = FixPulse.frame(at: FixPulse.duration / 2, restHeight: 2, reduceMotion: false)
    // Past the halfway mark at half time: most of the fade happens early.
    #expect(mid.strength < FixPulse.startStrength / 2)
    #expect(mid.strength > 0)
    #expect(FixPulse.progress(at: -1) == 0)
    #expect(FixPulse.progress(at: FixPulse.duration / 2) == 0.875)
}

@Test func reduceMotionKeepsTheHeight() {
    let frames = FixPulse.frames(restHeight: 2, reduceMotion: true)
    #expect(frames.allSatisfy { abs($0.scale - 2.0 / 3.0) < 1e-9 })
    #expect(frames.first?.strength == FixPulse.startStrength)
    #expect(frames.last?.strength == 0)
}

@Test func framesRunFromStartToEnd() {
    let frames = FixPulse.frames(restHeight: 2, reduceMotion: false)
    #expect(frames.count == FixPulse.samples)
    #expect(frames.first == FixPulse.frame(at: 0, restHeight: 2, reduceMotion: false))
    #expect(frames.last == FixPulse.frame(at: FixPulse.duration, restHeight: 2, reduceMotion: false))
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.strength >= $1.strength && $0.scale >= $1.scale })
}

@Test func increaseContrastStrengthensTheRestingLine() {
    #expect(FixPulse.restStrength(increaseContrast: false) == 0.45)
    #expect(FixPulse.restStrength(increaseContrast: true) > 0.45)
}
