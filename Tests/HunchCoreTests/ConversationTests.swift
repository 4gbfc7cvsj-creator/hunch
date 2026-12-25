import Foundation
import Testing
@testable import HunchCore

/// Voice conversation mode: reading a chat's messages, spotting finished replies, ending a turn on
/// silence, and spoken commands.
@Suite struct ConversationTests {
    // MARK: Tree helpers

    func text(_ s: String) -> ChatAXNode { ChatAXNode(role: "AXStaticText", value: s) }
    func group(_ kids: ChatAXNode..., classes: [String] = [], id: String = "") -> ChatAXNode {
        ChatAXNode(role: "AXGroup", domID: id, domClasses: classes, children: kids)
    }
    func heading(_ s: String) -> ChatAXNode { ChatAXNode(role: "AXHeading", title: s, children: [text(s)]) }
    func time(_ s: String) -> ChatAXNode {
        group(ChatAXNode(role: "AXGroup", subrole: "AXTimeGroup", children: [text("now")]), text(s))
    }
    func article(_ kids: ChatAXNode...) -> ChatAXNode {
        ChatAXNode(role: "AXGroup", subrole: "AXDocumentArticle", children: kids)
    }

    func mine(_ s: String) -> ChatAXNode {
        article(group(heading("You said: \(s)"), group(text(s)), ChatAXNode(role: "AXButton", title: "Copy"),
                      time("Friday at 9:00 PM")))
    }
    func theirs(_ paragraphs: [ChatAXNode], id: String = "") -> ChatAXNode {
        article(group(heading("Claude responded: …"), group(paragraphs: paragraphs), time("Friday at 9:01 PM"), id: id))
    }
    func group(paragraphs: [ChatAXNode]) -> ChatAXNode { ChatAXNode(role: "AXGroup", children: paragraphs) }

    func window(_ articles: ChatAXNode..., stop: Bool = false) -> ChatAXNode {
        var kids = articles
        kids.append(ChatAXNode(role: "AXTextArea", value: "draft in the box"))
        if stop { kids.append(ChatAXNode(role: "AXButton", title: "Stop")) }
        return ChatAXNode(role: "AXWindow", children: [group(ChatAXNode(role: "AXGroup", children: kids))])
    }

    // MARK: Reading messages

    @Test func sentTimesShownAsTextAreLeftOut() {
        let root = window(theirs([group(text("Here is the plan.")), group(text("4m ago")),
                                  group(text("Saturday, December 19, 2026 at 12:19 AM"))]))
        #expect(ChatTranscript.messages(in: root, sent: []).map(\.text) == ["Here is the plan."])
        #expect(!ChatTranscript.isSentTime("Meet me in 4m"))
        #expect(!ChatTranscript.isSentTime("typing \u{2026} 2026"))
    }

    /// A Discord message as its app draws it: a reply quote (buttons), a heading "Name time" holding the
    /// name, an emoji badge and both times, the text, then reactions and a hover toolbar.
    func discord(_ name: String, _ body: String, time: String = "11:12 AM") -> ChatAXNode {
        article(ChatAXNode(role: "AXButton", title: "Jump To Reply"),
                ChatAXNode(role: "AXButton", title: "Ah, vodka and cream", children: [text("Ah, vodka and cream")]),
                ChatAXNode(role: "AXHeading", title: "\(name) \(time)",
                           children: [ChatAXNode(role: "AXButton", title: name, children: [text(name)]),
                                      text(time), text("Saturday, December 19, 2026 at \(time)")]),
                group(text(body)),
                ChatAXNode(role: "AXCheckBox", subrole: "AXToggle", title: "dog bonk, 1 reaction"),
                text("Add Reaction"),
                ChatAXNode(role: "AXGroup", subrole: "AXApplicationGroup", title: "Message Actions",
                           children: [text(":heart:"), text("Click to react"), text("Reply")]))
    }

