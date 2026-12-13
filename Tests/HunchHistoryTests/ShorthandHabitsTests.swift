import Foundation
import HunchCore
import Testing
@testable import HunchHistory

private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// The user's chat shorthand habits (`ShorthandHabits`) and how the history service counts them.
@Suite struct ShorthandHabitsTests {
    func habits(_ messages: [String], at date: Date = t0) -> ShorthandHabits {
        var h = ShorthandHabits()
        for m in messages { h.add(ShorthandSwap.count(m), at: date) }
        return h
    }

    @Test func builtInShorthandStartsJustUnderTheBar() {
        #expect(ShorthandHabits().profile(now: t0).forms.isEmpty)
        let starter = ShorthandHabits().rows(now: t0).first { $0.short == "rn" }
        #expect(starter?.typed == 2 && starter?.spelledOut == 2 && starter?.inUse == false)
        // One use of the user's own puts it in use.
        #expect(habits(["busy rn"]).profile(now: t0).forms["rn"]?.uses == 3)
        // Spelling it out more often keeps it out.
        #expect(habits(["busy rn", "right now", "right now"]).profile(now: t0).forms["rn"] == nil)
    }

    @Test func spelledOutMoreOftenDoesNotQualify() {
        let h = habits(["u ok", "u there", "u up", "you ok", "you there", "you up", "are you"])
        #expect(h.profile(now: t0).forms["u"] == nil)
    }

    @Test func habitsFade() {
        let h = habits(["rn"])
        #expect(h.profile(now: t0 + 10 * day).forms["rn"] != nil)
        #expect(h.profile(now: t0 + 31 * day).forms["rn"] == nil)
        // The starting point itself never fades.
        #expect(h.rows(now: t0 + 365 * day).first { $0.short == "rn" }.map { $0.typed >= 2 } == true)
    }

    @Test func keepsTheLastTypedForm() {
        let h = habits(["IDK", "idk", "idk", "Idk"])
        #expect(h.profile(now: t0).forms["idk"]?.written == "Idk")
    }

    @Test func capFollowsHowManyShorthandsAMessageHolds() {
        #expect(habits(Array(repeating: "tbh idk rn", count: 3)).profile(now: t0).cap == 1)
        #expect(habits(Array(repeating: "tbh idk rn", count: 6)).profile(now: t0).cap == 2)
        let mostlyOne = Array(repeating: "idk", count: 8) + ["tbh idk"]
        #expect(habits(mostlyOne).profile(now: t0).cap == 1)
    }

    @Test func olderSentencesAddLess() {
        var h = ShorthandHabits()
        h.add(ShorthandSwap.count("rn"), at: t0)
        h.add(ShorthandSwap.count("rn"), at: t0 - 30 * day)
        #expect(abs(h.short["rn"]! - 1.5) < 0.001)
    }

