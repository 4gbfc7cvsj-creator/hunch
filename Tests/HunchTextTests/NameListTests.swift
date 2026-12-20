import Foundation
import Testing
@testable import HunchText

/// Names and places (`NameList`) on every autocorrect path: never changed into another word, and
/// capitalized only with Auto-capitalization on.
struct NameListTests {
    @Test func listHoldsNamesButNoEverydayOrShortWords() {
        for w in ["skylar", "Nashville", "taipei", "kaohsiung", "brooklyn", "priya", "jihoon", "skylar's", "skylar’s"] {
            #expect(NameList.contains(w), "\(w)")
        }
        for w in ["will", "grace", "hazel", "chase", "mark", "nice", "kai", "wei", "the", "monday"] {
            #expect(!NameList.contains(w) && !NameList.isAmbiguous(w), "\(w)")
        }
        // One slip from a common word: ambiguous, not protected.
        for w in ["clint", "paris", "brian", "seattle", "ting"] {
            #expect(NameList.isAmbiguous(w) && !NameList.contains(w), "\(w)")
        }
    }

    @Test func capitalFixCapitalizesListedNames() {
        func cap(_ t: String) -> String? { CapitalFix.fix(token: t, before: "i saw ", trailing: " ", isWord: { _ in true }) }
        #expect(cap("skylar") == "Skylar")
        #expect(cap("nashville") == "Nashville")
        #expect(cap("Skylar") == nil)
        #expect(cap("SKYLAR") == nil)
        #expect(cap("will") == nil)
        #expect(cap("hazel") == nil)
    }

    @Test func wordFixerNeverChangesANameIntoAnotherWord() {
        let fix = CorrectionProposal(misspelled: "skylar", replacement: "skyler", deleteCount: 7, trailing: " ")
        #expect(CorrectionFinder.keepingNames(.fix(fix)) == nil)
        let capital = CorrectionProposal(misspelled: "skylar", replacement: "Skylar", deleteCount: 7, trailing: " ")
        #expect(CorrectionFinder.keepingNames(.fix(capital)) == .fix(capital))
        // Over several words: the name must still be there.
        let span = CorrectionProposal(misspelled: "skylar caled", replacement: "skylar called", deleteCount: 13, trailing: " ")
        #expect(CorrectionFinder.keepingNames(.fix(span)) == .fix(span))
        let typo = AmbiguousTypo(misspelled: "nashville", candidates: ["Nashville", "nachos"], fallback: "nachos",
                                 deleteCount: 10, trailing: " ", preferred: "nachos")
        guard case .ambiguous(let kept)? = CorrectionFinder.keepingNames(.ambiguous(typo)) else {
            Issue.record("expected an ambiguous finding"); return
        }
        #expect(kept.candidates == ["Nashville"])
        #expect(kept.fallback == nil && kept.preferred == nil)
        // Other words are untouched.
        let teh = CorrectionProposal(misspelled: "teh", replacement: "the", deleteCount: 4, trailing: " ")
        #expect(CorrectionFinder.keepingNames(.fix(teh)) == .fix(teh))
    }

    private func reread(_ typed: String, _ revised: String, capitals: Bool = false) -> String {
        var o = RewriteOptions()
        o.fixesCapitals = capitals
        o.fixesPunctuation = false
        let target = RewriteTarget.find(before: typed, finished: true)!
        return FieldRewrite.apply(FieldRewrite.edits(target: target, revised: revised, options: o, locked: []).edits, to: typed)
    }

    @Test func strongRereadNeverChangesANameIntoAnotherWord() {
        #expect(reread("see you monday then", "see you sunday then") == "see you monday then")
        #expect(reread("flying to nashville next week", "flying to nashvile next week") == "flying to nashville next week")
        #expect(reread("skylar called me twice", "skyler called me twice") == "skylar called me twice")
        #expect(reread("we live in brooklyn now", "we live in brook lyn now") == "we live in brooklyn now")
        // Its capital (also with Fix punctuation off), and fixes around it, still go in.
        // (An all-lowercase field keeps its style; capitals come from `CapitalFix` there.)
        #expect(reread("I think skylar caled me twice", "I think Skylar called me twice", capitals: true)
            == "I think Skylar called me twice")
        #expect(reread("skylar caled me twice", "skylar called me twice") == "skylar called me twice")
    }
}

/// A capital-only change in the reread is a capital change, not punctuation: it needs Fix capitals only.
/// An added sentence-end mark is still refused.
struct RewriteCapitalOnlyTests {
    private func edits(_ typed: String, _ revised: String, capitals: Bool, punctuation: Bool) -> FieldRewrite.Result {
        var o = RewriteOptions()
        o.fixesCapitals = capitals
        o.fixesPunctuation = punctuation
        return FieldRewrite.edits(target: RewriteTarget.find(before: typed, finished: true)!, revised: revised,
                                  options: o, locked: [])
    }

