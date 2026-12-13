import Foundation
import HunchCore
import Testing
@testable import HunchHistory

private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// How the user writes chat messages (`ChatHabits`), for dictation's chat style.
@Suite struct ChatHabitsTests {
    func habits(_ messages: [String], fromStart: Bool = true, ends: Bool = true, at date: Date = t0) -> ChatHabits {
        var h = ChatHabits()
        for m in messages { h.add(ChatHabits.count(m, fromStart: fromStart, endsMessage: ends), at: date) }
        return h
    }

    @Test func countsSentenceStartsEndsAndExclamations() {
        let c = ChatHabits.count("Sounds good. see you there!", fromStart: true, endsMessage: true)
        #expect(c.capitalStarts == 1 && c.lowerStarts == 1)
        #expect(c.exclaimed == 1 && c.messages == 1)
        #expect(c.periodEnds == 0 && c.bareEnds == 0)
        let d = ChatHabits.count("on my way now.", fromStart: true, endsMessage: true)
        #expect(d.lowerStarts == 1 && d.periodEnds == 1)
        #expect(ChatHabits.count("on my way now", fromStart: true, endsMessage: true).bareEnds == 1)
    }

    @Test func ignoresWhatSaysNothing() {
        // "I", all caps and Chinese say nothing about capitals; an ellipsis isn't a period.
        let c = ChatHabits.count("I think so. OK then. 好的 wait...", fromStart: true, endsMessage: true)
        #expect(c.capitalStarts == 0 && c.lowerStarts == 0 && c.periodEnds == 0)
        // Lowercase "i" does.
        #expect(ChatHabits.count("i think so", fromStart: true, endsMessage: true).lowerStarts == 1)
        // Typing that didn't start the message has no first sentence start; nor typing after a break.
        #expect(ChatHabits.count("Sure thing", fromStart: false, endsMessage: true).capitalStarts == 0)
        #expect(ChatHabits.count("ok\nSure thing", fromStart: true, endsMessage: true).capitalStarts == 0)
        // Short messages say nothing about endings.
        #expect(ChatHabits.count("ok.", fromStart: true, endsMessage: true).periodEnds == 0)
        // Typing that didn't run to the end of the message says nothing about its ending.
        #expect(ChatHabits.count("on my way now.", fromStart: true, endsMessage: false).periodEnds == 0)
    }

    @Test func casualUntilEnoughIsSeen() {
        #expect(ChatHabits().style(now: t0) == .casual)
        #expect(habits(["Sounds good to me.", "On my way now."]).style(now: t0) == .casual)
        let h = habits(Array(repeating: "Sounds good to me.", count: 4))
        #expect(h.style(now: t0) == ChatStyle(capitals: true, periods: true, exclamations: false))
    }

    @Test func followsTheMajority() {
        let h = habits(["Sounds good to me", "On my way now", "see you there then", "Can't wait for it!",
                        "Yes that works", "ok cool thanks"])
        let s = h.style(now: t0)
        #expect(s.capitals && !s.periods && s.exclamations)
    }

    @Test func habitsFade() {
        let h = habits(Array(repeating: "Sounds good to me.", count: 5))
        #expect(h.style(now: t0 + 30 * day).capitals == false)
        // Newer lowercase typing outweighs older capitals.
        var g = h
        for _ in 0..<6 { g.add(ChatHabits.count("sounds good to me", fromStart: true, endsMessage: true), at: t0 + 20 * day) }
        #expect(g.style(now: t0 + 20 * day).capitals == false)
    }

    @Test func fieldStateKnowsWhereTheMessageStartedAndEnded() {
        var st = ShorthandFieldState(latest: "")
        for t in ["S", "Su", "Sur", "Sure"] { _ = st.observe(t, accepted: nil) }
        _ = st.observe("Sure thing, see you then", accepted: " thing, see you then")
        #expect(st.observe("", accepted: nil).sent)
        let a = st.take()
        #expect(a.fromStart && !a.endsTyped)
        for t in ["o", "ok"] { _ = st.observe(t, accepted: nil) }
        let b = st.take()
        #expect(b.text == "ok" && b.fromStart && b.endsTyped)
        var mid = ShorthandFieldState(latest: "draft")
        _ = mid.observe("draft x", accepted: nil)
        #expect(!mid.take().fromStart)
    }

    @Test func anEditInsideTheTextIsNotASend() {
        var st = ShorthandFieldState(latest: "")
        for t in ["I", "I ", "I t", "I te", "I teh", "I teh "] { _ = st.observe(t, accepted: nil) }
        // Hunch's own fix inside the message: the same message, not one that went out.
        #expect(!st.observe("I the ", accepted: nil).sent)
        for t in ["I the w", "I the wa"] { _ = st.observe(t, accepted: nil) }
        // Swapped for other text from the start (sent, and a new one typed): a send.
        #expect(st.observe("ok", accepted: nil).sent)
    }

    @Test func serviceCountsTypedChatsAndSeedsOnce() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ch-\(UUID().uuidString).bin")
        let store = EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider())
        var m = VocabularyModel()
        for i in 0..<5 { m.style.add(text: "Totally agree with that \(i)!", at: t0 + Double(i), appKey: "chat") }
        try? store.save(m)
        let svc = HistoryService(store: store, saveDelay: .seconds(60))
        await svc.seedChatHabitsIfNeeded { $0 == "chat" }
        var s = await svc.chatStyle(now: t0 + 10)
        #expect(s.capitals && s.exclamations && !s.periods)
        await svc.seedChatHabitsIfNeeded { $0 == "chat" }
        #expect(await svc.chatStyle(now: t0 + 10) == s)

        let f = FieldID(pid: 9, elementHash: 2, generation: 1)
        var t = t0 + 10
        await svc.record(.textChanged(field: f, before: "", appKey: "chat", countsShorthand: true), at: t)
        for _ in 0..<5 {
            var typed = ""
            for ch in "see you at the station." {
                typed.append(ch)
                t += 1
                await svc.record(.textChanged(field: f, before: typed, appKey: "chat", countsShorthand: true), at: t)
            }
            t += 1
            await svc.record(.textChanged(field: f, before: "", appKey: "chat", countsShorthand: true), at: t)
        }
        s = await svc.chatStyle(now: t)
        #expect(s.periods)
    }
}