    @Test func discordMessagesKnowTheUserByTheirName() {
        let w = window(discord("Sam Lee", "Ohhh that sounds good."),
                       discord("Alex Morgan", "Count me in for Friday.", time: "11:14 AM"),
                       discord("Alex Morgan", "Earlier one from me.", time: "11:15 AM"),
                       discord("Sam Lee", "Great, see you then.", time: "11:16 AM"))
        let m = ChatTranscript.messages(in: w, sent: ["Count me in for Friday."])
        #expect(m.map(\.text) == ["Ohhh that sounds good.", "Count me in for Friday.", "Earlier one from me.",
                                  "Great, see you then."])
        #expect(m.map(\.author) == [.them, .me, .me, .them])
        #expect(ChatTranscript.senderName("Alex Morgan Yesterday at 9:03 PM") == "Alex Morgan")
        #expect(ChatTranscript.senderName("Claude responded:") == nil)
    }

    @Test func readsAuthorsAndTextWithoutChrome() {
        let w = window(mine("hi there"),
                       theirs([group(text("Hello! ")), group(group(text("Bold start")), text(" and the rest."))], id: "msg-123456789-abc"))
        let m = ChatTranscript.messages(in: w)
        #expect(m.count == 2)
        #expect(m[0].author == .me)
        #expect(m[0].text == "hi there")
        #expect(m[1].author == .them)
        #expect(m[1].text == "Hello!\nBold start and the rest.")
        #expect(m[1].id == "msg-123456789-abc")
        #expect(!m[1].text.contains("Friday"))
    }

    @Test func linksStayInTheirSentence() {
        let p = group(text("See "), ChatAXNode(role: "AXLink", children: [text("the docs")]), text(" for more."))
        let m = ChatTranscript.messages(in: window(theirs([p])))
        #expect(m.first?.text == "See the docs for more.")
    }

    @Test func separateElementsGetASpace() {
        let row = group(text("in progress"), group(text("Branch and probe")))
        #expect(ChatTranscript.messages(in: window(theirs([row]))).first?.text == "in progress Branch and probe")
    }

    @Test func codeAndTablesAreSkippedAloud() {
        let code = group(text("let x = 1"), classes: ["code-block__code"])
        let table = ChatAXNode(role: "AXTable", children: [group(text("a")), group(text("b"))])
        let m = ChatTranscript.messages(in: window(theirs([group(text("Try this:")), code, table, group(text("Done"))])))
        #expect(m.first?.text.contains("let x = 1") == true)
        #expect(m.first?.spoken == "Try this:\nCode skipped.\nTable skipped.\nDone.")
    }

    @Test func withoutHeadingsSentTextsAreMine() {
        let a = article(group(text("on my way")))
        let b = article(group(text("great, see you")))
        let m = ChatTranscript.messages(in: window(a, b), sent: ["On my way!"])
        #expect(m.map(\.author) == [.me, .them])
    }

    @Test func stopButtonMeansResponding() {
        #expect(ChatTranscript.isResponding(window(mine("hi"), stop: true)))
        #expect(!ChatTranscript.isResponding(window(mine("hi"))))
    }

    @Test func spokenTextDropsMarkdownAndLinks() {
        #expect(SpokenText.clean("## Title\n- **one** item\nsee https://example.com/x now") == "Title.\none item.\nsee link now.")
    }

    // MARK: Finished replies

    func msg(_ author: ChatAuthor, _ text: String, id: String = "") -> ChatMessage {
        ChatMessage(author: author, text: text, spoken: SpokenText.clean(text), id: id)
    }

    @Test func baselineIsNeverRead() {
        let start = [msg(.me, "hi"), msg(.them, "hello")]
        var w = ReplyWatch(baseline: start)
        #expect(w.observe(start, responding: false, now: 0) == nil)
        #expect(w.observe(start, responding: false, now: 5) == nil)
    }

    @Test func aReplyIsReadOnceItSettles() {
        var w = ReplyWatch(baseline: [msg(.me, "hi")], settle: 1.5)
        let partial = [msg(.me, "hi"), msg(.them, "Hel", id: "r1")]
        let full = [msg(.me, "hi"), msg(.them, "Hello there.", id: "r1")]
        #expect(w.observe(partial, responding: false, now: 0) == nil)
        #expect(w.observe(full, responding: false, now: 1) == nil)
        #expect(w.observe(full, responding: false, now: 2) == nil)
        #expect(w.observe(full, responding: false, now: 2.6)?.map(\.text) == ["Hello there."])
        #expect(w.observe(full, responding: false, now: 5) == nil)
    }

    @Test func whileRespondingItWaitsLonger() {
        var w = ReplyWatch(baseline: [], settle: 1.5, respondingSettle: 6)
        let m = [msg(.me, "hi"), msg(.them, "Thinking about it", id: "r1")]
        #expect(w.observe(m, responding: true, now: 0) == nil)
        #expect(w.observe(m, responding: true, now: 3) == nil)
        #expect(w.observe(m, responding: true, now: 6.5)?.count == 1)
    }

    @Test func wordsAddedLaterAreReadOnTheirOwn() {
        var w = ReplyWatch(baseline: [], settle: 1)
        let first = [msg(.me, "hi"), msg(.them, "Let me look.", id: "r1")]
        _ = w.observe(first, responding: true, now: 0)
        #expect(w.observe(first, responding: true, now: 7)?.first?.spoken == "Let me look.")
        let more = [msg(.me, "hi"), msg(.them, "Let me look.\nFound it.", id: "r1")]
        _ = w.observe(more, responding: false, now: 8)
        #expect(w.observe(more, responding: false, now: 9.5)?.first?.spoken == "Found it.")
    }

    @Test func aReplyWithNoIdThatGrowsIsNotReadAgain() {
        var w = ReplyWatch(baseline: [], settle: 1)
        let first = [msg(.me, "hi"), msg(.them, "Let me look at the settings file.")]
        _ = w.observe(first, responding: true, now: 0)
        #expect(w.observe(first, responding: true, now: 7)?.first?.spoken == "Let me look at the settings file.")
        let more = [msg(.me, "hi"), msg(.them, "Let me look at the settings file.\nFound it.")]
        _ = w.observe(more, responding: false, now: 8)
        #expect(w.observe(more, responding: false, now: 9.5)?.first?.spoken == "Found it.")
    }

    @Test func myOwnMessageEndsTheTail() {
        var w = ReplyWatch(baseline: [], settle: 1)
        let m = [msg(.them, "old"), msg(.me, "new question")]
        _ = w.observe(m, responding: false, now: 0)
        #expect(w.observe(m, responding: false, now: 2) == nil)
    }

    @Test func severalNewMessagesAreReadTogether() {
        var w = ReplyWatch(baseline: [msg(.me, "hi")], settle: 1)
        let m = [msg(.me, "hi"), msg(.them, "One."), msg(.them, "Two.")]
        _ = w.observe(m, responding: false, now: 0)
        #expect(w.observe(m, responding: false, now: 1.2)?.map(\.text) == ["One.", "Two."])
    }

    @Test func anotherChatInTheWindowIsNotRead() {
        let a = [msg(.them, "Are we still on for Saturday morning?"), msg(.me, "Yes, see you at the market")]
        let b = [msg(.me, "Did the parcel arrive?"), msg(.them, "It came this morning, thank you so much")]
        var w = ReplyWatch(baseline: a, settle: 1)
        #expect(!w.isSameChat(b))
        #expect(w.observe(b, responding: false, now: 0) == nil)
        #expect(w.observe(b, responding: false, now: 5) == nil)
        // Back in the first chat, its new reply is read.
        let back = a + [msg(.them, "Great, bring the big bags")]
        #expect(w.observe(back, responding: false, now: 6) == nil)
        #expect(w.observe(back, responding: false, now: 7.5)?.map(\.text) == ["Great, bring the big bags"])
    }

    @Test func aShortTextInBothChatsIsNotTheSameChat() {
        let w = ReplyWatch(baseline: [msg(.me, "Lunch?"), msg(.them, "ok"), msg(.me, "Noon")])
        #expect(!w.isSameChat([msg(.me, "Parcel?"), msg(.them, "ok"), msg(.them, "Tomorrow"), msg(.me, "Thanks")]))
        // Its own chat with one more message is.
        #expect(w.isSameChat([msg(.me, "Lunch?"), msg(.them, "ok"), msg(.me, "Noon"), msg(.them, "Deal")]))
    }

    @Test func anEmptyChatsFirstMessagesAreItsOwnButAFullChatIsNot() {
        let w = ReplyWatch(baseline: [])
        #expect(w.isSameChat([msg(.me, "hi"), msg(.them, "Hello")]))
        #expect(!w.isSameChat((0..<6).map { msg(.them, "message \($0)") }))
    }

    @Test func aRepeatedShortReplyIsReadAgainAfterMyNewMessage() {
        let start = [msg(.me, "Lunch at noon?"), msg(.them, "ok")]
        var w = ReplyWatch(baseline: start, settle: 1)
        let next = start + [msg(.me, "And the tickets?"), msg(.them, "ok")]
        #expect(w.observe(next, responding: false, now: 0) == nil)
        #expect(w.observe(next, responding: false, now: 1.5)?.map(\.text) == ["ok"])
        // Once.
        #expect(w.observe(next, responding: false, now: 3) == nil)
        #expect(w.observe(next, responding: false, now: 6) == nil)
    }

    // MARK: Silence

    /// Feeds `level` every 50 ms from `from` to `to`.
    func run(_ g: inout SilenceGate, _ level: Float, from: Double, to: Double) -> SilenceGate.Verdict {
        var v = SilenceGate.Verdict.listening
        var t = from
        while t <= to + 1e-9 {
            v = g.feed(level: level, at: t)
            if v != .listening { return v }
            t += 0.05
        }
        return v
    }

    @Test func turnEndsAfterSilenceOnceSpoken() {
        var g = SilenceGate(silence: 1.5)
        #expect(run(&g, 0.02, from: 0, to: 0.5) == .listening)
        #expect(run(&g, 0.5, from: 0.55, to: 1.2) == .listening)
        #expect(g.heardSpeech)
        #expect(run(&g, 0.05, from: 1.25, to: 2.6) == .listening)
        #expect(g.feed(level: 0.05, at: 2.8) == .finished)
    }

    @Test func choppySpeechStillCounts() {
        // Levels that dip between words: never 250 ms unbroken, but plenty in total.
        var g = SilenceGate(silence: 1.5)
        _ = run(&g, 0.02, from: 0, to: 0.5)
        var t = 0.55
        for _ in 0..<6 {
            _ = g.feed(level: 0.4, at: t); _ = g.feed(level: 0.4, at: t + 0.05); _ = g.feed(level: 0.1, at: t + 0.1)
            t += 0.15
        }
        #expect(g.heardSpeech)
    }

    @Test func aQuietMicStillHearsSpeech() {
        var g = SilenceGate(silence: 1)
        _ = run(&g, 0.0, from: 0, to: 0.5)
        _ = run(&g, 0.22, from: 0.55, to: 1.2)
        #expect(g.heardSpeech)
    }

    @Test func aNoisyRoomRaisesTheBar() {
        var g = SilenceGate(silence: 1, noSpeechTimeout: 3)
        _ = run(&g, 0.3, from: 0, to: 0.5)
        #expect(g.effectiveThreshold > 0.35)
        #expect(run(&g, 0.32, from: 0.55, to: 6.1) == .nothingSaid)
    }

    @Test func softSpeechFromAFarMicCounts() {
        // Logged on a real Mac: silence peaks 0.01–0.03, speech about 0.1–0.2.
        var g = SilenceGate(silence: 1.5)
        _ = run(&g, 0.02, from: 0, to: 0.5)
        _ = run(&g, 0.12, from: 0.55, to: 1.5)
        #expect(g.heardSpeech)
        #expect(run(&g, 0.02, from: 1.55, to: 3.2) == .finished)
    }

    @Test func murmuringAtTheTimeoutKeepsListening() {
        var g = SilenceGate(silence: 1, noSpeechTimeout: 3)
        _ = run(&g, 0.0, from: 0, to: 0.5)
        // Just under the bar, so it never counts as speech, but it isn't silence either.
        #expect(run(&g, 0.06, from: 0.55, to: 4) == .listening)
        #expect(run(&g, 0.0, from: 4.05, to: 5.2) == .nothingSaid)
    }

    @Test func speechProbabilitiesEndTheTurnAfterAPause() {
        var g = SilenceGate.probabilities(silence: 1)
        // Talking straight away doesn't raise the bar (no room learning on probabilities).
        _ = run(&g, 0.95, from: 0, to: 0.6)
        #expect(g.effectiveThreshold == 0.5)
        #expect(g.heardSpeech)
        // A short breath between words keeps the turn open.
        #expect(run(&g, 0.1, from: 0.65, to: 1.4) == .listening)
        _ = run(&g, 0.9, from: 1.45, to: 2)
        #expect(run(&g, 0.05, from: 2.05, to: 3.1) == .finished)
    }

    @Test func aClickIsNotSpeech() {
        var g = SilenceGate(silence: 1, noSpeechTimeout: 3)
        _ = g.feed(level: 0, at: 0)
        _ = g.feed(level: 0.9, at: 0.6)
        _ = g.feed(level: 0, at: 0.65)
        #expect(!g.heardSpeech)
        #expect(g.peak == 0.9)
        #expect(g.feed(level: 0, at: 2) == .listening)
        #expect(g.feed(level: 0, at: 3.1) == .nothingSaid)
    }

    @Test func talkingAgainResetsTheSilence() {
        var g = SilenceGate(silence: 1)
        _ = run(&g, 0, from: 0, to: 0.5)
        _ = run(&g, 0.5, from: 0.55, to: 0.9)
        _ = run(&g, 0, from: 0.95, to: 1.5)
        _ = run(&g, 0.5, from: 1.55, to: 1.7)
        #expect(g.feed(level: 0, at: 1.8) == .listening)
        #expect(run(&g, 0, from: 1.85, to: 2.9) == .finished)
    }

    // MARK: Summaries

    @Test func readingTimeFollowsTheSpeed() {
        let text = Array(repeating: "word", count: 175).joined(separator: " ")
        #expect(abs(ReadingTime.seconds(text, rate: 0.5) - 60) < 0.01)
        #expect(ReadingTime.seconds(text, rate: 0.7) < 45)
        #expect(ReadingTime.seconds("今天下午三點開會", rate: 0.5) > 0)
    }

    @Test func onlyLongRepliesAreSummarized() {
        var s = ConversationSettings()
        let short = Array(repeating: "word", count: 40).joined(separator: " ")
        let long = Array(repeating: "word", count: 200).joined(separator: " ")
        #expect(!s.wantsSummary(short))
        #expect(s.wantsSummary(long))
        s.summarize = false
        #expect(!s.wantsSummary(long))
        s.summarize = true
        s.summarizeAfterSeconds = 120
        #expect(!s.wantsSummary(long))
    }

    @Test func summarySaysItIsOne() {
        #expect(SpokenSummary.spoken("The tests pass.\nIt needs your OK.", reply: String(repeating: "x", count: 500))
                == "In short: The tests pass. It needs your OK.")
        #expect(SpokenSummary.spoken("In short, it works.", reply: String(repeating: "x", count: 500)) == "In short, it works.")
        #expect(SpokenSummary.spoken("  ", reply: "long reply") == nil)
        #expect(SpokenSummary.spoken("Not shorter than the reply at all.", reply: "Short.") == nil)
    }

    @Test func readItAllOnlyWhenAskedOutright() {
        #expect(ConversationCommand.parse("Read it all.", phase: .answering) == .readAll)
        #expect(ConversationCommand.parse("read the whole thing", phase: .answering) == .readAll)
        #expect(ConversationCommand.parse("Can you read it all to the team tomorrow", phase: .answering) == nil)
        #expect(ConversationCommand.parse("read it all", phase: .confirming) == nil)
    }

    // MARK: Commands

    @Test func onlyStopIsACommandWhileAnswering() {
        #expect(ConversationCommand.parse("Stop.", phase: .answering) == .stop)
        #expect(ConversationCommand.parse("Send it", phase: .answering) == nil)
        #expect(ConversationCommand.parse("stop worrying about it", phase: .answering) == nil)
    }

    @Test func confirmingCommands() {
        #expect(ConversationCommand.parse("Send it.", phase: .confirming) == .send)
        #expect(ConversationCommand.parse("Yes, send it!", phase: .confirming) == .send)
        #expect(ConversationCommand.parse("Never mind.", phase: .confirming) == .cancel)
        #expect(ConversationCommand.parse("Change it to: See you at 5, okay?", phase: .confirming)
                == .change("See you at 5, okay?"))
        #expect(ConversationCommand.parse("Wait", phase: .confirming) == .wait)
        #expect(ConversationCommand.parse("what about tomorrow", phase: .confirming) == nil)
    }

    @Test func everydayYesAndWait() {
        let table: [(String, ConversationCommand.Phase, ConversationCommand?)] = [
            ("Okay.", .confirming, .send),
            ("Yeah.", .confirming, .send),
            ("Sure.", .confirming, .send),
            ("Sent it.", .confirming, .send),
            ("Okay, send it, please.", .confirming, .send),
            ("Yeah, send it.", .autoSendPause, .send),
            ("Wait a minute.", .confirming, .wait),
            ("No, wait!", .confirming, .wait),
            ("Hang on a second.", .autoSendPause, .wait),
            ("Wait, don't send it.", .autoSendPause, .wait),
            ("Scratch that.", .confirming, .cancel),
            ("Okay, cancel.", .confirming, .cancel),
            // Not commands: a message that only starts like one.
            ("Okay so what time works", .confirming, nil),
            ("Sure thing, see you then", .confirming, nil),
            ("Please", .confirming, nil),
        ]
        for (said, phase, expected) in table {
            #expect(ConversationCommand.parse(said, phase: phase) == expected, "\(said)")
        }
    }

    @Test func autoSendPauseHearsWait() {
        #expect(ConversationCommand.parse("Wait!", phase: .autoSendPause) == .wait)
        #expect(ConversationCommand.parse("hold on", phase: .autoSendPause) == .wait)
        #expect(ConversationCommand.parse("send it", phase: .autoSendPause) == .send)
    }

    @Test func autoSendPauseCancelKeepsTheText() {
        // "Cancel" or "no" before the automatic send stops the send; the text is read back.
        #expect(ConversationCommand.parse("Cancel.", phase: .autoSendPause) == .wait)
        #expect(ConversationCommand.parse("No.", phase: .autoSendPause) == .wait)
        #expect(ConversationCommand.parse("Never mind.", phase: .autoSendPause) == .wait)
        // Clearing outright still clears.
        #expect(ConversationCommand.parse("Delete it.", phase: .autoSendPause) == .cancel)
        #expect(ConversationCommand.parse("Start over.", phase: .autoSendPause) == .cancel)
    }

    @Test func stalledMicEndsTheTurn() {
        var g = SilenceGate(silence: 1.5)
        // Audio arriving: not stalled.
        _ = g.feed(level: 0.01, at: 0)
        #expect(g.stalled(at: 1, turnStart: 0) == nil)
        // Speech, then the audio stops (a route change): the words go to Whisper.
        _ = run(&g, 0.2, from: 0.05, to: 1.0)
        #expect(g.stalled(at: 3.5, turnStart: 0) == nil)
        #expect(g.stalled(at: 4.1, turnStart: 0) == .finished)
        // Nothing heard, then nothing fed: nothing said.
        var quiet = SilenceGate(silence: 1.5)
        _ = quiet.feed(level: 0.01, at: 0)
        #expect(quiet.stalled(at: 3.1, turnStart: 0) == .nothingSaid)
        // Never fed at all: counted from the turn's start.
        let never = SilenceGate(silence: 1.5)
        #expect(never.stalled(at: 2, turnStart: 0) == nil)
        #expect(never.stalled(at: 3, turnStart: 0) == .nothingSaid)
    }

    // MARK: Settings

    @Test func settingsDecodeOldFilesAndClamp() throws {
        let s = try JSONDecoder().decode(ConversationSettings.self, from: Data("{}".utf8))
        #expect(s == ConversationSettings())
        var t = ConversationSettings()
        t.silenceSeconds = 20
        #expect(t.silence == ConversationSettings.silenceRange.upperBound)
        t.shortcut = nil
        let back = try JSONDecoder().decode(ConversationSettings.self, from: JSONEncoder().encode(t))
        #expect(back.shortcut == nil)
    }
}
