import HunchCore
import HunchSettingsStore
import SwiftUI

/// Settings → Autocorrect: the general switches. Each can be overridden per app, site or category in
/// Apps & Sites → Autocorrect (Chats keep most of the fixes off).
struct AutocorrectPane: View {
    let model: SettingsModel
    /// Whether macOS's own red lines are off. macOS holds this, not Hunch's settings.
    @State private var redLinesHidden: Bool

    init(model: SettingsModel, redLinesHidden: Bool = MacRedLines.system.areHidden) {
        self.model = model
        _redLinesHidden = State(initialValue: redLinesHidden)
    }

    private var on: Bool { model.settings.autocorrectEnabled }
    private var action: AutocorrectAction { model.settings.autocorrectAction }
    private var automatic: Bool { action == .fix }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: model.bind(\.autocorrectEnabled)) {
                    SettingLabel(AutocorrectCopy.suggestTitle, info: AutocorrectCopy.suggestInfo)
                }
                .searchAnchor("autocorrect.suggest")
                // Everything below only matters while Autocorrect is on.
                if on {
                    AutocorrectActionPicker(selection: model.bind(\.autocorrectAction))
                        .searchAnchor("autocorrect.action")
                    if automatic {
                        toggle(AutocorrectCopy.unsureTitle, \.autocorrectUnderlinesUnsure,
                               info: AutocorrectCopy.unsureInfo)
                        .searchAnchor("autocorrect.unsure")
                        .dependentRow()
                    }
                }
                // Stays while the lines are hidden, so they can always be brought back.
                if on || redLinesHidden {
                    Toggle(isOn: redLines) {
                        SettingLabel(AutocorrectCopy.redLinesTitle, info: AutocorrectCopy.redLinesInfo)
                    }
                    .searchAnchor("autocorrect.redLines")
                }
            } header: { Text("Corrections") } footer: {
                if on || redLinesHidden {
                    VStack(alignment: .leading, spacing: 4) {
                        if on && automatic {
                            FooterText("Tips: " + (model.settings.autocorrectUndoGesture == .doubleBackspace
                                                   ? AutocorrectCopy.undoTipDoubleTap : AutocorrectCopy.undoTipBackspace))
                        } else if on && action == .underline {
                            FooterText("Tips: " + AutocorrectCopy.underlineTip)
                        }
                        FooterText("Tips: " + (redLinesHidden ? AutocorrectCopy.redLinesHiddenTip : AutocorrectCopy.redLinesShownTip))
                    }
                }
            }

            if on {
                Section {
                    let shown = AutocorrectStrength.allowed(model.settings.autocorrectStrength, action: action)
                    StopSlider(title: AutocorrectCopy.strengthTitle,
                               detail: shown.summary,
                               count: AutocorrectStrength.allCases.count,
                               index: Binding(
                                   get: { AutocorrectStrength.allCases.firstIndex(of: shown) ?? 1 },
                                   set: { model.set(\.autocorrectStrength,
                                                    to: AutocorrectStrength.allowed(AutocorrectStrength.allCases[$0], action: action)) }),
                               value: shown.title,
                               maxIndex: AutocorrectStrength.maxIndex(action: action))
                    .searchAnchor("autocorrect.strength")
                } header: { Text("Strength") } footer: {
                    FooterText("Tips: " + (action.allowsStrong ? "" : AutocorrectCopy.strongNeedsAction + " ")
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
                    // Underlined words in quotes change nothing by themselves, so there is nothing to choose.
                    if action != .underline {
                        toggle(AutocorrectCopy.quotesTitle, \.autocorrectFixQuotes, info: AutocorrectCopy.quotesInfo)
                        .searchAnchor("autocorrect.quotes")
                    }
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
                                    .dependentRow()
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            redLinesHidden = MacRedLines.system.areHidden
        }
    }

    /// Reads the setting back after writing, so the switch shows what macOS really has.
    private var redLines: Binding<Bool> {
        Binding(get: { redLinesHidden }, set: {
            MacRedLines.system.setHidden($0)
            redLinesHidden = MacRedLines.system.areHidden
        })
    }

    /// Strong is what the Strength slider shows (it falls back with Show the fix).
    private var strong: Bool {
        AutocorrectStrength.allowed(model.settings.autocorrectStrength, action: action) == .strong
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

/// "When Hunch finds a mistake", with what the choice does under the title.
struct AutocorrectActionPicker: View {
    @Binding var selection: AutocorrectAction

    var body: some View {
        Picker(selection: $selection) {
            ForEach(AutocorrectAction.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: {
            SettingLabel(AutocorrectCopy.actionTitle, info: AutocorrectCopy.actionInfo)
            Text(selection.summary)
        }
    }
}
