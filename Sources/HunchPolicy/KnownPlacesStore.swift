import Foundation
import HunchCore
import Synchronization

/// One app or website in Settings → Apps. Places stay listed until the user removes them.
public struct KnownPlace: Codable, Sendable, Equatable {
    public var key: PolicyKey
    /// The app's name when it was added, shown when the app is no longer installed.
    public var name: String?
    public var addedAt: Date
    /// Added with "+" rather than automatically.
    public var manual: Bool
    /// Listed automatically before apps Hunch adds by itself started off: keeps the general settings.
    public var legacy: Bool?
    /// Listed by Hunch while "Add apps automatically" was on: follows the general settings.
    public var onboarded: Bool?
    /// The new-app chip not answered yet (`NewAppChip`); nil: none, or answered.
    public var chip: NewAppChip.Progress?

    public init(key: PolicyKey, name: String? = nil, addedAt: Date, manual: Bool) {
        self.key = key
        self.name = name
        self.addedAt = addedAt
        self.manual = manual
    }
}

/// The apps and websites listed in Settings → Apps: added automatically the first time the
/// user types in them, or by hand with "+". Removing one with "−" also stops it from being
/// added automatically again (only "+" brings it back). Thread-safe; writes only on change
/// (the per-keystroke `noteUsed` check is a dictionary lookup).
public final class KnownPlacesStore: Sendable {
    public static let schemaVersion = 1
    /// Posted on the main queue after the list changes.
    public static let didChange = Notification.Name("Hunch.KnownPlacesDidChange")

    private struct State {
        var places: [PolicyKey: KnownPlace] = [:]
        var removed: Set<PolicyKey> = []
        /// Removed before apps Hunch adds by itself started off: they keep the general settings.
        var legacyRemoved: Set<PolicyKey> = []
        var migrations: Set<String> = []
        /// "Add apps automatically" (Settings → General). Off until the app says otherwise, so tests and
        /// tools see the start-off rule.
        var addsAutomatically = false
    }
    private struct FileFormat: Encodable {
        var schemaVersion: Int
        var places: [KnownPlace]
        var removed: [PolicyKey]
        /// Removed before apps Hunch adds started off (older builds drop the field).
        var legacyRemoved: [PolicyKey]?
        /// One-time updates already run on this file (older builds drop the field).
        var migrations: [String]?
    }
    /// The same file read one place at a time.
    private struct LenientFile: Decodable {
        var schemaVersion: Int
        var places: LenientArray<KnownPlace>
        var removed: LenientArray<PolicyKey>
        var legacyRemoved: LenientArray<PolicyKey>?
        var migrations: [String]?
    }
    /// Places listed automatically before apps Hunch adds started off are marked `legacy` once.
    static let legacyMigration = "startsOff1"

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private let url: URL?
    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    /// `fileURL` nil keeps the list in memory (tests). A missing, unreadable, or
    /// newer-schema file loads as empty, without any place that can't be read; a copy is kept (`SafeLoad`).
    public init(fileURL: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = fileURL
        self.now = now
        var s = State()
        if let fileURL, let file = SafeLoad.json(LenientFile.self, at: fileURL, decoder: Self.decoder) {
            if file.schemaVersion <= Self.schemaVersion {
                for p in file.places.values { s.places[p.key] = p }
                s.removed = Set(file.removed.values)
                s.legacyRemoved = Set(file.legacyRemoved?.values ?? []).intersection(s.removed)
                s.migrations = Set(file.migrations ?? [])
            } else if let data = try? Data(contentsOf: fileURL) {
                SafeLoad.keepCopy(of: data, from: fileURL)
            }
        }
        // Existing users: what was listed automatically keeps the general settings, so no app goes dark
        // on update. A new or empty list has nothing to mark.
        var migrated = false
        if !s.migrations.contains(Self.legacyMigration) {
            for (k, p) in s.places where !p.manual { s.places[k]?.legacy = true }
            // Removing an app only took it off the list then; it kept following the general settings.
            s.legacyRemoved = s.removed
            s.migrations.insert(Self.legacyMigration)
            migrated = !s.places.isEmpty || !s.removed.isEmpty
        }
        state = Mutex(s)
        if migrated { save() }
    }

    /// How a place got into the list (`UncategorizedApps` starts automatic ones off). Places listed
    /// with "Add apps automatically" on, and places not listed yet while it is on, count as `.manual`:
    /// they follow the general settings.
    public func origin(of key: PolicyKey) -> PlaceOrigin {
        state.withLock { s in
            if let p = s.places[key] {
                return p.manual || p.legacy == true || p.onboarded == true ? .manual : .automatic
            }
            guard s.removed.contains(key) else { return s.addsAutomatically ? .manual : .unlisted }
            return s.legacyRemoved.contains(key) ? .manual : .removed
        }
    }

    public var places: [KnownPlace] { state.withLock { Array($0.places.values) } }

    public func contains(_ key: PolicyKey) -> Bool { state.withLock { $0.places[key] != nil } }

