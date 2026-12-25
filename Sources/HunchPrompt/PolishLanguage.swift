// The language of a text the writer asked to polish, so the prompt can name it. Pure.
import Foundation
import HunchCore
import NaturalLanguage

/// "Keep the language I wrote in" isn't enough for a small model: E4B-it translated Chinese polishes into
/// English with an English keyboard's "I write in: English", and with no such line at all. Naming the
/// language of the text is what holds it (docs/features/polish-language.md).
enum PolishLanguage {
    struct Match: Equatable {
        /// BCP-47 code: "en", "fr", "zh-Hant", "zh-Hans", "zh" (neither script's own characters), "ja".
        var code: String
        /// As the prompt names it: "French", "Traditional Chinese".
        var name: String
    }

    /// How sure the recognizer must be of another language written in an alphabet, and the most it may
    /// give English beside it: rough English ("idk tbh, prob nah") reads as Indonesian at 0.99, and naming
    /// the wrong language would cause the very translation this prevents. English itself only has to lead.
    static let minConfidence = 0.9
    static let maxEnglish = 0.001
    static let minWords = 4

    /// The main language of `text`; nil when it is too short or unclear to say.
    static func detect(_ text: String) -> Match? {
        var han = 0, kana = 0, hangul = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: han += 1
            case 0x3041...0x3096, 0x30A1...0x30FA: kana += 1
            case 0xAC00...0xD7A3, 0x1100...0x11FF: hangul += 1
            default: break
            }
        }
        // Words in an alphabet, each counted like one East Asian character: Chinese with a few English
        // terms in it is Chinese ("這個 feature 我們下週 release").
        let words = text.split { !($0.isLetter || $0 == "'" || $0 == "\u{2019}") }
            .flatMap { $0.split { $0.unicodeScalars.contains { $0.value >= 0x1100 } } }.count
        let eastAsian = han + kana + hangul
        if eastAsian > words {
            if hangul * 2 > eastAsian { return Match(code: "ko", name: "Korean") }
            if kana * 10 > eastAsian { return Match(code: "ja", name: "Japanese") }
            if HanScript.usesTraditional(text) { return Match(code: "zh-Hant", name: "Traditional Chinese") }
            if HanScript.usesSimplified(text) { return Match(code: "zh-Hans", name: "Simplified Chinese") }
            return Match(code: "zh", name: "Chinese")
        }
        guard words >= minWords else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 20)
        guard let top = guesses.max(by: { $0.value < $1.value }) else { return nil }
        if top.key == .english { return top.value >= 0.5 ? Match(code: "en", name: "English") : nil }
        guard top.value >= minConfidence, guesses[.english] ?? 0 < maxEnglish,
              let name = Locale(identifier: "en_US").localizedString(forIdentifier: top.key.rawValue)
        else { return nil }
        return Match(code: top.key.rawValue, name: name)
    }

    /// What the "I write in:" line says for a polish: the language of the text, not of the selected
    /// keyboard. English keeps the writer's own form ("en-US"); empty (no line) when unsure.
    static func languages(for match: Match?, preferred: [String]) -> [String] {
        guard let match else { return [] }
        guard match.code == "en" else { return [match.name] }
        let own = preferred.filter { $0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first == "en" }
        return own.isEmpty ? [match.name] : own
    }
}
