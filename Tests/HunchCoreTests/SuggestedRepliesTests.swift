import Foundation
import Testing
@testable import HunchCore

@Suite struct SuggestedRepliesTests {
    // MARK: Parsing

    @Test func oneReplyPerLineInAnyListStyle() {
        #expect(SuggestedReplies.parse("Yes, Thursday works.\nNo, I'm away that week.\nMaybe, let me check.")
                == ["Yes, Thursday works.", "No, I'm away that week.", "Maybe, let me check."])
        #expect(SuggestedReplies.parse("1. Done testing, it all works.\n2) Skip testing for now.")
                == ["Done testing, it all works.", "Skip testing for now."])
        #expect(SuggestedReplies.parse("- \"Go ahead with the spec.\"\n* “Change the delay slider first.”\n• Looks good!")
                == ["Go ahead with the spec.", "Change the delay slider first.", "Looks good!"])
        #expect(SuggestedReplies.parse("(1) Tea, please.\n(2) Coffee, please.") == ["Tea, please.", "Coffee, please."])
    }

    @Test func headingsBlanksFencesAndDuplicatesAreDropped() {
        let raw = "Here are three replies:\n```\n\n**Yes, see you at 3.**\nyes, see you at 3.\nNo, can we do 4?\n```"
        #expect(SuggestedReplies.parse(raw) == ["Yes, see you at 3.", "No, can we do 4?"])
    }

    @Test func atMostThree() {
        #expect(SuggestedReplies.parse("a\nb\nc\nd\ne").count == 3)
    }

    @Test func noneMeansNothingToReplyTo() {
        #expect(SuggestedReplies.parse("NONE").isEmpty)
        #expect(SuggestedReplies.parse("None.").isEmpty)
        #expect(SuggestedReplies.parse("  \n").isEmpty)
    }

    @Test func traditionalChineseRepliesKeepTheirText() {
        let raw = "1．好啊，週四下午三點可以。\n2、不行，我那天要開會。\n「再看看，我確認一下行程。」"
        #expect(SuggestedReplies.parse(raw) == ["好啊，週四下午三點可以。", "不行，我那天要開會。", "再看看，我確認一下行程。"])
        #expect(SuggestedReplies.parse("回覆：\n可以。") == ["可以。"])
    }

    @Test func numbersInsideARelyStay() {
        #expect(SuggestedReplies.parse("3pm works for me.") == ["3pm works for me."])
        #expect(SuggestedReplies.parse("2026 is fine.") == ["2026 is fine."])
    }

    // MARK: Picker

    @Test func nothingIsHighlightedUntilTabThenItWraps() {
        var p = ReplyPicker(replies: ["a", "b", "c"])
        #expect(p.highlighted == nil && p.chosen == nil)
        p.next()
        #expect(p.chosen == "a")
        p.next(); p.next()
        #expect(p.chosen == "c")
        p.next()
        #expect(p.chosen == "a")
    }

    @Test func lengthFollowsThePreset() {
        let r = ReplyRequest(length: .long)
        #expect(r.minWords == 4 && r.maxWords == 7)
        #expect(ReplyRequest(length: .ultra).maxTokens <= 400)
    }

    // MARK: Gate

    private let app = AppIdentity(bundleID: "com.example.chat", pid: 7, localizedName: "Chat")
    private let field = FieldID(pid: 7, elementHash: 1, generation: 1)

    private func context(_ before: String = "", after: String = "", surface: SurfaceKind = .chat,
                         selection: Int = 0, marked: Bool = false) -> TextContext {
        TextContext(app: app, field: field, before: before, after: after, selectionLength: selection,
                    hasMarkedText: marked, metadata: FieldMetadata(surface: surface), contentSignature: 0)
    }

    private func offers(_ c: TextContext, featureOn: Bool = true, suggestionsOn: Bool = true,
                        policy: AppPolicy = .default) -> Bool {
        SuggestedRepliesGate.mayOffer(featureOn: featureOn, suggestionsOn: suggestionsOn, screenGlobally: true, context: c,
                                      policy: policy)
    }

    @Test func onlyInAnEmptyFieldWithEverythingOn() {
        #expect(offers(context()))
        #expect(offers(context(" \n")))
        #expect(!offers(context("H")))
        #expect(!offers(context(after: "draft")))
        #expect(!offers(context(), featureOn: false))
        #expect(!offers(context(), suggestionsOn: false))
    }

    @Test func perAppSwitchKeepsRepliesOut() {
        #expect(!offers(context(), policy: AppPolicy(suggestedRepliesAllowed: false)))
        #expect(SuggestedRepliesGate.whyNot(featureOn: true, suggestionsOn: true, screenGlobally: true, context: context(),
                                            policy: AppPolicy(suggestedRepliesAllowed: false)) == "replies off for this app")
    }

    @Test func whyNotNeverSaysTheText() {
        #expect(SuggestedRepliesGate.whyNot(featureOn: true, suggestionsOn: true, screenGlobally: true, context: context("secret"),
                                            policy: .default) == "field has text (6 characters, no placeholder, no label)")
    }

    // Discord's empty box holds U+FEFF and a newline; some web editors report their placeholder as
    // the value.
    @Test func invisibleCharactersAndPlaceholderCountAsEmpty() {
        #expect(offers(context("\u{FEFF}\n")))
        #expect(offers(context("\u{200B}")))
        var c = context(after: "Ask ChatGPT\n")
        #expect(!offers(c))
        c.metadata.placeholder = "Ask ChatGPT"
        #expect(offers(c))
        c.metadata.placeholder = nil
        c.metadata.label = "Ask ChatGPT Ask ChatGPT"   // ChatGPT names it only in its title and description
        #expect(offers(c))
        c.metadata.label = "Ask"
        #expect(!offers(c))
        #expect(BlankText.trimmed("\u{FEFF} hi\u{200B}\n") == "hi")
    }

    @Test func notInShellsSelectionsOrCompositionOrBlockedPlaces() {
        #expect(!offers(context(surface: .shell)))
        #expect(!offers(context(selection: 3)))
        #expect(!offers(context(marked: true)))
        var off = AppPolicy.default
        off.enabled = false
        #expect(!offers(context(), policy: off))
        var noScreen = AppPolicy.default
        noScreen.screenContextAllowed = false
        #expect(!offers(context(), policy: noScreen))
        var secure = AppPolicy.default
        secure.secureExcluded = true
        #expect(!offers(context(), policy: secure))
    }
}

