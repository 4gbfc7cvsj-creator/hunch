import Testing
@testable import HunchText
import HunchCore

private typealias Place = DictationChunks.Place

private let one = "Sentence one is here."
private let two = "The second one follows."
private let three = "Then comes a third."
private let four = "A fourth is next."
private let five = "Five is the last."

private func byNumber(_ phrases: [String]) -> [Int: String] {
    Dictionary(uniqueKeysWithValues: phrases.enumerated().map { ($0.offset, $0.element) })
}

/// The rule: the newest finished sentence and the one being said are held back; two finished ones in
/// front of them go.
@Suite struct DictationChunksNextTests {
    @Test func twoSentencesGoOnceTheThirdIsFinished() {
        #expect(DictationChunks.next(phrases: [one, two], from: Place(0)) == nil)
        #expect(DictationChunks.next(phrases: [one, two, "Then comes"], from: Place(0)) == nil)
        #expect(DictationChunks.next(phrases: [one, two, three], from: Place(0)) == Place(0)..<Place(2))
        #expect(DictationChunks.next(phrases: [one, two, three, "A fourth"], from: Place(0)) == Place(0)..<Place(2))
    }

    @Test func threeAndFourGoOnceTheFifthIsFinished() {
        #expect(DictationChunks.next(phrases: [one, two, three, four], from: Place(2)) == nil)
        #expect(DictationChunks.next(phrases: [one, two, three, four, five], from: Place(2)) == Place(2)..<Place(4))
    }

    @Test func everythingButTheNewestGoesWhenMoreIsWaiting() {
        // They piled up while a chunk was at the model.
        #expect(DictationChunks.next(phrases: [one, two, three, four, five], from: Place(0)) == Place(0)..<Place(4))
    }

    @Test func shortSentencesCountToo() {
        let phrases = ["Hi there. How are you? I'm fine."]
        #expect(DictationChunks.next(phrases: phrases, from: Place(0)) == Place(0)..<Place(0, 22))
    }

    @Test func aSentenceEndInsideAPhraseSplitsIt() {
        let phrases = ["\(one) The second", "one follows. Then comes a third. A fourth"]
        let range = DictationChunks.next(phrases: phrases, from: Place(0))
        #expect(range == Place(0)..<Place(1, 12))
        #expect(DictationChunks.text(phrases: phrases, Place(0)..<Place(1, 12)) == "\(one) The second one follows.")
        // The next chunk starts inside that phrase.
        let more = phrases + ["is next. Five is the last. And"]
        let later = DictationChunks.next(phrases: more, from: Place(1, 12))
        #expect(later == Place(1, 12)..<Place(2, 8))
        #expect(DictationChunks.text(phrases: more, Place(1, 12)..<Place(2, 8)) == "Then comes a third. A fourth is next.")
    }

    @Test func aChunkCanStartAndEndInsideOnePhrase() {
        let phrases = ["\(one) \(two) \(three) \(four) \(five)"]
        let from = Place(0, one.count + 1 + two.count)
        let range = DictationChunks.next(phrases: phrases, from: from)
        #expect(range.map { DictationChunks.text(phrases: phrases, $0) } == "\(three) \(four)")
    }

    @Test func emptyPhrasesDoNotCount() {
        #expect(DictationChunks.next(phrases: [one, "", two, "", three], from: Place(0)) == Place(0)..<Place(3))
        #expect(DictationChunks.next(phrases: [one, "", two, ""], from: Place(0)) == nil)
    }

    @Test func fillersAreNoSentence() {
        #expect(DictationChunks.next(phrases: ["Um.", "Uh. Hmm.", one], from: Place(0)) == nil)
        // They go with the sentence after them.
        #expect(DictationChunks.next(phrases: ["Um. \(one)", two, "Um."], from: Place(0)) == nil)
        #expect(DictationChunks.next(phrases: ["Um. \(one)", two, three], from: Place(0)) == Place(0)..<Place(2))
    }

    @Test func nothingPastTheEnd() {
        #expect(DictationChunks.next(phrases: [one, two, three], from: Place(3)) == nil)
        #expect(DictationChunks.next(phrases: [], from: Place(0)) == nil)
    }
}

/// Whisper's periods are taken as they are, whatever the next word looks like.
@Suite struct DictationChunksPlainCountTests {
    @Test func aLowercaseNextWordStillEndsTheSentence() {
        let phrases = [one, "the second one follows.", "and so it goes on."]
        #expect(DictationChunks.next(phrases: phrases, from: Place(0)) == Place(0)..<Place(2))
        #expect(DictationChunks.next(phrases: [one, two, "Um, and so it goes on."], from: Place(0)) == Place(0)..<Place(2))
    }

