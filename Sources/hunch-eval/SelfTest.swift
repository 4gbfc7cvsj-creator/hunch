// `selftest`: assertions for the harness's pure helpers (the executable has no XCTest target).
import Foundation
import HunchCore
import HunchPrompt
import HunchText

func runSelfTest() -> Int32 {
    var failures = 0
    func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1; printErr("FAIL: \(what)") }
    }
    check(percentile([], 0.5) == nil, "empty percentile")
    SessionSteer.selfTest(check)
    Drift.selfTest(check)
    KeptCalibration.selfTest(check)
    do {
        let long = String(repeating: "x", count: 30)
        func cap(_ text: String, _ screen: String) -> ReplayCase {
            ReplayCase(id: "cap-1", surface: .agentPrompt, tags: ["capture"], screen: screen, text: text)
        }
        let picked = captureCases([cap("first", long), cap("short screen", "x"), cap("first", long + "y")], minScreen: 20)
        check(picked.map(\.id) == ["real-01"] && picked.first?.screen == long + "y", "capture-cases keeps long, dedupes")
        check(picked.first?.tags == ["capture", "long", "real"], "capture-cases tags")
    }
    check(percentile([5, 1, 3, 2, 4], 0.5) == 3, "p50 of five")
    check(percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.95) == 10, "p95 of ten")
    check(percentile([7], 0.95) == 7, "single sample")

    check(firstWordMatches(expect: ["hearing"], before: "Looking forward to hea", completion: "ring from you"), "mid-word join")
    check(!firstWordMatches(expect: ["hearing"], before: "Looking forward to hea", completion: "d to"), "mid-word mismatch")
    check(firstWordMatches(expect: ["Student"], before: "I am a", completion: " student at"), "case-insensitive first word")
    check(!firstWordMatches(expect: ["stud"], before: "I am a", completion: " student"), "whole word only")
    check(firstWordMatches(expect: ["公园"], before: "我们一起去", completion: "公园玩"), "CJK prefix")
    check(!firstWordMatches(expect: ["x"], before: "a", completion: ""), "empty completion never matches")
    check(firstWord("  Hello, world") == "hello", "firstWord strips punctuation")

    let snips = [StyleSnippet(id: "a", text: "the kiln is booked saturday"), StyleSnippet(id: "b", text: "pushed the tidepool fix"),
                 StyleSnippet(id: "c", text: "nothing relevant here")]
    check(selectSnippets(StyleSetting(snippets: snips, k: 2, fill: false), before: "booked the kiln").map(\.id) == ["a"], "snippet overlap select")
    check(selectSnippets(StyleSetting(snippets: snips, k: 2, fill: true), before: "booked the kiln").map(\.id) == ["a", "b"], "snippet fill")
    check(selectSnippets(StyleSetting(snippets: snips, k: 0, fill: true), before: "kiln").isEmpty, "k=0 selects none")
    check(copiesSnippet("so the kiln is booked", snips) && !copiesSnippet("the kiln is", snips), "snippet copy detector")

    check(csvEscape("a,b") == "\"a,b\"", "csv comma quoting")
    check(csvEscape("say \"hi\"") == "\"say \"\"hi\"\"\"", "csv quote doubling")
    check(csvEscape("a\nb") == "a\\nb", "csv newline flattening")

    do {
        let cfg = try EvalConfig.parse(["length": "short", "decode": ["maxTokens": 9, "scoring": "mean"], "addBOS": false],
                                       fallbackName: "t")
        check(cfg.decode.maxWords == 2 && cfg.decode.minWords == 1, "length preset applied")
        check(cfg.decode.maxTokens == 9 && cfg.decode.scoring == .mean, "decode overrides applied")
        check(cfg.addBOS == false && cfg.framerOverride == nil, "addBOS and auto framer")
    } catch {
        check(false, "config parse threw \(error)")
    }
    check((try? EvalConfig.parse(["decode": ["bogus": 1]], fallbackName: "t")) == nil, "unknown decode key rejected")
    check((try? EvalConfig.parse(["wat": 1], fallbackName: "t")) == nil, "unknown top-level key rejected")

    let args = ParsedArgs(["--models", "a", "b", "--configs", "c", "--quick", "pos"], valueOptions: ["--models", "--configs"])
    check(args.values("--models") == ["a", "b"] && args.values("--configs") == ["c"], "multi-value options")
    check(args.flags.contains("--quick") && args.positionals == ["pos"], "flags and positionals")

    // PrefaceEcho (HunchText) keeps a copy of the framer header wording; fail when the framer gains/changes a phrase.
    let drift = prefaceDrift()
    check(drift.isEmpty, "PrefaceEcho built-ins out of step with DocumentFramer.prefacePhrases: \(drift.count) phrase(s) not caught : \(drift.joined(separator: " | "))")
    check(!DocumentFramer.prefacePhrases.isEmpty, "framer exposes preface phrases")
    let ctx = PostContext(before: "", after: "", requiredPrefix: "", allowNewlines: false, maxWords: 50)
    check(DefaultPostProcessor(classifier: NeverAIVoice(), prefaceTexts: [])
        .process("see you at the station tomorrow", meanLogProb: nil, context: ctx) == .show("see you at the station tomorrow"),
          "ordinary text is not a preface echo")
    check(isTraditionalText("謝謝你") == true && isTraditionalText("谢谢你") == false && isTraditionalText("hello") == nil,
          "traditional detection")

    // Replay typist: accepting matching words, shrinking on typed matches, hiding on a mismatch.
    var typist = Typist(prefix: "", text: "see you at the station tomorrow")
    for _ in 0..<7 { typist.typeNext() }                       // "see you"
    typist.show(" at the airport")
    check(typist.acceptMatching() == 2 && typist.before == "see you at the", "accepts matching words, stops at a mismatch")
    check(typist.ghost == " airport" && typist.keys == 9, "ghost keeps the rest; one key per accepted word")
    typist.typeNext()                                          // " " continues the ghost
    check(typist.ghost == "airport", "typed character shrinks the ghost")
    typist.typeNext()                                          // "s" ≠ "a"
    check(typist.ghost == nil, "mismatch hides the ghost")
    typist.show("tation tomorrow")
    check(typist.acceptMatching() == 2 && typist.done, "mid-word suggestion accepted to the end")
    check(typist.eventUnits == [2, 2] && typist.acceptKeys == 4, "accepted words counted per suggestion")
    check(abs(keystrokesSaved(characters: 31, keys: typist.keys) - Double(31 - typist.keys) / 31) < 1e-9,
          "keystrokes saved formula")
    var punct = Typist(prefix: "", text: "ok, sure")
    punct.typeNext(); punct.typeNext()
    punct.show(", sure thing")
    check(punct.acceptMatching() == 2 && punct.done, "punctuation is its own accept unit")
    var cjk = Typist(prefix: "", text: "我們明天見")
    cjk.typeNext(); cjk.typeNext()
    cjk.show("明天見面")
    check(cjk.acceptMatching() >= 1 && cjk.before.hasPrefix("我們明天"), "CJK words accepted")
    var blank = Typist(prefix: "", text: "abc")
    blank.show("   ")
    check(blank.ghost == nil && blank.acceptMatching() == 0, "blank suggestion shows nothing")
    let probeCases = (0..<10).map { ReplayCase(id: "c\($0)", surface: .chat, text: "one two three four five six seven eight") }
        + [ReplayCase(id: "code", surface: .code, text: "let names = users.map { $0.name }"),
           ReplayCase(id: "zh", surface: .chat, text: "好啊，那我們週六下午兩點在捷運站門口見")]
    let points = ratingPoints(probeCases, count: 6, seed: 2)
    let chars = { (i: Int) in Array(probeCases[i].text) }
    check(points.count == 6 && !points.contains { probeCases[$0.caseIndex].surface == .code }, "rating points skip code")
    check(points.filter { probeCases[$0.caseIndex].id == "zh" }.count == 1, "every Chinese case is in")
    check(points.filter { probeCases[$0.caseIndex].id != "zh" }.allSatisfy { chars($0.caseIndex)[$0.cut] == " " },
          "English cuts land on a space")
    check(ratingPoints(probeCases, count: 30, seed: 2).filter { probeCases[$0.caseIndex].id == "zh" }.count == 2,
          "two cuts per Chinese case on a full page")
    check(ratingPoints(probeCases, count: 6, seed: 2).map(\.cut) == points.map(\.cut), "rating points repeat for a seed")
    check(surfaceGuess(appKey: "com.tinyspeck.slackmacgap") == .chat && surfaceGuess(appKey: "mail.google.com") == .email
          && surfaceGuess(appKey: "claude.ai") == .agentPrompt, "history surface guess")

    // real-cases: accept spans, hash split, buckets.
    check(acceptedSpans(keys: Array("hi there ").map(String.init) + ["\t"] + Array("ok").map(String.init),
                        typed: "hi there my friend ok") == [9..<19], "accept span from keys with a tab")
    check(acceptedSpans(keys: Array("hello").map(String.init), typed: "hello") == [], "no tab, no accepted text")
    check(acceptedSpans(keys: Array("ab").map(String.init) + ["\u{8}", "c", "\t"], typed: "ac and more") == [2..<11], "backspace and trailing accept")
    check(acceptedSpans(keys: ["x", "\t", "q"], typed: "abc") == nil, "misaligned keys fail")
    check(cutFinal(typed: "see you at the pa", final: "see you at the pa", firstSpan: 16..<17) == "see you at the", "cut backs off a half word")
    check(fnv1a("a") == 0xaf63dc4c8601ec8c, "fnv1a known value")
    check(stratifiedSplit(ids: ["a", "b", "c", "d"]) == stratifiedSplit(ids: ["a", "b", "c", "d"]), "hash split is stable")
    check(Set(stratifiedSplit(ids: ["a", "b"]).values).count == 2, "split keeps both halves")
    check(bucketChoice(for: ReplayCase(id: "x", surface: .unknown, app: "Claude", text: "hello there friend"))?.0 == "aiPrompt", "bucket by app")
    check(bucketChoice(for: ReplayCase(id: "x", surface: .unknown, app: "Safari", domain: "www.reddit.com", text: "hello there friend"))?.1 == ["reddit"], "reddit tag")
    check(bucketChoice(for: ReplayCase(id: "x", surface: .code, text: "我們明天見面吧"))?.0 == "zhTrad", "Han text is the zh bucket")
    check(keepsEnough("a b c d e f g") && !keepsEnough("short text") && keepsEnough("我們明天見面"), "length rule")

    // replies-check: the automatic flags.
    do {
        let zh = ReplyThread(screen: "= Tuesday 8:52 PM\nAerial view\n没想到之前货车被拍到过")
        let en = ReplyChecks.flags(reply: "I don't know.", thread: zh, expect: MomentExpect(), surface: "chat")
        check(en.script.first?.hasPrefix("script:latin") == true, "english reply in a Chinese thread is flagged")
        check(ReplyChecks.flags(reply: "哈哈真的", thread: zh, expect: MomentExpect(), surface: "chat").script.isEmpty, "Han reply in a Han thread is fine")
        check(ReplyChecks.flags(reply: "这个很有趣", thread: zh, expect: MomentExpect(script: "han", hanVariant: "traditional"), surface: "chat")
            .script == ["script:simplified"], "simplified against a traditional expectation")
        let chat = ReplyThread(screen: "People who are still awake at 6 a.m\nlunch at 12:30?\nok\nwant to grab lunch at noon?")
        check(ReplyChecks.sideFlags(reply: "want to grab lunch at noon", thread: chat, expect: MomentExpect()) == ["side:parrots-newest"], "parrot of the newest line")
        check(ReplyChecks.sideFlags(reply: "People who are still awake", thread: chat, expect: MomentExpect()) == ["side:copies-screen"], "four words copied from the screen")
        check(ReplyChecks.sideFlags(reply: "Sure, noon works", thread: chat, expect: MomentExpect()).isEmpty, "a fine reply has no side flag")
        check(ReplyChecks.sideFlags(reply: "I owe you one", thread: chat, expect: MomentExpect(wrongSide: ["i owe you"])) == ["side:says-other-persons-line"], "wrong-side phrase")
        let mine = ReplyThread(screen: "= Sam\nwant to grab lunch?\n» sure, the usual place?\nDelivered")
        check(mine.lastIsWriter && ReplyChecks.sideFlags(reply: "Sounds good", thread: mine, expect: MomentExpect()) == ["side:writer-spoke-last"], "writer spoke last")
        check(ReplyChecks.sideFlags(reply: "Sounds good", thread: mine, expect: MomentExpect(shouldReply: true)).isEmpty, "expected reply after writer spoke")
        check(!ReplyChecks.shouldReply(MomentExpect(), thread: mine) && ReplyChecks.shouldReply(MomentExpect(), thread: chat), "default shouldReply")
        for meta in ["Here are the suggested replies:", "The last message from \"Them:\" is: ok", "Okay, I'll check the reference material",
                     "Them: sounds good", "Option 1: sure"] {
            check(!ReplyChecks.metaFlags(reply: meta, names: [], surface: "chat").isEmpty, "meta text flagged: \(meta)")
        }
        check(ReplyChecks.metaFlags(reply: "Sounds good, what are the options?", names: [], surface: "chat").isEmpty, "'options' in a plain reply is fine")
        check(ReplyChecks.metaFlags(reply: String(repeating: "word ", count: 30), names: [], surface: "chat") == ["meta:too-long"], "long chat reply")
        check(ReplyChecks.metaFlags(reply: "Jenni: sure", names: ["Jenni"], surface: "chat") == ["meta:label"], "name label")
        let m = Moment(id: "t", source: "s", app: nil, surface: "chat", screen: "~ Sam\nlunch?", windowTitle: nil, about: nil, length: nil,
                       screenTokens: nil, real: nil, expect: MomentExpect(script: "latin"))
        check(scoreMoment(m, run: 1, raw: "NONE", shown: [], ms: 1).usable == 0, "missed bubble is not usable")
        let none = Moment(id: "t", source: "s", app: nil, surface: "chat", screen: "doc", windowTitle: nil, about: nil, length: nil,
                          screenTokens: nil, real: nil, expect: MomentExpect(shouldReply: false))
        check(scoreMoment(none, run: 1, raw: "NONE", shown: [], ms: 1).usable == 1
              && scoreMoment(none, run: 1, raw: "Sure", shown: ["Sure"], ms: 1).usable == 0, "false bubble scores 0")
        let legacy = try? Moment.decode(line: #"{"id":"a","screen":"hi","minReplies":0,"traditional":true,"text":"yo"}"#, file: "f")
        check(legacy?.expect.shouldReply == false && legacy?.expect.hanVariant == "traditional" && legacy?.real == "yo", "write case read as a moment")
    }

    check(liveAppMatches(display: "Messages", bundle: "com.apple.MobileSMS") && liveAppMatches(display: "Google Chrome", bundle: "com.google.Chrome")
          && liveAppMatches(display: "Claude", bundle: "com.anthropic.claudefordesktop"), "live app names")
    check(cutBeforeAccepted("I think we should go now", accepted: ["should go"], minLength: 3) == "I think we", "cut before live accepted text")
    check(bucketChoice(for: ReplayCase(id: "x", surface: .unknown, app: "Safari", domain: "www.youtube.com", text: "hello there friend"))?.0 == "chat"
          && bucketChoice(for: ReplayCase(id: "x", surface: .unknown, app: "Safari", domain: "www.google.com", text: "hello there friend")) == nil, "site buckets")
    // Steering: one more letter skips a space on the way; two letters; the end of the text stops it.
    check(steerCut("see you there", from: 3, letters: 1) == 5 && steerCut("see you there", from: 4, letters: 2) == 6
          && steerCut("ok", from: 1, letters: 2) == nil && steerCut("我們明天見", from: 2, letters: 1) == 3, "steering cuts")
    check(sharedUnits(" focus on the core", " focus on role-based access") == 2 && sharedUnits(" for me.", " for me, how") == 1
          && sharedUnits("的事我幫你們", "的事我晚點") == 3 && sharedUnits("ice until", " ice") == 0, "shared opening words")
    do {
        let scores = [BandScore(moment: 1, step: nil, label: "A", accept: 3, closeness: 4, reason: nil),
                      BandScore(moment: 1, step: nil, label: "B", accept: 0, closeness: 1, reason: nil),
                      BandScore(moment: 1, step: 1, label: "B", accept: 0, closeness: 1, reason: nil)]
        let texts = ["1:0:A": " focus on the core", "1:0:B": " focus on role-based access", "1:1:B": " focus on role"]
        let (fixed, raised) = applySameStartRule(scores, texts: texts)
        check(fixed.map(\.accept) == [3, 2, 0] && raised == 1, "same-start rule raises a shared start, same step only")
    }
    do {
        // The eval's request comes from the app's builder: the case's place, screen and the profile's context.
        let c = ReplayCase(id: "t", surface: .chat, tags: nil, app: "Messages", domain: nil, windowTitle: "Jordan",
                           fieldLabel: "iMessage", screen: "Jordan\nare you coming?", clipboard: nil, prefix: nil,
                           text: "yes see you at 7", capturedAt: nil)
        let profile = ReplayProfile(name: "t", screen: true, windowTitle: true, clipboard: false, about: "Name: Alex.", styleExamples: 0, languages: ["en"], preferredHan: nil, screenTokenLimit: nil,
                                    persona: nil, clipboardFrom: nil)
        let r = replayRequest(c, profile: profile, before: "yes see", style: ["ok"], decode: replayDecode(ConfidenceOverrides()),
                              id: RequestID(1))
        check(r.input.surface == SurfaceKind.chat && r.input.windowTitle == "Jordan" && r.input.aboutWriter == "Name: Alex."
              && r.input.fieldLabel == "iMessage" && r.input.screenContext != nil && r.input.styleExamples == ["ok"]
              && r.input.appName == "Messages" && r.input.maxWords == r.decode.maxWords, "eval request through the app's builder")
    }
    check(meantText("hello there my friend", from: 5) == " there my friend" && meantText("done", from: 4) == ""
          && meantText("我們明天見", from: 2) == "明天見", "what the writer meant next")

    if failures == 0 { printOut("selftest: all checks passed") }
    return failures == 0 ? ExitCode.ok : ExitCode.failure
}
