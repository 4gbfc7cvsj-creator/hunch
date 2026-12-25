import Testing
@testable import HunchFocus

@Suite struct SlowAnswerTests {
    @Test func aBusyAppKeepsItsFieldForAMoment() {
        #expect(SlowAnswer.keepsField(timedOut: true, sameApp: true, consecutiveTimeouts: 0))
        #expect(SlowAnswer.keepsField(timedOut: true, sameApp: true, consecutiveTimeouts: 1))
        #expect(!SlowAnswer.keepsField(timedOut: true, sameApp: true, consecutiveTimeouts: 2))
    }

    @Test func aRealLossOrAnotherAppDoesNot() {
        #expect(!SlowAnswer.keepsField(timedOut: false, sameApp: true, consecutiveTimeouts: 0))
        #expect(!SlowAnswer.keepsField(timedOut: true, sameApp: false, consecutiveTimeouts: 0))
    }

    @Test func aSiteIsRememberedOnlyWhenTheBrowserAnswered() {
        #expect(WebHostMemory.remembers(host: "example.com", timedOut: true, earlierTimeouts: 0, isBrowser: true))
        #expect(WebHostMemory.remembers(host: nil, timedOut: false, earlierTimeouts: 0, isBrowser: true))
        #expect(!WebHostMemory.remembers(host: nil, timedOut: true, earlierTimeouts: 0, isBrowser: true))
        #expect(!WebHostMemory.remembers(host: nil, timedOut: true, earlierTimeouts: 50, isBrowser: true))
    }

    @Test func anAppThatNeverAnswersIsNotBlockedForGood() {
        #expect(!WebHostMemory.remembers(host: nil, timedOut: true, earlierTimeouts: 2, isBrowser: false))
        #expect(WebHostMemory.remembers(host: nil, timedOut: true, earlierTimeouts: 3, isBrowser: false))
    }
}