@Suite struct SuggestedRepliesScreenTests {
    private let chat = "Jordan: Morning! Did you see the slides?\nMe: Yes, they look great.\nJordan: Are you free Thursday at 3 for the review?"

    @Test func aRereadWithAFewMisreadWordsIsTheSameScreen() {
        let reread = chat.replacingOccurrences(of: "slides", with: "slidos").replacingOccurrences(of: "great", with: "qreat")
        #expect(SuggestedReplies.sameScreen(reread, chat))
    }

    @Test func aNewMessageIsAChange() {
        let newer = chat + "\nJordan: Actually, can we move it to Friday morning instead? The room is booked Thursday."
        #expect(!SuggestedReplies.sameScreen(newer, chat))
        #expect(!SuggestedReplies.sameScreen(chat, nil))
    }
}

@Suite struct SuggestedRepliesDiagnosticsTests {
    @Test func similarityIsOneForTheSameReadAndLowForANewMessage() {
        let chat = "Jordan: Are you free Thursday at 3 for the review?"
        #expect(SuggestedReplies.screenSimilarity(chat, chat) == 1)
        #expect(SuggestedReplies.screenSimilarity("", "") == 1)
        #expect(SuggestedReplies.screenSimilarity(chat, "Priya: Lunch tomorrow somewhere near the office?") < 0.2)
    }

    @Test func theConsoleListsTheRepliesTheAppRead() {
        var request = WriteRequest(id: RequestID(7), mode: .write, source: "", shape: .message,
                                   context: PromptInput(before: "", screenContext: "Jordan: Free Thursday?"))
        request.context.screenTokenLimit = 1000
        let replies = ReplyRequest(minWords: 4, maxWords: 8)
        let sections = DiagnosticSections.forReplies(request, replies: replies, raw: "1. Yes, Thursday works.\n2. No, sorry.")
        let read = sections.first { $0.title == "Replies read from the model's text" }
        #expect(read?.items.map(\.text) == ["Yes, Thursday works.", "No, sorry."])
        let asked = sections.first { $0.title == "Request" }
        #expect(asked?.items.contains { $0.text == "1000 tokens" } == true)
        let none = DiagnosticSections.forReplies(request, replies: replies, raw: "NONE")
        #expect(none.last?.items.first?.text.hasPrefix("None") == true)
    }

