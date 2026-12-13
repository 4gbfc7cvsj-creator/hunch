// Finds a macro right before the caret: a trigger character at the start of a line or after a
// space, then a query up to the caret. Only a query with a result counts, so an app's own slash
// commands (`/giphy`, `/remind`) are left alone. Pure.
import Foundation
import HunchCore

/// What the detector needs besides the text: the clock and locale for dates, and the clipboard for
/// snippets that ask for it (read only when one does).
public struct MacroEnvironment: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    public var clipboard: @Sendable () -> String?
    /// Screen awareness has a read for this field: a command that reads the screen may run with
    /// no text before it.
    public var hasScreen: Bool
    /// The cached exchange rates (currency in unit conversion), nil before the first fetch.
    public var currencyRates: CurrencyRates?

    public init(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
                clipboard: @escaping @Sendable () -> String? = { nil }, hasScreen: Bool = false,
                currencyRates: CurrencyRates? = nil) {
        self.hasScreen = hasScreen
        self.currencyRates = currencyRates
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.clipboard = clipboard
    }
}

public struct MacroMatch: Equatable {
    public enum Action: Equatable {
        /// Replace the typed trigger and query with `text`, then move the caret back `caretBack`
        /// characters (a snippet's `{cursor}`).
        case insert(text: String, caretBack: Int)
        /// Run a model command on `input`; its answer replaces `span` (the text before the caret,
        /// ending with the typed trigger and name).
        case command(ModelMacro, input: String, span: String)
        /// Ask a direct-prompt model `prompt` (maybe empty: the panel opens for one).
        case ask(PromptModel, prompt: String)
        /// Search GIFs for `query` (online; the grid picker takes over).
        case gifSearch(query: String)
        /// Look up synonyms or antonyms of `word` (online; the picker takes over with a word list).
        case wordSearch(WordRelation, word: String)
        /// An online lookup's first-use question: Tab allows it, Esc turns it off.
        case allowLookup(OnlineLookup)
        /// A currency query before any rates are cached: they are being fetched.
        case waitForRates
    }

    public enum WordRelation: String, Sendable, Equatable {
        case synonyms, antonyms
    }

    public var kind: MacroKind
    /// The trigger and query as typed, up to the caret.
    public var typed: String
    /// What the ghost shows after the caret.
    public var display: String
    public var action: Action
    /// A pick-list row: the trigger and name (`/sig`), and what it does (snippet's first line, command
    /// label, Ask model). Set on name matches only (`MacroDetector.candidates`).
    public var title: String = ""
    public var detail: String = ""
    /// A currency result or question: the app fetches rates when its cache is old or missing.
    public var usesRates = false
}

public enum MacroDetector {
    /// Longest stretch of a line looked at.
    static let maxLine = 2400
    /// Longest query for every kind but Ask (which takes a whole prompt).
    static let maxShortQuery = 60

    /// `models`: the direct-prompt models usable here (Ask). `commands`/`snippets` come from
    /// `settings`; commands whose model can't be used here should be filtered out by the caller.
    public static func detect(before: String, settings: MacroSettings, models: [PromptModel],
                              commands: [ModelMacro]? = nil,
                              environment: MacroEnvironment = MacroEnvironment()) -> MacroMatch? {
        guard settings.enabled, !before.isEmpty else { return nil }
        let commands = commands ?? settings.commands
        let line = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last.map(String.init)
            ?? before
        let window = String(line.suffix(maxLine))
        let triggers = Set(MacroKind.allCases.map { settings.trigger(for: $0) }.filter(MacroSettings.isUsableTrigger))
        guard !triggers.isEmpty else { return nil }

        // From the caret back: the nearest trigger whose query has a result wins.
        var index = window.endIndex
        while index > window.startIndex {
            index = window.index(before: index)
            let c = String(window[index])
            guard triggers.contains(c) else { continue }
            if index > window.startIndex, !window[window.index(before: index)].isWhitespace { continue }
            let query = String(window[window.index(after: index)...])
            let typed = c + query
            let textBefore = String(before.dropLast(typed.count))
            if let match = evaluate(trigger: c, query: query, typed: typed, textBefore: textBefore,
                                    settings: settings, models: models, commands: commands,
                                    environment: environment) {
                return match
            }
        }
        return nil
    }

