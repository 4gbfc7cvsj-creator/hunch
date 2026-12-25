import HunchCore
import Testing
@testable import HunchText

@Suite struct DictationTextTests {
    @Test func scrubsNonSpeechMarkers() {
        #expect(DictationText.scrubTranscript(" [BLANK_AUDIO] ") == "")
        #expect(DictationText.scrubTranscript("Hello [Music] there (laughs)") == "Hello there")
        #expect(DictationText.scrubTranscript("Thanks for watching!") == "")
        #expect(DictationText.scrubTranscript("字幕由 Amara.org 社群提供") == "")
        // A real sentence that happens to contain the words stays.
        let long = "I told him thanks for watching the kids yesterday, it really helped us get the move done."
        #expect(DictationText.scrubTranscript(long) == long)
        #expect(DictationText.scrubTranscript("Thanks for watching. Please subscribe!") == "")
        #expect(DictationText.scrubTranscript("請不吝點贊 訂閱 轉發 打賞支持明鏡與點點欄目") == "")
        #expect(DictationText.scrubTranscript("Subtitles by the Amara.org community") == "")
        // Short real sentences that hold the words stay.
        for said in ["Thanks for watching the kids", "Please subscribe me to the newsletter",
                     "我想訂閱這個頻道", "訂閱", "Thanks for watching. See you at six."] {
            #expect(DictationText.scrubTranscript(said) == said)
        }
        #expect(DictationText.isEmptySpeech("Um. Uh..."))
        #expect(DictationText.isEmptySpeech("嗯"))
        #expect(!DictationText.isEmptySpeech("Um, hi"))
    }

    @Test func dropsFillerSoundsBeforeChunkCleanup() {
        #expect(DictationText.droppingFillers("Um. So I think we should go.") == "So I think we should go.")
        #expect(DictationText.droppingFillers("I was, um, thinking about it.") == "I was thinking about it.")
        #expect(DictationText.droppingFillers("Uh, can you send it? Umm, by Friday.") == "can you send it? by Friday.")
        #expect(DictationText.droppingFillers("It's fine, I guess, uh.") == "It's fine, I guess.")
        #expect(DictationText.droppingFillers("Hmm... let me check. Erm, okay.") == "let me check. okay.")
        #expect(DictationText.droppingFillers("I was um... thinking") == "I was thinking")
        // Words that only look like fillers stay.
        for said in ["Mm-hmm, that works.", "Bring an umbrella.", "Er hat gesagt, dass es geht.", "The UHD screen.",
                     "Hummus is good.", "我們明天 呃 三點開會"] {
            #expect(DictationText.droppingFillers(said) == said)
        }
        #expect(DictationText.droppingFillers("Um.") == "")
        // Units, names in capitals, and "um" where it is a word.
        for said in ["Cut it to 5 mm.", "Make it 12mm wide.", "The HMM model."] {
            #expect(DictationText.droppingFillers(said) == said)
        }
        let german = "Wir treffen uns um drei Uhr."
        #expect(DictationText.droppingFillers(german, language: "de") == german)
        #expect(DictationText.droppingFillers("Also, uh, um drei Uhr.", language: "de") == "Also um drei Uhr.")
        #expect(DictationText.droppingFillers("We meet, um, at three.", language: "en") == "We meet at three.")
    }

    @Test func aPhraseKeepsWordsThatOnlyLookInvented() {
        #expect(DictationText.scrubTranscript("Thanks for watching.", keepsPhantoms: true) == "Thanks for watching.")
        #expect(DictationText.scrubTranscript("[BLANK_AUDIO]", keepsPhantoms: true) == "")
    }