    @Test func aBubbleFateReadsAsItsDetailAndListsAsItsSummary() {
        let fate = DiagnosticFate.replies(summary: "inserted #2", detail: "inserted reply 2 of 3 with Return after 2 Tabs")
        #expect(fate.summary == "inserted #2")
        #expect(fate.text.hasPrefix("inserted reply 2"))
        #expect(DiagnosticKind.suggestedReplies.title == "Quick replies")
    }
}

@Suite struct ReplyScoringTests {
    private func steps(_ pieces: [(String, Float, Float)]) -> [ReplyStep] {
        pieces.map { ReplyStep(bytes: Array($0.0.utf8), logProb: $0.1, stopLogProb: $0.2) }
    }

    @Test func eachReplyGetsItsConfidenceAndTheChanceOfStoppingBeforeIt() {
        let scores = ReplyScoring.score(steps([
            ("Done", 0, -9), (" testing", 0, -9), ("\n", 0, -6),
            ("Skip", log(0.5), -9), (" testing", log(0.5), -9), ("\n", 0, log(0.3)),
            ("Let", log(0.4), -9), (" me check", log(0.4), -9),
        ]))
        #expect(scores.map(\.reply) == ["Done testing", "Skip testing", "Let me check"])
        #expect(scores[0].stopChance == nil)
        #expect(abs(scores[0].confidence - 1) < 1e-6)
        #expect(abs(scores[1].confidence - 0.5) < 1e-6)
        #expect(abs((scores[2].stopChance ?? 0) - 0.3) < 1e-6)
    }

    @Test func aWeakLastReplyIsDroppedButNeverBelowTwo() {
        let a = ReplyScore(reply: "Done testing", confidence: 0.9, stopChance: nil)
        let b = ReplyScore(reply: "Skip testing", confidence: 0.9, stopChance: 0)
        let nearlyStopped = ReplyScore(reply: "Let me check", confidence: 0.9, stopChance: 0.3)
        let unsure = ReplyScore(reply: "Let me check", confidence: 0.4, stopChance: 0)
        let fine = ReplyScore(reply: "Let me check", confidence: 0.8, stopChance: 0.05)
        let three = ["Done testing", "Skip testing", "Let me check"]
        #expect(ReplyScoring.keep(three, scores: [a, b, nearlyStopped]).replies.count == 2)
        #expect(ReplyScoring.keep(three, scores: [a, b, unsure]).dropped == unsure)
        #expect(ReplyScoring.keep(three, scores: [a, b, fine]).replies == three)
        #expect(ReplyScoring.keep(Array(three.prefix(2)), scores: [a, nearlyStopped]).replies.count == 2)
        #expect(ReplyScoring.keep(three, scores: []).replies == three)   // an endpoint: no scores
    }
}

@Test func arrowsStepBetweenRepliesAndStopAtTheEnds() {
    var p = ReplyPicker(replies: ["a", "b", "c"])
    p.step(forward: true)
    #expect(p.highlighted == nil)  // nothing until Tab picks one
    p.next()
    p.step(forward: false)
    #expect(p.highlighted == 0)
    p.step(forward: true); p.step(forward: true); p.step(forward: true)
    #expect(p.highlighted == 2)
    p.step(forward: false)
    #expect(p.chosen == "b")
}

@Suite struct SpeakerLabelReplyTests {
    // MARK: Speaker labels (2026-11-27: "Me: The app sends learned…" in Claude desktop)

