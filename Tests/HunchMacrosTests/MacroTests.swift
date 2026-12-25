import Foundation
import HunchCore
import Testing
@testable import HunchMacros

/// Thursday 2026-12-03 15:30 UTC, US English.
private let env: MacroEnvironment = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 30))!
    return MacroEnvironment(now: now, calendar: calendar, locale: Locale(identifier: "en_US"),
                            clipboard: { "copied" })
}()

private func detect(_ before: String, _ settings: MacroSettings = MacroSettings(),
                    models: [PromptModel] = []) -> MacroMatch? {
    MacroDetector.detect(before: before, settings: settings, models: models, environment: env)
}

private func inserted(_ before: String, _ settings: MacroSettings = MacroSettings()) -> String? {
    guard case .insert(let text, _)? = detect(before, settings)?.action else { return nil }
    return text
}

@Suite struct MacroMathTests {
    @Test func basics() {
        #expect(MacroMath.evaluate("5+5") == 10)
        #expect(MacroMath.evaluate("5+5=") == 10)
        #expect(MacroMath.evaluate("(3+4)*2") == 14)
        #expect(MacroMath.evaluate("2^3^2") == 512)
        #expect(MacroMath.evaluate("-3 + 1") == -2)
        #expect(MacroMath.evaluate("10/4") == 2.5)
        #expect(MacroMath.evaluate("3x4") == 12)
        #expect(MacroMath.evaluate("8 ÷ 2 × 3") == 12)
        #expect(MacroMath.evaluate("15%") == 0.15)
        #expect(MacroMath.evaluate("15% of 80") == 12)
    }

    @Test func notCalculations() {
        #expect(MacroMath.evaluate("5") == nil)        // bare number
        #expect(MacroMath.evaluate("5/0") == nil)
        #expect(MacroMath.evaluate("5+") == nil)
        #expect(MacroMath.evaluate("(5+5") == nil)
        #expect(MacroMath.evaluate("abc") == nil)
        #expect(MacroMath.evaluate("5+x") == nil)
    }

    @Test func formatting() {
        #expect(MacroMath.format(10) == "10")
        #expect(MacroMath.format(2.5) == "2.5")
        #expect(MacroMath.format(1.0 / 3) == "0.3333333333")
        #expect(MacroMath.format(-4) == "-4")
    }
}

@Suite struct MacroUnitTests {
    @Test func conversions() {
        #expect(MacroUnits.evaluate("10km to mi") == "6.21 mi")
        #expect(MacroUnits.evaluate("10 km -> mi") == "6.21 mi")
        #expect(MacroUnits.evaluate("212f to c") == "100 °C")
        #expect(MacroUnits.evaluate("1 lb in g") == "453.59 g")
        #expect(MacroUnits.evaluate("3 cups to ml")?.hasSuffix(" ml") == true)
        #expect(MacroUnits.evaluate("6 feet to cm") == "182.88 cm")
        #expect(MacroUnits.evaluate("12in to cm") == "30.48 cm")
    }

    @Test func mismatchedOrUnknown() {
        #expect(MacroUnits.evaluate("10 km to kg") == nil)
        #expect(MacroUnits.evaluate("10 km to bananas") == nil)
        #expect(MacroUnits.evaluate("km to mi") == nil)
        #expect(MacroUnits.evaluate("10 km") == nil)
    }
}

@Suite struct MacroDateTests {
    private func date(_ q: String) -> String? {
        MacroDates.evaluate(q, now: env.now, calendar: env.calendar, locale: env.locale)
    }

    @Test func keywords() {
        #expect(date("today") == "Dec 3, 2026")
        #expect(date("tmrw") == "Dec 4, 2026")
        #expect(date("yesterday") == "Dec 2, 2026")
        #expect(date("today iso") == "2026-12-03")
        #expect(date("now 24h") == "15:30")
        #expect(date("today long") == "Thursday, December 3, 2026")
    }

    /// Job 131: codes agreed with the user 2026-12-04. Clock: Thursday Dec 3 2026, 15:30, en_US.
    @Test func customCodes() {
        #expect(date("today mmdd") == "12/03")
        #expect(date("next fri mmmdd") == "Dec 04")
        #expect(date("+8d mmmdd") == "Dec 11")
        #expect(date("today mmmd") == "Dec 3")
        #expect(date("today mmmm d") == "December 3")
        #expect(date("today ddd") == "Thu")
        #expect(date("today dddd") == "Thursday")
        #expect(date("today yyyy") == "2026")
        #expect(date("today yy") == "26")
        // Punctuation: as written.
        #expect(date("today mm-dd") == "12-03")
        #expect(date("today dd.mm.yyyy") == "03.12.2026")
        #expect(date("today mmm d, yyyy") == "Dec 3, 2026")
        #expect(date("today yyyy/mm/dd") == "2026/12/03")
        // Time: mm is minutes after an hour code or before seconds.
        #expect(date("now hhmm") == "03:30\u{202F}PM")   // hh is padded, h is not
        #expect(date("now hmm") == "3:30\u{202F}PM")
        #expect(date("now h:mm") == "3:30 PM")
        #expect(date("now hh:mm 24h") == "15:30")
        #expect(date("now h:mm:ss") == "3:30:00 PM")
        #expect(date("tmrw mmmd hmm") == "Dec 4 3:30\u{202F}PM")
        // Not codes: the old formats and plain words still work.
        #expect(date("today iso") == "2026-12-03")
        #expect(date("now 24h") == "15:30")
        #expect(date("next-fri") == "Dec 4, 2026")
        #expect(date("today mmmmm") == nil)
        #expect(date("today yyy") == nil)
        #expect(date("mmdd") == nil)
    }

