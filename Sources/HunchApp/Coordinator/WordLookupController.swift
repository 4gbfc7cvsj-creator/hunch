// Synonyms and antonyms (`/syn happy`, `/ant happy`): the lookups, and the word list in the GIF
// picker's panel. The coordinator owns the ghost and the keys; this owns what goes out to Datamuse
// (nothing before the user allows it) and what the list shows.
import AppKit
import HunchCore
import HunchGIF
import HunchMacros
import HunchOverlay

@MainActor
final class WordLookupController {
    /// Pause after the last letter before a lookup goes out.
    static let debounce: Duration = .milliseconds(300)
    static let cacheLimit = 32
    static var perPage: Int { GIFGridPanel.columns * GIFGridPanel.wordRows }

    enum Phase: Equatable {
        case consent, loading, results, empty
        case message(String)
    }

    let panel = GIFGridPanel()
    /// Results arrived: redraw the list.
    var onChange: (() -> Void)?
    /// nil until the user answers; `allowNow` covers the moment between Tab and the saved setting.
    private let consent: () -> Bool?
    private var allowNow = false

    private(set) var field: FieldID?
    private(set) var word = ""
    private(set) var relation: MacroMatch.WordRelation = .synonyms
    private(set) var phase: Phase = .loading
    /// When the shown word's lookup failed; a read after `retryAfter` tries again.
    private var failedAt: ContinuousClock.Instant?
    static let retryAfter: Duration = .seconds(5)
    private(set) var results: [String] = []
    /// Index into `results`.
    private(set) var selected = 0
    private var cache: [String: [String]] = [:]
    private var cacheOrder: [String] = []
    private var task: Task<Void, Never>?

    init(consent: @escaping () -> Bool?) {
        self.consent = consent
    }

    var isActive: Bool { field != nil }
    private var page: Int { PickListRules.page(of: selected, perPage: Self.perPage) }

    /// The text before the caret now ends in `/syn <word>` (or `/ant`) in `field`.
    func update(word: String, relation: MacroMatch.WordRelation, field: FieldID) {
        // The same word again: nothing to do, unless its lookup failed a while ago (offline, rate limit),
        // then the next read tries again (at most every `retryAfter`).
        let retry: Bool = if case .message = phase, let failedAt, ContinuousClock.now - failedAt >= Self.retryAfter {
            true
        } else {
            false
        }
        guard word != self.word || relation != self.relation || field != self.field || retry else { return }
        failedAt = nil
        self.field = field
        self.word = word
        self.relation = relation
        selected = 0
        task?.cancel()
        // `allowNow` only bridges the moment before the saved answer comes back; after that the saved
        // answer rules, so a lookup switched off and on again in Settings asks again.
        let saved = consent()
        if saved != nil { allowNow = false }
        guard saved == true || allowNow else {
            phase = .consent
            return
        }
        let key = relation.rawValue + ":" + word.lowercased()
        if let cached = cache[key] {
            show(cached)
            return
        }
        phase = .loading
        task = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            do {
                let found = try await DatamuseClient.words(for: word, antonyms: relation == .antonyms)
                guard !Task.isCancelled, let self, self.word == word, self.relation == relation,
                      self.field == field else { return }
                self.remember(found, for: key)
                self.show(found)
            } catch {
                guard !Task.isCancelled, let self, self.word == word, self.field == field else { return }
                if (error as? URLError)?.code == .cancelled { return }
                self.phase = .message(Self.describe(error))
                self.failedAt = .now
                SuggestionCoordinator.perf("word lookup failed: \(Self.describe(error))")
            }
            self?.onChange?()
        }
    }

    /// Tab on the question: allowed from now on (the caller saves it); look up what's typed.
    func allow() {
        allowNow = true
        let word = self.word, field = self.field
        self.word = ""
        if let field { update(word: word, relation: relation, field: field) }
    }

    func move(_ step: PickStep) {
        guard phase == .results else { return }
        selected = PickListRules.move(selected, count: results.count, columns: GIFGridPanel.columns, step: step)
    }

    /// Highlights the `index`th word of the page shown (a click); false when there's no such word.
    func selectOnPage(_ index: Int) -> Bool {
        let at = page * Self.perPage + index
        guard phase == .results, results.indices.contains(at) else { return false }
        selected = at
        return true
    }

    /// The highlighted word, in the typed word's case.
    var selectedWord: String? {
        guard phase == .results, results.indices.contains(selected) else { return nil }
        return DatamuseClient.matchCase(results[selected], to: word)
    }

    private var footer: String {
        "\(relation == .synonyms ? "Synonyms" : "Antonyms") of “\(word)” · Datamuse"
    }

    var gridState: GIFGridState {
        switch phase {
        case .consent:
            return .wordsNote(footer: footer, title: "Look up “\(word)” on Datamuse?",
                              detail: "Synonyms and antonyms send the word you type after /\(MacroSettings.synonymKeyword) "
                                  + "or /\(MacroSettings.antonymKeyword), and your IP address, to Datamuse. "
                                  + "Nothing else from the text box is sent.",
                              hint: "Tab  Allow     Esc  Not now")
        case .loading:
            return .wordsNote(footer: footer, title: "Looking up “\(word)”…", detail: nil)
        case .empty:
            return .wordsNote(footer: footer, title: "No \(relation.rawValue) for “\(word)”",
                              detail: "Try another word, or check its spelling.")
        case .message(let text):
            return .wordsNote(footer: footer, title: text, detail: nil)
        case .results:
            let start = page * Self.perPage
            let shown = Array(results[min(start, results.count)..<min(start + Self.perPage, results.count)])
            return .words(footer: footer, words: shown.map { DatamuseClient.matchCase($0, to: word) },
                          selected: selected - start, above: start > 0, below: start + Self.perPage < results.count)
        }
    }

    /// What the ghost at the caret says.
    var ghostText: String {
        switch phase {
        case .consent: "  ⇥ allow word lookups"
        case .results: "  ⇥ \(selectedWord ?? "")"
        default: "  \(relation.rawValue)"
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        field = nil
        word = ""
        results = []
        selected = 0
        panel.hide()
    }

    private func show(_ found: [String]) {
        results = found
        selected = min(selected, max(0, results.count - 1))
        phase = results.isEmpty ? .empty : .results
    }

    private func remember(_ found: [String], for key: String) {
        cache[key] = found
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.cacheLimit { cache[cacheOrder.removeFirst()] = nil }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case LookupError.http(429): "Too many lookups for now. Try again in a while."
        case LookupError.http(let code): "Datamuse isn't answering right now (error \(code))."
        case let url as URLError where url.code == .notConnectedToInternet: "You're offline."
        default: "Couldn't reach Datamuse."
        }
    }
}
