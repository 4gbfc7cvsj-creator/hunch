import Testing
@testable import HunchCore

/// The user's own chat shorthand swapped into suggestions (`ShorthandSwap`).
@Suite struct ShorthandSwapTests {
    func profile(_ forms: [String: Double], cap: Int = 1, written: [String: String] = [:]) -> ShorthandProfile {
        ShorthandProfile(forms: forms.reduce(into: [:]) { $0[$1.key] = .init(written: written[$1.key] ?? $1.key, uses: $1.value) },
                         cap: cap)
    }

    @Test func swapsAQualifyingPhrase() {
        let r = ShorthandSwap.apply("I'll get it right now", profile: profile(["rn": 5]))
        #expect(r.text == "I'll get it rn")
        #expect(r.swaps == [.init(long: "right now", short: "rn")])
    }

    @Test func emptyProfileChangesNothing() {
        #expect(ShorthandSwap.apply("right now", profile: .empty).text == "right now")
        #expect(ShorthandSwap.apply("right now", profile: profile(["tbh": 5])).text == "right now")
    }

    @Test func capLimitsSwapsLeftToRight() {
        let p = profile(["tbh": 3, "idk": 9, "rn": 4])
        let text = "to be honest I don't know right now"
        #expect(ShorthandSwap.apply(text, profile: p).text == "tbh I don't know right now")
        #expect(ShorthandSwap.apply(text, profile: ShorthandProfile(forms: p.forms, cap: 2)).text == "tbh idk right now")
    }

    @Test func wholeWordsOnly() {
        let p = profile(["r": 5, "u": 5, "ur": 5], cap: 3)
        #expect(ShorthandSwap.apply("aren't you're", profile: p).text == "aren't ur")
        #expect(ShorthandSwap.apply("you-know-who are", profile: p).text == "you-know-who r")
        #expect(ShorthandSwap.apply("youth", profile: p).text == "youth")
        #expect(ShorthandSwap.apply("you’re", profile: p).text == "ur")
    }

    @Test func longestPhraseWins() {
        let p = profile(["ty": 4, "u": 4, "tysm": 4])
        #expect(ShorthandSwap.apply("thank you so much!", profile: p).text == "tysm!")
        let noTysm = profile(["ty": 4, "u": 4])
        #expect(ShorthandSwap.apply("thank you so much!", profile: noTysm).text == "ty so much!")
    }

    @Test func mostUsedShorthandForALongForm() {
        let p = profile(["bc": 3, "cuz": 8])
        #expect(ShorthandSwap.apply("because it rained", profile: p).text == "cuz it rained")
    }

    @Test func usesTheUsersCasing() {
        let p = profile(["idk": 5], written: ["idk": "IDK"])
        #expect(ShorthandSwap.apply("I don't know yet", profile: p).text == "IDK yet")
    }

    @Test func phraseMustBeSpacedPlainly() {
        let p = profile(["rn": 5])
        #expect(ShorthandSwap.apply("right,now", profile: p).text == "right,now")
        #expect(ShorthandSwap.apply("right\nnow", profile: p).text == "right\nnow")
    }

    @Test func wordTheUserIsTypingIsTheirs() {
        // Typed "yo", the suggestion finishes "u": never swapped (it isn't "you" anyway), and a first word
        // that continues the user's word is skipped.
        let p = profile(["r": 5])
        #expect(ShorthandSwap.apply("are you", profile: p, continuesWord: true).text == "are you")
        #expect(ShorthandSwap.apply(" are you", profile: p, continuesWord: true).text == " r you")
    }

    @Test func partialHoldsBackAGrowingPhrase() {
        let p = profile(["rn": 5])
        #expect(ShorthandSwap.apply("I'll get it right", profile: p, partial: true).text == "I'll get it ")
        #expect(ShorthandSwap.apply("I'll get it rig", profile: p, partial: true).text == "I'll get it ")
        #expect(ShorthandSwap.apply("I'll get it right now", profile: p, partial: true).text == "I'll get it ")
        #expect(ShorthandSwap.apply("I'll get it right now ", profile: p, partial: true).text == "I'll get it rn ")
        #expect(ShorthandSwap.apply("I'll get it right away", profile: p, partial: true).text == "I'll get it right away")
    }

    @Test func partialHoldsBackAPhraseALongerOneStartsWith() {
        let p = profile(["ty": 4, "tysm": 4])
        #expect(ShorthandSwap.apply("ok thank you ", profile: p, partial: true).text == "ok ")
        #expect(ShorthandSwap.apply("ok thank you!", profile: p, partial: true).text == "ok ty!")
    }

    @Test func partialSwapsAreTheStartOfTheFinal() {
        let p = profile(["tbh": 5, "rn": 5], cap: 1)
        let final = ShorthandSwap.apply("tbh to be honest right now", profile: p).text
        for end in ["to be honest ", "to be honest right", "to be honest right now "] {
            let partial = ShorthandSwap.apply(end, profile: p, partial: true).text
            #expect(ShorthandSwap.apply(end + "x", profile: p).text.hasPrefix(partial))
        }
        #expect(final == "tbh tbh right now")
    }

    @Test func countsTypedShorthandAndLongForms() {
        let c = ShorthandSwap.count("ok rn idk, thank you tho. Right now you're busy")
        #expect(c.short["rn"] == 1)
        #expect(c.short["idk"] == 1)
        #expect(c.short["tho"] == 1)
        #expect(c.short["ok"] == 1)
        #expect(c.long["right now"] == 1)
        #expect(c.long["thank you"] == 1)
        #expect(c.long["you"] == 1)
        #expect(c.long["you're"] == 1)
        #expect(c.shorthandWords == 4)
    }

    @Test func countSkipsJoinedWords() {
        let c = ShorthandSwap.count("u-turn @rn r/apple")
        #expect(c.short.isEmpty)
    }
}