    @Test func customCodesFollowTheRegion() {
        let gb = MacroDates.evaluate("today mmdd", now: env.now, calendar: env.calendar, locale: Locale(identifier: "en_GB"))
        #expect(gb == "03/12")
        let de = MacroDates.evaluate("now hmm", now: env.now, calendar: env.calendar, locale: Locale(identifier: "de_DE"))
        #expect(de == "15:30")
    }

    @Test func weekdaysAndOffsets() {
        #expect(date("fri") == "Dec 4, 2026")
        #expect(date("thu") == "Dec 3, 2026")
        #expect(date("next thu") == "Dec 10, 2026")
        #expect(date("next-fri") == "Dec 4, 2026")
        #expect(date("last thu") == "Nov 26, 2026")
        #expect(date("+3d") == "Dec 6, 2026")
        #expect(date("-2w") == "Nov 19, 2026")
        #expect(date("+1m") == "Jan 3, 2027")
    }

    @Test func notDates() {
        #expect(date("th") == nil)
        #expect(date("hello") == nil)
        #expect(date("+3x") == nil)
    }
}

@Suite struct MacroDetectorTests {
    @Test func triggerBoundaries() {
        #expect(inserted("/5+5") == "10")
        #expect(inserted("total: /5+5") == "10")
        #expect(inserted("line one\n/today") == "Dec 3, 2026")
        #expect(detect("and/or") == nil)
        #expect(detect("see http://x") == nil)
        #expect(detect("1/2") == nil)
        #expect(detect("cd ~/path") == nil)
        #expect(detect("a / b") == nil)
        #expect(detect("/giphy cats") == nil)        // an app's own command: no result, left alone
        #expect(detect("/remind me") == nil)
        #expect(detect("/5") == nil)
    }

    @Test func traditionalChineseBefore() {
        #expect(inserted("總共 /5*3") == "15")
        #expect(inserted("明天見 /tmrw") == "Dec 4, 2026")
        let m = detect("總共 /5*3")
        #expect(m?.typed == "/5*3")
    }

    @Test func displayAndTyped() {
        let m = detect("pay /10 km to mi")
        #expect(m?.typed == "/10 km to mi")
        #expect(m?.display == "  → 6.21 mi")
        #expect(detect("/7*6")?.display == "  = 42")
    }

    @Test func customTriggers() {
        var s = MacroSettings()
        s.setTrigger("=", for: .math)
        #expect(inserted("/5+5", s) == nil)
        #expect(inserted("=5+5", s) == "10")
        #expect(inserted("/today", s) == "Dec 3, 2026")
        s.setTrigger("", for: .dates)    // off
        #expect(inserted("/today", s) == nil)
        s.enabled = false
        #expect(inserted("=5+5", s) == nil)
    }

    @Test func snippets() {
        var s = MacroSettings()
        s.snippets = [MacroSnippet(name: "sig", text: "Best,\nAlex Morgan"),
                      MacroSnippet(name: "addr", text: "Hi {cursor}, today is {date}"),
                      MacroSnippet(name: "clip", text: "[{clipboard}]")]
        #expect(inserted("thanks /sig", s) == "Best,\nAlex Morgan")
        #expect(inserted("/clip", s) == "[copied]")
        s.snippets.append(MacroSnippet(name: "stamp", text: "On {date mmdd} at {time h:mm 24h}"))
        #expect(inserted("/stamp", s) == "On 12/03 at 15:30")
        guard case .insert(let text, let back)? = detect("/addr", s)?.action else {
            Issue.record("no snippet")
            return
        }
        #expect(text == "Hi , today is Dec 3, 2026")
        #expect(back == ", today is Dec 3, 2026".count)
        // Part of a name completes it.
        let partial = detect("/si", s)
        #expect(partial?.display.hasPrefix("g  → Best, …") == true)
        #expect(partial?.typed == "/si")
    }

    @Test func cursorPlacement() {
        var s = MacroSettings()
        s.snippets = [MacroSnippet(name: "top", text: "{cursor}\nLine 2\nLine 3"),
                      MacroSnippet(name: "mid", text: "Dear Sam,\n{cursor}\nBest"),
                      MacroSnippet(name: "end", text: "Line 1\nLine 2{cursor}"),
                      MacroSnippet(name: "two", text: "a{cursor}b{cursor}c")]
        func action(_ typed: String) -> (String, Int)? {
            guard case .insert(let text, let back)? = detect(typed, s)?.action else { return nil }
            return (text, back)
        }
        // At the start, alone on its line: caret on the empty first line, above Line 2.
        #expect(action("/top")?.0 == "\nLine 2\nLine 3")
        #expect(action("/top")?.1 == "\nLine 2\nLine 3".count)
        #expect(action("/mid")?.0 == "Dear Sam,\n\nBest")
        #expect(action("/mid")?.1 == "\nBest".count)
        #expect(action("/end")?.1 == 0)
        // Only the first counts; later ones are dropped.
        #expect(action("/two")?.0 == "abc")
        #expect(action("/two")?.1 == 2)
        // The whole trigger is replaced.
        #expect(detect("note /top", s)?.typed == "/top")
    }

    @Test func insertCheck() {
        let cleared = MacroInsertCheck.expectedBefore("hi /test", deleteCount: 5)
        #expect(cleared == "hi ")
        #expect(MacroInsertCheck.shows(cleared, readBefore: "hi ", readIsCut: false))
        // A Backspace still on its way: not yet.
        #expect(!MacroInsertCheck.shows(cleared, readBefore: "hi /tes", readIsCut: false))
        #expect(!MacroInsertCheck.shows(cleared, readBefore: "hi /", readIsCut: false))
        // Empty field once the trigger is gone.
        #expect(MacroInsertCheck.shows("", readBefore: "", readIsCut: false))
        #expect(!MacroInsertCheck.shows("", readBefore: "/", readIsCut: false))
        let full = MacroInsertCheck.expectedBefore("/test", deleteCount: 5, inserted: "\nLine 2\nLine 3")
        #expect(MacroInsertCheck.shows(full, readBefore: "\rLine 2\r\nLine 3", readIsCut: false))
        #expect(!MacroInsertCheck.shows(full, readBefore: "", readIsCut: false))
        // A cut read: only the last part is there.
        #expect(MacroInsertCheck.shows("long text then hi ", readBefore: "then hi ", readIsCut: true))
        #expect(!MacroInsertCheck.shows("long text then hi ", readBefore: "then hi /te", readIsCut: true))
    }

