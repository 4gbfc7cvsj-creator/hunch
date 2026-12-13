import Foundation
import Testing
@testable import HunchText

/// Stage 3 of fast-typing autocorrect: more kinds of slips reach the model as candidates.
private struct TableSuggester: CorrectionSuggesting {
    var table: [String: CorrectionOptions] = [
        "deember": CorrectionOptions(confident: nil, guesses: ["december"]),
        "i'l": CorrectionOptions(confident: "i'll", guesses: ["i'll"]),
        "autocrereect": CorrectionOptions(confident: nil, guesses: []),
        "thebcat": CorrectionOptions(confident: nil, guesses: []),
        "ofc": CorrectionOptions(confident: "of", guesses: ["of"]),
        "thks": CorrectionOptions(confident: "thanks", guesses: ["thanks"]),
        // What the system checker makes of clear shorthand (macOS, 2026-12-12).
        "ngl": CorrectionOptions(confident: nil, guesses: ["nil"]),
        "rn": CorrectionOptions(confident: nil, guesses: ["run", "ran"]),
        "srry": CorrectionOptions(confident: "sorry", guesses: ["sorry", "spry"]),
        "bcs": CorrectionOptions(confident: "bus", guesses: ["bus"]),
        "idrc": CorrectionOptions(confident: "idc", guesses: ["idc", "iirc"]),
    ].merging(manglings.map { ($0.0, CorrectionOptions(confident: $0.1, guesses: [$0.1])) }) { a, _ in a }
    func correction(for word: String, context: String, languages: [String]) -> String? {
        table[word]?.confident ?? table[word]?.guesses.first
    }
    func options(for word: String, context: String, languages: [String]) -> CorrectionOptions {
        table[word] ?? CorrectionOptions(confident: nil, guesses: [])
    }
}

/// Clear shorthand and the word the system checker fixes it to (macOS, 2026-12-12).
private let manglings: [(String, String)] = [
    ("hmu", "hmm"), ("tbr", "tar"), ("bby", "baby"), ("ong", "one"), ("pov", "pop"), ("sus", "sis"),
    ("smol", "smog"), ("dms", "dis"), ("ftw", "few"), ("hyd", "had"), ("mfw", "mow"), ("nps", "ops"),
    ("tbf", "tbs"), ("ykw", "yew"), ("whatev", "what"), ("highkey", "highly"), ("gnight", "night"),
    ("deffo", "defy"), ("bbg", "big"), ("cyl", "cal"), ("ggs", "gas"), ("hafta", "hasta"), ("iktr", "intro"),
    ("ikyk", "icky"), ("ilyt", "islet"), ("kthx", "kith"), ("lysm", "lyse"), ("ntm", "nam"), ("smn", "son"),
    ("wsg", "wag"), ("afaict", "affect"), ("ttyt", "tty"), ("ofc", "of"),
]

private let spell = FakeSpell(manglings.map(\.1) + ["nil", "run", "ran", "sorry", "spry", "bus", "because"] + [
    // everyday
    "the", "they", "when", "switch", "with", "work", "for", "an", "so", "is", "it", "be", "off", "i", "i'll", "cat",
    "from", "form", "see", "you", "if", "of", "stage", "thanks", "sorry", "run", "ran", "hmm", "hum",
    // common, not everyday
    "thee", "thy", "december", "autocorrect", "fits", "nil", "spry", "tar",
    // accepted by the checker, not common
    "wrk", "wth", "na", "iff", "mp",
])
private let everyday: Set<String> = ["the", "they", "when", "switch", "with", "work", "for", "an", "so", "is", "it",
                                     "be", "off", "i", "i'll", "cat", "from", "form", "see", "you", "if", "of",
                                     "thanks", "sorry", "run", "ran", "hmm"]
private let common = everyday.union(["thee", "thy", "december", "autocorrect", "fits", "stage", "nil", "spry", "tar", "hum"])

private func finder(realWords: Bool = true) -> CorrectionFinder {
    let isEveryday: (@Sendable (String) -> Bool)? = realWords ? { @Sendable w in everyday.contains(w) } : nil
    return CorrectionFinder(spellChecker: spell, suggester: TableSuggester(), languages: ["en"], knownWords: [],
                            guesser: StubGuesser([:], default: ("en", 0.9)), isCommonWord: { common.contains($0) },
                            isEverydayWord: isEveryday)
}

