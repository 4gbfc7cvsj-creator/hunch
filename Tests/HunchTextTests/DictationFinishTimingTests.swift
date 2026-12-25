import XCTest
@testable import HunchText

final class DictationFinishTimingTests: XCTestCase {
    func testLineGivesEachStepFromTheStop() {
        var timing = DictationFinishTiming(stop: 100, fadeSeconds: 0.18)
        timing.mark(.heard, at: 100.05)
        timing.mark(.clean, at: 100.4)
        timing.mark(.read, at: 100.4)
        timing.mark(.paste, at: 100.41)
        timing.mark(.fade, at: 100.6)
        timing.mark(.seen, at: 100.6)
        timing.mark(.done, at: 100.61)
        timing.readWaitMs = 0
        timing.readWasFresh = true
        XCTAssertEqual(timing.line, "dictation finish releaseToHeardMs=50 releaseToCleanMs=400 releaseToReadMs=400 "
            + "releaseToPasteMs=410 releaseToFadeMs=600 releaseToGoneMs=780 releaseToSeenMs=600 "
            + "releaseToDoneMs=610 readWaitMs=0 readFresh=true")
    }

    func testFirstMarkWinsAndMissingStepsReadDash() {
        var timing = DictationFinishTiming(stop: 10, fadeSeconds: 0.18)
        timing.mark(.fade, at: 10.5)
        timing.mark(.fade, at: 11)  // the second call after the paste changes nothing
        XCTAssertEqual(timing.ms(.fade), 500)
        XCTAssertNil(timing.ms(.seen))
        XCTAssertTrue(timing.line.contains("releaseToSeenMs=-"))
        XCTAssertTrue(timing.line.contains("releaseToGoneMs=680"))
        XCTAssertFalse(timing.line.contains("readWaitMs"))
    }

    func testNoFadeMeansNoGoneTime() {
        let timing = DictationFinishTiming(stop: 0, fadeSeconds: 0.18)
        XCTAssertTrue(timing.line.contains("releaseToGoneMs=-"))
    }
}