    @Test func speakerLabelsAreTakenOffReplies() {
        #expect(SuggestedReplies.parse("Me: The app sends learned words.\nMe: The model gets them.\n- Me: Sure.")
                == ["The app sends learned words.", "The model gets them.", "Sure."])
        #expect(SuggestedReplies.parse("\"Me: Sounds good\"\nThem: ok") == ["Sounds good", "ok"])
        // The next turn written after mine is dropped.
        #expect(SuggestedReplies.parse("Sure, 7 works. Them: Great!") == ["Sure, 7 works."])
        // A sender name from the screen counts; ordinary words before a colon don't.
        #expect(SuggestedReplies.parse("Riley: on my way", labels: SpeakerLabel.labels(inScreen: "Me: hi\nRiley: where?"))
                == ["on my way"])
        #expect(SuggestedReplies.parse("Note: I'll be late") == ["Note: I'll be late"])
        #expect(SuggestedReplies.parse("Meet at 5: works?") == ["Meet at 5: works?"])
    }

    @Test func screenLabelsNeedAChatOrARepeat() {
        #expect(SpeakerLabel.labels(inScreen: "One gap left: the learned words\nJudges: steering") == ["Me", "Them"])
        #expect(SpeakerLabel.labels(inScreen: "Riley: hey\nRiley: you up?").contains("Riley"))
        // code-review-3 P2-4: email headers are not speakers.
        #expect(SpeakerLabel.labels(inScreen: "From: Alex Morgan\nTo: Jamie Fox\nSubject: Q3 plan\nHi Jamie,")
                == ["Me", "Them"])
        #expect(SpeakerLabel.labels(inScreen: "Me: hey\nJordan Lee: yes").contains("Jordan Lee"))
        // Times and bullets are never labels.
        #expect(SpeakerLabel.labels(inScreen: "Me: hi\n5:05 PM\n• Profile: built") == ["Me", "Them"])
        #expect(SpeakerLabel.nextTurnStart(in: "Theme: dark") == nil)
        #expect(SpeakerLabel.stripLeading("Me:") == "Me:")
    }

    @Test func headingsInsideAMessageAreNotSpeakers() {
        // 2026-12-19: a line of their message that looks like a label is not a new speaker.
        let screen = "Me: which one?\nThem: Soft Dome.\nOne additional thought: animate it.\nNote: keep it subtle."
        #expect(SpeakerLabel.labels(inScreen: screen) == ["Me", "Them"])
        #expect(SpeakerLabel.nextTurnStart(in: "sounds good. One additional thought: no",
                                           labels: SpeakerLabel.labels(inScreen: screen)) == nil)
        // A name still counts once, and any label seen twice stays as before.
        #expect(SpeakerLabel.labels(inScreen: "Me: hi\nSam Rivera: hey").contains("Sam Rivera"))
        #expect(SpeakerLabel.labels(inScreen: "Me: hi\nUpdate: one\nUpdate: two").contains("Update"))
    }
}

@Test func keepFirstDropsRepliesThatDidNotFit() {
    var p = ReplyPicker(replies: ["a", "b", "c"])
    p.next(); p.next(); p.next()
    p.keepFirst(2)
    #expect(p.replies == ["a", "b"] && p.highlighted == 1)
    p.next()
    #expect(p.highlighted == 0)
}

@Test func guardDropsTaskTalkAndParrots() {
    let screen = "~ Riley 11/5/26, 4:29 PM\nDistinguished gentleman cat"
    #expect(ReplyGuard.filter(["Distinguished gentleman cat", "Hello there"], screen: screen).kept == ["Hello there"])
    let talk = ["Okay, I'll check the reference material for the last message", "好的，我理解了。请提供参考材料", "Sounds good"]
    #expect(ReplyGuard.filter(talk, screen: "Them: dinner?").kept == ["Sounds good"])
    // Repeating an offered choice is an answer.
    #expect(ReplyGuard.filter(["The light purple one"], screen: "Them: the siamese or the light purple one?").kept.count == 1)
    // Agreeing in other words is kept; short lines are never parrots.
    #expect(ReplyGuard.filter(["Siamese is so cute", "Yes!"], screen: "Them: Siamese\nThem: looks like my cat").kept.count == 2)
    // My own line isn't theirs.
    #expect(ReplyGuard.filter(["see you at five then"], screen: "Me: see you at five then").kept.count == 1)
}

@Test func replyGuardComparesOnlyWithTheNewestSpeaker() {
    let screen = "Nora: Sunday works for me\nSam: what about you, Alex?"
    #expect(ReplyGuard.filter(["Sunday works for me"], screen: screen).kept == ["Sunday works for me"])
    #expect(ReplyGuard.filter(["What about you, Alex?"], screen: screen).kept.isEmpty)
    #expect(ReplyGuard.newestLines("Nora: hi\nSam: one\nSam: two") == ["two", "one"])
}