    /// The key for a site host: lowercased, without "www.".
    public static func siteKey(_ host: String) -> PolicyKey? {
        var h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h.isEmpty ? nil : .domain(pattern: h)
    }

    /// What the user typed under Websites → "+": a host ("example.com"), a subdomain pattern
    /// ("*.example.com") or a pasted URL. Nil when it isn't a site address.
    public static func siteKey(fromInput raw: String) -> PolicyKey? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: text), url.scheme != nil, let host = url.host() { text = host }
        let wildcard = text.hasPrefix("*.")
        let body = wildcard ? String(text.dropFirst(2)) : text
        guard SiteIdentity.isPlainHost(body), case .domain(let host)? = siteKey(body) else { return nil }
        return .domain(pattern: wildcard ? "*." + host : host)
    }

    /// "Add apps automatically" (Settings → General): new places follow the general settings and get
    /// the new-app chip. Places already listed keep what they have.
    public func setAddsAutomatically(_ on: Bool) {
        state.withLock { $0.addsAutomatically = on }
    }

    /// Automatic add: the user typed here. Ignored when already listed or removed by the user.
    /// Whether a field's app may be listed in Settings → Apps: never Hunch itself (its own prompt boxes pass the
    /// focus gate since `OwnTextInputs`, code-review-3 P2-13).
    public static func listable(bundleID: String, ownBundleID: String?) -> Bool {
        bundleID != ownBundleID
    }

    public func noteUsed(_ key: PolicyKey, name: String? = nil) {
        let changed = state.withLock { s -> Bool in
            guard s.places[key] == nil, !s.removed.contains(key) else { return false }
            var place = KnownPlace(key: key, name: name, addedAt: now(), manual: false)
            if s.addsAutomatically {
                place.onboarded = true
                if NewAppChip.offered(for: key) { place.chip = NewAppChip.Progress() }
            }
            s.places[key] = place
            return true
        }
        if changed { saveAndNotify() }
    }

    // MARK: New-app chip

    /// The place's chip progress while it is not answered yet; nil: no chip there.
    public func chipProgress(_ key: PolicyKey) -> NewAppChip.Progress? {
        state.withLock { $0.places[key]?.chip }
    }

    /// Updates a pending chip's progress; a quiet yes answers it. True when this answered it.
    @discardableResult
    public func updateChip(_ key: PolicyKey, _ change: (NewAppChip.Progress) -> NewAppChip.Progress) -> Bool {
        let result = state.withLock { s -> (changed: Bool, answered: Bool) in
            guard let p = s.places[key]?.chip else { return (false, false) }
            let next = change(p)
            guard next != p else { return (false, false) }
            if next.isQuietYes {
                s.places[key]?.chip = nil
                return (true, true)
            }
            s.places[key]?.chip = next
            return (true, false)
        }
        if result.changed { save() }
        return result.answered
    }

    /// The chip was answered (×, a switch, the settings button): it never shows there again.
    public func answerChip(_ key: PolicyKey) {
        let changed = state.withLock { s -> Bool in
            guard s.places[key]?.chip != nil else { return false }
            s.places[key]?.chip = nil
            return true
        }
        if changed { saveAndNotify() }
    }

    /// "+": lists the place (again) and allows automatic adding again.
    public func add(_ key: PolicyKey, name: String? = nil) {
        state.withLock { s in
            s.removed.remove(key)
            s.legacyRemoved.remove(key)
            if s.places[key] == nil { s.places[key] = KnownPlace(key: key, name: name, addedAt: now(), manual: true) }
        }
        saveAndNotify()
    }

    /// Lists places that have saved settings but aren't listed yet (no effect on removed ones).
    public func adopt(_ keys: some Sequence<PolicyKey>) {
        let changed = state.withLock { s -> Bool in
            var any = false
            for k in keys where s.places[k] == nil {
                s.places[k] = KnownPlace(key: k, addedAt: now(), manual: true)
                s.removed.remove(k)
                s.legacyRemoved.remove(k)
                any = true
            }
            return any
        }
        if changed { saveAndNotify() }
    }

    /// "−": unlists the place and keeps it from being added automatically.
    public func remove(_ key: PolicyKey) {
        state.withLock { s in
            s.places.removeValue(forKey: key)
            s.removed.insert(key)
            s.legacyRemoved.remove(key)
        }
        saveAndNotify()
    }

    private func saveAndNotify() {
        save()
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    private func save() {
        if let url {
            let file = state.withLock { s in
                FileFormat(schemaVersion: Self.schemaVersion,
                           places: s.places.values.sorted { String(describing: $0.key) < String(describing: $1.key) },
                           removed: s.removed.sorted { String(describing: $0) < String(describing: $1) },
                           legacyRemoved: s.legacyRemoved.isEmpty ? nil
                               : s.legacyRemoved.sorted { String(describing: $0) < String(describing: $1) },
                           migrations: s.migrations.sorted())
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(file) {
                try? PrivateFile.write(data, to: url)
            }
        }
    }
}