    @Test func snippetWinsOverCommand() {
        var s = MacroSettings()
        s.snippets = [MacroSnippet(name: "fix", text: "mine")]
        #expect(inserted("hello /fix", s) == "mine")
    }

    @Test func commands() {
        let s = MacroSettings()
        guard case .command(let command, let input, let span)? = detect("hello wrold /fix", s)?.action else {
            Issue.record("no command")
            return
        }
        #expect(command.name == "fix")
        #expect(input == "hello wrold")
        #expect(span == "hello wrold /fix")
        #expect(detect("hello wrold /fix", s)?.display == "  ⇥ Fix grammar")
        // Nothing to work on: no hint.
        #expect(detect("/fix", s) == nil)
        // Paragraph only: earlier lines stay.
        if case .command(_, let input, let span)? = detect("first\nsecond /fix", s)?.action {
            #expect(input == "second")
            #expect(span == "second /fix")
        } else {
            Issue.record("no paragraph command")
        }
        // tldr reads everything above and inserts in place of the trigger only.
        if case .command(_, let input, let span)? = detect("a\nb\n/tldr", s)?.action {
            #expect(input == "a\nb")
            #expect(span == "/tldr")
        } else {
            Issue.record("no tldr")
        }
        // Partial name lists the other matches.
        let partial = detect("text /f", s)
        #expect(partial?.display == "ix  ⇥ Fix grammar   · /formal")
    }

    @Test func screenCommandsInAnEmptyField() {
        let s = MacroSettings()
        var screen = env
        screen.hasScreen = true
        func run(_ before: String, _ e: MacroEnvironment) -> MacroMatch? {
            MacroDetector.detect(before: before, settings: s, models: [], environment: e)
        }
        // /tldr reads the screen: it runs with nothing before it when there's a screen read.
        guard case .command(let command, let input, let span)? = run("/tldr", screen)?.action else {
            Issue.record("no screen tldr")
            return
        }
        #expect(command.name == "tldr" && input.isEmpty && span == "/tldr")
        #expect(run("\n/tldr", screen) != nil)
        // No screen read, or a command that doesn't read the screen: nothing to work on.
        #expect(run("/tldr", env) == nil)
        #expect(run("/fix", screen) == nil)
        // The prompt then has the screen and no empty text section.
        let prompt = command.prompt(for: "", screen: "Sam: lunch?")
        #expect(prompt.contains("Sam: lunch?") && !prompt.contains("Text:"))
    }

    @Test func ask() {
        let claude = PromptModel(name: "Claude", source: .local)
        #expect(claude.command == "claude")
        guard case .ask(let model, let prompt)? = detect("/claude what's a good title?", models: [claude])?.action else {
            Issue.record("no ask")
            return
        }
        #expect(model.name == "Claude")
        #expect(prompt == "what's a good title?")
        if case .ask(_, let prompt)? = detect("/claude", models: [claude])?.action {
            #expect(prompt.isEmpty)
        } else {
            Issue.record("no bare ask")
        }
        #expect(detect("/claudex hi", models: [claude]) == nil)
        #expect(detect("/cla", models: [claude])?.display == "ude  ⇥ Ask Claude")
        // A nearer macro inside the prompt wins.
        #expect(detect("/claude convert /5+5", models: [claude])?.kind == .math)
    }

    @Test func oldPromptModelFilesGetANameFromTheirTitle() throws {
        let json = #"{"id":"6D0A3C52-1F0B-4B8E-9C11-0000000000AA","name":"My GPT!","prefix":"$\\","source":{"local":{}}}"#
        let model = try JSONDecoder().decode(PromptModel.self, from: Data(json.utf8))
        #expect(model.command == "mygpt")
    }

    @Test func reviewDefaults() throws {
        let byName = Dictionary(uniqueKeysWithValues: ModelMacro.builtIns.map { ($0.name, $0.review) })
        #expect(byName == ["fix": false, "formal": false, "shorter": false, "tldr": true])
        // Saved before the setting existed: a built-in takes its own default, a user's command reviews.
        let fix = ModelMacro.builtIns[0]
        let saved = #"{"id":"\#(fix.id.uuidString)","name":"fix","label":"Fix","instruction":"x","source":{"local":{}}}"#
        #expect(try JSONDecoder().decode(ModelMacro.self, from: Data(saved.utf8)).review == false)
        let mine = #"{"id":"6D0A3C52-1F0B-4B8E-9C11-0000000000BB","name":"mine","label":"M","instruction":"x"}"#
        #expect(try JSONDecoder().decode(ModelMacro.self, from: Data(mine.utf8)).review == true)
    }

