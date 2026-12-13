import Testing
@testable import HunchText

struct UndoneFixTests {
    @Test func caseOnly() {
        #expect(UndoneFix.isCaseOnly("i ", "I "))
        #expect(UndoneFix.isCaseOnly("monday", "Monday"))
        #expect(UndoneFix.isCaseOnly("i'm", "I'm"))
        #expect(UndoneFix.isCaseOnly("i\u{00A0}", "I "))
        #expect(!UndoneFix.isCaseOnly("im", "I'm"))
        #expect(!UndoneFix.isCaseOnly("mnonday", "Monday"))
        #expect(!UndoneFix.isCaseOnly("the", "the"))
    }

    @Test func keptWordsSkipCapitalOnlyChanges() {
        #expect(UndoneFix.keptWords(original: "taht i f", replacement: "that I f") == ["taht", "f"])
        #expect(UndoneFix.keptWords(original: "i", replacement: "I") == [])
        #expect(UndoneFix.keptWords(original: "teh", replacement: "the") == ["teh"])
        // A change that split or joined words: every typed word stays, as before.
        #expect(UndoneFix.keptWords(original: "momentsago i", replacement: "moments ago I") == ["momentsago", "i"])
    }

    @Test func noWatchForACapitalOnlyFix() {
        var w = FixRejectionWatch<Int>()
        w.fixApplied(field: 1, beforeFix: "so i ", word: "i", fix: "I", trailing: " ")
        #expect(!w.isWatching)
        w.fixApplied(field: 1, beforeFix: "so teh ", word: "teh", fix: "the", trailing: " ")
        #expect(w.isWatching)
    }
}

/// A word put back stays as typed even when a later finding spans it with the next word.
struct UndoneFixSpanTests {
    @Test func keptWordInsideASpanIsNotFixedAgain() {
        #expect(UndoneFix.changesKept(original: "nata to", replacement: "that to", kept: ["nata"]))
        #expect(UndoneFix.changesKept(original: "nata", replacement: "that", kept: ["nata"]))
        #expect(UndoneFix.changesKept(original: "Nata", replacement: "That", kept: ["nata"]))
        // Split or joined differently: the kept word goes with it.
        #expect(UndoneFix.changesKept(original: "nata to", replacement: "natato", kept: ["nata"]))
    }

    @Test func otherWordsInTheSpanStayFixable() {
        #expect(!UndoneFix.changesKept(original: "nata teh", replacement: "nata the", kept: ["nata"]))
        #expect(!UndoneFix.changesKept(original: "nata", replacement: "Nata", kept: ["nata"]))
        #expect(!UndoneFix.changesKept(original: "teh", replacement: "the", kept: []))
    }

    @Test func waitingTypoKeepsOnlyCandidatesThatSpareTheWord() {
        let typo = AmbiguousTypo(misspelled: "nata teh", candidates: ["that the", "nata the"], fallback: "that the",
                                 deleteCount: 9, trailing: " ", preferred: "that the")
        guard case .ambiguous(let t)? = UndoneFix.sparing(.ambiguous(typo), kept: ["nata"]) else {
            Issue.record("expected a waiting typo"); return
        }
        #expect(t.candidates == ["nata the"])
        #expect(t.fallback == nil && t.preferred == nil)
        let only = AmbiguousTypo(misspelled: "nata to", candidates: ["that to"], fallback: nil, deleteCount: 8, trailing: " ")
        #expect(UndoneFix.sparing(.ambiguous(only), kept: ["nata"]) == nil)
        let p = CorrectionProposal(misspelled: "nata to", replacement: "that to", deleteCount: 8, trailing: " ")
        #expect(UndoneFix.sparing(.fix(p), kept: ["nata"]) == nil)
    }

    /// Deleting a fix over "and nata" and typing "nata" again keeps "nata", not the span "and nata".
    @Test func changedWordsOfASpan() {
        let span = UndoneFix.changedWords(original: "and nata", replacement: "and that")
        #expect(span.map(\.word) == ["nata"] && span.map(\.fix) == ["that"])
        #expect(UndoneFix.changedWords(original: "teh", replacement: "the").map(\.word) == ["teh"])
        #expect(UndoneFix.changedWords(original: "i", replacement: "I").isEmpty)
        // Fix text with more after it (a Backspace undo's plan): the typed words it no longer has.
        let tail = UndoneFix.changedWords(original: "and nata", replacement: "and that jelly ")
        #expect(tail.map(\.word) == ["nata"] && tail.first?.fix == nil)
        #expect(UndoneFix.changedWords(original: "momentsago", replacement: "moments ago").map(\.word) == ["momentsago"])
    }
}