    @Test func roundTripsThroughTheModel() throws {
        var m = VocabularyModel()
        m.shorthand = habits(["rn", "rn", "rn"])
        m.shorthand.seeded = true
        let back = try JSONDecoder().decode(VocabularyModel.self, from: JSONEncoder().encode(m))
        #expect(back.shorthand == m.shorthand)
        let old = try JSONDecoder().decode(VocabularyModel.self, from: Data(#"{"entries":{}}"#.utf8))
        #expect(old.shorthand.isEmpty)
    }

    // MARK: Field typing

    @Test func fieldKeepsTypedTextOnly() {
        var st = ShorthandFieldState(latest: "")
        for t in ["o", "ok", "ok ", "ok r", "ok rn"] { _ = st.observe(t, accepted: nil) }
        // An accepted suggestion is left out.
        let r = st.observe("ok rn I'll be there right now", accepted: " I'll be there right now")
        #expect(r.rest == "" || r.rest == nil)
        _ = st.observe("ok rn I'll be there right now ", accepted: nil)
        _ = st.observe("ok rn I'll be there right now t", accepted: nil)
        let sent = st.observe("", accepted: nil)
        #expect(sent.sent)
        #expect(st.take().text == "ok rn\n t")
    }

    @Test func backspaceRemovesTyping() {
        var st = ShorthandFieldState(latest: "")
        for t in ["r", "rn", "r", "ri"] { _ = st.observe(t, accepted: nil) }
        #expect(st.take().text == "ri")
    }

    @Test func serviceCountsTypedChatShorthandNotAccepted() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sh-\(UUID().uuidString).bin")
        let svc = HistoryService(store: EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider()), saveDelay: .seconds(60))
        let f = FieldID(pid: 9, elementHash: 2, generation: 1)
        var t = t0
        func type(_ msg: String, counts: Bool = true) async {
            var s = ""
            for ch in msg {
                s.append(ch)
                t += 1
                await svc.record(.textChanged(field: f, before: s, appKey: "chat", countsShorthand: counts), at: t)
            }
            t += 1
            await svc.record(.textChanged(field: f, before: "", appKey: "chat", countsShorthand: counts), at: t)
        }
        await svc.record(.textChanged(field: f, before: "", appKey: "chat", countsShorthand: true), at: t)
        for _ in 0..<3 { await type("busy rn") }
        #expect(await svc.shorthandProfile(now: t).forms["rn"] != nil)
        // Accepted text never counts: three accepted "right now"s leave the habit alone.
        for _ in 0..<4 {
            t += 1
            await svc.record(.accepted(field: f, text: "right now"), at: t)
            await svc.record(.textChanged(field: f, before: "right now", appKey: "chat", countsShorthand: true), at: t)
            await svc.record(.textChanged(field: f, before: "", appKey: "chat", countsShorthand: true), at: t + 1)
        }
        #expect(await svc.shorthandProfile(now: t).forms["rn"] != nil)
        // Typing where shorthand isn't allowed doesn't count.
        for _ in 0..<5 { await type("right now", counts: false) }
        #expect(await svc.shorthandProfile(now: t).forms["rn"] != nil)
    }