    @Test func readsScreenDefaults() throws {
        let on = ModelMacro.builtIns.filter(\.readsScreen).map(\.name)
        #expect(on == ["tldr"])
        // Saved before the setting: /tldr reads the screen, its unedited old text moves to the new one.
        let tldr = ModelMacro.builtIns[3]
        // JSON-escaped quotes, as saved.
        let old = #"Summarize this text in one short sentence that starts with \"TL;DR:\". Use the text's language."#
        let saved = #"{"id":"\#(tldr.id.uuidString)","name":"tldr","label":"Summary","instruction":"\#(old)"}"#
        let decoded = try JSONDecoder().decode(ModelMacro.self, from: Data(saved.utf8))
        #expect(decoded.readsScreen)
        #expect(decoded.instruction == tldr.instruction)
        // An edited instruction stays; a user's command doesn't read the screen.
        let edited = #"{"id":"\#(tldr.id.uuidString)","name":"tldr","label":"S","instruction":"Mine"}"#
        #expect(try JSONDecoder().decode(ModelMacro.self, from: Data(edited.utf8)).instruction == "Mine")
        let mine = #"{"id":"6D0A3C52-1F0B-4B8E-9C11-0000000000BB","name":"mine","label":"M","instruction":"x"}"#
        #expect(try JSONDecoder().decode(ModelMacro.self, from: Data(mine.utf8)).readsScreen == false)
        // Round trip keeps the choice.
        var off = tldr
        off.readsScreen = false
        #expect(try JSONDecoder().decode(ModelMacro.self, from: JSONEncoder().encode(off)).readsScreen == false)
    }

    @Test func screenInPrompt() {
        var command = ModelMacro(name: "reply", label: "Reply", instruction: "Answer.", readsScreen: true)
        let prompt = command.prompt(for: "ok", screen: "Sam: lunch?")
        #expect(prompt.contains("On screen"))
        #expect(prompt.range(of: "Sam: lunch?")!.lowerBound < prompt.range(of: "Text:\nok")!.lowerBound)
        #expect(!command.prompt(for: "ok", screen: "  \n").contains("On screen"))
        #expect(!command.prompt(for: "ok", screen: nil).contains("On screen"))
        let long = String(repeating: "a", count: 5_000) + "NEAR"
        let kept = command.prompt(for: "ok", screen: long)
        #expect(kept.contains("NEAR") && kept.count < 4_200)
        command.readsScreen = false
        #expect(command.prompt(for: "ok", screen: "Sam: lunch?") == "Answer.\n\nReply with only the result, nothing else.\n\nText:\nok")
    }

    @Test func settingsDecodeWithBuiltIns() throws {
        let s = try JSONDecoder().decode(MacroSettings.self, from: Data("{}".utf8))
        #expect(s.enabled)
        #expect(s.commands.map(\.name) == ["fix", "formal", "shorter", "tldr"])
        #expect(s.trigger(for: .math) == "/")
    }
}

@Suite struct MacroCandidateListTests {
    private func list(_ before: String, _ s: MacroSettings, models: [PromptModel] = []) -> [MacroMatch] {
        MacroDetector.candidates(before: before, settings: s, models: models, environment: env)
    }

    private var settings: MacroSettings {
        var s = MacroSettings()
        s.commands = []
        s.snippets = [MacroSnippet(name: "sig", text: "Best,\nAlex Morgan"),
                      MacroSnippet(name: "signoff", text: "Cheers"),
                      MacroSnippet(name: "mysig", text: "— Alex"),
                      MacroSnippet(name: "addr", text: "1 Main St")]
        return s
    }

    @Test func prefixThenContains() {
        let rows = list("hi /si", settings)
        #expect(rows.map(\.title) == ["/sig", "/signoff", "/mysig"])
        #expect(rows.map(\.detail) == ["Best, …", "Cheers", "— Alex"])
        // The first row is what the ghost completes on its own.
        #expect(rows.first?.action == MacroDetector.detect(before: "hi /si", settings: settings, models: [],
                                                           environment: env)?.action)
        // The list's ghost has no "· others" tail.
        #expect(rows.first?.display == "g  → Best, …")
        #expect(rows.allSatisfy { $0.typed == "/si" })
    }

    @Test func exactFirst() {
        #expect(list("/sig", settings).map(\.title) == ["/sig", "/signoff", "/mysig"])
    }

    @Test func containsOnly() {
        // No name starts with "ysi": the contained match shows, its ghost naming it.
        let rows = list("/ysi", settings)
        #expect(rows.count == 1)
        #expect(rows.first?.display.hasPrefix("  /mysig  → ") == true)
        #expect(MacroDetector.detect(before: "/ysi", settings: settings, models: [], environment: env)?.title == "/mysig")
        // One letter never matches inside a name (an app's own slash command keeps it).
        #expect(list("/y", settings).isEmpty)
    }

    @Test func singleResults() {
        // A lone match, dates and math stay single ghosts.
        #expect(list("/add", settings).count == 1)
        // A name result carries its title (apps with their own list hide those); dates and math don't.
        #expect(list("/add", settings).first?.title == "/addr")
        #expect(list("/today", MacroSettings()).first?.title == "")
        #expect(list("/7*6", MacroSettings()).first?.title == "")
        #expect(list("/today", MacroSettings()).count == 1)
        #expect(list("/7*6", MacroSettings()).count == 1)
        #expect(list("/zz", settings).isEmpty)
    }

    @Test func limitAndAsk() {
        var s = settings
        s.snippets = (1...12).map { MacroSnippet(name: "note\($0)", text: "n\($0)") }
        #expect(list("/note", s).count == MacroDetector.listLimit)
        let model = PromptModel(name: "Notes AI", source: .local, command: "notesai")
        let rows = list("/notes", s, models: [model])
        #expect(rows.map(\.title) == ["/notesai"])
        #expect(rows.first?.detail == "Ask Notes AI")
    }
}

@Suite struct MacroKindSwitchTests {
    @Test func emptyTriggerFromOlderFilesBecomesOff() throws {
        let json = #"{"enabled":true,"triggers":{"math":"","units":">"}}"#
        let s = try JSONDecoder().decode(MacroSettings.self, from: Data(json.utf8))
        #expect(!s.isOn(.math) && s.trigger(for: .math) == "/")
        #expect(s.isOn(.units) && s.trigger(for: .units) == ">")
    }

