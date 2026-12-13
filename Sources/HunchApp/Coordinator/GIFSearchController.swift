// GIF search (`/gif cats`): the searches, the previews and the grid's state. The coordinator owns
// the ghost and the keys; this owns what goes out to KLIPY (nothing before the user allows it)
// and what the grid shows.
import AppKit
import HunchCore
import HunchEndpoint
import HunchGIF
import HunchOverlay

@MainActor
final class GIFSearchController {
    /// Keychain account of the user's own KLIPY key (Settings → Macros).
    static let keychainAccount = "gif.klipy"
    /// Pause after the last letter before a search goes out.
    static let debounce: Duration = .milliseconds(300)
    static let cacheLimit = 24

    enum Phase: Equatable {
        case consent, loading, results, empty
        case message(String)
    }

    let panel = GIFGridPanel()
    /// The grid's state changed (results or previews arrived): redraw it.
    var onChange: (() -> Void)?
    /// nil until the user answers; `allowNow` covers the moment between Tab and the saved setting.
    private let consent: () -> Bool?
    private var allowNow = false

    private(set) var field: FieldID?
    private(set) var query = ""
    private(set) var phase: Phase = .loading
    /// Every result loaded so far for `query`; the grid shows one page of them (two rows).
    private(set) var results: [GIFResult] = []
    /// Index into `results` (not the page).
    private(set) var selected = 0
    /// KLIPY's token for the batch after `results`; nil at the end.
    private var nextPos: String?
    private var moreTask: Task<Void, Never>?
    private var previews: [String: NSImage] = [:]
    private var cache: [String: GIFPage] = [:]
    private var cacheOrder: [String] = []
    private var searchTask: Task<Void, Never>?
    private var previewTasks: [String: Task<Void, Never>] = [:]

    init(consent: @escaping () -> Bool?) {
        self.consent = consent
    }

    var isActive: Bool { field != nil }

    /// GIFs on one page of the grid.
    static var perPage: Int { GIFGridPanel.columns * GIFGridPanel.rows }
    private var page: Int { PickListRules.page(of: selected, perPage: Self.perPage) }

    /// The key to search with: the user's own, else the one this build carries.
    static func key() -> String? {
        GIFKey.resolve(userKey: KeychainKeyStore().apiKey(forAccount: keychainAccount),
                       bundled: Bundle.main.object(forInfoDictionaryKey: GIFKey.infoKey) as? String)
    }

    static var hasBundledKey: Bool {
        GIFKey.resolve(userKey: nil, bundled: Bundle.main.object(forInfoDictionaryKey: GIFKey.infoKey) as? String) != nil
    }