    private static func evaluate(trigger: String, query: String, typed: String, textBefore: String,
                                 settings: MacroSettings, models: [PromptModel], commands: [ModelMacro],
                                 environment: MacroEnvironment) -> MacroMatch? {
        guard let first = query.first, !first.isWhitespace else { return nil }
        func uses(_ kind: MacroKind) -> Bool { settings.trigger(for: kind) == trigger }
        let short = query.count <= maxShortQuery
        let lower = query.lowercased()
        let isName = !query.contains(where: \.isWhitespace)

        // Exact names first: the user's snippets, then model commands.
        if uses(.snippets), short, isName,
           let snippet = settings.snippets.first(where: { $0.name.lowercased() == lower && !$0.name.isEmpty }) {
            return snippetMatch(snippet, typed: typed, completion: "", environment: environment)
        }
        if uses(.commands), short, isName,
           let command = commands.first(where: { $0.name.lowercased() == lower && !$0.name.isEmpty }),
           let match = commandMatch(command, typed: typed, completion: "", textBefore: textBefore,
                                     environment: environment) {
            return match
        }
        // Online macros: a keyword, a space and the search (GIFs, synonyms, antonyms) or place (map).
        if uses(.online), short {
            if settings.gifsAllowed != false, let search = MacroGIF.query(query) {
                return MacroMatch(kind: .online, typed: typed, display: "  ⇥ GIF", action: .gifSearch(query: search))
            }
            if settings.synonymsAllowed != false {
                for (keyword, relation) in [(MacroSettings.synonymKeyword, MacroMatch.WordRelation.synonyms),
                                            (MacroSettings.antonymKeyword, MacroMatch.WordRelation.antonyms)] {
                    guard let word = MacroGIF.query(query, keyword: keyword) else { continue }
                    let display = settings.synonymsAllowed == nil ? "  ⇥ allow word lookups" : "  ⇥ \(relation.rawValue)"
                    return MacroMatch(kind: .online, typed: typed, display: display,
                                      action: .wordSearch(relation, word: word))
                }
            }
            if let place = MacroGIF.query(query, keyword: MacroSettings.mapKeyword, minimum: 1),
               let text = MacroMap.text(place, provider: settings.mapProvider) {
                return MacroMatch(kind: .online, typed: typed,
                                  display: "  → \(MacroMap.title(place)): \(settings.mapProvider.title) link",
                                  action: .insert(text: text, caretBack: 0))
            }
        }
        // Ask: a model's name, then nothing or a space and the prompt.
        if uses(.ask), query.count <= DirectPromptTrigger.maxPromptCharacters {
            for model in models where !model.command.isEmpty {
                let name = model.command.lowercased()
                guard lower.hasPrefix(name), let rest = remainder(of: query, afterName: name) else { continue }
                guard rest.isEmpty || rest.first!.isWhitespace else { continue }
                let prompt = rest.trimmingCharacters(in: .whitespaces)
                return MacroMatch(kind: .ask, typed: typed, display: "  ⇥ Ask \(model.name)",
                                  action: .ask(model, prompt: prompt))
            }
        }
        guard short else { return nil }
        // The user's own longer name beats a built-in reading of what is typed so far: `/mon` with a snippet
        // `monthly` completes the snippet (and lists the other names), rather than showing Monday's date.
        let longerName = isName && (
            (uses(.snippets) && settings.snippets.contains { $0.name.count > query.count && $0.name.lowercased().hasPrefix(lower) })
            || (uses(.commands) && commands.contains { $0.name.count > query.count && $0.name.lowercased().hasPrefix(lower) })
            || (uses(.ask) && models.contains { $0.command.count > query.count && $0.command.lowercased().hasPrefix(lower) }))
        if uses(.dates), !longerName, let text = MacroDates.evaluate(query, now: environment.now, calendar: environment.calendar,
                                                        locale: environment.locale) {
            return MacroMatch(kind: .dates, typed: typed, display: "  → \(text)", action: .insert(text: text, caretBack: 0))
        }
        if uses(.units), let text = MacroUnits.evaluate(query) {
            return MacroMatch(kind: .units, typed: typed, display: "  → \(text)", action: .insert(text: text, caretBack: 0))
        }
        if uses(.units), settings.currencyAllowed != false, let currency = MacroCurrency.parse(query) {
            var match: MacroMatch?
            if settings.currencyAllowed == nil {
                match = MacroMatch(kind: .units, typed: typed, display: "  ⇥ allow exchange rates",
                                   action: .allowLookup(.currency))
            } else if let rates = environment.currencyRates {
                if let text = MacroCurrency.evaluate(currency, rates: rates) {
                    match = MacroMatch(kind: .units, typed: typed, display: "  → \(text)",
                                       action: .insert(text: text, caretBack: 0))
                }
            } else {
                match = MacroMatch(kind: .units, typed: typed, display: "  → getting exchange rates…",
                                   action: .waitForRates)
            }
            if var match {
                match.usesRates = true
                return match
            }
        }
        if uses(.math), let value = MacroMath.evaluate(query, locale: environment.locale) {
            let text = MacroMath.format(value)
            return MacroMatch(kind: .math, typed: typed, display: "  = \(text)", action: .insert(text: text, caretBack: 0))
        }
        // Part of a name: complete the first match and list the others.
        guard isName else { return nil }
        var names: [(name: String, make: (String) -> MacroMatch?)] = []
        if uses(.snippets) {
            for snippet in settings.snippets where snippet.name.lowercased().hasPrefix(lower) && snippet.name.count > query.count {
                names.append((snippet.name, { snippetMatch(snippet, typed: typed, completion: $0, environment: environment) }))
            }
        }
        if uses(.commands) {
            for command in commands where command.name.lowercased().hasPrefix(lower) && command.name.count > query.count {
                names.append((command.name, { commandMatch(command, typed: typed, completion: $0, textBefore: textBefore,
                                                environment: environment) }))
            }
        }
        if uses(.ask) {
            for model in models where model.command.lowercased().hasPrefix(lower) && model.command.count > query.count {
                names.append((model.command, { completion in
                    MacroMatch(kind: .ask, typed: typed, display: "\(completion)  ⇥ Ask \(model.name)",
                               action: .ask(model, prompt: ""))
                }))
            }
        }
        if uses(.online) {
            for (keyword, detail) in onlineKeywords(settings) where keyword.hasPrefix(lower) && keyword.count > query.count {
                names.append((keyword, { keywordMatch(keyword, detail: detail, trigger: trigger, typed: typed, completion: $0) }))
            }
        }
        for (offset, entry) in names.enumerated() {
            let completion = String(entry.name.dropFirst(query.count))
            guard var match = entry.make(completion) else { continue }
            let others = names.enumerated().filter { $0.offset != offset }.prefix(3).map { trigger + $0.element.name }
            if !others.isEmpty { match.display += "   · " + others.joined(separator: " ") }
            return match
        }
        // No name starts with it: one that contains it (two letters or more, so a lone letter stays the app's).
        guard query.count >= minContains else { return nil }
        return nameList(trigger: trigger, query: query, typed: typed, textBefore: textBefore, settings: settings,
                        models: models, commands: commands, environment: environment).first
    }

