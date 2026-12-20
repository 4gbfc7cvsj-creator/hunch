import Foundation
import HunchCore
import Testing

struct ScreenCardTests {
    private func shows(estimated: Bool = true, screenOn: Bool = false, suggestionsOn: Bool = true,
                       secure: Bool = false, answered: Bool = false, other: Bool = false) -> Bool {
        ScreenCard.shouldShow(estimatedCaret: estimated, screenOn: screenOn, suggestionsOn: suggestionsOn,
                              secure: secure, answered: answered, otherCardShowing: other)
    }

    @Test func showsOnlyWhenTheCaretIsGuessedAndScreenIsOff() {
        #expect(shows())
        #expect(!shows(estimated: false))
        #expect(!shows(screenOn: true))
    }

    @Test func neverAgainOnceAnsweredAndNotOverOtherCards() {
        #expect(!shows(answered: true))
        #expect(!shows(other: true))
        #expect(!shows(secure: true))
        #expect(!shows(suggestionsOn: false))
    }

    @Test func browsersCardIsTheSites() {
        #expect(ScreenCard.target(bundleID: "com.google.Chrome", urlHost: "www.Example.com")
            == .domain(pattern: "example.com"))
        #expect(ScreenCard.answerID(bundleID: "com.google.Chrome", urlHost: "www.example.com") == "example.com")
        #expect(ScreenCard.target(bundleID: "com.hnc.Discord", urlHost: nil) == .app(bundleID: "com.hnc.Discord"))
        #expect(ScreenCard.answerID(bundleID: "com.hnc.Discord", urlHost: "") == "com.hnc.Discord")
    }
}
