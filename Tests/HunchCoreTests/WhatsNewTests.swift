import Foundation
import HunchCore
import Testing

@Suite struct WhatsNewTests {
    let entries = [
        WhatsNew.Entry(version: "1.0.6", date: "2026-12-05", bullets: ["six"]),
        WhatsNew.Entry(version: "1.0.5", date: "2026-12-03", bullets: ["five"]),
        WhatsNew.Entry(version: "1.0.4", date: "2026-11-30", bullets: ["four"]),
    ]

    func versions(_ running: String, seen: String?, onboarded: Bool = true) -> [String] {
        WhatsNew.toShow(running: running, seen: seen, onboarded: onboarded, entries: entries).map(\.version)
    }

    @Test func newerVersionShowsItsNotes() { #expect(versions("1.0.5", seen: "1.0.4") == ["1.0.5"]) }
    @Test func sameVersionShowsNothing() { #expect(versions("1.0.5", seen: "1.0.5").isEmpty) }
    @Test func skippedVersionsShowNewestFirst() { #expect(versions("1.0.6", seen: "1.0.4") == ["1.0.6", "1.0.5"]) }
    @Test func notesNewerThanTheAppAreLeftOut() { #expect(versions("1.0.5", seen: "1.0.3") == ["1.0.5", "1.0.4"]) }
    @Test func freshInstallShowsNothing() { #expect(versions("1.0.5", seen: nil, onboarded: false).isEmpty) }
    @Test func devBuildShowsNothing() {
        #expect(versions("dev", seen: "1.0.4").isEmpty)
        #expect(versions("dev", seen: nil).isEmpty)
    }
    @Test func installFromBeforeTheSheetShowsOnlyTheRunningVersion() {
        #expect(versions("1.0.5", seen: nil) == ["1.0.5"])
    }
    @Test func runningVersionWithoutNotesShowsNothingNew() { #expect(versions("1.0.7", seen: "1.0.6").isEmpty) }
    @Test func downgradeShowsNothing() { #expect(versions("1.0.4", seen: "1.0.6").isEmpty) }

    @Test func markSeenSkipsDevBuilds() {
        let defaults = UserDefaults(suiteName: "WhatsNewTests-\(UUID().uuidString)")!
        WhatsNew.markSeen(running: "dev", in: defaults)
        #expect(defaults.string(forKey: WhatsNew.seenKey) == nil)
        WhatsNew.markSeen(running: "1.0.5", in: defaults)
        #expect(defaults.string(forKey: WhatsNew.seenKey) == "1.0.5")
    }

    @Test func shippedNotesAreNewestFirstAndParse() {
        let vs = WhatsNew.entries.map { AppVersion($0.version) }
        #expect(vs.allSatisfy { $0 != nil })
        #expect(zip(vs, vs.dropFirst()).allSatisfy { $1! < $0! })
        #expect(WhatsNew.entries.allSatisfy { !$0.bullets.isEmpty })
    }
}