    @Test func offKindIsNotDetected() {
        var s = MacroSettings()
        s.setOn(false, for: .math)
        #expect(inserted("/12*7", s.effective()) == nil)
        #expect(inserted("/12*7", MacroSettings().effective()) == "84")
    }

    @Test func appTriggerOverridesGeneral() {
        let s = MacroSettings().effective(triggers: ["math": "="])
        #expect(inserted("=12*7", s) == "84")
        #expect(inserted("/12*7", s) == nil)
    }

    @Test func kindsOnRoundTrips() throws {
        var s = MacroSettings()
        s.setOn(false, for: .ask)
        let back = try JSONDecoder().decode(MacroSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s && !back.isOn(.ask))
    }
}


// MARK: - Review fixes (engine)

private let enUS = Locale(identifier: "en_US")
private let deDE = Locale(identifier: "de_DE")

@Suite struct MacroMathFixTests {
    @Test func unaryMinusBindsLooserThanPower() {
        #expect(MacroMath.evaluate("-2^2") == -4)
        #expect(MacroMath.evaluate("(-2)^2") == 4)
        #expect(MacroMath.evaluate("2^-1") == 0.5)
        #expect(MacroMath.evaluate("2*-3") == -6)
        #expect(MacroMath.evaluate("2^3^2") == 512)
    }

    @Test func percentAddsAndSubtracts() {
        #expect(MacroMath.evaluate("200+10%") == 220)
        #expect(MacroMath.evaluate("100-10%") == 90)
        #expect(MacroMath.evaluate("10% of 50") == 5)
        #expect(MacroMath.evaluate("15%") == 0.15)
        #expect(MacroMath.evaluate("200+10%*2") == 200.2)   // only a bare percent adjusts the left side
        #expect(MacroMath.evaluate("200+10% of 50") == 205)
    }

    @Test func fixedNotation() {
        #expect(MacroMath.format(12345678902.5) == "12345678902.5")
        #expect(MacroMath.format(MacroMath.evaluate("12345678901.5+1")!) == "12345678902.5")
        #expect(MacroMath.format(0.00001234) == "0.00001234")
        #expect(MacroMath.format(1e-6) == "0.000001")
        #expect(MacroMath.format(1e10) == "10000000000")
        #expect(MacroMath.format(123456789012345678) == "123456789012345680")
        #expect(MacroMath.format(1.0 / 3) == "0.3333333333")
        #expect(MacroMath.format(0.1 + 0.2) == "0.3")
        #expect(!MacroMath.format(1.5e12 + 0.25).contains("e"))
    }

    @Test func thousandsAndDecimalCommas() {
        #expect(MacroMath.evaluate("1,000+5", locale: enUS) == 1005)
        #expect(MacroMath.evaluate("1,234,567*2", locale: enUS) == 2469134)
        #expect(MacroMath.evaluate("3,5*2", locale: enUS) == nil)
        #expect(MacroMath.evaluate("1,00+5", locale: enUS) == nil)
        #expect(MacroMath.evaluate("3,5*2", locale: deDE) == 7)
        #expect(MacroMath.evaluate("1.000+5", locale: deDE) == nil)       // ambiguous: never a wrong number
        #expect(MacroMath.evaluate("1.000,5+1", locale: deDE) == 1001.5)
        #expect(MacroMath.evaluate("1,000.5+1", locale: enUS) == 1001.5)
        #expect(MacroMath.evaluate("1,000+5", locale: deDE) == nil)
        #expect(MacroMath.evaluate("2.5*2", locale: enUS) == 5)
        // zh-Hant uses "." for decimals and "," for thousands.
        let zh = Locale(identifier: "zh_Hant_TW")
        #expect(MacroMath.evaluate("1,000+5", locale: zh) == 1005)
        #expect(MacroMath.evaluate("2.5*2", locale: zh) == 5)
    }
}

@Suite struct MacroUnitFixTests {
    @Test func smallResultsKeepSignificantDigits() {
        #expect(MacroUnits.evaluate("1 mm to km") == "0.000001 km")
        #expect(MacroUnits.evaluate("1 mg to kg") == "0.000001 kg")
        #expect(MacroUnits.evaluate("5 mm to km") == "0.000005 km")
        #expect(MacroUnits.evaluate("0.5 km to m") == "500 m")
        #expect(MacroUnits.format(0.00001234567) == "0.0000123457")
        #expect(MacroUnits.format(1e-30) != "0")
        #expect(MacroUnits.format(0) == "0")
    }

    @Test func separatorCollidingWithInch() {
        #expect(MacroUnits.evaluate("10 in in cm") == "25.4 cm")
        #expect(MacroUnits.evaluate("10 in to cm") == "25.4 cm")
        #expect(MacroUnits.evaluate("10 cm in in") == "3.94 in")
    }

    @Test func pluralsAndLabels() {
        #expect(MacroUnits.evaluate("10 ms to km") == nil)
        #expect(MacroUnits.evaluate("10 km to ms") == nil)
        #expect(MacroUnits.evaluate("10 kms to mi") == "6.21 mi")
        #expect(MacroUnits.evaluate("1 cup to cups") == "1 cup")
        #expect(MacroUnits.evaluate("2 cup to cups") == "2 cups")
        #expect(MacroUnits.evaluate("1 acres to acre") == "1 acre")
        #expect(MacroUnits.evaluate("2 acres to acres") == "2 acres")
        #expect(MacroUnits.evaluate("3 miles to km") == "4.83 km")
    }
}

@Suite struct MacroDateFixTests {
    private func date(_ q: String, now: Date = env.now, locale: Locale = enUS) -> String? {
        MacroDates.evaluate(q, now: now, calendar: env.calendar, locale: locale)
    }

