import Foundation
import Testing
import HunchCore
@testable import HunchHistory

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func service() -> (HistoryService, EncryptedHistoryStore) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("emoji-\(UUID().uuidString).bin")
    let store = EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider())
    return (HistoryService(store: store, saveDelay: .seconds(60)), store)
}

private func type(_ svc: HistoryService, _ f: FieldID, _ text: String, from start: String = "", at t: inout Date) async {
    var typed = start
    for ch in text {
        typed.append(ch)
        t += 1
        await svc.record(.textChanged(field: f, before: typed, appKey: "chat"), at: t)
    }
}

@Suite struct EmojiUsageTests {
    let f = FieldID(pid: 3, elementHash: 4, generation: 1)

    @Test func decaysByHalfLifeAndKeepsCapacity() {
        var u = EmojiUsage()
        u.add(["a", "a"], at: t0)
        #expect(abs((u.snapshot(now: t0)["a"] ?? 0) - 2) < 1e-9)
        #expect(abs((u.snapshot(now: t0 + EmojiUsage.halfLife)["a"] ?? 0) - 1) < 1e-9)
        #expect(u.snapshot(now: t0 + 10 * EmojiUsage.halfLife)["a"] == nil)
        for i in 0..<(EmojiUsage.capacity + 20) { u.add(["k\(i)"], at: t0 + Double(i)) }
        #expect(u.snapshot(now: t0 + 1e5).count == EmojiUsage.capacity)
    }

    @Test func countsTypedEmoji() async {
        let (svc, _) = service()
        var t = t0
        await svc.record(.textChanged(field: f, before: "", appKey: "chat"), at: t)
        await type(svc, f, "lol 😂 ok 👍🏽", at: &t)
        let u = await svc.emojiUsage(now: t)
        #expect(u[EmojiKey.key("😂")] != nil)
        #expect(u[EmojiKey.key("👍")] != nil)
    }

    @Test func pickReplacingAShortcodeCounts() async {
        let (svc, _) = service()
        var t = t0
        await svc.record(.textChanged(field: f, before: "", appKey: "chat"), at: t)
        await type(svc, f, "nice :fi", at: &t)
        t += 1
        await svc.record(.textChanged(field: f, before: "nice 🔥", appKey: "chat"), at: t)
        #expect(await svc.emojiUsage(now: t)[EmojiKey.key("🔥")] != nil)
    }

    @Test func pastesAndAcceptedSuggestionsDontCount() async {
        let (svc, _) = service()
        var t = t0
        await svc.record(.textChanged(field: f, before: "", appKey: "chat"), at: t)
        t += 1
        await svc.record(.textChanged(field: f, before: "a long pasted message with emoji 🎉 in it", appKey: "chat"), at: t)
        #expect(await svc.emojiUsage(now: t).isEmpty)

        let g = FieldID(pid: 3, elementHash: 5, generation: 1)
        await svc.record(.textChanged(field: g, before: "see you", appKey: "chat"), at: t)
        await svc.record(.accepted(field: g, text: " 🙌"), at: t)
        t += 1
        await svc.record(.textChanged(field: g, before: "see you 🙌", appKey: "chat"), at: t)
        #expect(await svc.emojiUsage(now: t).isEmpty)
    }

    @Test func firstReadOfAFieldDoesntCount() async {
        let (svc, _) = service()
        await svc.record(.textChanged(field: f, before: "already here 😀", appKey: "chat"), at: t0)
        #expect(await svc.emojiUsage(now: t0).isEmpty)
    }

    @Test func savedAndWipedWithTheRest() async throws {
        let (svc, store) = service()
        var t = t0
        await svc.record(.textChanged(field: f, before: "", appKey: "chat"), at: t)
        await type(svc, f, "yay 🎉", at: &t)
        await svc.flush()
        let reloaded = HistoryService(store: store, saveDelay: .seconds(60))
        #expect(await reloaded.emojiUsage(now: t)[EmojiKey.key("🎉")] != nil)
        try await reloaded.deleteAll()
        #expect(await reloaded.emojiUsage(now: t).isEmpty)
    }

    @Test func oldFilesWithoutEmojiStillLoad() throws {
        let data = #"{"entries":{}}"#.data(using: .utf8)!
        let m = try JSONDecoder().decode(VocabularyModel.self, from: data)
        #expect(m.emoji.isEmpty)
    }
}

@Suite struct EmojiUsageReviewTests {
    let f = FieldID(pid: 7, elementHash: 8, generation: 1)

