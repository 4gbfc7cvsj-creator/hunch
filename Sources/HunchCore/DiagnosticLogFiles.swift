import Foundation
import Synchronization

/// The diagnostic console's files on disk (Save to disk / Record to disk). They sit next to perf.log
/// (`DrawDebugLog.logDirectory`) with a `.log` extension, so Settings → Privacy & Data → Saved logs lists
/// them and can delete them (`SavedLogs.debugLogFiles`). Each entry is written as the console's Copy
/// button gives it (`DiagnosticRecord.plainText()`). Local only.
public enum DiagnosticLogFiles {
    /// "20261129-031502": when a file was made, in the user's time zone, sortable.
    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    /// A new file name in `directory` that isn't taken: `<prefix>-<stamp>.log`, then `-2`, `-3`, ….
    static func uniqueURL(prefix: String, date: Date, in directory: URL) -> URL {
        let base = "\(prefix)-\(stamp(date))"
        var url = directory.appendingPathComponent(base + ".log")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)-\(n).log")
            n += 1
        }
        return url
    }

    /// Saves one entry to its own file and returns where.
    @discardableResult
    public static func save(_ record: DiagnosticRecord, in directory: URL = DrawDebugLog.logDirectory,
                            now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = uniqueURL(prefix: "console-entry", date: now, in: directory)
        try PrivateFile.write(Data((record.plainText() + "\n").utf8), to: url)
        return url
    }
}

/// Record to disk: while on, every console entry is appended to one file. An entry is written once
/// it has settled (the app adds what was shown and what the user did shortly after a request): when
/// `settleCount` newer entries have come in or it is `settleSeconds` old. `stop()` writes the rest and
/// closes the file, so nothing is lost when the console closes or the app quits. A recording left on stops
/// by itself at `maxBytes` (a note at the end of the file says so), so it can't fill the disk. Thread-safe.
public final class DiagnosticRecording: Sendable {
    public static let settleCount = 3
    public static let settleSeconds: TimeInterval = 10
    /// 50 MB: days of busy typing.
    public static let defaultMaxBytes = 50 * 1024 * 1024

    public let url: URL
    private struct State {
        var handle: FileHandle?
        var written: Set<Int> = []
        var count = 0
        var bytes = 0
        var stoppedAtLimit = false
    }
    private let state: Mutex<State>
    private let now: @Sendable () -> Date
    public let maxBytes: Int

    /// Creates the file and starts recording.
    public init(directory: URL = DrawDebugLog.logDirectory, maxBytes: Int = defaultMaxBytes,
                now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.now = now
        self.maxBytes = maxBytes
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = DiagnosticLogFiles.uniqueURL(prefix: "console-recording", date: now(), in: directory)
        let header = "Hunch diagnostic console recording, started \(ISO8601DateFormatter().string(from: now()))\n"
        try PrivateFile.write(Data(header.utf8), to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.url = url
        state = Mutex(State(handle: handle, bytes: header.utf8.count))
    }

    /// The recording stopped by itself at `maxBytes`.
    public var stoppedAtLimit: Bool { state.withLock { $0.stoppedAtLimit } }

    public var isRecording: Bool { state.withLock { $0.handle != nil } }

    /// Entries written so far.
    public var count: Int { state.withLock { $0.count } }

    /// The console's entries changed (newest first): writes the ones that have settled.
    public func noteEntries(_ entries: [DiagnosticRecord]) {
        let t = now()
        write(entries.enumerated().filter { index, e in
            index >= Self.settleCount || t.timeIntervalSince(e.date) >= Self.settleSeconds
        }.map(\.element))
    }

    /// Writes every entry not written yet (oldest first), flushes and closes the file.
    public func stop(remaining entries: [DiagnosticRecord]) {
        write(entries)
        state.withLock { s in
            try? s.handle?.synchronize()
            try? s.handle?.close()
            s.handle = nil
        }
    }

    private func write(_ entries: [DiagnosticRecord]) {
        state.withLock { s in
            guard let handle = s.handle else { return }
            for e in entries.reversed() where !s.written.contains(e.id) {
                s.written.insert(e.id)
                s.count += 1
                let data = Data(("\n──────── entry \(e.id) ────────\n" + e.plainText() + "\n").utf8)
                try? handle.write(contentsOf: data)
                s.bytes += data.count
                if s.bytes >= maxBytes {
                    let note = "\n──────── recording stopped: the file reached \(maxBytes / 1_048_576) MB ────────\n"
                    try? handle.write(contentsOf: Data(note.utf8))
                    try? handle.synchronize()
                    try? handle.close()
                    s.handle = nil
                    s.stoppedAtLimit = true
                    return
                }
            }
            try? handle.synchronize()
        }
    }
}
