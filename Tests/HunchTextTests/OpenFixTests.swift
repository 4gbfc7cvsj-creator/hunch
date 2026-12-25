import Foundation
import Testing
@testable import HunchText

/// Words found wrong and left as typed (`docs/features/autocorrect-underline.md`).
struct OpenFixTests {
    private func open(_ word: String, _ guesses: [String], _ tail: String = " ") -> OpenFix {
        OpenFix(word: word, guesses: guesses, tail: tail)
    }

    @Test func followsTypingAndLeavesWhenEdited() throws {
        var h = FixHistory<Int>.openWords()
        let marked = h.mark(field: 1, before: "I saw teh ", open("teh", ["the", "ten"]))
        let id = try #require(marked)
        h.update(field: 1, before: "I saw teh cat")
        #expect(h.entry(id: id)?.span == "teh cat")
        #expect(h.entry(id: id)?.guesses == ["the", "ten"])
        // Edited in place: gone.
        h.update(field: 1, before: "I saw tehx", after: " cat")
        #expect(h.isEmpty)
    }

    @Test func survivesALineBreakAndGoesWhenTheFieldEmpties() {
        var h = FixHistory<Int>.openWords()
        h.mark(field: 1, before: "teh ", open("teh", ["the"]))
        h.update(field: 1, before: "teh \nnext line")
        #expect(h.entries.count == 1)
        h.update(field: 1, before: "")
        #expect(h.isEmpty)
    }

    @Test func typedOnBeforeTheWordWasNoted() {
        var h = FixHistory<Int>.openWords()
        h.update(field: 1, before: "a teh cat sat")
        h.mark(field: 1, before: "a teh cat ", open("teh", ["the"], " cat "))
        #expect(h.entries.first?.span == "teh cat sat")
    }

    @Test func sameWordKeepsItsIDAndOverlapsAreReplaced() throws {
        var h = FixHistory<Int>.openWords()
        let marked = h.mark(field: 1, before: "and nata ", open("nata", ["nate"]))
        let id = try #require(marked)
        let again = h.mark(field: 1, before: "and nata ", open("nata", ["that"]))
        #expect(again == id)
        #expect(h.entry(id: id)?.guesses == ["that", "nate"])
        h.mark(field: 1, before: "and nata ", open("and nata", ["and that"]))
        #expect(h.entries.map(\.replacement) == ["and nata"])
    }

    @Test func nothingToOfferIsNotNoted() {
        var h = FixHistory<Int>.openWords()
        h.mark(field: 1, before: "teh ", open("teh", ["teh"]))
        h.mark(field: 1, before: "other ", open("teh", ["the"]))
        #expect(h.isEmpty)
    }

    @Test func aWrongSpaceIsShownUnderTheWordBefore() {
        var h = FixHistory<Int>.openWords()
        h.mark(field: 1, before: "oh hello ,", open(" ,", [","], ""))
        #expect(h.entries.first?.replacement == "hello ," || h.entries.first?.replacement == "hello ")
        #expect(h.entries.first?.guesses.first?.hasPrefix("hello") == true)
        h.reset()
        h.mark(field: 1, before: " ,", open(" ,", [","], ""))
        #expect(h.isEmpty)  // no word to show it under
    }

    @Test func anEditByHunchMovesTheOnesBeforeAndDropsTheOnesInside() {
        var h = FixHistory<Int>.openWords()
        let text = "teh cta sat onn "
        h.mark(field: 1, before: text, open("teh", ["the"], " cta sat onn "))
        h.mark(field: 1, before: text, open("cta", ["cat"], " sat onn "))
        h.mark(field: 1, before: text, open("onn", ["on"], " "))
        // "cta" fixed, with one letter typed since the last read.
        h.edited(field: 1, before: text + "a", from: "cta sat onn a", to: "cat sat onn a")
        #expect(h.home == "teh cat sat onn a")
        #expect(h.entries.map(\.span) == ["teh cat sat onn a", "onn a"])
    }

    @Test func keepsTheNearestWhenThereAreTooMany() {
        var h = FixHistory<Int>.openWords()
        var text = ""
        for i in 0..<25 {
            text += "teh\(i) "
            h.mark(field: 1, before: text, open("teh\(i)", ["the"]))
        }
        #expect(h.entries.count == 20 && h.entries.last?.replacement == "teh24")
    }

    // MARK: The caret far back in a long text

    private let long = String(repeating: "some plain words here. ", count: 400)

