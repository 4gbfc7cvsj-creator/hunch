import Testing
@testable import HunchCore

/// The other side's newest messages after my last one (crunch job 98).
@Suite struct ThreadToneLatestTests {
    @Test func takesTheirMessagesAfterMine() {
        let screen = "Them: can you bring chairs\nMe: sure, how many\nThem: four\nand a table if you can"
        #expect(ThreadTone.latestIncoming(in: screen, writerName: nil) == "four\nand a table if you can")
    }

    @Test func nothingWhenMineIsLast() {
        #expect(ThreadTone.latestIncoming(in: "Them: thanks!\nMe: np", writerName: nil) == nil)
    }

    @Test func nothingWithoutMyMessages() {
        #expect(ThreadTone.latestIncoming(in: "Them: hi\nThem: you there?", writerName: nil) == nil)
    }
}

/// Email threads: the writer's own "From:" blocks are found by name (crunch job 102).
@Suite struct ThreadToneLatestEmailTests {
    @Test func emailAfterMyMessage() {
        let screen = "From: Alex Morgan\nSubject: Q3 plan\n\nDraft attached.\n\nFrom: Jordan Lee\n\nThanks. Can we meet Friday?"
        #expect(ThreadTone.latestIncoming(in: screen, writerName: "Alex Morgan") == "Thanks. Can we meet Friday?")
        #expect(ThreadTone.latestIncoming(in: screen, writerName: nil) == nil)
    }
}
