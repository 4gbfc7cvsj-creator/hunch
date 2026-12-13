import Testing
import HunchCore

@Suite struct SnippetNameTests {
    @Test func firstWordsLowercasedAndJoined() {
        #expect(MacroNames.suggestedName(for: "On my way, see you soon!", taken: []) == "on-my-way")
        #expect(MacroNames.suggestedName(for: "Done testing", taken: []) == "done-testing")
        #expect(MacroNames.suggestedName(for: "I\u{2019}ll call you", taken: []) == "ill-call-you")
        #expect(MacroNames.suggestedName(for: "  Sounds good :)", taken: []) == "sounds-good")
    }

    @Test func staysShortAndValid() {
        let name = MacroNames.suggestedName(for: "Unfortunately I'm unavailable tomorrow afternoon", taken: [])
        #expect(name == "unfortunately-im")
        #expect(MacroNames.problem(name, taken: []) == nil)
        let long = MacroNames.suggestedName(for: "Supercalifragilisticexpialidocious indeed", taken: [])
        #expect(long.count <= 24)
        #expect(MacroNames.problem(long, taken: []) == nil)
    }

    @Test func avoidsTakenNamesWithANumber() {
        #expect(MacroNames.suggestedName(for: "On my way", taken: ["On-My-Way"]) == "on-my-way-2")
        #expect(MacroNames.suggestedName(for: "On my way", taken: ["on-my-way", "on-my-way-2"]) == "on-my-way-3")
    }

    @Test func noLettersGivesReply() {
        #expect(MacroNames.suggestedName(for: "👍 !!", taken: []) == "reply")
    }

    @Test func chineseKeepsItsWords() {
        let name = MacroNames.suggestedName(for: "好的，謝謝", taken: [])
        #expect(name == "好的-謝謝")
        #expect(MacroNames.problem(name, taken: []) == nil)
    }
}