    /// Shortest query matched inside a name (not at its start).
    static let minContains = 2

    /// Most rows a pick list shows.
    public static let listLimit = 8

    /// The pick list for the macro before the caret: every snippet, command and Ask model whose name
    /// matches a name being typed (exact first, then by prefix, then containing it; up to `limit`),
    /// each with its `title` and `detail`. The first row is what `detect` completes. Anything that
    /// isn't a name (dates, units, math, an Ask prompt) is a single result, as is a name with one
    /// match. Empty when `detect` finds nothing.
    public static func candidates(before: String, settings: MacroSettings, models: [PromptModel],
                                  commands: [ModelMacro]? = nil, environment: MacroEnvironment = MacroEnvironment(),
                                  limit: Int = listLimit) -> [MacroMatch] {
        guard let first = detect(before: before, settings: settings, models: models, commands: commands,
                                 environment: environment) else { return [] }
        let isNameKind: Bool = {
            switch first.action {
            case .ask(_, let prompt): return prompt.isEmpty
            case .insert: return first.kind == .snippets || first.kind == .online
            case .command: return true
            case .gifSearch, .wordSearch, .allowLookup, .waitForRates: return false
            }
        }()
        guard isNameKind, let trigger = first.typed.first.map(String.init) else { return [first] }
        let query = String(first.typed.dropFirst())
        guard !query.isEmpty, !query.contains(where: \.isWhitespace) else { return [first] }
        let textBefore = String(before.dropLast(first.typed.count))
        let list = nameList(trigger: trigger, query: query, typed: first.typed, textBefore: textBefore,
                            settings: settings, models: models, commands: commands ?? settings.commands,
                            environment: environment)
        guard !list.isEmpty else { return [first] }
        return Array(list.prefix(max(1, limit)))
    }

