import Foundation
import Testing
@testable import HunchText

private let spell = FakeSpell(["see", "the", "this", "link", "at"])

private struct TehSuggester: CorrectionSuggesting {
    func correction(for word: String, context: String, languages: [String]) -> String? { word == "teh" ? "the" : nil }
}

private func finder() -> CorrectionFinder {
    CorrectionFinder(spellChecker: spell, suggester: TehSuggester(), languages: ["en"], knownWords: [],
                     guesser: StubGuesser([:], default: ("en", 0.9)))
}

private func fixes(_ before: String) -> Bool {
    if case .fix? = finder().finding(before: before, deferAmbiguous: true) { return true }
    return finder().proposal(before: before) != nil
}

@Suite struct LastWordWindowTests {
    @Test func windowReachesBackToTheChunkStart() {
        let link = "https://example.com/" + String(repeating: "a", count: 200) + "/teh"
        let w = CorrectionFinder.lastWordWindow("see " + link + " ")
        #expect(w.hasPrefix("https://"))
        #expect(CorrectionFinder.lastWordWindow("short text").count == 10)
        let words = String(repeating: "word ", count: 60)
        #expect(CorrectionFinder.lastWordWindow(words).count == 120)
        let huge = String(repeating: "x", count: 10_000)
        #expect(CorrectionFinder.lastWordWindow(huge).count == CorrectionFinder.maxChunkWindow)
    }

    @Test func aLongLinkIsNeverFixed() {
        #expect(fixes("see teh "))   // the fixture does fix a plain slip
        #expect(!fixes("see https://example.com/teh "))
        let long = "see https://example.com/" + String(repeating: "a", count: 200) + "/teh "
        #expect(!fixes(long))
        // The last 120 characters hold no "/" or ".": cut there, the chunk no longer looks like a link.
        let query = "see https://example.com/search?q=" + String(repeating: "a", count: 150) + "-teh "
        #expect(!fixes(query))
        let hyphenated = "see https://example.com/" + String(repeating: "word-", count: 40) + "teh "
        #expect(!fixes(hyphenated))
    }
}
