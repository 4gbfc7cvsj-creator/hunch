import Foundation
import Testing
@testable import HunchCore

@Suite struct ProcessingSweepTests {
    let sweep = ProcessingSweep(lineWidths: [400, 400, 120])

    @Test func linesFormOneStrip() {
        #expect(sweep.total == 920)
        #expect(sweep.offsets == [0, 400, 800])
        let a = sweep.locate(10)
        #expect(a?.line == 0 && a?.x == 10)
        // A line's end is the next line's start.
        let b = sweep.locate(400)
        #expect(b?.line == 1 && b?.x == 0)
        let c = sweep.locate(850)
        #expect(c?.line == 2 && c?.x == 50)
        #expect(sweep.locate(920) == nil)
        #expect(sweep.locate(-1) == nil)
    }

    @Test func bandMovesAtOneSpeedFromOffTheStartToOffTheEnd() {
        #expect(sweep.center(at: 0) == -ProcessingSweep.edge)
        let end = sweep.center(at: sweep.sweepDuration - 0.000_1) ?? .nan
        #expect(abs(end - (sweep.total + ProcessingSweep.edge)) < 0.5)
        // Equal steps in time are equal steps along the strip, across line ends too.
        let steps = (0..<20).compactMap { sweep.center(at: Double($0) * 0.1) }
        let moves = zip(steps.dropFirst(), steps).map { $0 - $1 }
        #expect(moves.allSatisfy { abs($0 - moves[0]) < 0.000_1 })
    }

    @Test func pauseBetweenSweepsThenAgain() {
        #expect(sweep.center(at: sweep.sweepDuration + ProcessingSweep.pause / 2) == nil)
        #expect(sweep.center(at: sweep.cycle) == -ProcessingSweep.edge)
    }

    @Test func longTextSweepsFasterButNeverLongerThanTheLongest() {
        let short = ProcessingSweep(lineWidths: [200])
        #expect(short.effectiveSpeed == ProcessingSweep.speed)
        let long = ProcessingSweep(lineWidths: Array(repeating: 600, count: 12))
        #expect(long.effectiveSpeed > ProcessingSweep.speed)
        #expect(abs(long.sweepDuration - ProcessingSweep.longestSweep) < 0.000_1)
    }

    @Test func bandCrossesALineEndWithoutAJump() {
        // Center right at the end of line 0: its tail is still on line 0, its head already on line 1,
        // and the two sides read the same brightness the same distance away.
        let t = (400 + ProcessingSweep.edge) / sweep.effectiveSpeed
        #expect(abs((sweep.center(at: t) ?? 0) - 400) < 0.000_1)
        let tail = sweep.alpha(line: 0, x: 380, at: t)
        let head = sweep.alpha(line: 1, x: 20, at: t)
        #expect(abs(tail - head) < 0.000_1)
        #expect(tail > ProcessingSweep.dimAlpha)
        // Line 2 not reached yet.
        #expect(sweep.alpha(line: 2, x: 0, at: t) == ProcessingSweep.dimAlpha)
    }

    @Test func bandShape() {
        #expect(ProcessingSweep.band(distance: 0) == 1)
        #expect(ProcessingSweep.band(distance: ProcessingSweep.edge) == 0)
        #expect(ProcessingSweep.band(distance: -ProcessingSweep.edge / 2) == ProcessingSweep.band(distance: ProcessingSweep.edge / 2))
        let stops = ProcessingSweep.gradientStops()
        #expect(stops.first?.alpha == 0 && stops.last?.alpha == 0)
        #expect(stops[stops.count / 2].alpha == 1)
    }

    @Test func eachLinesTravelMatchesTheStrip() {
        // Line 1's band, moving linearly from `from` to `to` over the sweep, is where the strip's band is.
        let travel = sweep.lineTravel(1)
        let t = sweep.sweepDuration * 0.4
        let local = travel.from + (travel.to - travel.from) * 0.4
        #expect(abs(local - ((sweep.center(at: t) ?? 0) - 400)) < 0.000_1)
        // Off the line at both ends.
        #expect(travel.from <= -ProcessingSweep.edge)
        #expect(travel.to >= 400 + ProcessingSweep.edge)
    }

    @Test func nothingToSweep() {
        let empty = ProcessingSweep(lineWidths: [])
        #expect(empty.isEmpty)
        #expect(empty.center(at: 0.5) == nil)
        #expect(empty.alpha(line: 0, x: 0, at: 0.5) == ProcessingSweep.dimAlpha)
    }
}