    @Test func capitalOnlyNeedsCapitalsNotPunctuation() {
        let on = edits("I think skylar called", "I think Skylar called", capitals: true, punctuation: false)
        #expect(on.edits.map(\.replacement) == ["Skylar"])
        #expect(on.edits.map(\.kind) == [.capital])
        let off = edits("I think skylar called", "I think Skylar called", capitals: false, punctuation: true)
        #expect(off.edits.isEmpty)
    }

    @Test func addedSentenceEndStaysRefused() {
        for punctuation in [true, false] {
            let r = edits("see you then, Alex and Sam", "see you then, Alex. and Sam", capitals: true, punctuation: punctuation)
            #expect(r.edits.isEmpty)
        }
    }
}

/// Ambiguous names ("clint" ← client) go to the model; words capitalized mid-sentence are names (rule A),
/// or, when not a word as typed, may only become another capitalized word (rule B).
struct AmbiguousAndManualNameTests {
    private let spell = FakeSpell(["i", "work", "for", "the", "client", "talked", "to", "today", "see", "you", "in",
                                   "deeper", "said", "clint", "flying", "pairs", "now", "my"])
    private func finder(caps: Bool = true) -> CorrectionFinder {
        var f = CorrectionFinder(spellChecker: spell, suggester: NoSuggestions(), languages: ["en"], knownWords: [],
                                 guesser: StubGuesser([:], default: ("en", 0.9)))
        f.fixesCapitals = caps
        return f
    }

    @Test func manualCapitalShape() {
        #expect(ManualCapital.isName("Clint", before: "I talked to "))
        #expect(ManualCapital.isName("McKinsey,", before: "we hired "))
        #expect(ManualCapital.isName("\"Clint\"", before: "he said "))
        #expect(!ManualCapital.isName("Clint", before: "Done. "))
        #expect(!ManualCapital.isName("Clint", before: ""))
        #expect(!ManualCapital.isName("THe", before: "I saw "))
        #expect(!ManualCapital.isName("NASA", before: "I saw "))
        #expect(!ManualCapital.isName("I'm", before: "so "))
        #expect(!ManualCapital.isName("clint", before: "I talked to "))
    }

    @Test func ambiguousNameGoesToTheModel() {
        for caps in [true, false] {
            guard case .ambiguous(let typo)? = finder(caps: caps).finding(before: "I work for the clint ", deferAmbiguous: true) else {
                Issue.record("expected the model to choose"); continue
            }
            #expect(typo.candidates.contains("client"))
            #expect(typo.candidates.contains("Clint") == caps)
            #expect(typo.fallback == nil && typo.preferred == nil)
            #expect(typo.margin >= CorrectionFinder.strictMargin)
        }
        // Never an instant fix, nor without the model.
        #expect(finder().finding(before: "I work for the clint ", deferAmbiguous: false) == nil)
        var light = finder()
        light.modelFree = true
        #expect(light.finding(before: "I work for the clint ", deferAmbiguous: true) == nil)
    }

    /// Without the model (Light, the Tab path) an ambiguous name stays as typed, even at a sentence start
    /// (review 5: the capital-only carve-out was taken back as a behavior change). With the model, the name with
    /// its capital is among the candidates.
    @Test func ambiguousNameStaysAsTypedWithoutTheModel() {
        var light = finder()
        light.modelFree = true
        #expect(light.finding(before: "Done. clint ", deferAmbiguous: true) == nil)
        #expect(finder().finding(before: "Done. clint ", deferAmbiguous: false) == nil)
        guard case .ambiguous(let typo)? = finder().finding(before: "Done. clint ", deferAmbiguous: true) else {
            Issue.record("expected the model to choose"); return
        }
        #expect(typo.candidates.contains("Clint") && typo.candidates.contains("client"))
        #expect(light.finding(before: "I work for the clint ", deferAmbiguous: true) == nil)
    }

    @Test func ruleACapitalizedRealWordStays() {
        #expect(finder().finding(before: "I talked to Clint ", deferAmbiguous: true) == nil)
        #expect(finder(caps: false).finding(before: "I talked to Clint ", deferAmbiguous: true) == nil)
        // Over several words: kept exactly.
        let span = CorrectionFinding.fix(CorrectionProposal(misspelled: "Clint todya", replacement: "client today",
                                                            deleteCount: 12, trailing: " "))
        #expect(finder().keepingManualNames(span, before: "I talked to Clint todya ") == nil)
    }