    @Test func aClickFarBackKeepsTheWordsAndFindsThem() throws {
        // As the field is read: 4000 characters before the caret, 400 after it.
        let all = long + "teh " + long.prefix(1200)
        func read(back: Int) -> (String, String) {
            (String(all.dropLast(back).suffix(4000)), String(all.suffix(back).prefix(400)))
        }
        var h = FixHistory<Int>.openWords()
        let home = read(back: 0).0
        let marked = h.mark(field: 1, before: home, open("teh", ["the"], " " + long.prefix(1200)))
        let id = try #require(marked)
        let (before, after) = read(back: 1202)  // inside the word
        h.update(field: 1, before: before, after: after)
        let fix = try #require(h.entry(id: id))
        #expect(FixHistory<Int>.stepsToWordEnd(fix, home: home, before: before, after: after) == 1)
        #expect(h.caretBack(before: before, after: after) == 1202)
    }

    @Test func anEditFarBackKeepsTheOtherWords() {
        let tail = String(long.prefix(900))
        var h = FixHistory<Int>.openWords()
        let text = "Alex saw teh cat. " + tail + "recieve "
        h.mark(field: 1, before: text, open("teh", ["the"], " cat. " + tail + "recieve "))
        h.mark(field: 1, before: text, open("recieve", ["receive"]))
        // A letter typed after "Alex": only 400 characters after the caret are read.
        h.update(field: 1, before: "Alexa", after: String(text.dropFirst(4).prefix(400)))
        #expect(h.entries.map(\.replacement) == ["teh", "recieve"])
        #expect(h.home == "Alexa saw teh cat. " + tail + "recieve ")
    }

    @Test func aChangedTextIsNoCaretMove() {
        #expect(CaretMove.text(home: "hello world", before: "help", after: "o world") == nil)
        #expect(CaretMove.text(home: "hello world", before: "hello", after: " wor") == nil)
        #expect(CaretMove.text(home: "hello", before: "hello", after: "x") == "")
    }

    // MARK: Strong rereads after typing only

    @Test func aClickStartsNoReread() {
        let text = "I received the address from Sam. "
        var gate = RereadGate()
        func read(_ before: String, _ after: String = "") -> Bool { gate.allows(before: before, after: after, sameField: true) }
        // Coming into the field starts none, also when it is read again.
        #expect(!read("I received the address from Sam."))
        #expect(!read("I received the address from Sam."))
        #expect(read(text))
        #expect(read(text))
        // Into a word, before a word, and the same read again.
        #expect(!read("I received the a", "ddress from Sam. "))
        #expect(!read("I received the ", "address from Sam. "))
        #expect(!read("I received the ", "address from Sam. "))
        #expect(!read(text))
        // Typing on starts one again, also in the middle of the text.
        #expect(read(text + "Bye. "))
        #expect(!read("I received the ", "address from Sam. Bye. "))
        #expect(read("I received the old ", "address from Sam. Bye. "))
        // Inside a word, never.
        #expect(!read("I received the old addx", "ress from Sam. Bye. "))
    }

    @Test func deletingIsNoMoveAndAnotherFieldStartsAnew() {
        var gate = RereadGate()
        let first = gate.allows(before: "one two ", after: "", sameField: true)
        let deleted = gate.allows(before: "one tw", after: "", sameField: true)
        let moved = gate.allows(before: "one ", after: "tw", sameField: true)
        let other = gate.allows(before: "one ", after: "two", sameField: false)
        #expect(!first && deleted && !moved && !other)
        // A host that renames the field while it is typed in.
        let typedOn = gate.allows(before: "one more ", after: "two", sameField: false)
        #expect(typedOn)
    }

    // MARK: Which words are left open

    private func trigger(quoted: Bool = false) -> StretchTrigger {
        var typo = AmbiguousTypo(misspelled: "fo", candidates: ["to", "of", "for"], fallback: "to", deleteCount: 3, trailing: " ")
        typo.quoted = quoted
        return StretchTrigger(before: "thanks fo that ", head: "thanks ", slots: [typo], gaps: [" that"], tail: " ")
    }
    private let combos: [JointChoice.Combo] = [[0], [1], [2], [3]]

    @Test func aCloseCallIsLeftOpenWithTheBestGuessesFirst() {
        let r = JointChoice.resolve(trigger(), combos: combos, scores: [-20, -10.5, -14, -10])
        #expect(r.fix == nil)
        #expect(r.open.first?.guesses.prefix(2) == ["for", "to"])
        #expect(r.open.first?.tail == " that ")
    }

