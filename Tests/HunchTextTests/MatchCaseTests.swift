import Testing
@testable import HunchText

@Suite struct MatchCaseTests {
    @Test func lowercaseTypingKeepsBuiltInCapitals() {
        func keep(_ r: String, _ o: String) -> String { CorrectionFinder.matchCase(r, to: o, keepCapitals: true) }
        #expect(keep("Monday", "mondya") == "Monday")
        #expect(keep("I'm", "im") == "I'm")
        #expect(keep("I\u{2019}ll", "ill") == "I\u{2019}ll")
        #expect(keep("iPhone", "iphne") == "iPhone")
        #expect(keep("December", "decmber") == "December")
    }

    @Test func capitalizationOffKeepsLowercase() {
        // "Fix capitalization" off: a lowercase word gets a lowercase fix, as before.
        #expect(CorrectionFinder.matchCase("Monday", to: "mondya") == "monday")
        #expect(CorrectionFinder.matchCase("I'm", to: "im") == "i'm")
        #expect(CorrectionFinder.matchCase("iPhone", to: "iphne") == "iphone")
    }

    @Test func otherCapitalsAreLowered() {
        func keep(_ r: String, _ o: String) -> String { CorrectionFinder.matchCase(r, to: o, keepCapitals: true) }
        #expect(keep("Bill", "bil") == "bill")
        #expect(keep("March", "marhc") == "march")
        #expect(keep("May", "mya") == "may")
        #expect(keep("NASA", "nsaa") == "nasa")
    }

    @Test func typedCapitalsStillWin() {
        #expect(CorrectionFinder.matchCase("monday", to: "MONDYA") == "MONDAY")
        #expect(CorrectionFinder.matchCase("tomorrow", to: "Tommorow") == "Tomorrow")
        #expect(CorrectionFinder.matchCase("teh", to: "123") == "teh")
    }
}
