import Foundation
import Testing
@testable import HunchText

/// A dictionary like the system's: day names are spelled only with their capital ("monday" is misspelled).
private final class CasedSpell: SpellChecking, @unchecked Sendable {
    let valid: Set<String> = ["see", "you", "on", "Monday", "Tuesday", "Wednesday", "Thursday", "Sunday", "Paris", "pairs", "data"]
    func isMisspelled(_ word: String, languages: [String]) -> Bool { !valid.contains(word) && !valid.contains(word.lowercased()) }
    func isKnownPrefix(_ partial: String, languages: [String]) -> Bool { false }
}

private struct DaySuggester: CorrectionSuggesting {
    let table = ["mnonday": "Monday", "teusday": "Tuesday", "wendesday": "Wednesday", "thrusday": "Thursday",
                 "monday": "Sunday", "nata": "data"]  // the system's guess for lowercase "monday" when it reads it as misspelled
    func correction(for word: String, context: String, languages: [String]) -> String? { table[word] }
    func options(for word: String, context: String, languages: [String]) -> CorrectionOptions {
        if word == "paris" { return CorrectionOptions(confident: nil, guesses: ["Paris", "pairs"]) }
        return CorrectionOptions(confident: table[word], guesses: table[word].map { [$0] } ?? [])
    }
}

private func fix(_ before: String, caps: Bool) -> String? {
    var f = CorrectionFinder(spellChecker: CasedSpell(), suggester: DaySuggester(), languages: ["en"], knownWords: [],
                             guesser: StubGuesser([:], default: ("en", 0.9)))
    f.fixesCapitals = caps
    if case .fix(let p)? = f.finding(before: before, deferAmbiguous: true) { return p.replacement }
    return nil
}

private func found(_ before: String, caps: Bool) -> CorrectionFinding? {
    var f = CorrectionFinder(spellChecker: CasedSpell(), suggester: DaySuggester(), languages: ["en"], knownWords: [],
                             guesser: StubGuesser([:], default: ("en", 0.9)))
    f.fixesCapitals = caps
    return f.finding(before: before, deferAmbiguous: true)
}

struct WeekdaySlipTests {
    /// The system spells day names only with a capital; its suggestion was lowercased before the spelling
    /// check, read as misspelled and dropped, so no weekday slip was ever fixed.
    @Test func weekdaySlipsAreFixed() {
        #expect(fix("see you on mnonday ", caps: true) == "Monday")
        #expect(fix("see you on teusday ", caps: true) == "Tuesday")
        #expect(fix("see you on wendesday ", caps: true) == "Wednesday")
        #expect(fix("see you on thrusday ", caps: true) == "Thursday")
    }

    @Test func capitalizationOffKeepsLowercase() {
        #expect(fix("see you on mnonday ", caps: false) == "monday")
        #expect(fix("see you on thrusday ", caps: false) == "thursday")
    }

    /// With capitals off (Chats), lowercase "monday" is meant as typed: it read as misspelled (the
    /// dictionary only knows "Monday") and was "fixed" to "sunday".
    @Test func lowercaseDayNameIsLeftAlone() {
        for caps in [false, true] {
            var f = CorrectionFinder(spellChecker: CasedSpell(), suggester: DaySuggester(), languages: ["en"], knownWords: [],
                                     guesser: StubGuesser([:], default: ("en", 0.9)))
            f.fixesCapitals = caps
            let found = f.finding(before: "see you on monday ", deferAmbiguous: true)
            if caps {
                if case .fix(let p)? = found { #expect(p.replacement == "Monday") } else { Issue.record("expected Monday") }
            } else {
                #expect(found == nil)
            }
        }
    }

    /// Any word the system knows only with its capital, typed in lowercase, is never fixed at once:
    /// "paris" is an ambiguous place (one slip from "pairs"), so the model chooses in context, strictly,
    /// with no fallback; "Paris" is a choice where capitals are on. A real typo stays fixed.
    @Test func lowercaseNameIsLeftAloneButTyposAreFixed() {
        for caps in [false, true] {
            guard case .ambiguous(let typo)? = found("flying to paris ", caps: caps) else {
                Issue.record("expected the model to choose"); continue
            }
            #expect(typo.fallback == nil && typo.preferred == nil)
            #expect(typo.candidates.contains("pairs"))
            #expect(typo.candidates.contains("Paris") == caps)
        }
        #expect(fix("see you on nata ", caps: false) == "data")
    }
}