    @Test func seedsFromSavedChatSentencesOnce() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sh-\(UUID().uuidString).bin")
        let store = EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider())
        var m = VocabularyModel()
        for i in 0..<3 { m.style.add(text: "I'm so tired rn honestly lol \(i).", at: t0 + Double(i), appKey: "chat") }
        m.style.add(text: "I will review it right now, thanks.", at: t0, appKey: "mail")
        try? store.save(m)
        let svc = HistoryService(store: store, saveDelay: .seconds(60))
        await svc.seedShorthandIfNeeded(isShorthandPlace: { $0 == "chat" })
        #expect(await svc.shorthandProfile(now: t0 + 10).forms["rn"] != nil)
        await svc.seedShorthandIfNeeded(isShorthandPlace: { $0 == "chat" })
        let uses = await svc.shorthandProfile(now: t0 + 10).forms["rn"]?.uses ?? 0
        #expect(uses < 5.01)
    }

    // MARK: The user's own shorthand

    @Test func addedShorthandStartsAtTheBarThenFades() {
        var h = ShorthandHabits()
        #expect(h.addCustom(short: "Lmaoo", long: "That's hilarious!", now: t0) == "lmaoo")
        #expect(h.custom["lmaoo"] == ["that's hilarious"])
        let p = h.profile(now: t0)
        #expect(p.forms["lmaoo"]?.uses == 3)
        #expect(p.forms["lmaoo"]?.written == "Lmaoo")
        #expect(p.forms["lmaoo"]?.longs == ["that's hilarious"])
        #expect(h.long["that's hilarious"] == 3)
        #expect(h.mine == ["lmaoo"])
        #expect(h.profile(now: t0 + 10 * day).forms["lmaoo"] == nil)
        // Typing it keeps it going, and it counts like the table's.
        h.add(ShorthandSwap.count("lmaoo ok", extra: h.custom), at: t0 + day)
        #expect(h.profile(now: t0 + day).forms["lmaoo"] != nil)
    }

    @Test func addedShorthandSwapsIntoSuggestions() {
        var h = ShorthandHabits()
        h.addCustom(short: "ofc", long: "naturally", now: t0)
        let r = ShorthandSwap.apply("naturally, I'll be there", profile: h.profile(now: t0))
        #expect(r.text == "ofc, I'll be there")
        // A built-in shorthand keeps its own meaning too.
        #expect(ShorthandSwap.apply("of course", profile: h.profile(now: t0)).text == "ofc")
    }

    @Test func invalidPairsAreRefused() {
        var h = ShorthandHabits()
        #expect(h.addCustom(short: "r n", long: "right now", now: t0) == nil)
        #expect(h.addCustom(short: "rn", long: "", now: t0) == nil)
        #expect(h.addCustom(short: "rn", long: "one two three four five six seven", now: t0) == nil)
        #expect(h.addCustom(short: "rn", long: "rn", now: t0) == nil)
        #expect(h.isEmpty)
    }

    @Test func makeMineScalesSpelledOutToTheBar() {
        var h = habits(["rn", "right now", "right now", "right now", "right now", "right now", "right now"])
        #expect(h.profile(now: t0).forms["rn"] == nil)
        h.makeMine("rn", now: t0)
        let row = h.rows(now: t0).first { $0.short == "rn" }
        #expect(row?.typed == 3 && row?.spelledOut == 3)
        #expect(h.profile(now: t0).forms["rn"] != nil)
        #expect(h.mine.contains("rn"))
    }

    @Test func neverUseResetAndRemove() {
        var h = habits(["rn", "rn", "rn"])
        h.setBlocked("rn", true)
        #expect(h.profile(now: t0).forms["rn"] == nil)
        #expect(h.rows(now: t0).first { $0.short == "rn" }?.blocked == true)
        h.setBlocked("rn", false)
        #expect(h.profile(now: t0).forms["rn"] != nil)
        h.resetCounts("rn")
        #expect(h.profile(now: t0).forms["rn"] == nil)
        h.addCustom(short: "xo", long: "hugs and kisses", now: t0)
        h.addCustom(short: "zzz", long: "going to sleep", now: t0)
        h.removeCustom("zzz")
        #expect(h.rows(now: t0).map(\.short).contains("zzz") == false)
        h.removeCustom("xo")
        #expect(h.mine.isEmpty)
    }

    @Test func rowsListTypedAddedAndBlocked() {
        var h = habits(["rn", "rn", "rn", "rn", "tbh", "to be honest", "to be honest"])
        h.addCustom(short: "gl", long: "good luck", now: t0)
        let rows = h.rows(now: t0)
        #expect(rows.first?.short == "rn")
        #expect(rows.first { $0.short == "rn" }?.inUse == true)
        #expect(rows.first { $0.short == "tbh" }?.inUse == false)
        #expect(rows.first { $0.short == "gl" }?.mine == true)
        #expect(rows.first { $0.short == "gl" }?.customLongs == ["good luck"])
    }

    @Test func customDataSurvivesSaving() throws {
        var m = VocabularyModel()
        m.shorthand.addCustom(short: "gl", long: "good luck", now: t0)
        m.shorthand.setBlocked("rn", true)
        let back = try JSONDecoder().decode(VocabularyModel.self, from: JSONEncoder().encode(m))
        #expect(back.shorthand == m.shorthand)
        // The first build's saved counts (no custom keys) still read.
        let first = #"{"entries":{},"shorthand":{"short":{"rn":2},"written":{},"long":{},"messages":1,"multiMessages":0,"seeded":true}}"#
        #expect(try JSONDecoder().decode(VocabularyModel.self, from: Data(first.utf8)).shorthand.short["rn"] == 2)
    }
}