/// Job 59 (2026-12-01): in Claude desktop the assistant's closing request sits above status lines, so it was
/// past the newest three lines and its repeat got through.
@Test func replyGuardCatchesAParrotAboveAnAppsStatusLines() {
    let screen = """
    Hunch is now the test build: current master plus the reply gate, switched on. Tests pass
    and the app is running. I haven't seen the gate decide on a real bubble yet; that needs
    your hand test.
    Tell me how the gate feels once you've used it for a while.
    Done testing Skip testing
    cache
    Idle
    139.2M J283k tokens
    """
    let replies = ["Tell me how the gate feels once you've used it.", "I will use it for a while and report back."]
    #expect(ReplyGuard.filter(replies, screen: screen).kept == ["I will use it for a while and report back."])
    #expect(ReplyGuard.filter(replies, screen: screen, parrot: .newestLines).kept.count == 2)
}

@Test func replyGuardKeepsOptionsAndAnswersFurtherUp() {
    // Short option lines further up are choices a reply may copy.
    let options = "Which layout?\nSheet over grid (Recommended)\nSplit view, grid left\nOther\nSubmit\ncache\nIdle\n12k tokens"
    #expect(ReplyGuard.filter(["Sheet over grid (Recommended)"], screen: options).kept.count == 1)
    // A yes/no question restated as an instruction answers it; repeating the question doesn't.
    let ask = "Should I turn on both screen-stability switches by default?\nDone\ncache\nIdle\n12k tokens"
    #expect(ReplyGuard.filter(["Turn on both screen-stability switches by default."], screen: ask).kept.count == 1)
    #expect(ReplyGuard.filter(["Should I turn on both screen-stability switches by default?"], screen: ask).kept.isEmpty)
    // My own message ends their newest message.
    #expect(ReplyGuard.newestMessage("Them: one\nMe: ok\nThem: two\nThem: three\nMe: hm") == ["three", "two"])
}

/// Messages, 2026-12-01: under their new question the bubble offered their older "gottt ittty" back.
@Test func replyGuardDropsAnExactCopyOfAnEarlierShortLine() {
    let screen = """
    Me: yeah no, the shop doesn't take that card anyway
    I'll just pay cash when I pick it up.
    Them: gottt ittty
    Today 9:48 AM
    hey, the book club asked if we could host next friday
    and what snacks we might bring?
    """
    #expect(ReplyGuard.filter(["gottt ittty", "Sure, how many people?"], screen: screen).kept == ["Sure, how many people?"])
    // Echoing their newest line, and short replies, stay.
    #expect(ReplyGuard.filter(["hahaha"], screen: "Me: and then it fell over\nThem: hahaha").kept == ["hahaha"])
    #expect(ReplyGuard.filter(["ok"], screen: "Them: ok\nThem: see you at 5").kept == ["ok"])
}

/// 2026-12-19, Claude desktop: the bubble offered the assistant's closing question back.
@Test func replyGuardDropsASentenceLiftedOutOfTheirMessage() {
    let screen = """
    Me: can we be any faster?
    Them: The gap comes from waiting for a pause. A faster recognizer could fill it. Want me to add it as a setting so you can compare?
    """
    let r = ReplyGuard.filter(["Want me to add it as a setting so you can compare?", "Yes, add it as a setting"], screen: screen)
    #expect(r.kept == ["Yes, add it as a setting"])
    // Restating their yes/no question without the question mark is an answer.
    #expect(ReplyGuard.filter(["Add it as a setting so I can compare."],
                              screen: "Them: Should I add it as a setting so you can compare?").kept.count == 1)
}

@Test func replyLengthCurveGrowsPastTheFreeWords() {
    let c = ReplyLengthCurve(freeWords: 4, perWord: 0.6, power: 1.5)
    #expect(c.endBonus(words: 4) == 0)
    #expect(c.endBonus(words: 5) > 0)
    #expect(c.endBonus(words: 9) > 2 * c.endBonus(words: 6))
    #expect(ReplyLengthCurve.words(inLastLine: "Sure, see you\nI can bring the board") == 5)
    #expect(ReplyLengthCurve.words(inLastLine: "好的我馬上到") == 3)
    #expect(ReplyLengthCurve.endsReply(Array("\n".utf8)[...]))
    #expect(ReplyLengthCurve.endsReply(Array(" !".utf8)[...]))
    #expect(!ReplyLengthCurve.endsReply(Array(" the".utf8)[...]))
}