    private let morning: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 5))!
    }()

    @Test func optionsInAnyOrder() {
        #expect(date("today 24h mmdd") == "12/03")
        #expect(date("today mmdd 24h") == "12/03")
        #expect(date("now 24h hmm") == "15:30")
        #expect(date("now hh:mm 24h") == date("now 24h hh:mm"))
        #expect(date("tmrw 24h mmmd hhmm") == "Dec 4 15:30")
        #expect(date("tmrw mmmd 24h hhmm") == "Dec 4 15:30")
    }

    @Test func hourPadding() {
        #expect(date("now h:mm", now: morning) == "9:05 AM")
        #expect(date("now hh:mm", now: morning) == "09:05 AM")
        #expect(date("now hmm", now: morning) == "9:05\u{202F}AM")
        #expect(date("now hhmm", now: morning) == "09:05\u{202F}AM")
        #expect(date("now h:mm 24h", now: morning) == "9:05")
        #expect(date("now hh:mm 24h", now: morning) == "09:05")
        #expect(date("now hmm 24h", now: morning) == "9:05")
        #expect(date("now hhmm 24h", now: morning) == "09:05")
        let de = date("now hmm", now: morning, locale: deDE)
        #expect(de == "9:05")
        #expect(date("now hhmm", now: morning, locale: deDE) == "09:05")
    }

    @Test func ampmFollowsTheLocale() {
        let zh = Locale(identifier: "zh_Hant_TW")
        let ja = Locale(identifier: "ja_JP")
        // Chinese and Japanese put AM/PM before the time.
        #expect(date("now h:mm", locale: zh) == "下午3:30")
        #expect(date("now hh:mm", locale: zh) == "下午03:30")
        #expect(date("now h:mm 24h", locale: zh) == "15:30")
        // Japanese is a 24-hour locale by default; with a 12-hour clock AM/PM comes first too.
        #expect(date("now h:mm", locale: ja) == "15:30")
        let ja12 = date("now h:mm", locale: Locale(identifier: "ja_JP@hours=h12"))
        #expect(ja12 == "午後3:30")
        // English after.
        #expect(date("now h:mm") == "3:30 PM")
        // AM/PM sits with the time, not the whole text.
        #expect(date("today mmm d h:mm", locale: enUS) == "Dec 3 3:30 PM")
    }
}

@Suite struct MacroDetectorFixTests {
    private func snippetSettings(_ snippets: [MacroSnippet]) -> MacroSettings {
        var s = MacroSettings()
        s.snippets = snippets
        return s
    }

    @Test func clipboardCannotMoveTheCaret() {
        let s = snippetSettings([MacroSnippet(name: "c", text: "A{clipboard}B{cursor}C")])
        var env2 = env
        env2.clipboard = { "x{cursor}y" }
        let match = MacroDetector.detect(before: "/c", settings: s, models: [], environment: env2)
        guard case .insert(let text, let back)? = match?.action else { Issue.record("no match"); return }
        #expect(text == "Ax{cursor}yBC")
        #expect(back == 1)
        // Clipboard after the caret counts toward caretBack.
        let t = snippetSettings([MacroSnippet(name: "d", text: "A{cursor}{clipboard}")])
        guard case .insert(let text2, let back2)? = MacroDetector.detect(before: "/d", settings: t, models: [], environment: env2)?.action else { Issue.record("no match"); return }
        #expect(text2 == "Ax{cursor}y")
        #expect(back2 == "x{cursor}y".count)
    }

    @Test func clipboardNeverShownOnScreen() {
        var env2 = env
        env2.clipboard = { "hunter2-secret" }
        let s = snippetSettings([MacroSnippet(name: "pw", text: "{clipboard}\nmore")])
        let exact = MacroDetector.detect(before: "/pw", settings: s, models: [], environment: env2)
        #expect(exact?.display.contains("hunter2") == false)
        #expect(exact?.display.contains("[clipboard]") == true)
        guard case .insert(let text, _)? = exact?.action else { Issue.record("no match"); return }
        #expect(text == "hunter2-secret\nmore")
        let partial = MacroDetector.detect(before: "/p", settings: s, models: [], environment: env2)
        #expect(partial?.display.contains("hunter2") == false)
        #expect(partial?.detail.contains("hunter2") == false)
        let list = MacroDetector.candidates(before: "/p", settings: s, models: [], environment: env2)
        #expect(list.allSatisfy { !$0.display.contains("hunter2") && !$0.detail.contains("hunter2") })
    }