    /// Phrases that start in lowercase, as Whisper writes most of them: chunks keep going all the way.
    @Test func lowercasePhrasesKeepSettling() {
        let phrases = (1...9).map { "so this is sentence number \($0)." }
        var ledger = DictationChunkLedger()
        var chunks: [String] = []
        for heard in 1...phrases.count {
            guard let chunk = ledger.take(phrases: Array(phrases.prefix(heard))) else { continue }
            chunks.append(chunk.raw)
            ledger.settle(chunk.raw)
        }
        #expect(chunks.count == 4)
        #expect(ledger.next == Place(8))
    }

    @Test func caselessScriptsAreNeverAContinuation() {
        #expect(!DictationChunks.startsLowercase("我們明天開會。"))
        #expect(!DictationChunks.startsLowercase("明日は会議です。"))
        #expect(!DictationChunks.startsLowercase("\"Hello\""))
        #expect(DictationChunks.startsLowercase("\"and then"))
    }

    @Test func chineseSplitsInsideAPhrase() {
        let phrases = ["我們明天早上開會。請大家準備", "好報告。會後我會寄出記錄。然後"]
        let range = DictationChunks.next(phrases: phrases, from: Place(0))
        #expect(range == Place(0)..<Place(1, 4))
        #expect(DictationChunks.next(phrases: ["你好。我很好！你呢？"], from: Place(0)) == Place(0)..<Place(0, 7))
    }
}

@Suite struct DictationChunksSentenceTests {
    @Test func sentenceEnds() {
        #expect(DictationChunks.endsSentence("Hi."))
        #expect(DictationChunks.endsSentence("Really?"))
        #expect(DictationChunks.endsSentence("He said \"no.\""))
        #expect(DictationChunks.endsSentence("我們明天開會。"))
        #expect(!DictationChunks.endsSentence("and then"))
        #expect(!DictationChunks.endsSentence("Wait..."))
        #expect(!DictationChunks.endsSentence("Wait…"))
    }

    @Test func sentenceCounts() {
        #expect(DictationChunks.sentenceCount("One. Two? Three!") == 3)
        #expect(DictationChunks.sentenceCount("Version 1.5 is out.") == 1)
        #expect(DictationChunks.sentenceCount("Well... okay.") == 1)
        #expect(DictationChunks.sentenceCount("你好。我很好。") == 2)
        #expect(DictationChunks.sentenceCount("no end here") == 0)
    }

    @Test func placesOfSentenceEnds() {
        #expect(DictationChunks.sentenceEnds(in: "Hi. He said \"no.\" Bye") == [3, 17])
        #expect(DictationChunks.sentenceEnds(in: "你好。我很好。") == [3, 7])
    }

    @Test func abbreviationsAreNoSentenceEnd() {
        #expect(DictationChunks.sentenceCount("I met Dr. Morgan at 9 a.m. on Monday.") == 1)
        #expect(DictationChunks.sentenceCount("J. Morgan called.") == 1)
        #expect(DictationChunks.sentenceCount("So am I. Good.") == 2)
    }
}

@Suite struct DictationChunksTextTests {
    @Test func readOnlyKeepsTheLastWords() {
        let words = (1...200).map { "w\($0)" }
        let out = DictationChunks.readOnly([words.joined(separator: " ")], words: 150)
        #expect(out?.split(separator: " ").count == 150)
        #expect(out?.hasPrefix("w51 ") == true)
        #expect(out?.hasSuffix("w200") == true)
    }

    @Test func readOnlyOfShortTextIsAllOfIt() {
        #expect(DictationChunks.readOnly(["Hello there.", "How are you?"]) == "Hello there. How are you?")
        #expect(DictationChunks.readOnly([]) == nil)
        #expect(DictationChunks.readOnly(["  "]) == nil)
    }

    @Test func readOnlyCapsChineseByCharacters() {
        let text = String(repeating: "我們開會。", count: 200)
        #expect(DictationChunks.readOnly([text], words: 10)?.count == 20)
    }

