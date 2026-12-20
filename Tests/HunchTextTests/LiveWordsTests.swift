import Testing
@testable import HunchText

@Suite struct LiveWordsPreviewTests {
    @Test func roughWordsWhileWhisperWorks() {
        let preview = LiveWords.preview(speaking: 0, whisper: [:], rough: [0: "Transcript ion"])
        #expect(preview == LiveWords.Preview(heard: "", rough: "Transcript ion"))
    }

    @Test func whisperTextReplacesItsPhrasesRoughWords() {
        let preview = LiveWords.preview(speaking: 2, whisper: [0: "The live transcription"],
                                        rough: [0: "Transcript ion", 1: "in dication dictation", 2: "and voice"])
        #expect(preview == LiveWords.Preview(heard: "The live transcription",
                                             rough: "in dication dictation and voice"))
    }

    @Test func emptyPhrasesLeaveNoGaps() {
        let preview = LiveWords.preview(speaking: 2, whisper: [0: "Hello there.", 1: ""], rough: [0: "Hello there", 2: " "])
        #expect(preview == LiveWords.Preview(heard: "Hello there.", rough: ""))
    }

    @Test func whisperTextOnlyCountsInOrder() {
        // Whisper works through phrases in order; a later phrase's text alone isn't shown as heard.
        let preview = LiveWords.preview(speaking: 1, whisper: [1: "world"], rough: [0: "hello", 1: "word"])
        #expect(preview == LiveWords.Preview(heard: "", rough: "hello word"))
    }

    @Test func nothingYet() {
        #expect(LiveWords.preview(speaking: 0, whisper: [:], rough: [:]).isEmpty)
    }
}

@Suite struct LiveWordsContinuationTests {
    @Test func spaceAfterAWord() {
        #expect(LiveWords.continuation("and now I'm dictating", after: "I typed this by hand") == " and now I'm dictating")
    }

    @Test func noSpaceAfterSpaceOrNothing() {
        #expect(LiveWords.continuation("and now", after: "by hand ") == "and now")
        #expect(LiveWords.continuation("and now", after: "line one\n") == "and now")
        #expect(LiveWords.continuation("Hello", after: "") == "Hello")
    }

    @Test func punctuationHugsTheWordBefore() {
        #expect(LiveWords.continuation(", and then", after: "by hand") == ", and then")
        #expect(LiveWords.continuation(".", after: "by hand") == ".")
        #expect(LiveWords.continuation("? Maybe", after: "really") == "? Maybe")
    }

    @Test func nothingToShow() {
        #expect(LiveWords.continuation("", after: "by hand") == "")
    }
}

@Suite struct LiveWordsBoxTextTests {
    @Test func typedTextThenTheDictation() {
        #expect(LiveWords.boxText(typed: "I typed this by hand", heard: "and now I'm dictating", rough: "until the end")
                == "I typed this by hand and now I'm dictating until the end")
    }

    @Test func noDoubleSpaces() {
        #expect(LiveWords.boxText(typed: "by hand ", heard: " and now", rough: "") == "by hand and now")
    }

    @Test func emptyPartsLeftOut() {
        #expect(LiveWords.boxText(typed: "", heard: "", rough: "how are") == "how are")
        #expect(LiveWords.boxText(typed: "by hand", heard: "", rough: "how are") == "by hand how are")
    }
}
