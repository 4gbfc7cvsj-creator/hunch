import HunchCore
import HunchInput
import SwiftUI

struct GeneralPane: View {
    let model: SettingsModel
    @State private var macPredictionsOn = MacInlinePredictions.isEnabled

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .searchScrollTarget("general")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            macPredictionsOn = MacInlinePredictions.isEnabled
        }
        .onAppear { macPredictionsOn = MacInlinePredictions.isEnabled }
    }

    @ViewBuilder private var content: some View {
            if macPredictionsOn {
                Section {
                    LabeledContent {
                        Button("Open Keyboard Settings") { MacInlinePredictions.openKeyboardSettings() }
                    } label: {
                        Label("macOS inline predictions are on", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Apple apps like Mail and Notes show their own grey prediction at the cursor, so it can overlap Hunch\u{2019}s. Turn off \u{201C}Show inline predictive text\u{201D} under Keyboard \u{2192} Text Input.")
                    }
                }
            }
            LoginItemSection()
            UpdatesSection()
            Section {
                Toggle(isOn: model.bind(\.addAppsAutomatically)) {
                    SettingLabel("Add apps automatically", info: Self.addAppsInfo)
                }
                .searchAnchor("general.addApps")
            }
            Section {
                Button("Welcome tour") {
                    NotificationCenter.default.post(name: .showWelcomeTour, object: nil)
                }
                .searchAnchor("general.welcomeTour")
            }
    }

    static let addAppsInfo = "Apps you start typing in get suggestions and autocorrect. The first time Hunch "
        + "suggests or fixes something in a new app, a small card offers to turn either off there. In a browser, "
        + "the card sets the browser, and sites follow it. Off: new apps without a category start with "
        + "everything off until you switch something on in " + SettingsLinks.md("Apps & Sites", "apps") + "."

    /// A log-probability bar with its chance: "−0.75 · 47%".
    static func barLabel(_ logProb: Float) -> String {
        let value = String(format: "%.2f", logProb).replacingOccurrences(of: "-", with: "\u{2212}")
        let percent = Double(exp(logProb)) * 100
        return "\(value) · " + (percent < 1 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent))
    }

    /// The ⓘ for "Dynamic length" (General and per app).
    static let dynamicLengthInfo = "Hunch picks each suggestion\u{2019}s length from how sure it is: one word when unsure, "
        + "up to 15 words when sure, never past the end of the line you\u{2019}re typing on."

    static func lengthName(_ p: LengthPreset) -> String {
        switch p {
        case .short: "Short"
        case .medium: "Medium"
        case .long: "Long"
        case .veryLong: "Very long"
        case .ultra: "Ultra"
        }
    }
}

struct ShortcutsPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                recorder("Accept next word", \.bindings.word)
                .searchAnchor("shortcuts.acceptWord")
                recorder("Accept whole suggestion", \.bindings.full)
                .searchAnchor("shortcuts.acceptAll")
                recorder("Next suggestion style", \.bindings.styleNext)
                .searchAnchor("shortcuts.styleNext")
                recorder("Previous suggestion style", \.bindings.stylePrevious)
                .searchAnchor("shortcuts.stylePrevious")
                recorder("Write for me", \.bindings.writeForMe,
                         info: "Turns the instruction you typed (or the text you selected) into a draft, or polishes it.")
                .searchAnchor("shortcuts.writeForMe")
                DictationShortcutRow(model: model)
                .searchAnchor("shortcuts.dictation")
                VoiceInstructionShortcutRow(model: model)
                .searchAnchor("shortcuts.voiceInstruction")
                ConversationShortcutRow(model: model)
                .searchAnchor("shortcuts.conversation")
            } footer: {
                FooterText("Tips: Click a field and press the keys. Delete clears it, Esc cancels. Letters, numbers, Space and Return need ⌃, ⌥ or ⌘.")
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("shortcuts")
    }

    private func recorder(_ title: String, _ keyPath: WritableKeyPath<HunchSettings, KeyChord?> & Sendable,
                          info: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                KeyRecorder(chord: model.bind(keyPath)).frame(width: 150, height: 24)
            } label: {
                SettingLabel(title, info: info)
            }
            ShortcutConflictWarning(settings: model.settings, keyPath: keyPath)
        }
    }
}

/// A slider with evenly spaced stops, its value on the right, and a title and detail on the left:
/// the look General uses for every scale.
/// One of the held-back placeholder's tuning sliders (Experimental), with its value beside it.
struct HeldBackLookSlider: View {
    let title: String
    let info: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit = ""
    /// The value beside the slider; nil = the number and `unit`.
    var format: ((Double) -> String)? = nil

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: $value, in: range, step: step)
                Text(format?(value) ?? (step < 1 ? String(format: "%.1f %@", value, unit) : "\(Int(value)) \(unit)"))
                    .monospacedDigit().frame(width: 100, alignment: .trailing)
            }
            .frame(maxWidth: 260)
        } label: {
            SettingLabel(title, info: info)
        }
    }
}

