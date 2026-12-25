// Voice runs macros: a dictation that starts with a keyword runs the macro it names instead of
// going in as text. "deepseek, what's the capital of Peru" asks that Ask model; "calculate 15% of 80",
// "convert 5 miles to km" and "date next friday" put the result in. The spoken words are turned into
// what the user would have typed (`/deepseek …`, `=15% of 80`, …) and run through `MacroDetector`, so a
// voice macro follows the typed one's rules exactly: the kind must be on here, and only a query with a
// result counts. No keyword, or no result: ordinary dictation. Pure.
import Foundation
import HunchCore

public enum VoiceMacro {
    /// Spoken keywords per kind (lowercased). English and Chinese, traditional and simplified.
    public static let keywords: [(kind: MacroKind, words: [String])] = [
        (.math, ["calculate", "compute", "計算", "计算"]),
        (.units, ["convert", "換算", "换算", "轉換", "转换"]),
        (.dates, ["date", "日期"]),
    ]

    /// What the dictation `transcript` asks for, or nil for ordinary dictation. `settings` are the macro
    /// settings in effect here (`MacroSettings.effective`), `models` the Ask models usable here. Only an
    /// Ask or a result to insert counts: a currency query that still needs the user's consent or rates
    /// is left as dictation.
    public static func detect(_ transcript: String, settings: MacroSettings, models: [PromptModel],
                              environment: MacroEnvironment = MacroEnvironment()) -> MacroMatch? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.enabled, !text.isEmpty, !text.contains(where: \.isNewline) else { return nil }

        // Ask: the model's command name (what is typed after the trigger), then a comma or colon, then the
        // prompt. Not its display name: "Claude, can you send the file" is talking to a person.
        // Built here rather than through `MacroDetector`, which reads from the end and would take a later
        // trigger inside the prompt ("what is /5 + 5") for its own macro. The Ask kind is on here when its
        // trigger is usable (`MacroSettings.effective` empties it otherwise); `models` are the usable ones.
        let askTrigger = settings.trigger(for: .ask)
        if MacroSettings.isUsableTrigger(askTrigger) {
            for model in models where !model.command.isEmpty {
                guard let rest = after(model.command, in: text, needsMark: true) else { continue }
                let prompt = rest.trimmingCharacters(in: .whitespaces)
                guard !prompt.isEmpty, prompt.count <= DirectPromptTrigger.maxPromptCharacters else { continue }
                return MacroMatch(kind: .ask, typed: askTrigger + model.command + " " + prompt,
                                  display: "  ⇥ Ask \(model.name)", action: .ask(model, prompt: prompt))
            }
        }

