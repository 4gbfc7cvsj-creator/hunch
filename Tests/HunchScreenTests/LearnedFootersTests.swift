import CoreGraphics
import Foundation
import Testing
import HunchCore
@testable import HunchScreen

/// Learned footers (crunch job 28, off by default).
@Suite struct LearnedFootersTests {
    @Test func templateMasksDigits() {
        #expect(LearnedFooters.template("Opus 5.5  · Medium · Auto") == "Opus #.# · Medium · Auto")
        #expect(LearnedFooters.template("91% 2/7") == "#% #/#")
    }

    @Test func shortLinesOfferNothing() {
        #expect(LearnedFooters.units(of: "sounds good").isEmpty)
        #expect(LearnedFooters.units(of: "ok").isEmpty)
    }

    @Test func aNameAndFixedPhraseIsLearnedByItsEnd() {
        var learner = LearnedFooters.Learner()
        for (i, name) in ["Sam", "Jordan", "Priya"].enumerated() {
            let newly = learner.observe(zoneLines: ["\(name) has notifications silenced"], chat: "title:\(name)")
            #expect(newly.isEmpty == (i < 2))
        }
        #expect(learner.learned == [LearnedFooters.Unit(text: "has notifications silenced", anchor: .end)])
        #expect(LearnedFooters.matchesAny("Sam has notifications silenced", learner.learned))
        #expect(!LearnedFooters.matchesAny("has notifications on", learner.learned))
    }

    @Test func oneChatNeverTeaches() {
        var learner = LearnedFooters.Learner()
        for _ in 0..<20 { learner.observe(zoneLines: ["Sam has notifications silenced"], chat: "title:Sam") }
        #expect(learner.learned.isEmpty)
    }

    @Test func modelPickerEndMatchesOCRVariants() {
        var learner = LearnedFooters.Learner()
        let rows = ["91% 2/7 • Job 27: worktree + read ScreenTextPipeline Opus 5.5 • Medium • Auto",
                    "40% 1/3 • Map the request builder Opus 5.5 • Medium • Auto",
                    "12% 4/4 • Read save and stats code Opus 5.5 • Medium • Auto"]
        for (i, row) in rows.enumerated() { learner.observe(zoneLines: [row], chat: "day:\(i)") }
        #expect(learner.learned.count == 1, "\(learner.learned)")
        let unit = learner.learned[0]
        #expect(unit.anchor == .end)
        #expect(unit.text.hasSuffix("Opus #.# • Medium • Auto"))
        for line in ["Opus.Medium.Auto", "Opus 5.5 Medium Auto O", "Opus 5.5 - Medium • Auto",
                     "7% 1/2 • Something else entirely Opus 5.5 • Medium • Auto"] {
            #expect(LearnedFooters.matchesAny(line, learner.learned), "\(line)")
        }
        #expect(!LearnedFooters.matchesAny("Opus 5.5 • High • Auto", learner.learned))
    }

    @Test func chatKeyFallsBackToTheDay() {
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(LearnedFooters.chatKey(windowTitle: "Sam", appName: "Messages", day: d) == "title:Sam")
        #expect(LearnedFooters.chatKey(windowTitle: "Claude", appName: "Claude", day: d).hasPrefix("day:"))
        #expect(LearnedFooters.chatKey(windowTitle: nil, appName: "Claude", day: d).hasPrefix("day:"))
    }