    @Test func breaksAtAChunksEdgesAreKept() {
        #expect(DictationText.keepingBreaks("That's the plan.", raw: "That's the plan. New paragraph.") == "That's the plan.\n\n")
        #expect(DictationText.keepingBreaks("Next is the budget.", raw: "New line. Next is the budget.") == "\nNext is the budget.")
        #expect(DictationText.keepingBreaks("我們走吧。", raw: "換行，我們走吧。") == "\n我們走吧。")
        // The cleanup took the words as words.
        for said in ["I need a new line.", "New line items are in."] {
            #expect(DictationText.keepingBreaks(said, raw: said) == said)
        }
        #expect(DictationText.keepingBreaks("The new line items are in.", raw: "New line items are in.") == "The new line items are in.")
        #expect(DictationText.isOnlyLayout("New paragraph."))
        #expect(!DictationText.isOnlyLayout("New paragraph, please."))
    }

    @Test func acceptsAnOrdinaryCleanup() {
        let said = "um so can you send me the the slides by thursday no wait friday"
        #expect(DictationText.check("Can you send me the slides by Friday?", transcript: said, textBefore: nil)
                == .accept("Can you send me the slides by Friday?"))
        // Wrappers and labels come off.
        #expect(DictationText.check("Cleaned transcript: <transcript>Hi there.</transcript>", transcript: "hi there",
                                    textBefore: nil) == .accept("Hi there."))
        #expect(DictationText.check("我們明天四點開會。", transcript: "我們明天 呃 三點開會 不對 四點開會 句號",
                                    textBefore: nil) == .accept("我們明天四點開會。"))
    }

    @Test func rejectsAnswersAndOtherDrift() {
        #expect(DictationText.check("  ", transcript: "hello", textBefore: nil) == .reject(.empty))
        // Answering the question instead of writing it down.
        let answer = "The capital of France is Paris. It has been the capital since the tenth century and is the "
            + "largest city in the country, home to about two million people."
        #expect(DictationText.check(answer, transcript: "what's the capital of france", textBefore: nil)
                == .reject(.tooLong))
        // Cut off or summarised.
        let said = "first we need to finish the onboarding screens then fix the crash on launch and after "
            + "that ship the beta to the testers on friday"
        #expect(DictationText.check("Finish onboarding.", transcript: said, textBefore: nil) == .reject(.tooShort))
        // The whole thing twice.
        let once = "Please send the updated contract to the legal team today"
        #expect(DictationText.check(once + " " + once, transcript: once.lowercased(), textBefore: nil)
                == .reject(.doubled))
        // Said twice for real: kept.
        #expect(DictationText.check(once + " " + once, transcript: once + " " + once, textBefore: nil)
                == .accept(once + " " + once))
        // The field's text copied in.
        let before = "Thanks for the notes from yesterday's planning meeting about the launch timeline."
        let copied = "Thanks for the notes from yesterday's planning meeting. Sounds good."
        #expect(DictationText.check(copied, transcript: "sounds good", textBefore: before) == .reject(.copiedContext))
        let saidMore = "sounds good to me and I think we can move ahead with the plan as written by the team"
        let copiedLong = "Thanks for the notes from yesterday's planning meeting. Sounds good to me, and I think we "
            + "can move ahead with the plan."
        #expect(DictationText.check(copiedLong, transcript: saidMore, textBefore: before) == .reject(.copiedContext))
    }

    @Test func fitsAfterTheFieldText() {
        #expect(DictationText.fitted("Hello", after: "") == "Hello")
        #expect(DictationText.fitted("Hello", after: "Done.") == " Hello")
        #expect(DictationText.fitted("Hello", after: "Done. ") == "Hello")
        #expect(DictationText.fitted("Hello", after: "line\n") == "Hello")
        #expect(DictationText.fitted(", then", after: "first") == ", then")
        #expect(DictationText.fitted("我們走吧", after: "好的。") == "我們走吧")
        #expect(DictationText.fitted("OK", after: "好的") == "OK")
        #expect(DictationText.fitted("name", after: "(") == "name")
    }

    @Test func fitsMidSentence() {
        // The caret before a word: a space after, and no period when the sentence carries on. (The
        // result is only the inserted text; the field keeps its own words around it.)
        #expect(DictationText.fitted("Really nice.", after: "a ", following: "day") == "Really nice ")
        #expect(DictationText.fitted("really nice", after: "a", following: "day") == " really nice ")
        #expect(DictationText.fitted("done.", after: "all ", following: " now") == "done")
        // The next word starts a sentence or a name: the period stays, a space is still added.
        #expect(DictationText.fitted("We're done.", after: "", following: "Then") == "We're done. ")
        #expect(DictationText.fitted("Wait...", after: "", following: "now") == "Wait... ")
        // Nothing after, a line break or punctuation after: as before.
        #expect(DictationText.fitted("Done.", after: "", following: "") == "Done.")
        #expect(DictationText.fitted("Done.", after: "", following: "\nnext") == "Done.")
        #expect(DictationText.fitted("well", after: "", following: ", then") == "well")
        #expect(DictationText.fitted("我們", after: "", following: "走吧") == "我們")
    }

    @Test func rawTranscriptLosesItsSentenceCapitalMidSentence() {
        #expect(DictationText.fitted("Tomorrow at noon.", after: "see you", raw: true) == " tomorrow at noon.")
        #expect(DictationText.fitted("Then we left", after: "first,", raw: true) == " then we left")
        // Only the raw path, and only inside a sentence.
        #expect(DictationText.fitted("Tomorrow at noon.", after: "see you") == " Tomorrow at noon.")
        #expect(DictationText.fitted("Tomorrow at noon.", after: "Done.", raw: true) == " Tomorrow at noon.")
        #expect(DictationText.fitted("Tomorrow at noon.", after: "", raw: true) == "Tomorrow at noon.")
        // "I", acronyms, inner capitals and known names keep theirs.
        #expect(DictationText.fitted("I think so", after: "and", raw: true) == " I think so")
        #expect(DictationText.fitted("I'm in", after: "and", raw: true) == " I'm in")
        #expect(DictationText.fitted("NASA called", after: "and", raw: true) == " NASA called")
        #expect(DictationText.fitted("iOS works", after: "and", raw: true) == " iOS works")
        #expect(DictationText.fitted("Alex said yes", after: "and", raw: true, names: ["Alex Morgan"])
                == " Alex said yes")
        #expect(DictationText.fitted("Alex said yes", after: "and", raw: true, names: ["Alex"]) == " Alex said yes")
    }

    @Test func lowercaseTermsFromTheScreen() {
        let screen = "Run kubectl apply on the csv export. Kubernetes reads kubectl config; Alex Morgan owns nginx."
        let known: Set<String> = ["run", "apply", "on", "the", "export", "reads", "config", "owns"]
        let words = ScreenWords(text: screen, isMisspelled: { !known.contains($0) })
        let names = DictationText.names(in: screen)
        let terms = DictationText.screenTerms(in: screen, words: words, names: names)
        #expect(terms.contains("kubectl"))
        // Capitalized names are names() business; everyday words aren't terms.
        #expect(!terms.contains("kubernetes") && !terms.contains("alex") && !terms.contains("the"))
        #expect(DictationText.screenTerms(in: screen, words: .empty, names: names).isEmpty)
    }

    @Test func namesFromTitlesAndScreens() {
        #expect(DictationText.names(in: "Re: Q3 Roadmap with Alex Morgan — Inbox") == ["Q3 Roadmap", "Alex Morgan"])
        let screen = "Hi Jordan, the Hunch build for iOS is ready. Jordan said GPT-5 runs fine on the M4. "
            + "The team met on Monday."
        let names = DictationText.names(in: screen)
        #expect(names.first == "Jordan")
        #expect(names.contains("Hunch") && names.contains("iOS") && names.contains("GPT-5") && names.contains("M4"))
        #expect(!names.contains("The") && !names.contains("Monday") && !names.contains("Hi"))
        #expect(DictationText.names(in: "我們今天開會").isEmpty)
        #expect(DictationText.names(in: String(repeating: "Alpha Beta ", count: 10), limit: 1).count == 1)
    }
}
