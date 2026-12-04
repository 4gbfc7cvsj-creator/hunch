import Testing
@testable import HunchText

@Suite struct DraftCopyGuardTests {
    let screen = """
        Them: Dear Alex, our records show that the service agreement for your office expires on December 31.
        Me: Thank you, I will review the terms this week.
        """

    @Test func copiedMessageIsCaught() {
        #expect(DraftCopyGuard.copiesScreen("Our records show that the service agreement for your office expires on December 31.",
                                            screen: screen))
    }

    @Test func ordinaryReplyPasses() {
        #expect(!DraftCopyGuard.copiesScreen("Thank you for the reminder. Could we discuss renewal terms on Thursday?",
                                             screen: screen))
        // Restating a short detail is fine.
        #expect(!DraftCopyGuard.copiesScreen("Yes, the agreement expires on December 31, so let's talk before then.",
                                             screen: screen))
    }

    @Test func noScreenNoCheck() {
        #expect(!DraftCopyGuard.copiesScreen("anything at all here with many words in it to check", screen: nil))
    }
}
