import Foundation
import Testing
import HunchCore
@testable import HunchEmoji

@Suite struct EmojiUsageRankingTests {
    @Test func keysFoldTonesVariationAndGender() {
        #expect(EmojiKey.key("👍🏽") == EmojiKey.key("👍"))
        #expect(EmojiKey.key("🤦‍♀️") == EmojiKey.key("🤦"))
        #expect(EmojiKey.key("❤️") == EmojiKey.key("❤"))
        #expect(EmojiKey.key("👨‍👩‍👧") != EmojiKey.key("👨"))
    }

    @Test func emojiInTextSkipsDigitsAndTextSymbols() {
        #expect(EmojiKey.keys(in: "ok 2 #1 © lol 😂😂 nice 👍🏻") == [EmojiKey.key("😂"), EmojiKey.key("😂"), EmojiKey.key("👍")])
        #expect(EmojiKey.keys(in: "no emoji here: 3 * 4") == [])
        #expect(EmojiKey.keys(in: "❤️") == [EmojiKey.key("❤")])
    }

    @Test func usedMatchMovesToTheTop() {
        let plain = EmojiSearch.query("heart", limit: 8).map(\.emoji)
        #expect(plain.count >= 3)
        let pick = plain[2]
        let ranked = EmojiSearch.query("heart", limit: 8, usage: [EmojiKey.key(pick): 3]).map(\.emoji)
        #expect(ranked.first == pick)
        // The rest keep their order.
        #expect(Array(ranked.dropFirst()) == plain.filter { $0 != pick }.prefix(ranked.count - 1).map { $0 })
    }

    @Test func usedMatchBeyondTheLimitComesIn() {
        let wide = EmojiSearch.query("smi", limit: 40).map(\.emoji)
        let far = try! #require(wide.dropFirst(10).first)
        let narrow = EmojiSearch.query("smi", limit: 5, usage: [EmojiKey.key(far): 2]).map(\.emoji)
        #expect(narrow.first == far)
    }

    @Test func mostUsedFirstAndFadedUseIgnored() {
        let plain = EmojiSearch.query("heart", limit: 8).map(\.emoji)
        let a = plain[3], b = plain[4]
        let ranked = EmojiSearch.query("heart", limit: 8,
                                       usage: [EmojiKey.key(a): 1, EmojiKey.key(b): 5]).map(\.emoji)
        #expect(Array(ranked.prefix(2)) == [b, a])
        let faded = EmojiSearch.query("heart", limit: 8, usage: [EmojiKey.key(a): 0.2]).map(\.emoji)
        #expect(faded == plain)
    }

    @Test func usageNeverAddsNonMatches() {
        let ranked = EmojiSearch.query("heart", limit: 8, usage: [EmojiKey.key("🔥"): 50]).map(\.emoji)
        #expect(!ranked.contains("🔥"))
    }

    @Test func toneStillApplied() {
        let prefs = EmojiPreferences(skinTone: .medium)
        let ranked = EmojiSearch.query("thumbs", limit: 3, preferences: prefs,
                                       usage: [EmojiKey.key("👍"): 2]).map(\.emoji)
        #expect(ranked.first == "👍🏽")
    }

    @Test func triggerPassesUsage() {
        let plain = try! #require(EmojiTrigger.detect(before: "hi :heart", limit: 8))
        let pick = plain.candidates[3].emoji
        let t = try! #require(EmojiTrigger.detect(before: "hi :heart", limit: 8, usage: [EmojiKey.key(pick): 2]))
        #expect(t.candidates.first?.emoji == pick)
    }
}

@Suite struct EmojiUsageTierTests {
    @Test func looselyMatchedFavoriteStaysBelowTheExactMatch() {
        let plain = EmojiSearch.query("fire", limit: 40).map(\.emoji)
        let first = try! #require(plain.first)
        // Any later, weaker match the user uses a lot doesn't jump the exact one.
        let weak = try! #require(plain.last)
        let ranked = EmojiSearch.query("fire", limit: 40, usage: [EmojiKey.key(weak): 50]).map(\.emoji)
        #expect(ranked.first == first || ranked.first == weak && plain.count < 3)
    }
}