    @Test func ruleBCapitalizedNonWordOnlyBecomesACapitalizedWord() {
        let typo = AmbiguousTypo(misspelled: "Deember", candidates: ["December", "Deeper", "Client"], fallback: "Deeper",
                                 deleteCount: 8, trailing: " ", preferred: "Deeper")
        guard case .ambiguous(let kept)? = finder().keepingManualNames(.ambiguous(typo), before: "see you in Deember ") else {
            Issue.record("expected the model to choose"); return
        }
        #expect(kept.candidates == ["December"])
        #expect(kept.fallback == nil && kept.preferred == nil)
        #expect(kept.margin >= CorrectionFinder.strictMargin)
        // Never at once: a sure fix becomes the model's choice. Never an ordinary word.
        let now = CorrectionFinding.fix(CorrectionProposal(misspelled: "Deember", replacement: "December", deleteCount: 8, trailing: " "))
        if case .ambiguous(let t)? = finder().keepingManualNames(now, before: "see you in Deember ") {
            #expect(t.candidates == ["December"] && t.fallback == nil && t.margin == TypoChoice.defaultMargin)
        } else { Issue.record("expected the model to choose") }
        // The pronoun run into a word, and May, count as capitalized words.
        let pronoun = AmbiguousTypo(misspelled: "Ibshould", candidates: ["I should", "Isolde"], fallback: nil, deleteCount: 9, trailing: " ")
        if case .ambiguous(let p)? = finder().keepingManualNames(.ambiguous(pronoun), before: "so then Ibshould ") {
            #expect(p.candidates.first == "I should")
        } else { Issue.record("expected the pronoun fix to stay a choice") }
        let mya = AmbiguousTypo(misspelled: "Mya", candidates: ["May", "My"], fallback: nil, deleteCount: 4, trailing: " ")
        if case .ambiguous(let m)? = finder().keepingManualNames(.ambiguous(mya), before: "see you in Mya ") {
            #expect(m.candidates == ["May"])
        } else { Issue.record("expected May to stay a choice") }
        let clnt = AmbiguousTypo(misspelled: "Clnt", candidates: ["Client"], fallback: nil, deleteCount: 5, trailing: " ")
        #expect(finder().keepingManualNames(.ambiguous(clnt), before: "the Clnt ") == nil)
    }

    private func reread(_ typed: String, _ revised: String) -> String {
        var o = RewriteOptions()
        o.isKnownWord = { w in ["I", "work", "for", "the", "client", "talked", "to", "today", "see", "you", "in",
                                "December", "said", "Clint", "now", "Seattle", "settle"].contains(w) }
        let target = RewriteTarget.find(before: typed, finished: true)!
        return FieldRewrite.apply(FieldRewrite.edits(target: target, revised: revised, options: o, locked: []).edits, to: typed)
    }

    @Test func strongRereadFollowsTheSameRules() {
        // Ambiguous name: the model's real word one slip away goes in.
        #expect(reread("I work for the clint now", "I work for the client now") == "I work for the client now")
        // Rule A: a capitalized real word stays, also with capitals changed only.
        #expect(reread("I talked to Clint today", "I talked to client today") == "I talked to Clint today")
        #expect(reread("I talked to Clint today", "I talked to clint today") == "I talked to Clint today")
        // Rule B: a capitalized non-word may become a capitalized word only.
        #expect(reread("see you in Deember now", "see you in December now") == "see you in December now")
        #expect(reread("I work for the Clnt now", "I work for the client now") == "I work for the Clnt now")
        #expect(reread("I talked to Clint today", "I talked to CLINT today") == "I talked to Clint today")
        #expect(reread("so then Ibshould see you", "so then I should see you") == "so then I should see you")
    }
}

private struct NoSuggestions: CorrectionSuggesting {
    func correction(for word: String, context: String, languages: [String]) -> String? { nil }
}

/// Fixes over several words: a changed ambiguous name or rule-B word goes to the model, strictly.
struct MultiWordNameFixTests {
    private let finder: CorrectionFinder = {
        var f = CorrectionFinder(spellChecker: FakeSpell(["your", "take", "numbers", "to"]), suggester: NoSuggestionsAgain(),
                                 languages: ["en"], knownWords: [], guesser: StubGuesser([:], default: ("en", 0.9)))
        f.fixesCapitals = true
        return f
    }()

    @Test func ambiguousNameInsideASpanGoesToTheModel() {
        let fix = CorrectionFinding.fix(CorrectionProposal(misspelled: "taek your tim", replacement: "take your time",
                                                           deleteCount: 14, trailing: " "))
        guard case .ambiguous(let t)? = finder.ambiguousName(fix, before: "no worries, taek your tim ", deferAmbiguous: true) else {
            Issue.record("expected the model to choose"); return
        }
        #expect(t.candidates == ["take your time"] && t.fallback == nil && t.margin >= CorrectionFinder.strictMargin)
        #expect(finder.ambiguousName(fix, before: "no worries, taek your tim ", deferAmbiguous: false) == nil)
    }

    @Test func ruleBWordInsideASpanGoesToTheModel() {
        let fix = CorrectionFinding.fix(CorrectionProposal(misspelled: "fo Thursday'x", replacement: "to Thursday's",
                                                           deleteCount: 14, trailing: " "))
        guard case .ambiguous(let t)? = finder.keepingManualNames(fix, before: "the numbers fo Thursday'x ") else {
            Issue.record("expected the model to choose"); return
        }
        #expect(t.candidates == ["to Thursday's"] && t.fallback == nil && t.margin == TypoChoice.defaultMargin)
    }
}

private struct NoSuggestionsAgain: CorrectionSuggesting {
    func correction(for word: String, context: String, languages: [String]) -> String? { nil }
}