private func ambiguous(_ before: String, _ f: CorrectionFinder = finder()) -> AmbiguousTypo? {
    if case .ambiguous(let typo)? = f.finding(before: before, deferAmbiguous: true) { return typo }
    return nil
}

struct RealWordSlipTests {
    @Test func uncommonDictionaryWordIsAskedWithAStrictMargin() throws {
        let typo = try #require(ambiguous("lots of wrk "))
        #expect(typo.candidates.contains("work"))
        #expect(typo.margin == CorrectionFinder.strictMargin)
        #expect(typo.fallback == nil)
        #expect(try #require(ambiguous("na ")).candidates.contains("an"))
    }

    @Test func commonRealWordGetsOnlyEverydayCandidatesAndTheStrictestMargin() throws {
        let typo = try #require(ambiguous("go to thee "))
        #expect(typo.candidates.contains("the"))
        #expect(typo.candidates.allSatisfy { everyday.contains($0) })
        #expect(typo.margin == CorrectionFinder.realWordMargin)
    }

    @Test func everydayWordsAreNeverQuestioned() {
        #expect(finder().finding(before: "taken form ", deferAmbiguous: true) == nil)
        #expect(finder().finding(before: "the cat ", deferAmbiguous: true) == nil)
    }

    @Test func offWithoutEverydayListOrOutsideFixAutomatically() {
        #expect(finder(realWords: false).finding(before: "lots of wrk ", deferAmbiguous: true) == nil)
        #expect(finder().finding(before: "lots of wrk ", deferAmbiguous: false) == nil)
    }

    @Test func formsOfTheSameWordAndLongerWordsWithAnExtraLetterAreNotSlips() {
        // Stage 5: the real-word path broke "fully", "starter", "totals", "slide".
        #expect(!CorrectionFinder.plausibleRealWordSlip(typed: "fully", meant: "full"))
        #expect(!CorrectionFinder.plausibleRealWordSlip(typed: "starter", meant: "started"))
        #expect(!CorrectionFinder.plausibleRealWordSlip(typed: "totals", meant: "total"))
        #expect(!CorrectionFinder.plausibleRealWordSlip(typed: "slide", meant: "side"))
        // Still slips: "thee", "wee", "tim", "writ", "clint", "greta".
        for (typed, meant) in [("thee", "the"), ("wee", "we"), ("tim", "time"), ("writ", "write"), ("clint", "client"),
                               ("greta", "great"), ("wrk", "work")] {
            #expect(CorrectionFinder.plausibleRealWordSlip(typed: typed, meant: meant), "\(typed) → \(meant)")
        }
    }

    @Test func dictionaryWordWithNoCommonNeighbourStays() {
        #expect(finder().finding(before: "the mp ", deferAmbiguous: true) == nil)
    }
}

struct ChatShorthandTests {
    // "Allow chat shorthand" off still means "fix shorthand here", but clear shorthand ("ngl", "rn") is
    // never fixed right away to the nearest word: "ngl" became "nil" at every strength in TextEdit
    // (2026-12-12 hand test, W1). The model chooses in context, strictly, and the word stays when it isn't
    // sure; without the model (Light, the Tab path) it stays as typed.
    @Test func clearShorthandWaitsForTheModelWhereNotAllowed() throws {
        for (typed, mangled) in manglings + [("ngl", "nil"), ("rn", "run")] {
            #expect(ChatShorthand.isClear(typed), "\(typed)")
            let finding = finder().finding(before: "ok \(typed) ", deferAmbiguous: true)
            guard case .ambiguous(let typo)? = finding else {
                Issue.record("\(typed): \(String(describing: finding))"); continue
            }
            #expect(typo.candidates.contains(mangled), "\(typed)")
            #expect(typo.margin >= CorrectionFinder.strictMargin, "\(typed)")
            #expect(typo.fallback == nil && typo.preferred == nil, "\(typed)")
        }
        // A capital at the start of a sentence, and punctuation after it, change nothing.
        for typed in ["Ngl ", "ok ngl, "] {
            guard case .ambiguous(let typo)? = finder().finding(before: typed, deferAmbiguous: true) else {
                Issue.record("\(typed)"); continue
            }
            #expect(typo.fallback == nil)
        }
    }

    @Test func clearShorthandStaysWithoutTheModelOrWhereAllowed() {
        var light = finder()
        light.modelFree = true
        var chat = finder()
        chat.leavesShorthand = true
        for (typed, _) in manglings + [("ngl", "nil"), ("rn", "run"), ("srry", "sorry")] {
            #expect(light.finding(before: "ok \(typed) ", deferAmbiguous: true) == nil, "\(typed)")
            #expect(finder().proposal(before: "ok \(typed) ") == nil, "\(typed)")
            #expect(chat.finding(before: "ok \(typed) ", deferAmbiguous: true) == nil, "\(typed)")
        }
    }

