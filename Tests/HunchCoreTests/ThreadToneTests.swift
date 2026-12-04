import Foundation
import Testing
@testable import HunchCore

/// Reading a thread's tone off the screen (`ThreadTone`): the writer's own messages weigh more.
@Suite struct ThreadToneTests {
    @Test func casualChat() {
        let screen = "Them: wanna grab pizza later??\nMe: omg yes\nThem: sweet, 8ish"
        #expect(ThreadTone.of(screen: screen, surface: .chat, writerName: "Alex Morgan") == .casual)
    }

    @Test func formalChat() {
        let screen = """
            Them: Good afternoon, this is the front desk at Harbor Hotel. Your room will be ready at 3 PM.
            Me: Thank you for letting me know. I would like to request a late checkout as well.
            Them: Certainly. Please let me know what time you would prefer.
            """
        #expect(ThreadTone.of(screen: screen, surface: .chat, writerName: nil) == .formal)
    }

    @Test func ownMessagesOutweighTheirs() {
        // A formal other side, a casual writer: the writer's register wins.
        let screen = """
            Them: Dear Alex, I would like to confirm our meeting on Tuesday at your earliest convenience.
            Me: yep tues works lol
            """
        #expect(ThreadTone.of(screen: screen, surface: .chat, writerName: "Alex Morgan") == .casual)
        // And the other way round.
        let other = """
            Me: Dear Ms. Reed, thank you for your order. Your invoice is attached.
            Them: yay thx!! 🙌
            """
        #expect(ThreadTone.of(screen: other, surface: .chat, writerName: "Alex Morgan") == .formal)
    }

    @Test func emailBlocksByName() {
        let screen = """
            Subject: Lunch

            From: Alex Morgan
            To: Sam Lee
            Date: Mon, Nov 3

            Dear Sam,

            Thank you for the invitation. I would be glad to join you on Friday.

            Kind regards,
            Alex

            From: Sam Lee
            To: Alex Morgan

            haha great!! see u then
            """
        let messages = ThreadTone.messages(in: screen, writerName: "Alex Morgan")
        #expect(messages.count == 2)
        #expect(messages.first?.mine == true)
        #expect(messages.last?.mine == false)
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan") == .formal)
    }

    @Test func noThreadNoTone() {
        #expect(ThreadTone.of(screen: nil, surface: .chat, writerName: nil) == nil)
        #expect(ThreadTone.of(screen: "Them: lol", surface: .document, writerName: nil) == nil)
        // A neutral exchange has no clear tone.
        #expect(ThreadTone.of(screen: "Them: The meeting moved to Thursday.\nMe: Thanks.", surface: .chat,
                              writerName: nil) == nil)
    }

    // Job 82: one incoming message has to carry the tone on its own.
    @Test func singleCasualEmail() {
        let screen = """
            From: Mom
            To: Alex Morgan

            Hi sweetie! Dad and I would love to have you over Sunday, just let us know! Love you xx
            """
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan", reader: .v1) == nil)
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan") == .casual)
        #expect(ThreadTone.of(screen: "Them: hey you around later? want to grab food", surface: .chat,
                              writerName: nil) == .casual)
    }

    @Test func signatureDoesNotHideAFormalBody() {
        let screen = """
            From: Grace Hill
            To: Alex Morgan

            Hi Alex,

            Please send your slides for the quarterly review by Wednesday so that we can prepare the agenda.

            Thank you,
            Grace
            """
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan", reader: .v1) == nil)
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan") == .formal)
    }

    @Test func casualMailWithHiNameStaysCasualOrUnclear() {
        // "Hi Alex," opens casual mail too: it must not read formal.
        let screen = """
            From: Jo Lee
            To: Alex Morgan

            Hi Alex,

            Hope you're good! I'm around this weekend if you want to catch up.

            Jo
            """
        #expect(ThreadTone.of(screen: screen, surface: .email, writerName: "Alex Morgan") != .formal)
    }
}
