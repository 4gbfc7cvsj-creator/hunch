import Foundation
import HunchCore

/// The welcome tour's Macros demo, as data: a line of text and the macro typed after it. The results
/// come from the real detector (`result(of:settings:environment:)`), so the demo can't promise
/// something macros don't do.
public enum MacrosDemo {
    public struct Example: Sendable, Equatable {
        /// The text already typed, with its trailing space.
        public let before: String
        /// The macro, without its trigger.
        public let query: String
        public let kind: MacroKind
    }

    public static let script: [Example] = [
        Example(before: "With the discount that\u{2019}s ", query: "20% off 80", kind: .math),
        Example(before: "Let\u{2019}s meet on ", query: "in 3 days", kind: .dates),
        Example(before: "The trail is ", query: "10km to mi", kind: .units),
    ]

    /// The macro as typed: the kind's own trigger, or the default when that one can't be used.
    public static func typed(_ example: Example, settings: MacroSettings) -> String {
        let trigger = settings.trigger(for: example.kind)
        return (MacroSettings.isUsableTrigger(trigger) ? trigger : MacroSettings.defaultTrigger) + example.query
    }

    /// What the ghost shows after the macro and what Tab puts in its place; nil when it has no result.
    /// Only the triggers count: the demo shows every kind, whatever is switched off.
    public static func result(of example: Example, settings: MacroSettings,
                              environment: MacroEnvironment = MacroEnvironment()) -> (display: String, text: String)? {
        let typed = typed(example, settings: settings)
        var plain = MacroSettings()
        plain.setTrigger(String(typed.dropLast(example.query.count)), for: example.kind)
        guard let match = MacroDetector.detect(before: example.before + typed, settings: plain, models: [], environment: environment),
              match.kind == example.kind, match.typed == typed,
              case .insert(let text, _) = match.action else { return nil }
        return (match.display, text)
    }
}