    @Test func spelledOutFormLeadsTheCandidates() throws {
        // "srry" → "sorry", "bcs" → "because" (its own long form, though the checker says "bus").
        let srry = try #require(ambiguous("oh srry "))
        #expect(srry.candidates.first == "sorry" && srry.fallback == nil)
        let bcs = try #require(ambiguous("ok bcs "))
        #expect(bcs.candidates.first == "because" && bcs.candidates.contains("bus"))
        // Typed with a capital, the long form gets one too.
        #expect(try #require(ambiguous("Srry ")).candidates.first == "Sorry")
    }

    @Test func otherShorthandIsNoCandidate() {
        // E4B took "idrc" to "idc" in the eval (2026-12-12): shorthand for shorthand is never a fix.
        #expect(finder().finding(before: "ok idrc ", deferAmbiguous: true) == nil)
    }

    @Test func theModelDecidesEachReadingInContext() throws {
        // Scores stand in for the model: in "ok ngl that was fun" the typed word reads best and stays; in
        // "i need to rn to the store" "run" clearly beats it and goes in; a close call is only offered.
        let ngl = try #require(ambiguous("ok ngl "))
        #expect(TypoChoice.decide(candidates: ngl.candidates, scores: [-3.0, -7.5], margin: ngl.margin) == .keep)
        let rn = try #require(ambiguous("i need to rn "))
        let run = rn.candidates.firstIndex(of: "run")! + 1
        var sure = [Float](repeating: -12, count: rn.candidates.count + 1)
        sure[0] = -9; sure[run] = -2
        #expect(TypoChoice.decide(candidates: rn.candidates, scores: sure, margin: rn.margin) == .fix("run"))
        // What clears the ordinary margin but not the strict one stays an offer, never an instant change.
        var close = sure
        close[0] = -4.5
        #expect(TypoChoice.decide(candidates: rn.candidates, scores: close, margin: rn.margin) == .unsure("run"))
    }

    @Test func clearShorthandIsNoPartOfAFixOverTwoWords() {
        // "ngl" next to a garbled word is never merged or split with it.
        #expect(finder().finding(before: "ngl thebcat ", deferAmbiguous: true)?.misspelled != "ngl thebcat")
        #expect(finder().finding(before: "ok ngl ", deferAmbiguous: true)?.misspelled == "ngl")
    }

    @Test func shorthandIsLeftAloneOnlyWhenAsked() throws {
        // "na" stands in for shorthand the checker accepts; "tbh" for shorthand it doesn't.
        #expect(ambiguous("lots of wrk ") != nil)
        var f = finder()
        f.leavesShorthand = true
        #expect(ChatShorthand.contains("TBH") && ChatShorthand.contains("ofc") && ChatShorthand.contains("id"))
        #expect(f.finding(before: "ok tbh ", deferAmbiguous: true) == nil)
        #expect(f.finding(before: "lots of wrk ", deferAmbiguous: true) != nil)
    }

    @Test func theSwitchIsPerFinderCopyAndCoversTheStruckThroughFix() {
        // The coordinator copies the shared finder and sets the flag per app: the original is unchanged.
        let base = finder()
        var chat = base
        chat.leavesShorthand = true
        #expect(!base.leavesShorthand && chat.leavesShorthand)
        // The Tab (struck-through) path honors it, and ordinary slips are still fixed in chat. Shorthand
        // that is also a slip of a common word ("thks") is fixed only where shorthand isn't allowed.
        #expect(base.proposal(before: "ok thks ") != nil)
        #expect(chat.proposal(before: "ok thks ") == nil)
        #expect(chat.finding(before: "ok thks ", deferAmbiguous: true) == nil)
        #expect(chat.proposal(before: "in deember ") != nil)
    }