    /// The text before the caret now ends in `/gif <query>` in `field`.
    func update(query: String, field: FieldID) {
        guard query != self.query || field != self.field else { return }
        self.field = field
        self.query = query
        selected = 0
        searchTask?.cancel()
        moreTask?.cancel()
        moreTask = nil
        guard consent() == true || allowNow else {
            phase = .consent
            return
        }
        guard let key = Self.key() else {
            phase = .message("Add a KLIPY API key in Settings → Macros to search GIFs.")
            return
        }
        let normalized = query.lowercased()
        if let cached = cache[normalized] {
            show(cached)
            return
        }
        phase = .loading
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            do {
                let found = try await KlipyClient.search(key: key, query: query)
                guard !Task.isCancelled, let self, self.query == query else { return }
                self.remember(found, for: normalized)
                self.show(found)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self, self.query == query else { return }
                if (error as? URLError)?.code == .cancelled { return }
                self.phase = .message(Self.describe(error))
                SuggestionCoordinator.perf("gif search failed: \(Self.describe(error))")
            }
            self?.onChange?()
        }
    }

    /// Tab on the consent grid: allowed from now on (the caller saves it); search what's typed.
    func allow() {
        allowNow = true
        let query = self.query, field = self.field
        self.query = ""
        if let field { update(query: query, field: field) }
    }

    func move(_ step: PickStep) {
        guard phase == .results else { return }
        selected = PickListRules.move(selected, count: results.count, columns: GIFGridPanel.columns, step: step)
        loadPreviews()
        // On the last loaded page: fetch the next batch, so Down finds it there.
        let loadedPages = (results.count + Self.perPage - 1) / Self.perPage
        if page >= loadedPages - 1 { loadMore() }
    }

    /// The batch after `results`, appended (a result already shown is skipped).
    private func loadMore() {
        guard moreTask == nil, let pos = nextPos, let key = Self.key() else { return }
        let query = self.query, normalized = query.lowercased()
        moreTask = Task { [weak self] in
            let next = try? await KlipyClient.search(key: key, query: query, pos: pos)
            guard let self, !Task.isCancelled, self.query == query else { return }
            self.moreTask = nil
            guard let next else {
                self.nextPos = nil   // a failed batch ends paging for this search
                return
            }
            let seen = Set(self.results.map(\.id))
            self.results += next.results.filter { !seen.contains($0.id) }
            self.nextPos = next.next
            self.remember(GIFPage(results: self.results, next: self.nextPos), for: normalized)
            self.loadPreviews()
            self.onChange?()
        }
    }

    /// Highlights result `index` (a click); false when there's no such result.
    func select(_ index: Int) -> Bool {
        guard phase == .results, results.indices.contains(index) else { return false }
        selected = index
        return true
    }

    /// Highlights the `index`th GIF of the page shown (a click); false when there's no such result.
    func selectOnPage(_ index: Int) -> Bool {
        select(page * Self.perPage + index)
    }

    var selectedResult: GIFResult? {
        phase == .results && results.indices.contains(selected) ? results[selected] : nil
    }

    var gridState: GIFGridState {
        switch phase {
        case .consent: .consent(query: query)
        case .loading: .loading(query: query)
        case .empty: .empty(query: query)
        case .message(let text): .message(text)
        case .results:
            pageState()
        }
    }

    /// The page holding the highlight: its GIFs, and whether there are more above or below.
    private func pageState() -> GIFGridState {
        let start = page * Self.perPage
        let shown = Array(results[min(start, results.count)..<min(start + Self.perPage, results.count)])
        let below = start + Self.perPage < results.count || nextPos != nil
        return .results(query: query, titles: shown.map(\.title), images: shown.map { previews[$0.id] },
                        selected: selected - start, above: start > 0, below: below)
    }

    /// What the ghost at the caret says.
    var ghostText: String {
        switch phase {
        case .consent: "  ⇥ allow GIF search"
        case .results: "  ⇥ insert GIF"
        default: "  GIF"
        }
    }

    func reset() {
        searchTask?.cancel()
        searchTask = nil
        previewTasks.values.forEach { $0.cancel() }
        previewTasks = [:]
        moreTask?.cancel()
        moreTask = nil
        field = nil
        query = ""
        nextPos = nil
        results = []
        selected = 0
        panel.hide()
    }

    private func show(_ found: GIFPage) {
        results = found.results
        nextPos = found.next
        selected = min(selected, max(0, results.count - 1))
        phase = results.isEmpty ? .empty : .results
        loadPreviews()
    }

    /// Previews for the page shown and the one after it (fetched once each).
    private func loadPreviews() {
        let start = page * Self.perPage
        let wanted = results[min(start, results.count)..<min(start + 2 * Self.perPage, results.count)]
        for result in wanted where previews[result.id] == nil && previewTasks[result.id] == nil {
            previewTasks[result.id] = Task { [weak self] in
                let data = try? await KlipyClient.download(result.previewURL)
                guard let self else { return }
                self.previewTasks[result.id] = nil
                guard let data, let image = NSImage(data: data) else { return }
                self.previews[result.id] = image
                if self.results.contains(where: { $0.id == result.id }) { self.onChange?() }
            }
        }
        // Previews for other searches are dropped (they are small; the cache keeps the lists).
        if previews.count > 96 {
            let keep = Set(results.map(\.id))
            previews = previews.filter { keep.contains($0.key) }
        }
    }

    private func remember(_ found: GIFPage, for query: String) {
        cache[query] = found
        cacheOrder.removeAll { $0 == query }
        cacheOrder.append(query)
        while cacheOrder.count > Self.cacheLimit { cache[cacheOrder.removeFirst()] = nil }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case KlipyError.http(401), KlipyError.http(403): "KLIPY refused the API key."
        case KlipyError.http(429): "Too many GIF searches for now. Try again in a while."
        case KlipyError.http(let code): "KLIPY isn't answering right now (error \(code))."
        case KlipyError.tooLarge: "That GIF is too big to paste."
        case let url as URLError where url.code == .notConnectedToInternet: "You're offline."
        default: "Couldn't reach KLIPY."
        }
    }

    // MARK: Inserting

    /// The picked GIF as a file in Hunch's caches (pasted as an attachment), or nil if it can't be had.
    /// Off the main thread (nonisolated): writing a few MB and pruning the folder would stall typing
    /// right between the Backspaces and the paste. Only real GIF data is kept (an HTML error page
    /// answered with 200 isn't pasted as a .gif).
    nonisolated static func file(for result: GIFResult, query: String) async -> (url: URL, data: Data)? {
        guard let data = try? await KlipyClient.download(result.gifURL), !data.isEmpty,
              data.starts(with: Array("GIF8".utf8)) else { return nil }
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("Hunch/GIFs", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        pruneOldFiles(in: folder)
        let url = folder.appendingPathComponent(GIFInsertRules.fileName(query: query, id: result.id))
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return (url, data)
    }

    /// GIFs pasted more than a day ago (the app that took one has its own copy by then).
    nonisolated private static func pruneOldFiles(in folder: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-86_400)
        for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff { try? fm.removeItem(at: url) }
        }
    }
}