    /// Name matches for a list, best first: exact, then prefix, then contains; snippets, then commands,
    /// then Ask models within each.
    private static func nameList(trigger: String, query: String, typed: String, textBefore: String,
                                 settings: MacroSettings, models: [PromptModel], commands: [ModelMacro],
                                 environment: MacroEnvironment) -> [MacroMatch] {
        func uses(_ kind: MacroKind) -> Bool { settings.trigger(for: kind) == trigger }
        let lower = query.lowercased()
        var scored: [(rank: Int, order: Int, match: MacroMatch)] = []
        func add(name: String, make: (String) -> MacroMatch?) {
            let n = name.lowercased()
            guard !n.isEmpty else { return }
            let rank = n == lower ? 0 : n.hasPrefix(lower) ? 1
                : (lower.count >= minContains && n.contains(lower)) ? 2 : -1
            guard rank >= 0 else { return }
            // A prefix match completes the name in the ghost; a contained one can't, so its ghost shows the name.
            let completion = rank == 2 ? "  \(trigger)\(name)" : String(name.dropFirst(query.count))
            guard var match = make(completion) else { return }
            match.title = trigger + name
            scored.append((rank, scored.count, match))
        }
        if uses(.snippets) {
            for snippet in settings.snippets {
                add(name: snippet.name) { snippetMatch(snippet, typed: typed, completion: $0, environment: environment) }
            }
        }
        if uses(.commands) {
            for command in commands {
                add(name: command.name) { commandMatch(command, typed: typed, completion: $0, textBefore: textBefore,
                                                environment: environment) }
            }
        }
        if uses(.ask) {
            for model in models where !model.command.isEmpty {
                add(name: model.command) { completion in
                    MacroMatch(kind: .ask, typed: typed, display: "\(completion)  ⇥ Ask \(model.name)",
                               action: .ask(model, prompt: ""), detail: "Ask \(model.name)")
                }
            }
        }
        if uses(.online) {
            for (keyword, detail) in onlineKeywords(settings) {
                add(name: keyword) { keywordMatch(keyword, detail: detail, trigger: trigger, typed: typed, completion: $0) }
            }
        }
        var seen = Set<String>()
        return scored.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map(\.match)
            .filter { seen.insert($0.title.lowercased()).inserted }
    }

    /// What follows `name` in the original `query`, matched by lowercased text but cut at the original's
    /// own indices (lowercasing can change a character count: "İ" becomes two).
    private static func remainder(of query: String, afterName name: String) -> Substring? {
        var end = query.startIndex
        while end < query.endIndex, query[..<end].lowercased().count < name.count {
            end = query.index(after: end)
        }
        guard query[..<end].lowercased() == name else { return nil }
        return query[end...]
    }