    private func service() -> HistoryService {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emoji2-\(UUID().uuidString).bin")
        return HistoryService(store: EncryptedHistoryStore(url: url, keys: InMemoryKeyProvider()), saveDelay: .seconds(60))
    }

    @Test func typedOnceCountsOnce() async {
        let svc = service()
        await svc.record(.textChanged(field: f, before: "ok ", appKey: "chat", after: ""), at: t0)
        await svc.record(.textChanged(field: f, before: "ok 😂", appKey: "chat", after: ""), at: t0 + 1)
        #expect(await svc.emojiUsage(now: t0 + 1)[EmojiKey.key("😂")] == 1)
    }

    @Test func hunchsOwnRetypeDoesntCountAgain() async {
        // "hte 😂" typed, then autocorrect deletes back to "hte" and types "the 😂" again: the emoji
        // came back by Hunch's hand, not the user's (review 5 U6).
        let svc = service()
        await svc.record(.textChanged(field: f, before: "ok hte ", appKey: "chat", after: ""), at: t0)
        await svc.record(.textChanged(field: f, before: "ok hte 😂", appKey: "chat", after: ""), at: t0 + 1)
        await svc.record(.textChanged(field: f, before: "ok ", appKey: "chat", after: "", ownEdit: true), at: t0 + 2)
        await svc.record(.textChanged(field: f, before: "ok the", appKey: "chat", after: "", ownEdit: true), at: t0 + 2)
        await svc.record(.textChanged(field: f, before: "ok the 😂", appKey: "chat", after: "", ownEdit: true),
                         at: t0 + 2)
        await svc.record(.textChanged(field: f, before: "ok the 😂", appKey: "chat", after: ""), at: t0 + 3)
        #expect(abs((await svc.emojiUsage(now: t0 + 3)[EmojiKey.key("😂")] ?? 0) - 1) < 0.01)
        // The user's next emoji still counts.
        await svc.record(.textChanged(field: f, before: "ok the 😂😂", appKey: "chat", after: ""), at: t0 + 4)
        #expect(abs((await svc.emojiUsage(now: t0 + 4)[EmojiKey.key("😂")] ?? 0) - 2) < 0.01)
    }

    @Test func caretMovesDontCount() async {
        let svc = service()
        // The caret steps right over an emoji already in the text: what follows the caret changes.
        await svc.record(.textChanged(field: f, before: "ok ", appKey: "chat", after: "😂 yes"), at: t0)
        await svc.record(.textChanged(field: f, before: "ok 😂", appKey: "chat", after: " yes"), at: t0 + 1)
        // Jumping to the end (Command+Right) over a longer stretch.
        await svc.record(.textChanged(field: f, before: "ok 😂 yes", appKey: "chat", after: ""), at: t0 + 2)
        #expect(await svc.emojiUsage(now: t0 + 2).isEmpty)
    }

    @Test func skinToneAddedInTwoStepsCountsOnce() async {
        let svc = service()
        await svc.record(.textChanged(field: f, before: "ok ", appKey: "chat", after: ""), at: t0)
        await svc.record(.textChanged(field: f, before: "ok 👍", appKey: "chat", after: ""), at: t0 + 1)
        await svc.record(.textChanged(field: f, before: "ok 👍🏽", appKey: "chat", after: ""), at: t0 + 2)
        #expect(abs((await svc.emojiUsage(now: t0 + 2)[EmojiKey.key("👍")] ?? 0) - 1) < 0.001)
    }

    @Test func shrinkingCountsOnlyForAPick() async {
        let svc = service()
        await svc.record(.textChanged(field: f, before: "go 🔥 now", appKey: "chat", after: ""), at: t0)
        // Deleting back over text (the field ends on an emoji again): not typing.
        await svc.record(.textChanged(field: f, before: "go 🔥", appKey: "chat", after: ""), at: t0 + 1)
        #expect(await svc.emojiUsage(now: t0 + 1).isEmpty)
    }

    @Test func oldAcceptDoesntSwallowLaterTyping() async {
        let svc = service()
        await svc.record(.textChanged(field: f, before: "see you", appKey: "chat", after: ""), at: t0)
        await svc.record(.accepted(field: f, text: " 🙌"), at: t0)
        await svc.record(.textChanged(field: f, before: "see you", appKey: "chat", after: ""), at: t0 + 10)
        await svc.record(.textChanged(field: f, before: "see you🙌", appKey: "chat", after: ""), at: t0 + 11)
        #expect(abs((await svc.emojiUsage(now: t0 + 11)[EmojiKey.key("🙌")] ?? 0) - 1) < 0.001)
    }
}
