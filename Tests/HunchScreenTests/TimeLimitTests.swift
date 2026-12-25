import Foundation
import HunchCore
import Testing
@testable import HunchScreen

@Suite struct TimeLimitTests {
    @Test func aResultInTimeComesBack() async {
        #expect(await TimeLimit.run(.seconds(60)) { 7 } == 7)
        #expect(await TimeLimit.run(.seconds(60)) { nil as Int? } == nil)
    }

    /// Work that never answers, as reported for ScreenCaptureKit.
    /// No check on how long it took: in a full run, busy tests hold up the shared threads for many seconds.
    @Test(.timeLimit(.minutes(2))) func workThatNeverAnswersGivesNil() async {
        let result: Int? = await TimeLimit.run(.milliseconds(50)) {
            await withUnsafeContinuation { (_: UnsafeContinuation<Int?, Never>) in }
        }
        #expect(result == nil)
    }

    @Test func aPurgeStartsANewEpoch() {
        var store = ExcerptCacheStore<String>(interval: .seconds(3))
        let before = store.epoch
        store.purge()
        #expect(store.epoch != before)
    }
}
