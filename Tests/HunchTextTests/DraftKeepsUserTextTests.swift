import HunchCore
import Testing
@testable import HunchText

/// Clean-up takes off what a model adds, never what the user wrote (review 8, W1, W3, D2).
@Suite struct DraftKeepsUserTextTests {
    private func polish(_ reply: String, from source: String) -> String {
        DraftCleanup.clean(reply, mode: .polish, shape: .message, source: source)
    }

    @Test(arguments: [
        ("heres what we decided\n- ship friday\n- skip the beta", "Here's what we decided:\n- Ship on Friday\n- Skip the beta"),
        ("ok team three things:\n1. a\n2. b", "Okay team, three things:\n1. a\n2. b"),
        ("here is the draft agenda:\nbudget", "Here is the draft agenda:\nBudget"),
        ("here's the message:\nwe moved", "Here's the message:\nWe moved."),
    ])
    func polishKeepsTheUsersFirstLine(source: String, reply: String) {
        #expect(polish(reply, from: source) == reply)
    }

    @Test(arguments: ["Here's what we decided:\n- Ship on Friday", "Sure, here are the times that work:\nMonday 3 PM",
                      "Okay team, three things:\n1. a", "Here is the plan for Friday:\nLunch"])
    func writeKeepsAnOpeningLineOfItsOwn(_ draft: String) {
        #expect(DraftCleanup.clean(draft, mode: .write, shape: .message, source: "tell them") == draft)
    }

    @Test(arguments: ["Here's a draft:", "Sure! Here is the polished text:", "Certainly! Here\u{2019}s a revised version:",
                      "Of course:", "Sure, here you go:", "Here is an email you can send:", "OK, here's the corrected message:"])
    func aHandOffStillGoes(_ line: String) {
        #expect(polish(line + "\nWe ship on Friday.", from: "we ship friday") == "We ship on Friday.")
        #expect(DraftCleanup.clean(line + "\nWe ship on Friday.", mode: .write, shape: .message, source: "say we ship friday")
            == "We ship on Friday.")
    }

    @Test func polishKeepsTheUsersOwnMarks() {
        #expect(polish("Call f(**kwargs); 2**3 is 8.", from: "call f(**kwargs), 2**3 is 8") == "Call f(**kwargs); 2**3 is 8.")
        #expect(polish("We ship **Friday**.", from: "we ship friday") == "We ship Friday.")
        #expect(polish("Me: I disagree.", from: "me: i disagre") == "Me: I disagree.")
        #expect(polish("\"Be kind.\"", from: "\"be kind\"") == "\"Be kind.\"")
        #expect(polish("```\nlet a = 1\n```", from: "```\nlet a=1\n```") == "```\nlet a = 1\n```")
    }

    @Test func aDictatedLabelStays() {
        #expect(DictationText.check("Output: the results look fine.", transcript: "Output, the results look fine", textBefore: nil)
            == .accept("Output: the results look fine."))
        #expect(DictationText.check("Output: The results look fine.", transcript: "the results look fine", textBefore: nil)
            == .accept("The results look fine."))
        #expect(DictationText.stripWrappers("Cleaned text: Hello.", transcript: "hello") == "Hello.")
    }
}
