import Foundation
import Testing
@testable import HunchCore

/// "Start suggesting after: Auto": a one-word minimum at the gate, and a word-start floor raised for
/// the first words of a line (`EarlyLineFloor`), easing back to "Suggestion confidence".
@Suite struct AutoStartTests {
    let app = AppIdentity(bundleID: "com.example.notes", pid: 7, localizedName: "Notes")
    let field = FieldID(pid: 7, elementHash: 1, generation: 1)

    func decode(_ before: String, start: Int, appStart: Int? = nil,
                confidence: SuggestionConfidence = .standard) -> DecodeConfig {
        var s = HunchSettings()
        s.minWordsBeforeSuggesting = start
        s.suggestionConfidence = confidence
        var policy = AppPolicy()
        policy.minWordsBeforeSuggesting = appStart
        let context = TextContext(app: app, field: field, before: before, after: "",
                                  metadata: FieldMetadata(surface: .note), contentSignature: 0)
        return SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: policy, settings: s,
                                             environment: RequestEnvironment()).decode
    }

    @Test func gateWords() {
        #expect(HunchSettings.requiredWords(start: HunchSettings.autoStartWords) == 1)
        #expect(HunchSettings.requiredWords(start: 0) == 0)
        #expect(HunchSettings.requiredWords(start: 3) == 3)
    }

    @Test func newInstallsStartOnAutoPlainDefaultsKeepTwoWords() {
        #expect(HunchSettings.firstLaunch.minWordsBeforeSuggesting == HunchSettings.autoStartWords)
        #expect(HunchSettings().minWordsBeforeSuggesting == 2)
        #expect(HunchSettings().experimentalHeldBackHint == false)
    }

    @Test func floorRisesEarlyAndEasesBack() {
        let auto = HunchSettings.autoStartWords
        #expect(near(decode("Thanks ", start: auto).wordStartMinFirstLogProb, -0.05))
        #expect(near(decode("Thanks for ", start: auto).wordStartMinFirstLogProb, -0.25))
        #expect(near(decode("Thanks for the ", start: auto).wordStartMinFirstLogProb, -0.75))
        #expect(decode("Thanks for the notes ", start: auto).wordStartMinFirstLogProb == -1.5)
        #expect(decode("Thanks for the notes ", start: auto).earlyLineWords == nil)
        #expect(decode("Thanks ", start: auto).earlyLineWords == 1)
    }

    @Test func countsTheCaretLineOnly() {
        let d = decode("A long first line of text here.\nOk ", start: HunchSettings.autoStartWords)
        #expect(near(d.wordStartMinFirstLogProb, -0.05))
    }

    @Test func aNewSentenceOnTheLineStartsOver() {
        let auto = HunchSettings.autoStartWords
        let first = "Thanks for the notes yesterday. "
        #expect(near(decode(first, start: auto).wordStartMinFirstLogProb, -0.05))
        #expect(near(decode(first + "I ", start: auto).wordStartMinFirstLogProb, -0.05))
        #expect(near(decode(first + "I will ", start: auto).wordStartMinFirstLogProb, -0.25))
        #expect(near(decode(first + "I will send ", start: auto).wordStartMinFirstLogProb, -0.75))
        #expect(decode(first + "I will send them ", start: auto).wordStartMinFirstLogProb == -1.5)
        // Only the first word mid-word; words 2 and 3 keep the ordinary floor.
        #expect(near(decode(first + "Ple", start: auto).midWordMinMeanLogProb, -0.35))
        #expect(decode(first + "I wi", start: auto).midWordMinMeanLogProb == -8)
        #expect(decode(first, start: 1).wordStartMinFirstLogProb == -1.5)
    }

    @Test func whatStartsANewSentence() {
        func words(_ s: String) -> Int? { TypedWords.inNewSentence(s, surface: .note) }
        #expect(words("Can you send it") == nil)
        #expect(words("We are done.") == nil)               // no space yet
        #expect(words("We are done! ") == 0)
        #expect(words("He said \"no way.\" Then ") == 1)
        #expect(words("Ask Dr. Morgan about ") == nil)
        #expect(words("Bring snacks, e.g. chips ") == nil)
        #expect(words("Buy 1. eggs 2. milk ") == nil)
        #expect(words("Version 3.5 is out ") == nil)
        #expect(words("Wait... what ") == 1)
        #expect(words("Done. Next one? Yes ") == 1)
        #expect(words("First line. Second.\nThird ") == nil)
        #expect(TypedWords.inNewSentence("let a = b. c", surface: .code) == nil)
    }

    @Test func placeholderWaitsInANewSentenceToo() {
        func early(_ s: String) -> Bool {
            HeldBackFit.inAutoEarlyWords(s, surface: .note, startSetting: HunchSettings.autoStartWords)
        }
        #expect(early("Thanks for the notes yesterday. I will"))
        #expect(!early("Thanks for the notes yesterday. I will send them"))
    }

    @Test func fixedStartKeepsTheSetting() {
        #expect(decode("Thanks ", start: 1).wordStartMinFirstLogProb == -1.5)
        #expect(decode("Thanks ", start: 1).earlyLineWords == nil)
    }

    @Test func appChoiceWins() {
        #expect(near(decode("Thanks ", start: 2, appStart: HunchSettings.autoStartWords).wordStartMinFirstLogProb, -0.05))
        #expect(decode("Thanks ", start: HunchSettings.autoStartWords, appStart: 2).wordStartMinFirstLogProb == -1.5)
    }

    @Test func confidenceOffStaysOff() {
        #expect(decode("Thanks ", start: HunchSettings.autoStartWords, confidence: .off).wordStartMinFirstLogProb == nil)
    }

    @Test func followsAStricterSetting() {
        #expect(near(decode("Thanks ", start: HunchSettings.autoStartWords, confidence: .minus1_0).wordStartMinFirstLogProb, 0.45))
    }

    @Test func earlyLineWordsIsNotSaved() throws {
        var d = DecodeConfig()
        d.earlyLineWords = 2
        let back = try JSONDecoder().decode(DecodeConfig.self, from: JSONEncoder().encode(d))
        #expect(back.earlyLineWords == nil)
    }

    @Test func placeholderColorFollowsTheEffect() {
        var a = AppearanceSettings()
        a.animation = .neon
        #expect(a.signatureColor == StoredColor(hex: 0xFF4FD8))
        #expect(a.signatureColor(onLight: true) == StoredColor(hex: 0xCF0099))
        a.animation = .decode   // "Matrix"
        #expect(a.signatureColor == StoredColor(hex: 0x3DF57A))
        // No final color: Color fade's.
        a.animation = .custom
        a.customRecipe.colorFadeOn = true
        a.customRecipe.colorFadeColor = .green
        #expect(a.signatureColor == StoredColor(red: 0.2, green: 0.95, blue: 0.4))
    }

    @Test func placeholdersVaryAndTrailOff() {
        let texts = HunchSettings.heldBackPlaceholders
        #expect(Set(texts.map(\.count)).count >= 5)
        #expect(texts.allSatisfy { $0.hasSuffix("...") })
    }

    @Test func oldFilesGetTheDefaultLook() throws {
        let s = try JSONDecoder().decode(HeldBackHintLook.self, from: Data(#"{"fadeMs": 1200}"#.utf8))
        #expect(s.fadeMs == 1200)
    }

    @Test func blurFollowsTheShortfall() {
        var look = HeldBackHintLook()
        look.blur = 3
        look.maxBlur = 9
        #expect(look.finalBlur(shortfall: nil) == 3)
        #expect(look.finalBlur(shortfall: 0) == 3)
        #expect(look.finalBlur(shortfall: 1) == 6)
        #expect(look.finalBlur(shortfall: 5) == 9)
        #expect(look.forShortfall(2).blur == 9)
        #expect(HeldBackScore(score: -2, floor: -1.5).shortfall == 0.5)
        #expect(HeldBackScore(score: -1, floor: -1.5).shortfall == 0)
    }

    @Test func midWordFloorRisesEarly() {
        let auto = HunchSettings.autoStartWords
        #expect(near(decode("Than", start: auto).midWordMinMeanLogProb, -0.35))
        #expect(decode("Than", start: auto).earlyLineWords == 1)
        #expect(decode("Thanks fo", start: auto).midWordMinMeanLogProb == -0.5)
        #expect(decode("Thanks for th", start: auto).midWordMinMeanLogProb == -0.5)
        #expect(decode("Thanks for the no", start: auto).midWordMinMeanLogProb == -8)
        #expect(decode("Than", start: 1).midWordMinMeanLogProb == -8)
        // Off still gets the mid-word floors.
        #expect(near(decode("Than", start: auto, confidence: .off).midWordMinMeanLogProb, -0.35))
    }

    @Test func tuningComesFromSettings() {
        var s = HunchSettings()
        s.minWordsBeforeSuggesting = HunchSettings.autoStartWords
        s.earlyLineTuning.raise1 = 1.25
        s.earlyLineTuning.midWord1 = -1.5
        let context = TextContext(app: app, field: field, before: "Thanks ", after: "",
                                  metadata: FieldMetadata(surface: .note), contentSignature: 0)
        let d = SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: AppPolicy(), settings: s,
                                              environment: RequestEnvironment()).decode
        #expect(d.wordStartMinFirstLogProb == -0.25)
        #expect(d.midWordMinMeanLogProb == -1.5)
    }

    @Test func tuningDecodesTolerantly() throws {
        let t = try JSONDecoder().decode(EarlyLineTuning.self, from: Data(#"{"raise1": 1}"#.utf8))
        #expect(t.raise1 == 1 && t.midWord1 == -0.35)
    }

    @Test func placeholderFitsTheRoomOrNothing() {
        let choices = ["hmm...", "still thinking...", "thinking about what comes next..."]
        let width: (String) -> CGFloat = { CGFloat($0.count * 7) }
        #expect(HeldBackFit.pick(choices, room: 1000, width: width, random: { $0 - 1 }) == choices[2])
        #expect(HeldBackFit.pick(choices, room: 150, width: width, random: { $0 - 1 }) == "still thinking...")
        #expect(HeldBackFit.pick(choices, room: 50, width: width, random: { _ in 0 }) == "hmm...")
        #expect(HeldBackFit.pick(choices, room: 30, width: width) == nil)
    }

    @Test func noPlaceholderAfterSentenceEnd() {
        for s in ["Done.", "Done. ", "Really?", "Wow! ", "He said \"hi.\" ", "(see above.) ", "好。", "真的嗎？", "Wait... "] {
            #expect(HeldBackFit.afterSentenceEnd(s), "\(s)")
        }
        for s in ["", " ", "Done. Next", "Hello, ", "I think", "e.g", "\"quote\" "] {
            #expect(!HeldBackFit.afterSentenceEnd(s), "\(s)")
        }
    }

    /// Auto start: no placeholder during a line's first three words; from the fourth on it may show.
    @Test func noPlaceholderInAutoEarlyWords() {
        let auto = HunchSettings.autoStartWords
        for s in ["", "I", "I am", "I am a", "I am a ", "Done.\nOne two three"] {
            #expect(HeldBackFit.inAutoEarlyWords(s, surface: .unknown, startSetting: auto), "\(s)")
        }
        for s in ["I am a te", "I am a test ", "One two three four five"] {
            #expect(!HeldBackFit.inAutoEarlyWords(s, surface: .unknown, startSetting: auto), "\(s)")
        }
        // A fixed start setting keeps the old behavior.
        #expect(!HeldBackFit.inAutoEarlyWords("I am", surface: .unknown, startSetting: 2))
    }

    /// Job 65: typing mid-sentence in a chat box, the blurred placeholder covered the words after the caret.
    @Test func noPlaceholderOverFollowingText() {
        // Mid-line: words after the caret on its line, inline or card.
        for card in [false, true] {
            #expect(HeldBackFit.coversText(after: " the rest of my sentence", caretAtLineEnd: false, card: card))
            #expect(HeldBackFit.coversText(after: "ing here\nnext line", caretAtLineEnd: false, card: card))
            // Not at the line end but nothing read after the caret: unknown, so no placeholder.
            #expect(HeldBackFit.coversText(after: "", caretAtLineEnd: false, card: card))
        }
        // Only spaces left on the line: inline is fine; card is fine too when nothing follows at all.
        #expect(!HeldBackFit.coversText(after: "   ", caretAtLineEnd: false, card: false))
        #expect(!HeldBackFit.coversText(after: "  ", caretAtLineEnd: false, card: true))
        // Line end, inline: text on later lines is untouched.
        #expect(!HeldBackFit.coversText(after: "", caretAtLineEnd: true, card: false))
        #expect(!HeldBackFit.coversText(after: "\nSecond paragraph", caretAtLineEnd: true, card: false))
        // Line end, card (the line below): only when nothing follows in the field.
        #expect(!HeldBackFit.coversText(after: "", caretAtLineEnd: true, card: true))
        #expect(!HeldBackFit.coversText(after: "\n\n", caretAtLineEnd: true, card: true))
        #expect(HeldBackFit.coversText(after: "\nSecond paragraph", caretAtLineEnd: true, card: true))
    }
}

private func near(_ value: Float?, _ expected: Float) -> Bool {
    guard let value else { return false }
    return abs(value - expected) < 0.0001
}

@Test func docsBrailleHintShowsOnceWhenBrailleIsOff() {
    #expect(DocsBrailleHint.shouldShow(enabled: true, dismissed: false, brailleOff: true, alreadyShowing: false))
    #expect(!DocsBrailleHint.shouldShow(enabled: false, dismissed: false, brailleOff: true, alreadyShowing: false))
    #expect(!DocsBrailleHint.shouldShow(enabled: true, dismissed: true, brailleOff: true, alreadyShowing: false))
    #expect(!DocsBrailleHint.shouldShow(enabled: true, dismissed: false, brailleOff: false, alreadyShowing: false))
    #expect(!DocsBrailleHint.shouldShow(enabled: true, dismissed: false, brailleOff: true, alreadyShowing: true))
}