    @Test func joinsWithSpacesExceptBetweenChinese() {
        #expect(DictationChunks.join(["Hello.", " World. "]) == "Hello. World.")
        #expect(DictationChunks.join(["你好。", "我很好。"]) == "你好。我很好。")
        #expect(DictationChunks.join(["你好。", "OK then."]) == "你好。 OK then.")
        #expect(DictationChunks.join(["", "Only."]) == "Only.")
        // Line breaks at an edge go between the two, not at the ends.
        #expect(DictationChunks.join(["One.\n\n", "Two."]) == "One.\n\nTwo.")
        #expect(DictationChunks.join(["One.\n", "\n\nTwo.\n"]) == "One.\n\nTwo.")
        #expect(DictationChunks.join(["你好。\n", "", "我很好。"]) == "你好。\n我很好。")
        #expect(DictationChunks.join(["\nOne.", "Two.\n\n"], keepsEdges: true) == "\nOne. Two.\n\n")
    }
}

@Suite struct DictationChunkLedgerTests {
    @Test func takeSettleAndTakeAgain() {
        var ledger = DictationChunkLedger()
        let first = ledger.take(phrases: [one, two, three])
        #expect(first?.range == Place(0)..<Place(2))
        #expect(first?.raw == "\(one) \(two)")
        // One at a time.
        let second = ledger.take(phrases: [one, two, three, four, five])
        #expect(second == nil)
        ledger.settle("Cleaned one.")
        #expect(ledger.settledTexts == ["Cleaned one."])
        #expect(ledger.next == Place(2))
        #expect(ledger.inFlight == nil)
        let third = ledger.take(phrases: [one, two, three, four, five])
        #expect(third?.raw == "\(three) \(four)")
    }

