import Foundation

/// Learned footers per app (crunch job 28, `PromptCacheSwitches.learnedFooters`): the learned units are
/// saved (interface text only, digits masked); the candidates being counted stay in memory, since a
/// candidate can be message text.
public final class LearnedFooterStore {
    /// Learned units kept per app.
    public static let perApp = 40

    public struct Entry: Codable, Equatable, Sendable {
        public var unit: LearnedFooters.Unit
        public var learnedAt: Date
    }

    private let fileURL: URL?
    private var saved: [String: [Entry]] = [:]
    private var learners: [String: LearnedFooters.Learner] = [:]
    /// Called after every change (learned, deleted), for Settings.
    public var onChange: (() -> Void)?

    /// `fileURL` nil keeps everything in memory (tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: [Entry]].self, from: data) else { return }
        saved = decoded
    }

    public func units(app: String) -> [LearnedFooters.Unit] { (saved[app] ?? []).map(\.unit) }

    /// Counts one read's zone lines for `chat` (`LearnedFooters.chatKey`). Writes only when a unit was learned.
    public func observe(zoneLines: [String], app: String, chat: String, now: Date = Date()) {
        guard !zoneLines.isEmpty else { return }
        var learner = learners[app] ?? LearnedFooters.Learner(learned: units(app: app))
        let newly = learner.observe(zoneLines: zoneLines, chat: chat)
        learners[app] = learner
        guard !newly.isEmpty else { return }
        let list = (saved[app] ?? []) + newly.map { Entry(unit: $0, learnedAt: now) }
        saved[app] = Array(list.suffix(Self.perApp))
        write()
    }

    /// Every learned unit with its app key, newest first.
    public func all() -> [(app: String, entry: Entry)] {
        saved.flatMap { app, list in list.map { (app: app, entry: $0) } }
            .sorted { $0.entry.learnedAt > $1.entry.learnedAt }
    }

    /// Forgets one learned unit; it can be learned again.
    public func delete(app: String, unit: LearnedFooters.Unit) {
        guard let list = saved[app], list.contains(where: { $0.unit == unit }) else { return }
        let rest = list.filter { $0.unit != unit }
        saved[app] = rest.isEmpty ? nil : rest
        learners[app]?.forget(unit)
        write()
    }

    /// Forgets every learned unit and every count.
    public func clear() {
        learners = [:]
        guard !saved.isEmpty else { return }
        saved = [:]
        write()
    }

    private func write() {
        onChange?()
        guard let fileURL else { return }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