    @Test func askNameWithCharacterThatChangesLengthWhenLowercased() {
        // "İ".lowercased() is two characters ("i" + combining dot), so cutting the original query by the
        // lowercased name's length would cut in the wrong place.
        let model = PromptModel(name: "Turkish", source: .local, command: "İx")
        let match = MacroDetector.detect(before: "/İx hello world", settings: MacroSettings(), models: [model], environment: env)
        if case .ask(_, let prompt)? = match?.action { #expect(prompt == "hello world") } else { Issue.record("no ask") }
        let bare = MacroDetector.detect(before: "/İx", settings: MacroSettings(), models: [model], environment: env)
        if case .ask(_, let prompt)? = bare?.action { #expect(prompt == "") } else { Issue.record("no bare ask") }
        let notName = MacroDetector.detect(before: "/İxtra", settings: MacroSettings(), models: [model], environment: env)
        #expect(notName == nil)
    }
}

@Suite struct MacroGIFTests {
    @Test func searchNeedsKeywordSpaceAndTwoLetters() {
        #expect(detect("/gif cats")?.action == .gifSearch(query: "cats"))
        #expect(detect("hi /GIF  happy dance ")?.action == .gifSearch(query: "happy dance"))
        #expect(detect("/gif c") == nil)
        #expect(detect("/gifcats") == nil)
        #expect(detect("a/gif cats") == nil)   // a trigger needs a space or line start before it
    }

    @Test func keywordCompletesToSearch() {
        #expect(inserted("/gi") == "/gif ")
        #expect(inserted("/gif") == "/gif ")
        #expect(detect("/gif ") == nil)
    }

    @Test func offOrOwnTrigger() {
        var off = MacroSettings()
        off.setOn(false, for: .online)
        #expect(detect("/gif cats", off.effective()) == nil)
        var own = MacroSettings()
        own.setTrigger("~", for: .online)
        #expect(detect("~gif cats", own)?.action == .gifSearch(query: "cats"))
        #expect(detect("/gif cats", own) == nil)
    }

    @Test func snippetNamedGifWins() {
        var settings = MacroSettings()
        settings.snippets = [MacroSnippet(name: "gift", text: "a present")]
        // `/gif` lists both: the snippet and the GIF keyword.
        let list = MacroDetector.candidates(before: "/gif", settings: settings, models: [], environment: env)
        #expect(list.map(\.title).contains("/gift"))
        #expect(list.map(\.title).contains("/gif"))
    }

    @Test func consentSurvivesCoding() throws {
        var settings = MacroSettings()
        settings.gifsAllowed = true
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(MacroSettings.self, from: data).gifsAllowed == true)
        let old = try JSONDecoder().decode(MacroSettings.self, from: Data("{}".utf8))
        #expect(old.gifsAllowed == nil)
        #expect(old.isOn(.online))
    }
}

// MARK: More online macros: currency, synonyms, map links

private let rates = CurrencyRates(base: "EUR", rates: ["USD": 1.0, "TWD": 32.15, "JPY": 155.2, "GBP": 0.79,
                                                       "KRW": 1400],
                                  date: "2026-12-10", fetchedAt: Date(timeIntervalSince1970: 0))

private func detectWithRates(_ before: String, allowed: Bool? = true, rates: CurrencyRates? = rates) -> MacroMatch? {
    var settings = MacroSettings()
    settings.currencyAllowed = allowed
    var environment = env
    environment.currencyRates = rates
    return MacroDetector.detect(before: before, settings: settings, models: [], environment: environment)
}

@Suite struct MacroCurrencyTests {
    @Test func parsesCodesSymbolsAndNames() {
        #expect(MacroCurrency.parse("100 usd to twd") == .init(amount: 100, from: "USD", to: "TWD"))
        #expect(MacroCurrency.parse("100usd in twd") == .init(amount: 100, from: "USD", to: "TWD"))
        #expect(MacroCurrency.parse("$20 -> eur") == .init(amount: 20, from: "USD", to: "EUR"))
        #expect(MacroCurrency.parse("1,000 yen → ntd") == .init(amount: 1000, from: "JPY", to: "TWD"))
        #expect(MacroCurrency.parse("50 dollars to euros") == .init(amount: 50, from: "USD", to: "EUR"))
        #expect(MacroCurrency.parse("100 美金 to 台幣") == .init(amount: 100, from: "USD", to: "TWD"))
        #expect(MacroCurrency.parse("100美金 to 臺幣") == .init(amount: 100, from: "USD", to: "TWD"))
        #expect(MacroCurrency.parse("3000 日圓 to 歐元") == .init(amount: 3000, from: "JPY", to: "EUR"))
        #expect(MacroCurrency.parse("nt$500 to usd") == .init(amount: 500, from: "TWD", to: "USD"))
    }

    @Test func rejectsWhatIsntOne() {
        #expect(MacroCurrency.parse("lak to twd") == nil)   // no amount: only for well-known currencies
        #expect(MacroCurrency.parse("100 usd to usd") == nil)
        #expect(MacroCurrency.parse("100 btc to usd") == nil)   // no crypto
        #expect(MacroCurrency.parse("100 xyz to usd") == nil)
        #expect(MacroCurrency.parse("hello to you") == nil)
    }

    @Test func formatsInSymbolStyle() {
        #expect(MacroCurrency.format(3215.4, code: "TWD") == "NT$3,215")
        #expect(MacroCurrency.format(3.11, code: "USD") == "$3.11")
        #expect(MacroCurrency.format(15520, code: "JPY") == "¥15,520")
        #expect(MacroCurrency.format(46.06, code: "EUR") == "€46.06")
        #expect(MacroCurrency.format(0.00071, code: "USD") == "$0.00071")
        #expect(MacroCurrency.format(12.5, code: "SGD") == "12.50 SGD")
    }

    @Test func detectorConvertsWithRates() {
        let match = detectWithRates("/100 usd to twd")
        #expect(match?.kind == .units)
        #expect(match?.action == .insert(text: "NT$3,215", caretBack: 0))
        #expect(match?.usesRates == true)
        // Units still win where both could read it.
        #expect(detectWithRates("/10 km to mi")?.action == .insert(text: "6.21 mi", caretBack: 0))
    }

    @Test func asksFirstWaitsWithoutRatesAndStaysOffWhenRefused() {
        #expect(detectWithRates("/100 usd to twd", allowed: nil)?.action == .allowLookup(.currency))
        #expect(detectWithRates("/100 usd to twd", allowed: true, rates: nil)?.action == .waitForRates)
        #expect(detectWithRates("/100 usd to twd", allowed: false) == nil)
        // A currency the source doesn't have: nothing.
        #expect(detectWithRates("/100 usd to chf") == nil)
    }