    /// The user's log, 2026-12-21: talking on without pauses, about 22 words and two sentences a phrase,
    /// hardly any phrase ending where a sentence does. (The words are made up.)
    @Test func talkingOnWithoutPauses() {
        let phrases = [
            "okay so the first thing I looked at was the list. It loads much faster now and I like it. The part that",
            "still bothers me is the order of the rows. They should follow the date and not the name of the file.",
            "The second thing is the search box on the left. It works fine but it could be a little wider so that",
            "longer names fit in it without being cut off. I also tried the new button and it did what I expected",
            "it to do every time. That is all I have for today.",
        ]
        var ledger = DictationChunkLedger()
        var taken: [Int: String] = [:]  // phrases heard so far → the chunk sent then
        for heard in 1...phrases.count {
            guard let chunk = ledger.take(phrases: Array(phrases.prefix(heard))) else { continue }
            taken[heard] = chunk.raw
            ledger.settle("Cleaned.")
        }
        #expect(taken == [
            2: "okay so the first thing I looked at was the list. It loads much faster now and I like it. "
                + "The part that still bothers me is the order of the rows.",
            4: "They should follow the date and not the name of the file. The second thing is the search box on the left.",
            5: "It works fine but it could be a little wider so that longer names fit in it without being cut off. "
                + "I also tried the new button and it did what I expected it to do every time.",
        ])
        #expect(ledger.settled.last?.range.upperBound == Place(4, 20))
        // Nothing lost or doubled: the chunks and the tail are the whole dictation.
        let tail = ledger.tailPlan(phrases: byNumber(phrases), phraseCount: 5)
        #expect(LiveWords.joined(ledger.settled.map(\.raw) + (tail?.heard ?? [])) == LiveWords.joined(phrases))
    }

    @Test func failedChunkWaitsForAnotherSentenceAndStopsAfterTwo() {
        var ledger = DictationChunkLedger()
        _ = ledger.take(phrases: [one, two, three])
        ledger.fail()
        #expect(ledger.next == Place(0))
        #expect(!ledger.isStopped)
        // The same sentences again would likely fail the same way.
        let same = ledger.take(phrases: [one, two, three, "A fourth"])
        #expect(same == nil)
        let retry = ledger.take(phrases: [one, two, three, four])
        #expect(retry?.range == Place(0)..<Place(3))
        ledger.fail()
        #expect(ledger.isStopped)
        let after = ledger.take(phrases: [one, two, three, four, five])
        #expect(after == nil)
    }

    @Test func droppedChunkIsNotAFailure() {
        var ledger = DictationChunkLedger()
        _ = ledger.take(phrases: [one, two, three])
        ledger.drop()
        #expect(ledger.failures == 0)
        #expect(ledger.next == Place(0))
        #expect(ledger.settled.isEmpty)
    }

    @Test func finalPlanRedoesTheLastSettledChunk() {
        var ledger = DictationChunkLedger()
        let phrases = [one, two, three, four, five]
        #expect(ledger.finalPlan(phrases: [:]) == .init(kept: [], redoFrom: 0))
        _ = ledger.take(phrases: [one, two, three])
        ledger.settle("A.")
        #expect(ledger.finalPlan(phrases: byNumber(phrases)) == .init(kept: [], redoFrom: 0))
        _ = ledger.take(phrases: phrases)
        ledger.settle("B.")
        #expect(ledger.finalPlan(phrases: byNumber(phrases)) == .init(kept: ["A."], redoFrom: 2))
    }

    /// The last chunk starts inside phrase 1: its rest comes from the text, the audio from phrase 2 on.
    @Test func finalPlanWithASplitPhrase() {
        var ledger = DictationChunkLedger()
        let phrases = [one, "\(two) Then comes", "a third. \(four) \(five)"]
        _ = ledger.take(phrases: phrases)
        ledger.settle("A.")
        #expect(ledger.next == Place(2, 8 + 1 + four.count))
        ledger = DictationChunkLedger()
        _ = ledger.take(phrases: [one, "\(two) \(three) A fourth"])
        ledger.settle("A.")
        _ = ledger.take(phrases: [one, "\(two) \(three) A fourth", "is next. \(five)"])
        ledger.settle("B.")
        let all = byNumber([one, "\(two) \(three) A fourth", "is next. \(five)"])
        #expect(ledger.finalPlan(phrases: all) == .init(kept: ["A."], heard: "\(three) A fourth", redoFrom: 2))
        #expect(ledger.afterSettled(phrases: all) == (five, 3))
        #expect(ledger.tailPlan(phrases: all, phraseCount: 3)
                == .init(kept: ["A.", "B."], heard: [five], transcribeFrom: 3, phraseCount: 3))
    }

    @Test func tailOnlyAtLightAndStandardNotThoroughOrPolished() {
        #expect(DictationChunkLedger.endsWithTailOnly(.light))
        #expect(DictationChunkLedger.endsWithTailOnly(.standard))
        #expect(!DictationChunkLedger.endsWithTailOnly(.thorough))
        #expect(!DictationChunkLedger.endsWithTailOnly(.polished))
    }

    @Test func thoroughSitsBetweenStandardAndPolished() {
        // The settings slider's order.
        #expect(DictationPreset.allCases == [.light, .standard, .thorough, .polished])
    }

    @Test func tailPlanKeepsEverySettledChunkAndTakesThePhrasesAfter() {
        var ledger = DictationChunkLedger()
        #expect(ledger.tailPlan(phrases: [:], phraseCount: 0) == nil)
        _ = ledger.take(phrases: ["Hi there. How", "are you?", "Fine.", "And"])
        #expect(ledger.next == Place(2))
        ledger.settle("A.")
        // Phrases 3 and 4 arrived, 5 didn't (still at Whisper when the user stopped).
        let heard = [0: "Hi there. How", 1: "are you?", 2: "Fine.", 3: "And then.", 4: "Um, more."]
        let plan = ledger.tailPlan(phrases: heard, phraseCount: 6)
        #expect(plan == .init(kept: ["A."], heard: ["Fine.", "And then.", "Um, more."], transcribeFrom: 5, phraseCount: 6))
        #expect(plan?.onlyUncutLeft == false)
        // Everything cut arrived: only the speech after the last cut is left.
        let all = ledger.tailPlan(phrases: heard, phraseCount: 5)
        #expect(all?.heard == ["Fine.", "And then.", "Um, more."])
        #expect(all?.onlyUncutLeft == true)
        // Nothing after the chunk.
        let none = ledger.tailPlan(phrases: heard, phraseCount: 2)
        #expect(none == .init(kept: ["A."], heard: [], transcribeFrom: 2, phraseCount: 2))
    }

    @Test func aCorrectionCountsOnlyAtTheStartOfASentence() {
        for yes in ["Correction: it is Tuesday.", "Actually no, make that Tuesday.", "Thanks. Scratch that, it's at four.", "Wait, eight chairs, not six.",
                    "Sorry, I mean the cafe.", "好的。不對，是星期二。"] {
            #expect(DictationChunks.opensWithCorrection(yes), "\(yes)")
        }
        for no in ["Meet at three, no wait, four.", "I actually know the place.", "Wait for me there.", "Not today.",
                   "No waiting around.", "I'm sorry I missed it."] {
            #expect(!DictationChunks.opensWithCorrection(no), "\(no)")
        }
    }

    @Test func aLateCorrectionTakesTheLastChunksBack() {
        var ledger = DictationChunkLedger()
        #expect(ledger.reachingBack(tail: ["Actually no, Tuesday."]) == nil)
        var phrases = (0..<8).map { "Line \($0) is here." }
        for i in 0..<3 {
            let chunk = ledger.take(phrases: Array(phrases.prefix(3 + 2 * i)))
            #expect(chunk != nil)
            ledger.settle("C\(i).")
        }
        #expect(ledger.reachingBack(tail: ["Thanks a lot."]) == nil)
        let back = ledger.reachingBack(tail: ["Actually no, line three is gone."])
        #expect(back?.kept == ["C0."])
        #expect(back?.heard.count == 3)
        #expect(back?.heard.last == "Actually no, line three is gone.")
        // The correction itself was settled already.
        ledger = DictationChunkLedger()
        phrases[2] = "Scratch that, line one is gone."
        for n in [3, 5] {
            #expect(ledger.take(phrases: Array(phrases.prefix(n))) != nil)
            ledger.settle("C.")
        }
        #expect(ledger.reachingBack(tail: ["Thanks."])?.kept == [])
    }
}

