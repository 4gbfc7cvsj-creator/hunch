import Testing
@testable import HunchCore

/// The text being typed counts toward a chat's or email's tone as one more of the writer's messages.
@Suite struct ThreadToneDraftTests {
    let casual = "Them: lol yeah\nMe: omg haha same 😂"
    let formal = """
        Them: Good afternoon. Please find the revised agenda attached.
        Me: Thank you for sending it. I would like to review it before Friday.
        Them: Kind regards, I would be grateful for your comments.
        Me: Thank you. I would appreciate a copy of the minutes as well.
        """

    @Test func emptyChatTakesTheDraftsTone() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: nil, surface: .chat, writerName: nil, draft: "Dear Ms. Chen")
        #expect(r.tone == .formal)
        #expect(r.draftSignals?.isEmpty == false)
        #expect(r.consoleLine(style: nil, placeTone: nil, category: nil).contains("with your draft"))
        #expect(cache.reading(key: "k", screen: nil, surface: .chat, writerName: nil, draft: "hey whats up").tone == .casual)
    }

    @Test func draftIsNeverKept() {
        var cache = ThreadToneCache()
        _ = cache.reading(key: "k", screen: nil, surface: .chat, writerName: nil, draft: "Dear Ms. Chen")
        #expect(cache.reading(key: "k", screen: nil, surface: .chat, writerName: nil).tone == nil)
        #expect(cache.reading(key: "k", screen: nil, surface: .chat, writerName: nil, draft: "").tone == nil)
    }

    @Test func draftNudgesACasualThread() {
        var cache = ThreadToneCache()
        // Only the other side was casual: the writer's formal draft (3x) outweighs it.
        let theirs = "Them: lol yeah\nMe: Sure."
        #expect(cache.tone(key: "k", screen: theirs, surface: .chat, writerName: nil) == .casual)
        let draft = "Dear Ms. Chen, I would like to confirm our meeting. Kind regards,\nAlex"
        #expect(cache.reading(key: "k", screen: theirs, surface: .chat, writerName: nil, draft: draft).tone == .formal)
        // The screen's tone comes back once the draft is gone.
        #expect(cache.tone(key: "k", screen: theirs, surface: .chat, writerName: nil) == .casual)
        // The writer's own casual messages hold against one formal draft.
        #expect(cache.reading(key: "c", screen: casual, surface: .chat, writerName: nil, draft: draft).tone == .casual)
    }

    @Test func longFormalThreadHoldsAgainstAShortDraft() {
        var cache = ThreadToneCache()
        #expect(cache.tone(key: "k", screen: formal, surface: .chat, writerName: nil) == .formal)
        #expect(cache.reading(key: "k", screen: formal, surface: .chat, writerName: nil, draft: "hey").tone == .formal)
    }

    @Test func notAThreadIgnoresTheDraft() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: nil, surface: .document, writerName: nil, draft: "Dear Ms. Chen")
        #expect(r.tone == nil)
        #expect(r.draftSignals == nil)
    }

    @Test func neutralDraftKeepsScreenReading() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil, draft: "The Thursday plan")
        #expect(r.tone == .casual)
        #expect(r.draftSignals == nil)
    }

    @Test func emailQuoteIsNotTheDraft() {
        let field = "Sounds good, see you then.\n\nOn Mon, Dec 1, Pat wrote:\n> lol ok see u there 😂"
        #expect(ThreadTone.draft(field) == "Sounds good, see you then.")
        #expect(ThreadTone.draft("> quoted only") == nil)
        #expect(ThreadTone.draft("Hi Pat,\n-----Original Message-----\nFrom: Pat") == "Hi Pat,")
    }
}
