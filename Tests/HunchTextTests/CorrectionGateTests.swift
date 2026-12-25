import Testing
@testable import HunchText

/// Whether the words before the caret are looked at for spelling fixes (`CorrectionGate`).
struct CorrectionGateTests {
    private func words(_ before: String, atLineEnd: Bool = true, placed: Bool = true, accepted: String? = nil,
                       since: Duration? = nil, emojiDismissed: Bool = false, holding: Bool = false) -> CorrectionGate.Words {
        CorrectionGate.words(before: before, caretAtLineEnd: atLineEnd, caretPlaced: placed, acceptedBefore: accepted,
                             sinceAccept: since, emojiDismissedHere: emojiDismissed, holdingAccept: holding)
    }

    @Test func wordsTypedAreLookedAt() {
        #expect(words("i realy ") == .init(looked: true, settledThrough: nil))
    }

    @Test func notWithoutAPlacedCaretAtTheLineEnd() {
        #expect(!words("i realy ", placed: false).looked)
        #expect(!words("i realy ", atLineEnd: false).looked)
        #expect(!words("i realy ", emojiDismissed: true).looked)
        #expect(!words("i realy ", holding: true).looked)
    }

    @Test func justAfterASuggestionItsWordsAreLeftAlone() {
        let accepted = "Thanks, see you tomorow "
        #expect(words(accepted, accepted: accepted, since: .milliseconds(500))
            == .init(looked: false, settledThrough: accepted.count))
        // Two seconds on, the read is looked at again; the taken words still settle.
        #expect(words(accepted, accepted: accepted, since: .seconds(2))
            == .init(looked: true, settledThrough: accepted.count))
    }

    @Test func aWordTypedAfterTheSuggestionIsLookedAtRightAway() {
        let accepted = "Thanks, see you "
        #expect(words(accepted + "tomorow ", accepted: accepted, since: .milliseconds(500))
            == .init(looked: true, settledThrough: accepted.count))
        // Only spaces or punctuation after it: still the model's.
        #expect(!words(accepted + ". ", accepted: accepted, since: .milliseconds(500)).looked)
    }

    @Test func anEditedSuggestionSettlesNothing() {
        #expect(words("Thanks, sea you ", accepted: "Thanks, see you ", since: .seconds(5)).settledThrough == nil)
        // A suggestion in another field: nothing just accepted here, but the clock still holds (any field).
        #expect(!words("hello ", accepted: nil, since: .milliseconds(500)).looked)
    }

    @Test func dismissedWordsAreSpared() {
        let fix = CorrectionFinding.fix(CorrectionProposal(misspelled: "Teh", replacement: "The", deleteCount: 4,
                                                           trailing: " "))
        let ambiguous = CorrectionFinding.ambiguous(AmbiguousTypo(misspelled: "fo", candidates: ["of", "for"],
                                                                  fallback: nil, deleteCount: 3, trailing: " "))
        #expect(CorrectionGate.sparing(fix, dismissed: ["teh"]) == nil)
        #expect(CorrectionGate.sparing(fix, dismissed: ["fo"]) == fix)
        #expect(CorrectionGate.sparing(ambiguous, dismissed: ["fo"]) == nil)
        #expect(CorrectionGate.sparing(ambiguous, dismissed: []) == ambiguous)
        #expect(CorrectionGate.sparing(nil, dismissed: ["teh"]) == nil)
        #expect(CorrectionGate.isDismissed("TEH", dismissed: ["teh"]))
    }

    @Test func aWaitingFixIsLeftForTheReread() {
        var p = CorrectionProposal(misspelled: "gguf", replacement: "gruff", deleteCount: 5, trailing: " ")
        let typo = CorrectionFinding.ambiguous(AmbiguousTypo(misspelled: "gguf", candidates: ["gruff"], fallback: nil,
                                                             deleteCount: 5, trailing: " "))
        #expect(CorrectionGate.leavingForReread(.fix(p), waits: { _, _ in true }) == nil)
        #expect(CorrectionGate.leavingForReread(.fix(p), waits: { _, _ in false }) == .fix(p))
        #expect(CorrectionGate.leavingForReread(typo, waits: { _, _ in true }) == typo)
        #expect(CorrectionGate.leavingForReread(nil, waits: { _, _ in true }) == nil)
        // In quotes it is only underlined, never put in: nothing to wait for.
        p.quoted = true
        #expect(CorrectionGate.leavingForReread(.fix(p), waits: { _, _ in true }) == .fix(p))
    }
}
