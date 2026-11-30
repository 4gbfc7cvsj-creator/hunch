import Foundation
import Testing
@testable import HunchCore

@Suite struct DiagnosticLogFilesTests {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gt-console-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func rec(_ id: Int, _ app: String, at date: Date) -> DiagnosticRecord {
        DiagnosticRecord(id: id, date: date, kind: .suggestion, appName: app)
    }
    private func files(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test func saveOneWritesTheCopyTextToAUniqueLogFile() throws {
        let dir = folder()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let r = rec(7, "Notes", at: t)
        let a = try DiagnosticLogFiles.save(r, in: dir, now: t)
        let b = try DiagnosticLogFiles.save(r, in: dir, now: t)
        #expect(a != b)
        #expect(a.pathExtension == "log" && a.lastPathComponent.hasPrefix("console-entry-"))
        #expect(try String(contentsOf: a, encoding: .utf8) == r.plainText() + "\n")
        // Listed (and deletable) under Saved logs.
        #expect(Set(SavedLogs.debugLogFiles(in: dir).map(\.url.lastPathComponent)) == [a.lastPathComponent, b.lastPathComponent])
    }

    @Test func recordStartNEntriesStop() throws {
        let dir = folder()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = Clock(t0)
        let rec1 = try DiagnosticRecording(directory: dir, now: { clock.now })
        #expect(rec1.isRecording)
        var entries: [DiagnosticRecord] = []
        for i in 1...5 {
            entries.insert(rec(i, "App\(i)", at: t0), at: 0)
            rec1.noteEntries(entries)
        }
        // The newest three haven't settled yet; the first two are written.
        #expect(rec1.count == 2)
        clock.now = t0.addingTimeInterval(DiagnosticRecording.settleSeconds)
        rec1.noteEntries(entries)
        #expect(rec1.count == 5)
        entries.insert(rec(6, "App6", at: clock.now), at: 0)
        rec1.stop(remaining: entries)
        #expect(!rec1.isRecording)
        #expect(rec1.count == 6)
        let text = try String(contentsOf: rec1.url, encoding: .utf8)
        // Oldest first, each once.
        let order = (1...6).compactMap { text.range(of: "entry \($0) ")?.lowerBound }
        #expect(order.count == 6 && order == order.sorted())
        // Nothing after stop.
        rec1.noteEntries([rec(9, "Late", at: clock.now)] + entries)
        #expect(try String(contentsOf: rec1.url, encoding: .utf8) == text)
    }

    @Test func stopOnCloseWritesEverythingStillPending() throws {
        let dir = folder()
        let t = Date()
        let r = try DiagnosticRecording(directory: dir, now: { t })
        let entries = [rec(2, "B", at: t), rec(1, "A", at: t)]
        r.noteEntries(entries)
        #expect(r.count == 0)
        r.stop(remaining: entries)
        #expect(r.count == 2)
        #expect(files(dir).count == 1 && files(dir)[0].lastPathComponent.hasPrefix("console-recording-"))
    }

    @Test func entryUpdatedBeforeSettlingIsWrittenInItsLatestState() throws {
        let dir = folder()
        let t = Date()
        let r = try DiagnosticRecording(directory: dir, now: { t })
        var e = rec(1, "Before", at: t)
        r.noteEntries([e])
        e.appName = "After"
        r.stop(remaining: [e])
        let text = try String(contentsOf: r.url, encoding: .utf8)
        #expect(text.contains("After") && !text.contains("Before"))
    }

    @Test func recordingStopsAtItsSizeLimit() throws {
        let dir = folder()
        let t = Date()
        let r = try DiagnosticRecording(directory: dir, maxBytes: 400, now: { t })
        let entries = (1...40).reversed().map { rec($0, String(repeating: "app", count: 10), at: t) }
        r.stop(remaining: entries)
        #expect(r.stoppedAtLimit)
        #expect(r.count < 40)
        #expect(!r.isRecording)
        let text = try String(contentsOf: files(dir)[0], encoding: .utf8)
        #expect(text.contains("recording stopped"))
        // Nothing more is written once it stopped.
        let size = text.utf8.count
        r.noteEntries([rec(99, "Z", at: t.addingTimeInterval(-60))])
        #expect(try String(contentsOf: files(dir)[0], encoding: .utf8).utf8.count == size)
    }
}

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ d: Date) { now = d }

}