        // Math, units, dates: the keyword, then the query.
        for (kind, words) in keywords {
            let trigger = settings.trigger(for: kind)
            guard MacroSettings.isUsableTrigger(trigger) else { continue }
            for word in words {
                guard let rest = after(word, in: text, needsMark: false) else { continue }
                var query = trimEnd(rest.trimmingCharacters(in: .whitespaces))
                query = spokenNumbers(query)
                if kind == .math { query = spokenMath(query) }
                if kind == .units { query = spokenUnits(query) }
                guard !query.isEmpty else { continue }
                // The whole query, not a later trigger inside it ("10 / 2" with "/" as a trigger).
                guard let match = MacroDetector.detect(before: trigger + query, settings: settings, models: [],
                                                       commands: [], environment: environment),
                      match.kind == kind, match.typed == trigger + query, case .insert = match.action else { continue }
                return match
            }
        }
        return nil
    }

    /// The text after `word` at the start of `text`, or nil. Case and spaces or hyphens inside the word
    /// are ignored ("Deep Seek" for "deepseek"). After it comes a comma or colon (`needsMark`), or for a
    /// keyword a space, a comma or colon, or nothing when either side is Chinese.
    static func after(_ word: String, in text: String, needsMark: Bool) -> Substring? {
        let target = Array(word.lowercased().filter { !$0.isWhitespace && $0 != "-" })
        guard !target.isEmpty else { return nil }
        var i = text.startIndex
        var matched = 0
        while i < text.endIndex, matched < target.count {
            let c = Character(text[i].lowercased())
            if c == target[matched] {
                matched += 1
            } else if !(matched > 0 && (c == " " || c == "-")) {
                return nil
            }
            i = text.index(after: i)
        }
        guard matched == target.count else { return nil }
        let rest = text[i...]
        guard let next = rest.first else { return nil }
        if ",:，：、".contains(next) { return rest.dropFirst() }
        if needsMark { return nil }
        if next.isWhitespace { return rest }
        let cjk = word.unicodeScalars.contains(where: VoiceScript.isCJK) || next.unicodeScalars.contains(where: VoiceScript.isCJK)
        return cjk ? rest : nil
    }

    /// Drops the end marks speech-to-text adds (".", "?", "!", "。").
    static func trimEnd(_ s: String) -> String {
        var out = s
        while let last = out.last, ".?!。？！".contains(last) { out.removeLast() }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty",
        "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million",
    ]

    /// Number words as digits, as speech-to-text often writes small ones: "in three days" → "in 3 days",
    /// "twenty-five times two" → "25 times 2". A run that doesn't read as one number stays as it is.
    static func spokenNumbers(_ s: String) -> String {
        let words = s.split(separator: " ").map(String.init)
        guard words.contains(where: { $0.lowercased().split(separator: "-").allSatisfy { numberWords.contains(String($0)) } })
        else { return s }
        let reader = NumberFormatter()
        reader.numberStyle = .spellOut
        reader.locale = Locale(identifier: "en_US")
        func isNumber(_ w: String) -> Bool {
            let parts = w.lowercased().split(separator: "-")
            return !parts.isEmpty && parts.allSatisfy { numberWords.contains(String($0)) }
        }
        // "one hundred and five"
        func joins(_ k: Int) -> Bool {
            words[k].lowercased() == "and" && k > 0 && k + 1 < words.count && isNumber(words[k + 1])
                && ["hundred", "thousand", "million"].contains(words[k - 1].lowercased())
        }
        var out: [String] = []
        var i = 0
        while i < words.count {
            var end = i
            while end < words.count, isNumber(words[end]) || joins(end) { end += 1 }
            guard end > i else { out.append(words[i]); i += 1; continue }
            let run = words[i..<end].flatMap { $0.lowercased().split(separator: "-").map(String.init) }.filter { $0 != "and" }
            out.append(value(run, reader: reader) ?? words[i..<end].joined(separator: " "))
            i = end
        }
        // "2 point 5" → "2.5"
        return out.joined(separator: " ")
            .replacingOccurrences(of: "([0-9]) point ([0-9])", with: "$1.$2", options: .regularExpression)
    }

    /// "twenty five" → "25". The formatter wants its own spelling ("twenty-five"), so tens and ones are joined.
    /// Digits said one by one ("two three") are no number: the formatter would read 203.
    private static func value(_ run: [String], reader: NumberFormatter) -> String? {
        let scales: Set<String> = ["hundred", "thousand", "million"]
        for (word, next) in zip(run, run.dropFirst()) where !scales.contains(word) && !word.hasSuffix("ty") {
            // After "nineteen" a ten may follow ("nineteen ninety nine"); after a single digit only "hundred" and up.
            let year = (word.hasSuffix("teen") || ["ten", "eleven", "twelve"].contains(word)) && next.hasSuffix("ty")
            guard scales.contains(next) || year else { return nil }
        }
        var spelled = ""
        for (k, word) in run.enumerated() {
            let afterTens = k > 0 && run[k - 1].hasSuffix("ty") && !word.hasSuffix("ty")
                && !["hundred", "thousand", "million"].contains(word)
            spelled += k == 0 ? word : (afterTens ? "-" : " ") + word
        }
        return reader.number(from: spelled).map { "\($0.intValue)" }
    }

    /// Spoken operators as symbols: "15 times 4" → "15 * 4", "2 to the power of 8" → "2 ^ 8".
    static func spokenMath(_ s: String) -> String {
        var out = " " + s.lowercased() + " "
        let words: [(String, String)] = [
            ("the square root of", "sqrt"), ("square root of", "sqrt"), ("to the power of", "^"), ("multiplied by", "*"), ("divided by", "/"), ("percent", "%"),
            ("plus", "+"), ("minus", "-"), ("times", "*"), ("squared", "^ 2"), ("cubed", "^ 3"),
            ("加", "+"), ("減", "-"), ("减", "-"), ("乘以", "*"), ("乘", "*"), ("除以", "/"),
        ]
        for (spoken, symbol) in words {
            out = out.replacingOccurrences(of: " \(spoken) ", with: " \(symbol) ")
            if spoken.unicodeScalars.contains(where: VoiceScript.isCJK) {
                out = out.replacingOccurrences(of: spoken, with: " \(symbol) ")
            }
        }
        return out.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// "5 miles into km" → "5 miles to km".
    static func spokenUnits(_ s: String) -> String {
        s.replacingOccurrences(of: " into ", with: " to ")
    }
}

enum VoiceScript {
    /// Han, kana and Hangul scalars.
    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FFFF:
            return true
        default:
            return false
        }
    }
}