    /// The online keywords in use and what each does (a lookup turned off isn't offered).
    private static func onlineKeywords(_ settings: MacroSettings) -> [(String, String)] {
        var out: [(String, String)] = []
        if settings.gifsAllowed != false { out.append((MacroSettings.gifKeyword, "Search GIFs")) }
        if settings.synonymsAllowed != false {
            out.append((MacroSettings.synonymKeyword, "Synonyms"))
            out.append((MacroSettings.antonymKeyword, "Antonyms"))
        }
        out.append((MacroSettings.mapKeyword, "Map link"))
        return out
    }

    /// `/gi` or `/gif` (`/sy`, `/ma`…): Tab puts in `/gif ` to type the search after.
    private static func keywordMatch(_ keyword: String, detail: String, trigger: String, typed: String,
                                     completion: String) -> MacroMatch {
        MacroMatch(kind: .online, typed: typed, display: "\(completion)  → \(detail.lowercased())",
                   action: .insert(text: trigger + keyword + " ", caretBack: 0), detail: detail)
    }

    private static func snippetMatch(_ snippet: MacroSnippet, typed: String, completion: String,
                                     environment: MacroEnvironment) -> MacroMatch {
        let expanded = MacroSnippetText.expand(snippet.text, environment: environment)
        // What the ghost and pick list show never contains the clipboard (a copied password).
        let shown = MacroSnippetText.expand(snippet.text, environment: environment, clipboardText: "[clipboard]")
        let firstLine = shown.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let preview = firstLine.count > 40 ? String(firstLine.prefix(40)) + "…"
            : (shown.text.contains(where: \.isNewline) ? firstLine + " …" : firstLine)
        return MacroMatch(kind: .snippets, typed: typed, display: "\(completion)  → \(preview)",
                          action: .insert(text: expanded.text, caretBack: expanded.caretBack),
                          detail: preview)
    }

    /// nil when the command has nothing to work on: no text before it, and no screen read for a
    /// command that reads the screen.
    private static func commandMatch(_ command: ModelMacro, typed: String, completion: String,
                                     textBefore: String, environment: MacroEnvironment) -> MacroMatch? {
        let source: String
        switch command.input {
        case .paragraph:
            source = textBefore.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last
                .map(String.init) ?? textBefore
        case .allAbove:
            source = textBefore
        }
        let input = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty || (command.readsScreen && environment.hasScreen) else { return nil }
        let span = command.output == .replace ? source + typed : typed
        return MacroMatch(kind: .commands, typed: typed, display: "\(completion)  ⇥ \(command.label)",
                          action: .command(command, input: input, span: span), detail: command.label)
    }
}

/// Online macro queries (GIF search, synonyms, map). Pure.
public enum MacroGIF {
    /// Shortest search sent.
    public static let minQuery = 2

    /// The search in `gif cats` (after the keyword and a space), or nil when it isn't one or is shorter
    /// than `minimum`.
    public static func query(_ query: String, keyword: String = MacroSettings.gifKeyword,
                             minimum: Int = minQuery) -> String? {
        guard query.count > keyword.count, query.lowercased().hasPrefix(keyword) else { return nil }
        let rest = query.dropFirst(keyword.count)
        guard rest.first == " " else { return nil }
        let search = rest.trimmingCharacters(in: .whitespaces)
        return search.count >= minimum ? search : nil
    }
}

