import Foundation
import HunchCore

/// Learned footers per app (crunch job 28, `PromptCacheSwitches.learnedFooters`): the learned units are
/// saved (interface text only, digits masked); the candidates' text stays in memory, since a candidate
/// can be message text. With `countsURL` (`PromptCacheSwitches.footerCounts`, crunch job 67) their
/// counts are saved too, as hashes only (`LearnedFooters.countKey`, hashed chat keys), so a relaunch
/// doesn't start them over.
public final class LearnedFooterStore {
    /// Learned units kept per app.
    public static let perApp = 40

    public struct Entry: Codable, Equatable, Sendable {
        public var unit: LearnedFooters.Unit
        public var learnedAt: Date
    }

    private let fileURL: URL?
    private let countsURL: URL?
    /// Saved counts per app, read at launch, handed to each app's learner when it is first made.
    private var savedCounts: [String: [String: [UInt64]]] = [:]
    private var saved: [String: [Entry]] = [:]
    private var learners: [String: LearnedFooters.Learner] = [:]
    /// Called after every change (learned, deleted), for Settings.
    public var onChange: (() -> Void)?

    /// `fileURL` nil keeps everything in memory (tests). `countsURL` nil keeps the counts in memory.
    public init(fileURL: URL?, countsURL: URL? = nil) {
        self.fileURL = fileURL
        self.countsURL = countsURL
        if let countsURL, let data = try? Data(contentsOf: countsURL),
           let decoded = try? JSONDecoder().decode([String: [String: [UInt64]]].self, from: data) {
            savedCounts = decoded
        }
        guard let fileURL else { return }
        saved = SafeLoad.json(LenientDictionary<LenientArray<Entry>>.self, at: fileURL)?.values.mapValues(\.values) ?? [:]
    }

    public func units(app: String) -> [LearnedFooters.Unit] { (saved[app] ?? []).map(\.unit) }

    /// Counts one read's zone for `chat` (`LearnedFooters.chatKey`). Writes only when a unit was learned.
    public func observe(zone: [FooterZoneLine], app: String, chat: String, now: Date = Date()) {
        guard !zone.isEmpty else { return }
        var learner = learners[app]
            ?? LearnedFooters.Learner(learned: units(app: app), counts: countsURL == nil ? [:] : savedCounts[app] ?? [:])
        let added = learner.chatsAdded
        let newly = learner.observe(zone: zone, chat: chat)
        learners[app] = learner
        // Counts change on a candidate's first sighting in a chat (a new chat, or for Claude desktop a new
        // day), not on every read.
        if countsURL != nil, learner.chatsAdded != added || !newly.isEmpty {
            savedCounts[app] = learner.counts
            writeCounts()
        }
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
        if countsURL != nil, !savedCounts.isEmpty {
            savedCounts = [:]
            writeCounts()
        }
        if let fileURL { try? SafeLoad.removeCopies(of: fileURL) }
        guard !saved.isEmpty else { return }
        saved = [:]
        write()
    }

    private func writeCounts() {
        guard let countsURL, let data = try? JSONEncoder().encode(savedCounts) else { return }
        try? FileManager.default.createDirectory(at: countsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: countsURL, options: .atomic)
    }

    private func write() {
        onChange?()
        guard let fileURL else { return }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