    @Test func storeSavesOnlyLearnedUnits() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("footers-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LearnedFooterStore(fileURL: url)
        func zone(_ t: String) -> [FooterZoneLine] { [FooterZoneLine(text: t)] }
        store.observe(zone: zone("Sam has notifications silenced") + zone("see you at 6 then"), app: "m", chat: "a")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.observe(zone: zone("Jordan has notifications silenced"), app: "m", chat: "b")
        store.observe(zone: zone("Priya has notifications silenced"), app: "m", chat: "c")
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("has notifications silenced"))
        #expect(!saved.contains("Priya") && !saved.contains("see you"))
        #expect(LearnedFooterStore(fileURL: url).units(app: "m").count == 1)
        store.delete(app: "m", unit: store.units(app: "m")[0])
        #expect(store.units(app: "m").isEmpty)
    }

    /// Job 67: Claude desktop counts days, and every relaunch wiped the counts, so its model picker
    /// row never reached three. Saved counts carry over; they hold hashes, never text.
    @Test func savedCountsSurviveARelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("footers-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("learned.json"), counts = dir.appendingPathComponent("counts.json")
        func zone(_ t: String) -> [FooterZoneLine] { [FooterZoneLine(text: t)] }
        let picker = "Opus 5.5 • Medium • Auto"
        for (n, day) in ["day:2026-11-29", "day:2026-11-30", "day:2026-12-01"].enumerated() {
            // A new launch every day.
            let store = LearnedFooterStore(fileURL: url, countsURL: counts)
            store.observe(zone: zone(picker) + zone(["see you at the pier tomorrow", "the ferry was late again", "bring snacks for the trip"][n]), app: "c", chat: day)
            store.observe(zone: zone(picker), app: "c", chat: day)
            #expect(store.units(app: "c").isEmpty == (n < 2))
        }
        #expect(LearnedFooterStore(fileURL: url).units(app: "c").map(\.text) == ["Opus #.# • Medium • Auto"])
        let savedCounts = try String(contentsOf: counts, encoding: .utf8)
        #expect(!savedCounts.lowercased().contains("pier") && !savedCounts.lowercased().contains("opus")
                && !savedCounts.contains("day:"))
        // Delete All forgets the counts too.
        let store = LearnedFooterStore(fileURL: url, countsURL: counts)
        store.observe(zone: zone("see you at the pier tomorrow"), app: "c", chat: "day:2026-12-02")
        store.clear()
        #expect(try String(contentsOf: counts, encoding: .utf8) == "{}")
    }

    @Test func withoutSavedCountsARelaunchStartsOver() {
        let picker = [FooterZoneLine(text: "Opus 5.5 • Medium • Auto")]
        for day in ["day:2026-11-29", "day:2026-11-30", "day:2026-12-01"] {
            let store = LearnedFooterStore(fileURL: nil)
            store.observe(zone: picker, app: "c", chat: day)
            #expect(store.units(app: "c").isEmpty)
        }
    }

    @Test func learnerCountsRoundTripAndStayCapped() {
        var a = LearnedFooters.Learner()
        a.observe(zoneLines: ["Opus 5.5 • Medium • Auto"], chat: "x")
        a.observe(zoneLines: ["Opus 5.5 • Medium • Auto"], chat: "y")
        var b = LearnedFooters.Learner(counts: a.counts)
        #expect(b.observe(zoneLines: ["Opus 5.5 • Medium • Auto"], chat: "y").isEmpty)   // same chat again
        #expect(b.observe(zoneLines: ["Opus 5.5 • Medium • Auto"], chat: "z").map(\.text) == ["Opus #.# • Medium • Auto"])
        #expect(LearnedFooters.stableHash("day:2026-12-01") == LearnedFooters.stableHash("day:2026-12-01"))
        var many: [String: [UInt64]] = [:]
        for i in 0..<(LearnedFooters.Learner.maxPending + 50) { many[String(i, radix: 16)] = [1] }
        var c = LearnedFooters.Learner(counts: many)
        #expect(c.counts.count == LearnedFooters.Learner.maxPending)
        c.observe(zoneLines: ["Sam has notifications silenced"], chat: "q")
        #expect(c.counts.count <= LearnedFooters.Learner.maxPending)
    }

    @Test func pipelineDropsALearnedLineAndTheInterfaceAboveIt() {
        // Field at the bottom; nearest line is the leaked picker row, above it a status line.
        let field = CGRect(x: 100, y: 600, width: 500, height: 20)
        func line(_ t: String, _ y: CGFloat) -> OCRLine {
            OCRLine(text: t, confidence: 0.9, rect: CGRect(x: 110, y: y, width: 300, height: 16))
        }
        let lines = [line("Here is the plan for the next step of the job.", 400),
                     line("context 14%", 540),
                     line("91% 2/7 • Job 27: worktree + read ScreenTextPipeline Opus 5.5 • Medium • Auto", 570)]
        let caret = CGPoint(x: 110, y: 610)
        let before = ScreenTextPipeline.process(lines: lines, caret: caret, field: field, maxCharacters: 4000)
        #expect(before?.text.contains("Medium") == true)
        #expect(before?.footerZone.first?.text.contains("Medium") == true)
        // The picker row is four+ words, so it is the zone's writing line; beyond it, the status line.
        #expect(before?.footerZone.first?.writing == true)
        #expect(before?.footerZone.first?.beyond == "context 14%")
        let unit = LearnedFooters.Unit(text: "Opus #.# • Medium • Auto", anchor: .end)
        let after = ScreenTextPipeline.process(lines: lines, caret: caret, field: field, maxCharacters: 4000,
                                               learnedFooters: [unit])
        // "context 14%" is too short to learn (two words) and isn't interface by shape: it stays.
        #expect(after?.text == "Here is the plan for the next step of the job.\ncontext 14%", "\(after?.text ?? "nil")")
        #expect(after?.learnedFootersDropped == 1)
    }

    @Test func unreadCountsDontMakeNewChats() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let a = LearnedFooters.chatKey(windowTitle: "(3) Team chat", appName: "Chat", day: day)
        let b = LearnedFooters.chatKey(windowTitle: "(12) Team chat", appName: "Chat", day: day)
        #expect(a == b)
        #expect(a != LearnedFooters.chatKey(windowTitle: "Other chat", appName: "Chat", day: day))
        // A count around the app's own name says nothing about the chat: the day is the chat.
        #expect(LearnedFooters.chatKey(windowTitle: "Chat (4)", appName: "Chat", day: day).hasPrefix("day:"))
    }

    @Test func oneChatWithAChangingCountLearnsNothing() {
        var learner = LearnedFooters.Learner()
        for n in 1...5 {
            let chat = LearnedFooters.chatKey(windowTitle: "(\(n)) Team chat", appName: "Chat", day: Date())
            learner.observe(zoneLines: ["let me know if you have any questions"], chat: chat)
        }
        #expect(learner.learned.isEmpty)
    }

    // Stays put (crunch job 46): the zone's writing line counts only when it stayed while the line
    // beyond it (the newest message) changed since the chat's previous read.

    func writing(_ t: String, beyond: String?) -> [FooterZoneLine] { [FooterZoneLine(text: t, writing: true, beyond: beyond)] }

    @Test func aSignOffPushedUpByTheNextMessageIsNotLearned() {
        var learner = LearnedFooters.Learner()
        for chat in ["title:Sam", "title:Jordan", "title:Priya"] {
            // The sign-off is the newest line, read a few times while nothing changes ...
            for _ in 0..<3 { learner.observe(zone: writing("talk soon and take care", beyond: "how was the trip"), chat: chat) }
            // ... then the next message pushes it up and out of the zone.
            learner.observe(zone: writing("did you get my photos", beyond: "talk soon and take care"), chat: chat)
        }
        #expect(learner.learned.isEmpty, "\(learner.learned)")
    }

    @Test func aStatusLineUnderChangingMessagesIsLearned() {
        var learner = LearnedFooters.Learner()
        var newly: [LearnedFooters.Unit] = []
        for name in ["Sam", "Jordan", "Priya"] {
            let status = "\(name) has notifications silenced"
            learner.observe(zone: writing(status, beyond: "see you at the station"), chat: "title:\(name)")
            newly += learner.observe(zone: writing(status, beyond: "running ten minutes late"), chat: "title:\(name)")
        }
        #expect(learner.learned == [LearnedFooters.Unit(text: "has notifications silenced", anchor: .end)])
        #expect(newly == learner.learned)
    }

    @Test func anUnchangedScreenReadAgainCountsOnce() {
        var learner = LearnedFooters.Learner()
        // Two chats: one message change each, then the same screen read many times.
        for name in ["Sam", "Jordan"] {
            let status = "\(name) has notifications silenced"
            learner.observe(zone: writing(status, beyond: "first message here"), chat: "title:\(name)")
            learner.observe(zone: writing(status, beyond: "second message here"), chat: "title:\(name)")
            for _ in 0..<10 { learner.observe(zone: writing(status, beyond: "second message here"), chat: "title:\(name)") }
        }
        #expect(learner.learned.isEmpty)
        // Three chats where the screen never changes: nothing counts at all.
        var still = LearnedFooters.Learner()
        for name in ["Sam", "Jordan", "Priya", "Lee"] {
            for _ in 0..<10 { still.observe(zone: writing("\(name) has notifications silenced", beyond: "same message"), chat: "title:\(name)") }
        }
        #expect(still.learned.isEmpty)
    }

    @Test func ocrJitterInTheMessageIsNotAChange() {
        var learner = LearnedFooters.Learner()
        for name in ["Sam", "Jordan", "Priya"] {
            learner.observe(zone: writing("talk soon and take care", beyond: "how was the trip to Lisbon"), chat: "title:\(name)")
            learner.observe(zone: writing("talk soon and take care", beyond: "how was the trip to Lisb0n"), chat: "title:\(name)")
        }
        #expect(learner.learned.isEmpty)
    }

    @Test func interfaceAndOtherZoneLinesStillCountOnEveryRead() {
        var learner = LearnedFooters.Learner()
        for (i, row) in ["Opus 5.5 • Medium • Auto • a", "Opus 5.5 • Medium • Auto • b", "Opus 5.5 • Medium • Auto • c"].enumerated() {
            learner.observe(zone: [FooterZoneLine(text: row)], chat: "day:\(i)")
        }
        #expect(!learner.learned.isEmpty)
    }

    @Test func pipelineMarksTheWritingLineAndWhatIsBeyondIt() {
        let field = CGRect(x: 100, y: 600, width: 500, height: 20)
        func line(_ t: String, _ y: CGFloat) -> OCRLine {
            OCRLine(text: t, confidence: 0.9, rect: CGRect(x: 110, y: y, width: 300, height: 16))
        }
        let lines = [line("Are we still on for dinner tonight?", 500),
                     line("Sam has notifications silenced", 570)]
        let out = ScreenTextPipeline.process(lines: lines, caret: CGPoint(x: 110, y: 610), field: field, maxCharacters: 4000)
        #expect(out?.footerZone == [FooterZoneLine(text: "Sam has notifications silenced", writing: true,
                                                   beyond: "Are we still on for dinner tonight?")])
    }
}