    @Test func aSureFixGoesInUnlessNothingIsAppliedOrItIsQuoted() {
        let scores: [Float] = [-20, -18, -19, -5]
        let sure = JointChoice.resolve(trigger(), combos: combos, scores: scores)
        #expect(sure.fix?.replacement == "for" && sure.open.isEmpty)
        for r in [JointChoice.resolve(trigger(), combos: combos, scores: scores, applies: false),
                  JointChoice.resolve(trigger(quoted: true), combos: combos, scores: scores)] {
            #expect(r.fix == nil && r.open.first?.guesses.first == "for")
        }
        // The model keeps the word: no line.
        #expect(JointChoice.resolve(trigger(), combos: combos, scores: [-2, -18, -19, -15], applies: false).open.isEmpty)
    }

    @Test func aWordSpelledRightGetsNoLineOnACloseCall() {
        func open(spelledRight: Bool) -> [OpenFix] {
            var slot = AmbiguousTypo(misspelled: "went", candidates: ["sent", "wet"], fallback: nil, deleteCount: 5, trailing: " ")
            slot.spelledRight = spelledRight
            let trigger = StretchTrigger(before: "and went for ", head: "and ", slots: [slot], gaps: [" for"], tail: " ")
            return JointChoice.resolve(trigger, combos: [[0], [1], [2]], scores: [-10, -9.9, -14]).open
        }
        #expect(open(spelledRight: true).isEmpty)
        #expect(open(spelledRight: false).first?.guesses.first == "sent")
    }

    @Test func onlyGuessesCloseToTheTypedWord() {
        func near(_ typed: String, _ guesses: [String]) -> [String] { FixHistory<Int>.near(guesses, to: typed) }
        #expect(near("definately", ["definitely", "instead", "different", "defiantly"]) == ["definitely", "defiantly"])
        #expect(near("beleive", ["believe", "behavior", "Bellevue"]) == ["believe"])
        #expect(near("recieved", ["received", "relieved"]) == ["received", "relieved"])
        #expect(near("teh", ["the", "ten", "that", "tech"]) == ["the", "ten", "tech"])
        #expect(near("wont", ["won't", "want", "will not"]) == ["won't", "want"])
        #expect(near("alot", ["a lot", "allot", "about"]) == ["a lot", "allot"])
        #expect(near("adress", ["address", "dress", "dares"]) == ["address", "dress"])
        #expect(near("rigth", ["right", "with", "high"]) == ["right"])
        #expect(FixHistory<Int>.near(["with"], to: "rigth", slack: 1) == ["with"])
        #expect(near("thankyousomuch", ["thank you so much"]) == ["thank you so much"])
    }

    // MARK: Strong

    @Test func anOpenChangeFollowsHunchsOwnFixesBeforeIt() throws {
        // The field holds "thanks for teh"; Hunch had put "for" in for "fo", which the model gets as typed.
        let sent = RewriteOwnFixes.asTyped(RewriteTarget(text: "thanks for teh", start: 0, before: "", heldTail: 0),
                                           fixes: [OwnFix(range: 7..<10, typed: "fo", fixed: "for")])
        #expect(sent.target.text == "thanks fo teh")
        let edit = RewriteEdit(range: 10..<13, original: "teh", replacement: "the", kind: .word)
        #expect(try #require(sent.onCurrent(edit)).range == 11..<14)
        #expect(sent.onCurrent(RewriteEdit(range: 7..<9, original: "fo", replacement: "of", kind: .word)) == nil)
    }

    private func rewrite(_ typed: String, _ revised: String, quotes: Bool = true) -> FieldRewrite.Result {
        var options = RewriteOptions()
        options.leavesQuotes = quotes
        options.isKnownWord = { !["thankyousomuch", "recieve", "teh"].contains($0.lowercased()) }
        return FieldRewrite.edits(target: RewriteTarget(text: typed, start: 0, before: "", heldTail: 0),
                                  revised: revised, options: options)
    }

    @Test func aLongRunOfWordsIsOfferedNotPutIn() {
        let r = rewrite("thankyousomuch for teh help today", "thank you so much for the help today")
        #expect(r.open == [RewriteEdit(range: 0..<14, original: "thankyousomuch", replacement: "thank you so much", kind: .spacing)])
        #expect(r.edits.map(\.replacement) == ["The"] || r.edits.map(\.replacement) == ["the"])
        // Other letters: a rewording, nothing offered.
        #expect(rewrite("thankyousomuch for the help today", "thanks a whole lot for the help today").open.isEmpty)
    }

    @Test func aWrongWordInQuotesIsOffered() {
        let typed = "She wrote \"please recieve this\" on the card yesterday"
        let fixed = "She wrote \"please receive this\" on the card yesterday"
        let r = rewrite(typed, fixed)
        #expect(r.edits.isEmpty && r.open.map(\.replacement) == ["receive"])
        let on = rewrite(typed, fixed, quotes: false)
        #expect(on.open.isEmpty && on.edits.map(\.replacement) == ["receive"])
    }
}