    @Test func staleness() {
        let fetched = Date(timeIntervalSince1970: 1_000_000)
        let r = CurrencyRates(base: "EUR", rates: [:], date: "", fetchedAt: fetched)
        #expect(!r.isStale(now: fetched.addingTimeInterval(3600)))
        #expect(r.isStale(now: fetched.addingTimeInterval(86_400)))
        #expect(r.isStale(now: fetched.addingTimeInterval(-60)))   // clock moved back
        #expect(r.rates["EUR"] == 1)
    }
}

@Suite struct MacroWordsTests {
    @Test func synonymsAndAntonyms() {
        var allowed = MacroSettings()
        allowed.synonymsAllowed = true
        #expect(detect("/syn happy", allowed)?.action == .wordSearch(.synonyms, word: "happy"))
        #expect(detect("so /ant Happy", allowed)?.action == .wordSearch(.antonyms, word: "Happy"))
        #expect(detect("/syn h", allowed) == nil)
        // Not asked yet: the same match, with the question in the ghost.
        #expect(detect("/syn happy")?.display.contains("allow") == true)
        var refused = MacroSettings()
        refused.synonymsAllowed = false
        #expect(detect("/syn happy", refused) == nil)
    }

    @Test func keywordCompletion() {
        #expect(inserted("/sy") == "/syn ")
        #expect(inserted("/ma") == "/map ")
        var refused = MacroSettings()
        refused.synonymsAllowed = false
        #expect(inserted("/sy", refused) == nil)
    }

    @Test func gifRefusedLeavesOtherOnlineMacros() {
        var settings = MacroSettings()
        settings.gifsAllowed = false
        #expect(detect("/gif cats", settings) == nil)
        #expect(inserted("/map paris", settings) != nil)
    }
}

@Suite struct MacroMapTests {
    @Test func appleAndGoogleLinks() {
        #expect(inserted("/map taipei 101") == "Taipei 101: https://maps.apple.com/?q=taipei%20101")
        var google = MacroSettings()
        google.mapProvider = .google
        #expect(inserted("/map Taipei 101", google)
                == "Taipei 101: https://www.google.com/maps/search/?api=1&query=Taipei%20101")
    }

    @Test func titleAndEncoding() {
        #expect(MacroMap.title("bank of america plaza") == "Bank of America Plaza")
        #expect(MacroMap.title("1600 Amphitheatre Pkwy") == "1600 Amphitheatre Pkwy")
        let url = MacroMap.url("A&W + co", provider: .apple)?.absoluteString
        #expect(url == "https://maps.apple.com/?q=A%26W%20%2B%20co")
        #expect(inserted("/map") == "/map ")   // like /gif: Tab puts in the keyword and a space
        #expect(detect("/map ") == nil)
    }

    @Test func settingsRoundTrip() throws {
        var settings = MacroSettings()
        settings.currencyAllowed = true
        settings.synonymsAllowed = false
        settings.mapProvider = .google
        let back = try JSONDecoder().decode(MacroSettings.self, from: JSONEncoder().encode(settings))
        #expect(back.currencyAllowed == true && back.synonymsAllowed == false && back.mapProvider == .google)
        let old = try JSONDecoder().decode(MacroSettings.self, from: Data("{}".utf8))
        #expect(old.currencyAllowed == nil && old.synonymsAllowed == nil && old.mapProvider == .apple)
    }
}

@Suite struct CurrencyAmountTests {
    @Test func thousandsAndDecimals() {
        #expect(MacroCurrency.plainNumber("100") == "100")
        #expect(MacroCurrency.plainNumber("1.5") == "1.5")
        #expect(MacroCurrency.plainNumber("1,000") == "1000")
        #expect(MacroCurrency.plainNumber("1,000,000") == "1000000")
        #expect(MacroCurrency.plainNumber("1.000.000") == "1000000")
        #expect(MacroCurrency.plainNumber("1,234.50") == "1234.50")
        #expect(MacroCurrency.plainNumber("1.234,50") == "1234.50")
    }

    @Test func decimalComma() {
        #expect(MacroCurrency.plainNumber("1,5") == "1.5")
        #expect(MacroCurrency.plainNumber("12,50") == "12.50")
        #expect(MacroCurrency.plainNumber("1,00") == "1.00")
    }

    @Test func unclearAmountsAreNothing() {
        #expect(MacroCurrency.plainNumber("1,0000") == nil)
        #expect(MacroCurrency.plainNumber("1.2.3") == nil)
        #expect(MacroCurrency.plainNumber("1,2,3") == nil)
        #expect(MacroCurrency.plainNumber(",5") == nil)
        #expect(MacroCurrency.plainNumber("1.000,5,0") == nil)
    }
}

@Suite struct CurrencyFormatEdgeTests {
    @Test func negativeAndRoundedAmounts() {
        #expect(MacroCurrency.format(-12.5, code: "SGD") == "-12.50 SGD")
        #expect(MacroCurrency.format(-12.5, code: "USD") == "-$12.50")
        #expect(MacroCurrency.format(999.999, code: "USD") == "$1,000")
        #expect(MacroCurrency.format(999.5, code: "USD") == "$999.50")
        #expect(MacroCurrency.format(1234.4, code: "USD") == "$1,234")
    }
}

@Suite struct MacroNamesBeforeDatesTests {
    @Test func aLongerSnippetNameBeatsADateWord() {
        var s = MacroSettings()
        s.snippets = [MacroSnippet(name: "monthly", text: "Monthly report attached."),
                      MacroSnippet(name: "timesheet", text: "Timesheet: {date}")]
        let mon = MacroDetector.detect(before: "see /mon", settings: s, models: [])
        #expect(mon?.kind == .snippets)
        #expect(MacroDetector.detect(before: "/time", settings: s, models: [])?.kind == .snippets)
        // With no such name, the date as before.
        #expect(MacroDetector.detect(before: "/mon", settings: MacroSettings(), models: [])?.kind == .dates)
        // The whole name typed: the snippet; a date word nobody's name starts with: the date.
        #expect(MacroDetector.detect(before: "/monthly", settings: s, models: [])?.kind == .snippets)
        #expect(MacroDetector.detect(before: "/fri", settings: s, models: [])?.kind == .dates)
    }
}