struct StopSlider: View {
    let title: String
    let detail: String
    let count: Int
    @Binding var index: Int
    let value: String
    /// The detail doesn't change with the slider: show it behind an info icon instead.
    var detailAsInfo = false
    /// The highest stop that may be picked (nil: the last); stops above it stay visible but the
    /// slider snaps back to it.
    var maxIndex: Int? = nil

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: Binding(get: { Double(index) },
                                      set: { index = min(max(Int($0.rounded()), 0), maxIndex ?? count - 1) }),
                       in: 0...Double(count - 1), step: 1)
                Text(value).monospacedDigit().frame(width: 70, alignment: .trailing)
            }
            .frame(maxWidth: 260)
        } label: {
            if detailAsInfo {
                SettingLabel(title, info: detail)
            } else {
                Text(title)
                Text(detail)
            }
        }
    }
}

extension GeneralPane {
    /// "Start suggesting after": Auto, then 1 to 5 words; older values outside it show at the nearest end.
    static let minWordsRange = 1...5
    /// Auto's stop comes first, then one per word count.
    static let startStopCount = minWordsRange.count + 1

    static func startIndex(_ stored: Int) -> Int {
        stored == HunchSettings.autoStartWords ? 0
            : min(max(stored, minWordsRange.lowerBound), minWordsRange.upperBound) - minWordsRange.lowerBound + 1
    }

    static func startValue(_ index: Int) -> Int {
        index == 0 ? HunchSettings.autoStartWords : minWordsRange.lowerBound + index - 1
    }

    static func wordsLabel(_ n: Int) -> String { n == 1 ? "1 word" : "\(n) words" }

    /// The value shown beside the slider: Auto, or the stored count, even one below the first word
    /// stop (a 0 from a URL command or an older build shows as "0 words", not "1 word").
    static func startLabel(_ stored: Int) -> String {
        if stored == HunchSettings.autoStartWords { return "Auto" }
        return stored < minWordsRange.lowerBound ? wordsLabel(max(stored, 0))
            : wordsLabel(min(stored, minWordsRange.upperBound))
    }

    /// What the selected stop does, under the slider's title.
    static func startDetail(_ stored: Int) -> String {
        if stored == HunchSettings.autoStartWords {
            return "After the first word, Hunch suggests once it has a good guess, and waits for more "
                + "of the line when it doesn\u{2019}t."
        }
        let n = stored < minWordsRange.lowerBound ? max(stored, 0) : min(stored, minWordsRange.upperBound)
        return n == 0 ? "Suggestions can appear on an empty line. Unsure ones stay hidden."
            : "Never before \(wordsLabel(n)) on the line. Unsure suggestions stay hidden after that too."
    }

    /// The slider stop closest to a stored value (older values like 150 snap to the nearest).
    static func pauseStopIndex(_ ms: Int) -> Int {
        let stops = HunchSettings.suggestionPauseStops
        return stops.indices.min(by: { abs(stops[$0] - ms) < abs(stops[$1] - ms) }) ?? 0
    }

    /// "Off", then each floor with a typographic minus; the default is marked.
    static func confidenceLabel(_ level: SuggestionConfidence) -> String {
        guard level != .off else { return "Off" }
        let value = level.rawValue.replacingOccurrences(of: "-", with: "−")
        return level == .standard ? "\(value) (default)" : value
    }

    static func pauseLabel(_ ms: Int) -> String {
        ms <= 0 ? "No wait" : ms >= 1000 ? "\(ms / 1000) s" : "\(ms) ms"
    }

    static let quickRepliesInfo = "In an empty text box, a bubble above the cursor offers a few ways to answer "
        + "the message on screen. Tab picks one, Return or a click inserts it (nothing is sent), Esc closes it. "
        + "Needs screen context and an instruct model."
    static let quickRepliesLayoutInfo = "Stacked: one panel above the caret. Row above the box: side-by-side chips "
        + "above the text box. Inline: outlined chips at the caret, inside the box."

    static func replyLayoutLabel(_ layout: SuggestedRepliesLayout) -> String {
        switch layout {
        case .verticalStack: "Stacked above the caret"
        case .rowAboveField: "Row above the box"
        case .inlineAtCaret: "Inline at the caret"
        }
    }

    static func nearest(_ value: Int, in stops: [Int]) -> Int {
        stops.indices.min(by: { abs(stops[$0] - value) < abs(stops[$1] - value) }) ?? 0
    }
}
