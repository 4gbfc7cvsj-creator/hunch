import Testing
@testable import HunchFocus

@Suite struct FieldLabelTests {
    @Test func sameTextInBothIsKeptOnce() {
        #expect(FieldLabel.combine("Message to general", "Message to general") == "Message to general")
        #expect(FieldLabel.combine("Write your prompt", " write your  prompt ") == "Write your prompt")
    }

    @Test func oneHoldingTheOtherKeepsTheLonger() {
        #expect(FieldLabel.combine("Message", "Message to general") == "Message to general")
        #expect(FieldLabel.combine("Message to general", "general") == "Message to general")
    }

    @Test func differentTextIsJoined() {
        #expect(FieldLabel.combine("Reply", "Thread with Jordan") == "Reply Thread with Jordan")
    }

    @Test func missingOrBlankPartsAreSkipped() {
        #expect(FieldLabel.combine(nil, nil) == nil)
        #expect(FieldLabel.combine("", "  ") == nil)
        #expect(FieldLabel.combine("Search", nil) == "Search")
        #expect(FieldLabel.combine(nil, "Search") == "Search")
    }
}
