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

    public init(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
                clipboard: @escaping @Sendable () -> String? = { nil }, hasScreen: Bool = false) {
        self.hasScreen = hasScreen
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
        if uses(.dates), let text = MacroDates.evaluate(query, now: environment.now, calendar: environment.calendar,
                                                        locale: environment.locale) {
            return MacroMatch(kind: .dates, typed: typed, display: "  → \(text)", action: .insert(text: text, caretBack: 0))
        }
        if uses(.units), let text = MacroUnits.evaluate(query) {
            return MacroMatch(kind: .units, typed: typed, display: "  → \(text)", action: .insert(text: text, caretBack: 0))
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
            case .insert: return first.kind == .snippets
            case .command: return true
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
