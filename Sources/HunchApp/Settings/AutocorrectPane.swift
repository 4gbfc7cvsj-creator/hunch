import HunchCore
import SwiftUI

/// Settings → Autocorrect: the general switches. Each can be overridden per app, site or category in
/// Apps & Sites → Autocorrect (Chats keep most of the fixes off).
struct AutocorrectPane: View {
    let model: SettingsModel

    private var on: Bool { model.settings.autocorrectEnabled }
    /// Strong's reread changes text by itself, so it needs Apply Corrections Automatically.
    private var automatic: Bool { model.settings.autocorrectFixAutomatically }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: model.bind(\.autocorrectEnabled)) {
                    SettingLabel(AutocorrectCopy.suggestTitle, info: AutocorrectCopy.suggestInfo)
                }
                .searchAnchor("autocorrect.suggest")
                // Everything below only matters while Suggest Corrections is on.
                if on {
                    toggle(AutocorrectCopy.automaticTitle, \.autocorrectFixAutomatically,
                           info: AutocorrectCopy.automaticInfo)
                    .searchAnchor("autocorrect.automatic")
                }
            } header: { Text("Corrections") } footer: {
                if on && automatic {
                    FooterText("Tips: " + (model.settings.autocorrectUndoGesture == .doubleBackspace
                                           ? AutocorrectCopy.undoTipDoubleTap : AutocorrectCopy.undoTipBackspace))
                }
            }

            if on {
                Section {
                    let shown = AutocorrectStrength.allowed(model.settings.autocorrectStrength, automatic: automatic)
                    StopSlider(title: AutocorrectCopy.strengthTitle,
                               detail: shown.summary,
                               count: AutocorrectStrength.allCases.count,
                               index: Binding(
                                   get: { AutocorrectStrength.allCases.firstIndex(of: shown) ?? 1 },
                                   set: { model.set(\.autocorrectStrength,
                                                    to: AutocorrectStrength.allowed(AutocorrectStrength.allCases[$0], automatic: automatic)) }),
                               value: shown.title,
                               maxIndex: AutocorrectStrength.maxIndex(automatic: automatic))
                    .searchAnchor("autocorrect.strength")
                } header: { Text("Strength") } footer: {
                    FooterText("Tips: " + (automatic ? "" : AutocorrectCopy.strongNeedsAutomatic + " ")
                               + "Apps, sites and categories can use their own strength in "
                               + SettingsLinks.md("Apps & Sites \u{2192} Autocorrect", "apps.autocorrect") + ". In "
                               + SettingsLinks.md("Dynamic Power Mode", "model.dynamicPower")
                               + "\u{2019}s Efficiency state, autocorrect acts like Light.")
                }
                Section {
                    toggle(AutocorrectCopy.capitalizationTitle, \.autocorrectCapitalization,
                           info: AutocorrectCopy.capitalizationInfo)
                    .searchAnchor("autocorrect.capitalization")
                    toggle(AutocorrectCopy.punctuationTitle, \.fixPunctuation,
                           info: AutocorrectCopy.punctuationInfo)
                    .searchAnchor("autocorrect.punctuation")
                    toggle(AutocorrectCopy.confusedTitle, \.autocorrectFixConfusedWords,
                           info: AutocorrectCopy.confusedInfo)
                    .searchAnchor("autocorrect.confused")
                    toggle(AutocorrectCopy.shorthandTitle, \.autocorrectLeaveChatShorthand,
                           info: AutocorrectCopy.shorthandInfo)
                    .searchAnchor("autocorrect.shorthand")
                    toggle(AutocorrectCopy.quotesTitle, \.autocorrectFixQuotes, info: AutocorrectCopy.quotesInfo)
                    .searchAnchor("autocorrect.quotes")
                } header: { Text("Customizations") } footer: {
                    FooterText("Tips: Apps, sites and categories can override these switches in "
                               + SettingsLinks.md("Apps & Sites \u{2192} Autocorrect", "apps.autocorrect") + ".")
                }
                // The undo timing needs automatic fixes; the pause only matters for Strong's reread.
                if automatic || strong {
                    Section("Advanced") {
                        if automatic {
                            undoGesturePicker
                            .searchAnchor("autocorrect.undoGesture")
                            if model.settings.autocorrectUndoGesture == .doubleBackspace {
                                undoDoubleTapSlider
                            }
                        }
                        if strong {
                            rewritePauseSlider
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("autocorrect")
    }

    /// Strong is what the Strength slider shows (it falls back while automatic fixes are off).
    private var strong: Bool {
        AutocorrectStrength.allowed(model.settings.autocorrectStrength, automatic: automatic) == .strong
    }

    private var rewritePauseSlider: some View {
        LabeledContent {
            HStack {
                Slider(value: model.bind(\.autocorrectRewritePause),
                       in: HunchSettings.rewritePauseRange, step: 0.1)
                Text(String(format: "%.1f s", model.settings.autocorrectRewritePause))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        } label: {
            SettingLabel(AutocorrectCopy.rewritePauseTitle, info: AutocorrectCopy.rewritePauseInfo)
        }
        .searchAnchor("autocorrect.rewritePause")
    }

    private var undoGesturePicker: some View {
        Picker(selection: model.bind(\.autocorrectUndoGesture)) {
            Text("Backspace").tag(AutocorrectUndoGesture.backspace)
            Text("Double Backspace").tag(AutocorrectUndoGesture.doubleBackspace)
        } label: {
            SettingLabel(AutocorrectCopy.undoGestureTitle, info: AutocorrectCopy.undoGestureInfo)
        }
        .pickerStyle(.segmented)
    }

    /// Double Backspace: how quickly the second press must follow the first to undo a fix.
    private var undoDoubleTapSlider: some View {
        let range = HunchSettings.undoDoubleTapRange
        let ms = min(max(model.settings.autocorrectUndoDoubleTapMs, range.lowerBound), range.upperBound)
        return LabeledContent {
            HStack {
                Slider(value: Binding(get: { Double(ms) },
                                      set: { model.set(\.autocorrectUndoDoubleTapMs, to: Int(($0 / 25).rounded()) * 25) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: 25)
                Text("\(ms) ms")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        } label: {
            SettingLabel(AutocorrectCopy.undoDoubleTapTitle, info: AutocorrectCopy.undoDoubleTapInfo)
        }
    }

    private func toggle(_ title: String, _ keyPath: WritableKeyPath<HunchSettings, Bool> & Sendable,
                        info: String) -> some View {
        Toggle(isOn: model.bind(keyPath)) { SettingLabel(title, info: info) }
    }
}