@Suite struct LiveWordsChunkedTests {
    /// The chunk ends inside phrase 1: only its part of that phrase sweeps.
    private let phrases = [one, "\(two) \(three)", "Still"]

    private func parts(_ ledger: DictationChunkLedger, final: Bool = false) -> LiveWords.Parts {
        LiveWords.chunked(speaking: 3, whisper: byNumber(phrases), rough: [3: "going on"], ledger: ledger, final: final)
    }

    @Test func partsWhileAChunkIsAtTheModel() {
        var ledger = DictationChunkLedger()
        #expect(parts(ledger) == LiveWords.Parts(heard: LiveWords.joined(phrases), rough: "going on"))
        _ = ledger.take(phrases: phrases)
        #expect(parts(ledger) == LiveWords.Parts(cleaning: "\(one) \(two)", heard: "\(three) Still", rough: "going on"))
    }

    @Test func settledTextReplacesItsSentences() {
        var ledger = DictationChunkLedger()
        _ = ledger.take(phrases: phrases)
        ledger.settle("Cleaned.")
        #expect(parts(ledger) == LiveWords.Parts(settled: "Cleaned.", heard: "\(three) Still", rough: "going on"))
        let final = parts(ledger, final: true)
        #expect(final == LiveWords.Parts(redo: "Cleaned.", heard: "\(three) Still", rough: "going on"))
        #expect(final.all == "Cleaned. \(three) Still going on")
    }

    /// `cleaning` is only ever the chunk at the model while the user talks, and a chunk that
    /// failed, or was dropped at the stop, goes back to the live words (then swept with the tail).
    @Test func onlyTheChunkAtTheModelIsCleaning() {
        let phrases = [one, "\(two) \(three)", "\(four) \(five)"]
        func parts(_ ledger: DictationChunkLedger) -> LiveWords.Parts {
            LiveWords.chunked(speaking: 3, whisper: byNumber(phrases), rough: [:], ledger: ledger)
        }
        var ledger = DictationChunkLedger()
        _ = ledger.take(phrases: Array(phrases.prefix(2)))
        ledger.settle("Cleaned.")
        #expect(parts(ledger).cleaning.isEmpty)
        _ = ledger.take(phrases: phrases)
        #expect(parts(ledger) == LiveWords.Parts(settled: "Cleaned.", cleaning: "\(three) \(four)", heard: five))
        let back = LiveWords.Parts(settled: "Cleaned.", heard: "\(three) \(four) \(five)")
        var failed = ledger
        failed.fail()
        #expect(parts(failed) == back)
        var dropped = ledger
        dropped.drop()
        #expect(parts(dropped) == back)
    }
}

@Suite struct DictationChunksPauseReportTests {
    @Test func listsEachPhrasesPauseAndSentenceEnds() {
        let phrases = [0: "First one.", 1: "and then", 2: "More words here.", 3: "Last"]
        let pauses: [Int: Double] = [0: 0.52, 1: 0.61, 2: 1.4]
        let report = DictationChunks.pauseReport(phrases: phrases, pauses: pauses, count: 4)
        #expect(report == "phrases=4 sentenceEnds=2 endsPaused=1 endPauses=[0.52,1.40] midPauses=[0.61] "
            + "each=0:0.52S 1:0.61l 2:1.40S 3:cut")
    }
}