    @Test func listsAreSeparateAndStretchedSpellingsCount() {
        #expect(ChatShorthand.words.isDisjoint(with: ChatShorthand.slipShaped))
        // Clear shorthand counts everywhere; slip-shaped only where shorthand is allowed.
        for w in ["yk", "ykw", "u", "rn", "wdyt", "imma"] { #expect(ChatShorthand.isClear(w) && ChatShorthand.contains(w)) }
        for w in ["tn", "js", "ab", "dw"] { #expect(!ChatShorthand.isClear(w) && ChatShorthand.contains(w)) }
        // Stretched: a repeated last letter cut to one or two gives a listed or base word.
        for w in ["lmaooo", "LMAOOOO", "plss", "sooo", "okayy", "yesss", "frrr", "nooo"] { #expect(ChatShorthand.contains(w)) }
        #expect(!ChatShorthand.isClear("lmaooo"))
        // Not stretched: an ordinary doubled letter, or a word whose cut form isn't shorthand.
        for w in ["too", "off", "all", "see", "tell", "will", "teh"] { #expect(!ChatShorthand.contains(w)) }
    }

    @Test func stretchedAndNewShorthandIsLeftAloneInChat() {
        var chat = finder()
        chat.leavesShorthand = true
        for line in ["ok yk ", "lmaooo ", "ok sooo ", "ok smth ", "ok tn "] {
            #expect(chat.proposal(before: line) == nil, "\(line)")
        }
    }
}

struct SymbolSlipTests {
    @Test func aDigitFarFromTheLettersBesideItIsALabel() {
        // From a saved sample: "stage2." is not "stage." (2 is above w/q, not near e).
        #expect(finder().finding(before: "or stage2. ", deferAmbiguous: true) == nil)
        #expect(finder().finding(before: "or stage2 ", deferAmbiguous: true) == nil)
    }

    @Test func digitInsideAWord() throws {
        #expect(try #require(ambiguous("ask whe4n ")).candidates == ["when"])
        #expect(try #require(ambiguous("ask whe4n ")).fallback == "when")
        #expect(try #require(ambiguous("so I9 ")).candidates == ["I"])
    }

    @Test func digitForALetterAboveIt() throws {
        // "0f": 0 sits above o/p; "8t": 8 above i/u.
        #expect(try #require(ambiguous("one 0f ")).candidates.contains("of"))
        #expect(try #require(ambiguous("is 8t ")).candidates.contains("it"))
    }

    @Test func digitAndAnotherSlip() throws {
        #expect(try #require(ambiguous("main s3with ")).candidates.contains("switch"))
    }

    @Test func shiftLetGoOnAClosingBracket() throws {
        let typo = try #require(ambiguous("turns left (off0 "))
        #expect(typo.candidates.first == "off)")
        #expect(typo.misspelled == "off0")
    }

    @Test func namesAndCodesWithDigitsStay() {
        for text in ["play the mp3 ", "use k8s ", "the 4th ", "a B2B deal ", "row a1 ", "covid19 "] {
            #expect(finder().finding(before: text, deferAmbiguous: true) == nil, "\(text)")
        }
    }

    @Test func onlyWhenFixingAutomatically() {
        #expect(finder().finding(before: "ask whe4n ", deferAmbiguous: false) == nil)
    }
}

struct CapitalMidSentenceTests {
    @Test func capitalizedTypoMidSentenceGoesToTheModelStrictly() throws {
        let typo = try #require(ambiguous("see you in Deember "))
        #expect(typo.candidates == ["December"])
        #expect(typo.margin == CorrectionFinder.strictMargin)
        #expect(typo.fallback == nil)
    }

    @Test func confidentFixOfACapitalIsNotAppliedAtOnce() throws {
        let typo = try #require(ambiguous("then I'l "))
        #expect(typo.candidates.first == "I'll")
    }

    @Test func correctlySpelledCapitalStays() {
        #expect(finder().finding(before: "see you in December ", deferAmbiguous: true) == nil)
        #expect(finder().finding(before: "ask Thy ", deferAmbiguous: true) == nil)
    }
}

struct FieldAndSpaceCandidateTests {
    @Test func garbledWordMatchesOneAlreadyInTheField() throws {
        let typo = try #require(ambiguous("autocorrect is off when autocrereect "))
        #expect(typo.candidates.first == "autocorrect")
    }

    @Test func fieldWordsNeedTheSameFirstLetterAndFewEdits() {
        #expect(finder().fieldCandidates(for: "autocrereect", in: "the switch ").isEmpty)
        #expect(finder().fieldCandidates(for: "zutocorrect", in: "autocorrect ").isEmpty)
    }

    @Test func letterNextToTheSpaceBarForASpace() throws {
        #expect(finder().spaceKeyCandidates(for: "thebcat") == ["the cat"])
        #expect(try #require(ambiguous("saw thebcat ")).candidates.contains("the cat"))
    }
}