/// 2026-12-19, a Chinese work chat: the replies described the task instead of answering.
@Test func replyGuardDropsChineseTaskTalk() {
    let r = ReplyGuard.filter(["好的，我會幫你找出最新的訊息並根據你的指示生成最可能的", "目標訊息： \"加到 wheniwork\"",
                               "要求： 回覆這個訊息", "好的，我晚點加"], screen: "Them: 新员工记得帮我加到 wheniwork哦")
    #expect(r.kept == ["好的，我晚點加"])
}

@Test func replyRepeatingWhatIJustSaidIsDropped() {
    let screen = "Alex Morgan: are we still on for tonight?\nMe: Sounds good, see you at 6\nAlex Morgan: wait which place?"
    let mine = ReplyGuard.myNewestLine(screen)
    #expect(mine == ["Sounds good, see you at 6"])
    let r = ReplyGuard.filter(["Sounds good, see you at 6!", "The taco place on Main"], screen: screen, mine: mine)
    #expect(r.kept == ["The taco place on Main"])
    // Without it, as before.
    #expect(ReplyGuard.filter(["Sounds good, see you at 6!"], screen: screen).kept.count == 1)
    #expect(ReplyGuard.myNewestLine("Alex Morgan: hi").isEmpty)
}

@Test func finishedExchangeInALabeledChat() {
    #expect(ReplyGuard.finishedExchange("Alex Morgan: can you send the file?\nMe: Sent!\nAlex Morgan: ok thanks!"))
    #expect(ReplyGuard.finishedExchange("Me: see you at 6\nAlex Morgan: See ya \u{1F44B}"))
    #expect(ReplyGuard.finishedExchange("Me: done\nAlex Morgan: \u{1F44D}"))
    #expect(ReplyGuard.finishedExchange("Me: on my way\nAlex Morgan: okk thanksss"))
    // A real message, several of theirs, nothing of mine before, or no labels: not judged finished.
    #expect(!ReplyGuard.finishedExchange("Me: done\nAlex Morgan: thanks! can you also send the slides?"))
    #expect(!ReplyGuard.finishedExchange("Me: done\nAlex Morgan: ok\nAlex Morgan: one more thing"))
    // A run of one speaker is labeled once: the unlabeled line is their next message.
    #expect(!ReplyGuard.finishedExchange("Me: I'll get milk\nAlex Morgan: ok\nwhich brand do you want?"))
    #expect(!ReplyGuard.finishedExchange("Me: done\nAlex Morgan: ok\none more thing"))
    #expect(ReplyGuard.finishedExchange("Me: done\nAlex Morgan: ok\nthanks!"))
    #expect(ReplyGuard.finishedExchange("Me: done\nAlex Morgan: ok\nRead 9:43 PM"))
    // Asked or proposed, not closed.
    #expect(!ReplyGuard.finishedExchange("Me: when?\nAlex Morgan: 5:30 ok?"))
    #expect(!ReplyGuard.finishedExchange("Me: almost there\nAlex Morgan: done?"))
    #expect(!ReplyGuard.finishedExchange("Alex Morgan: thanks"))
    #expect(!ReplyGuard.finishedExchange("ok thanks"))
    // The newest message is mine: that's `newestIsMine`'s case, not this one.
    #expect(!ReplyGuard.finishedExchange("Alex Morgan: thanks\nMe: np"))
}

@Test func aChoiceReplyMayCopyTheOption() {
    let screen = "Alex Morgan: Which one?\n- Keep the old layout for existing users only\n- Switch everyone over right now"
    let replies = ["Keep the old layout for existing users only", "Switch everyone over right now"]
    #expect(ReplyGuard.filter(replies, screen: screen, kind: .choice).kept == replies)
}

@Test func myNewestLineHasTheUnlabeledLinesOfTheRun() {
    #expect(ReplyGuard.myNewestLine("Me: on my way\nsee you at 6\nAlex Morgan: ok\nbring snacks") == ["on my way", "see you at 6"])
}
