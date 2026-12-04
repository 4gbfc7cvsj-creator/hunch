import Foundation
import Testing
@testable import HunchText

/// Strong's rescan: when a non-word is left, and how a later scan's answer joins the chain.
struct RewriteRescanTests {
    /// A tiny dictionary: lowercase words, plus names known only with a capital.
    private static let words: Set<String> = ["i", "will", "be", "there", "at", "the", "can", "you", "come", "he", "said",
                                             "to", "me", "is", "a", "and", "it", "we", "go", "now", "see", "ok", "this",
                                             "driving", "home", "in", "insurance", "Paris", "France", "Hunchly"]
    private let known: (String) -> Bool = { RewriteRescanTests.words.contains($0) }

    private func nonword(_ text: String, heldTail: Int = 0) -> Bool {
        RewriteRescan.hasNonword(text, heldTail: heldTail, isKnownWord: known)
    }

    @Test func realTypoOutsideQuotesCounts() {
        #expect(nonword("i wil be there"))
        #expect(nonword("can you come, drivign home"))
        #expect(!nonword("i will be there."))
    }

    @Test func quotedTextDoesNotCount() {
        #expect(!nonword("he said \"recieve\" to me"))
        #expect(!nonword("he said “recieve” to me"))
        #expect(!nonword("he said ‘recieve’ to me"))
        #expect(!nonword("he said `recieve` to me"))
        // Outside the closed quote it counts again.
        #expect(nonword("he said \"ok\" wil"))
    }

    @Test func tokensWithDigitsAtOrSlashDoNotCount() {
        #expect(!nonword("see you at 5pm"))
        #expect(!nonword("i will be at @jfox now"))
        #expect(!nonword("go to w/e now"))
    }

    @Test func lowercaseNameAndLearnedWordDoNotCount() {
        #expect(!nonword("i will be in paris france"))
        #expect(!nonword("this is hunchly"))
        // A learned word comes in through the check itself.
        let learned: (String) -> Bool = { $0 == "zorb" || RewriteRescanTests.words.contains($0) }
        #expect(!RewriteRescan.hasNonword("i will zorb it", isKnownWord: learned))
    }

    @Test func keptWordsDoNotCount() throws {
        // A word the user put back (or one on screen) stays as typed: no rescan for it.
        #expect(!RewriteRescan.hasNonword("i wil be there", kept: ["wil"], isKnownWord: known))
        #expect(RewriteRescan.hasNonword("i wil be tehre", kept: ["wil"], isKnownWord: known))
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        let partial = FieldRewrite.edits(target: t, revised: "i wil be there.")
        let held = RewriteRescan.heldText(partial.edits, on: t)
        #expect(!RewriteRescan.wantsScan(after: partial, held: held, target: t, kept: ["wil"], isKnownWord: known))
    }

    @Test func emptyOrPunctuationOnly() {
        #expect(!nonword(""))
        #expect(!nonword("... !! ?"))
        #expect(!nonword("   "))
    }

    @Test func unfinishedWordAtTheCaretIsSkipped() throws {
        let open = try #require(RewriteTarget.find(before: "i will be in ins"))
        #expect(open.heldTail == 3)
        #expect(!nonword(open.text, heldTail: open.heldTail))
        for done in ["i will be in ins.", "i will be in ins "] {
            let t = try #require(RewriteTarget.find(before: done))
            #expect(t.heldTail == 0)
            #expect(nonword(t.text, heldTail: t.heldTail))
        }
        // A non-word earlier in the text still counts.
        let earlier = try #require(RewriteTarget.find(before: "i wil be in ins"))
        #expect(nonword(earlier.text, heldTail: earlier.heldTail))
    }

    @Test func heldTextAppliesEditsToTheTarget() throws {
        let t = try #require(RewriteTarget.find(before: "Hi. i wil be tehre.", finished: true))
        let r = FieldRewrite.edits(target: t, revised: "i will be there.")
        #expect(RewriteRescan.heldText(r.edits, on: t) == "i will be there.")
        #expect(RewriteRescan.heldTarget("i will be there.", from: t).before == t.before)
    }

    @Test func wantsScanOnlyAfterAChangeWithANonwordLeft() throws {
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        let partial = FieldRewrite.edits(target: t, revised: "i wil be there.")
        let held = RewriteRescan.heldText(partial.edits, on: t)
        #expect(RewriteRescan.wantsScan(after: partial, held: held, target: t, isKnownWord: known))
        let none = FieldRewrite.edits(target: t, revised: t.text)
        #expect(!RewriteRescan.wantsScan(after: none, held: t.text, target: t, isKnownWord: known))
        let full = FieldRewrite.edits(target: t, revised: "i will be there.")
        #expect(!RewriteRescan.wantsScan(after: full, held: RewriteRescan.heldText(full.edits, on: t), target: t,
                                         isKnownWord: known))
    }

    @Test func laterAnswerIsGuardedAgainstWhatWasTyped() throws {
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        // A reworded later answer: thrown out whole, scan 1 stands.
        let step = RewriteRescan.combine(revised: "Count on me showing up at that place soon enough.", target: t,
                                         previousHeld: "i wil be there.", options: .init())
        #expect(step == .dropped)
    }

    @Test func scanOnesChangesKeptWhenTheLaterAnswerKeepsThem() throws {
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        let step = RewriteRescan.combine(revised: "i will be there.", target: t, previousHeld: "i wil be there.",
                                         options: .init())
        guard case .taken(let result, let held, let changed) = step else { Issue.record("not taken"); return }
        #expect(held == "i will be there.")
        #expect(changed)
        #expect(result.edits.count == 2)
    }

    @Test func laterAnswerDroppingScanOnesFixIsCombinedFromTheTypedText() throws {
        // The later answer reverts scan 1's fix: combined from the typed text, only its own change is left.
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        let step = RewriteRescan.combine(revised: "i will be tehre.", target: t, previousHeld: "i wil be there.",
                                         options: .init())
        guard case .taken(let result, let held, _) = step else { Issue.record("not taken"); return }
        #expect(held == "i will be tehre.")
        #expect(result.edits.count == 1)
    }

    @Test func chainStopsWhenTheHeldTextDoesNotChange() throws {
        let t = try #require(RewriteTarget.find(before: "i wil be tehre.", finished: true))
        let step = RewriteRescan.combine(revised: "i wil be there.", target: t, previousHeld: "i wil be there.",
                                         options: .init())
        guard case .taken(_, _, let changed) = step else { Issue.record("not taken"); return }
        #expect(!changed)
    }
}
