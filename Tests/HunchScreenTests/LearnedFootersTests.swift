import CoreGraphics
import Foundation
import Testing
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
        store.observe(zoneLines: ["Sam has notifications silenced", "see you at 6 then"], app: "m", chat: "a")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.observe(zoneLines: ["Jordan has notifications silenced"], app: "m", chat: "b")
        store.observe(zoneLines: ["Priya has notifications silenced"], app: "m", chat: "c")
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(saved.contains("has notifications silenced"))
        #expect(!saved.contains("Priya") && !saved.contains("see you"))
        #expect(LearnedFooterStore(fileURL: url).units(app: "m").count == 1)
        store.delete(app: "m", unit: store.units(app: "m")[0])
        #expect(store.units(app: "m").isEmpty)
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
        #expect(before?.footerZone.first?.contains("Medium") == true)
        let unit = LearnedFooters.Unit(text: "Opus #.# • Medium • Auto", anchor: .end)
        let after = ScreenTextPipeline.process(lines: lines, caret: caret, field: field, maxCharacters: 4000,
                                               learnedFooters: [unit])
        // "context 14%" is too short to learn (two words) and isn't interface by shape: it stays.
        #expect(after?.text == "Here is the plan for the next step of the job.\ncontext 14%", "\(after?.text ?? "nil")")
        #expect(after?.learnedFootersDropped == 1)
    }
}