/// `/map taipei 101` → "Taipei 101: <link>", built here (nothing goes online). Pure.
public enum MacroMap {
    /// The place as written into the text: typed all in lowercase, each word gets a capital (short
    /// joining words after the first stay lowercase); any capital typed keeps it as typed.
    public static func title(_ place: String) -> String {
        let trimmed = place.trimmingCharacters(in: .whitespaces)
        guard trimmed == trimmed.lowercased() else { return trimmed }
        let small: Set<String> = ["of", "the", "and", "de", "la", "le", "du", "da", "on", "at", "in", "by", "y"]
        return trimmed.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { index, word in
            let w = String(word)
            if index > 0, small.contains(w) { return w }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    public static func url(_ place: String, provider: MapProvider) -> URL? {
        let query = place.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        switch provider {
        case .apple:
            parts.host = "maps.apple.com"
            parts.path = "/"
            parts.queryItems = [URLQueryItem(name: "q", value: query)]
        case .google:
            parts.host = "www.google.com"
            parts.path = "/maps/search/"
            parts.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "query", value: query)]
        }
        // "+" and "&" in a place name must not read as a space or a new parameter.
        parts.percentEncodedQuery = parts.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    /// What goes in: "Taipei 101: https://maps.apple.com/?q=taipei%20101".
    public static func text(_ place: String, provider: MapProvider) -> String? {
        guard let url = url(place, provider: provider) else { return nil }
        return "\(title(place)): \(url.absoluteString)"
    }
}

/// Snippet placeholders: `{date}`, `{time}`, `{clipboard}`, `{cursor}` (where the caret ends up).
public enum MacroSnippetText {
    public static let placeholders = ["{date}", "{time}", "{clipboard}", "{cursor}"]

    /// `clipboardText` stands in for `{clipboard}` when given (display uses a placeholder); otherwise the
    /// real clipboard is read.
    public static func expand(_ text: String, environment: MacroEnvironment,
                              clipboardText: String? = nil) -> (text: String, caretBack: Int) {
        var out = text
        // "{date mmdd}", "{time hh:mm 24h}": the codes the date macros take.
        for (tag, base) in [("date", "today"), ("time", "now")] {
            while let open = out.range(of: "{\(tag) "), let close = out[open.upperBound...].firstIndex(of: "}") {
                let codes = out[open.upperBound..<close].trimmingCharacters(in: .whitespaces)
                let value = MacroDates.evaluate("\(base) \(codes)", now: environment.now,
                                                calendar: environment.calendar, locale: environment.locale) ?? ""
                out.replaceSubrange(open.lowerBound...close, with: value)
            }
        }
        if out.contains("{date}") {
            let date = MacroDates.evaluate("today", now: environment.now, calendar: environment.calendar,
                                           locale: environment.locale) ?? ""
            out = out.replacingOccurrences(of: "{date}", with: date)
        }
        if out.contains("{time}") {
            let time = MacroDates.evaluate("now", now: environment.now, calendar: environment.calendar,
                                           locale: environment.locale) ?? ""
            out = out.replacingOccurrences(of: "{time}", with: time)
        }
        // The clipboard goes in last, so text copied from anywhere can't add or move a {cursor}.
        let mark = "\u{E000}"
        out = out.replacingOccurrences(of: "{clipboard}", with: mark)
        func fill(_ part: String) -> String {
            guard part.contains(mark) else { return part }
            return part.replacingOccurrences(of: mark, with: clipboardText ?? environment.clipboard() ?? "")
        }
        guard let range = out.range(of: "{cursor}") else { return (fill(out), 0) }
        let before = fill(String(out[..<range.lowerBound]))
        let after = fill(out[range.upperBound...].replacingOccurrences(of: "{cursor}", with: ""))
        return (before + after, after.count)
    }
}

/// A multi-line macro goes in by steps (Backspaces, paste, arrow keys), each waiting for a field read
/// that shows the last one landed: some hosts (Messages) take posted Backspaces, Cmd-V and arrows out
/// of order, so the paste lands after the arrows, or after the clipboard is put back.
public enum MacroInsertCheck {
    /// The text the field should hold before the caret once the trigger's `deleteCount` characters
    /// are gone and `inserted` is in.
    public static func expectedBefore(_ before: String, deleteCount: Int, inserted: String = "") -> String {
        String(before.dropLast(max(0, deleteCount))) + inserted
    }

    /// Whether a read's text before the caret shows `expected`. A cut read (only the last part of a
    /// long field) must end with `expected`'s last part. Line breaks compare alike whatever the host
    /// reports (\r, \r\n, U+2028).
    public static func shows(_ expected: String, readBefore: String, readIsCut: Bool) -> Bool {
        let want = normalized(expected), got = normalized(readBefore)
        guard readIsCut else { return got == want }
        return got.hasSuffix(String(want.suffix(min(want.count, max(1, got.count)))))
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }
}
