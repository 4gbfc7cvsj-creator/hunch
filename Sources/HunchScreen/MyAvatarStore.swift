import Foundation
import HunchCore

/// The writer's own avatars in list chats (Discord), learned from groups holding a message they sent
/// (`ChatSides.assignList`), saved per app (and site) so they survive relaunches. Holds avatar
/// fingerprints and the names read beside them, never message text. A new avatar is saved only once
/// two different sent messages showed up under it (a wrong one would label someone else as the
/// writer for months; late is better). Saved ones refresh on any sighting; old ones drop out by
/// count and age. Main-thread use only.
public final class MyAvatarStore {
    /// Avatars kept per app: several, since each Discord server can show its own (server profile).
    public static let perApp = 8
    /// An avatar not learned again for this long is dropped.
    public static let maxAge: TimeInterval = 180 * 24 * 3600

    private let fileURL: URL?
    private var byApp: [String: [MyAvatar]] = [:]
    /// Different sent messages needed under a new avatar before it's saved.
    public static let confirmationsNeeded = 2
    /// New avatars seen under a sent message, not saved yet, with the sent messages' keys. In memory.
    private var pending: [String: [(avatar: MyAvatar, keys: Set<String>)]] = [:]
    /// Called after every change (learned, deleted), for Settings.
    public var onChange: (() -> Void)?

    /// `fileURL` nil keeps everything in memory (tests).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL else { return }
        byApp = SafeLoad.json(LenientDictionary<LenientArray<MyAvatar>>.self, at: fileURL)?.values.mapValues(\.values) ?? [:]
    }

    public func avatars(app: String, now: Date = Date()) -> [MyAvatar] {
        (byApp[app] ?? []).filter { now.timeIntervalSince($0.learnedAt) <= Self.maxAge }
    }

    /// Adds or refreshes avatars learned on one read. Writes only when something changed.
    public func learn(_ learned: [MyAvatar], app: String, now: Date = Date()) {
        guard !learned.isEmpty else { return }
        var list = avatars(app: app, now: now)
        let before = list
        for entry in learned {
            if let i = list.firstIndex(where: { $0.print.distance(to: entry.print) <= ChatSides.avatarMatch }) {
                var e = list.remove(at: i)
                for n in entry.names where !e.names.contains(n) { e.names.append(n) }
                e.names = Array(e.names.suffix(6))
                // The newest look at the avatar, so a slowly changed picture keeps matching.
                e.print = entry.print
                e.learnedAt = now
                list.append(e)
            } else if let key = entry.sentKey {
                var waiting = pending[app] ?? []
                let i = waiting.firstIndex { $0.avatar.print.distance(to: entry.print) <= ChatSides.avatarMatch }
                var item = i.map { waiting.remove(at: $0) } ?? (avatar: MyAvatar(print: entry.print, names: []), keys: [])
                for n in entry.names where !item.avatar.names.contains(n) { item.avatar.names.append(n) }
                item.keys.insert(key)
                if item.keys.count >= Self.confirmationsNeeded {
                    list.append(MyAvatar(print: entry.print, names: item.avatar.names, learnedAt: now))
                } else {
                    waiting.append(item)
                }
                pending[app] = Array(waiting.suffix(Self.perApp))
            }
        }
        list = Array(list.suffix(Self.perApp))
        guard list != before else { return }
        byApp[app] = list
        write()
    }

    /// Every saved avatar, with its app key (`ScreenContextController.sentKey`), newest first.
    public func all(now: Date = Date()) -> [(app: String, avatar: MyAvatar)] {
        byApp.keys.flatMap { app in avatars(app: app, now: now).map { (app: app, avatar: $0) } }
            .sorted { $0.avatar.learnedAt > $1.avatar.learnedAt }
    }

    /// Forgets one saved avatar.
    public func delete(app: String, print: AvatarPrint) {
        guard let list = byApp[app], list.contains(where: { $0.print == print }) else { return }
        let rest = list.filter { $0.print != print }
        byApp[app] = rest.isEmpty ? nil : rest
        write()
    }

    /// Forgets every saved avatar.
    public func clear() {
        pending = [:]
        if let fileURL { try? SafeLoad.removeCopies(of: fileURL) }
        guard !byApp.isEmpty else { return }
        byApp = [:]
        write()
    }

    private func write() {
        onChange?()
        guard let fileURL else { return }
        guard let data = try? JSONEncoder().encode(byApp) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
