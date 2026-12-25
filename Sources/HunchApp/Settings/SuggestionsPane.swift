import HunchCore
import HunchEmoji
import SwiftUI

/// Settings → Suggestions: the switch, how suggestions show and are accepted, and (Advanced) their
/// length, timing and confidence.
struct SuggestionsPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Suggestions", isOn: model.bind(\.enabled))
                .searchAnchor("suggestions.enabled")
                // The rest only matters while suggestions are on.
                if model.settings.enabled {
                    Toggle(isOn: model.bind(\.midLineByDefault)) {
                        SettingLabel("Mid-sentence suggestion", info: "Suggest inside existing text, not just at the end.")
                    }
                    .searchAnchor("suggestions.midSentence")
                    heldBackRows
                    Toggle(isOn: model.bind(\.suggestedRepliesEnabled)) {
                        SettingLabel("Quick replies", info: GeneralPane.quickRepliesInfo)
                    }
                    .searchAnchor("suggestions.suggestedReplies")
                    if model.settings.suggestedRepliesEnabled {
                        if let reason = SuggestedRepliesStatus.shared.blockedReason {
                            Label(reason, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }
                        Picker(selection: model.bind(\.suggestedRepliesLayout)) {
                            ForEach(SuggestedRepliesLayout.allCases, id: \.self) { layout in
                                Text(GeneralPane.replyLayoutLabel(layout)).tag(layout)
                            }
                        } label: {
                            SettingLabel("Quick replies layout", info: GeneralPane.quickRepliesLayoutInfo)
                        }
                        .searchAnchor("suggestions.suggestedRepliesLayout")
                        .dependentRow()
                    }
                    Toggle("Trailing space", isOn: model.bind(\.wordUnits.includeTrailingSpace))
                    .searchAnchor("suggestions.trailingSpace")
                    Toggle("Include trailing punctuation", isOn: model.bind(\.wordUnits.includeTrailingPunctuation))
                    .searchAnchor("suggestions.trailingPunctuation")
                    Picker("Esc key", selection: model.bind(\.escapeBehavior)) {
                        Text("Dismiss it").tag(EscapeBehavior.dismiss)
                        Text("Dismiss and pause briefly").tag(EscapeBehavior.dismissAndPauseBriefly)
                        Text("Turn off until I switch apps").tag(EscapeBehavior.dismissUntilAppSwitch)
                    }
                    .searchAnchor("suggestions.escape")
                    emojiRows
                }
            } header: {
                Text("Suggestions")
            } footer: {
                if model.settings.enabled {
                    FooterText("Tips: \(SettingsLinks.md("Apps & Sites", "apps")) can set mid-sentence suggestions and "
                               + "length per app, for example shorter suggestions for chat apps and longer ones for work apps.")
                }
            }
            if model.settings.enabled {
                Section("Advanced") {
                    advancedRows
                }
                if Self.showsEarlyLineSliders {
                    Section {
                        earlyLineSliders
                    } header: {
                        Text("Experimental: Auto start")
                    } footer: {
                        FooterText("These apply when \(SettingsLinks.md("Start suggesting after", "suggestions.startAfter")) is Auto. "
                                   + "Percentages are how likely the model thought the guess was.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("suggestions")
    }

    // MARK: Rows

    @ViewBuilder private var heldBackRows: some View {
        Toggle(isOn: model.bind(\.experimentalHeldBackHint)) {
            SettingLabel("Show blurred text when uncertain",
                         info: "When Hunch has a guess but isn\u{2019}t sure enough to show it, a blurred "
                             + "placeholder appears at the caret, in your suggestion effect\u{2019}s color, "
                             + "so you can tell it\u{2019}s waiting for more of what you\u{2019}re typing. "
                             + "It can\u{2019}t be accepted and goes away when you type.")
        }
        .searchAnchor("suggestions.heldBackHint")
        if Self.showsHeldBackLookSliders && model.settings.experimentalHeldBackHint {
            HeldBackLookSlider(title: "Delay", info: "How long before the placeholder starts to appear.",
                               value: model.bind(\.heldBackHintLook.delayMs),
                               range: HeldBackHintLook.delayRange, step: 50, unit: "ms")
            HeldBackLookSlider(title: "Fade-in", info: "How long the placeholder takes to fade in and for its blur to settle.",
                               value: model.bind(\.heldBackHintLook.fadeMs),
                               range: HeldBackHintLook.fadeRange, step: 50, unit: "ms")
            HeldBackLookSlider(title: "Starting blur", info: "How blurred the placeholder is as it starts to fade in.",
                               value: model.bind(\.heldBackHintLook.startBlur),
                               range: HeldBackHintLook.blurRange, step: 0.5, unit: "pt")
            HeldBackLookSlider(title: "Final blur", info: "How blurred the placeholder stays once it has faded in, "
                                   + "when Hunch\u{2019}s guess only just missed being shown.",
                               value: model.bind(\.heldBackHintLook.blur),
                               range: HeldBackHintLook.blurRange, step: 0.5, unit: "pt")
            HeldBackLookSlider(title: "Blur when very unsure", info: "The final blur when Hunch\u{2019}s guess "
                                   + "was far from being shown. Guesses in between get a blur in between.",
                               value: model.bind(\.heldBackHintLook.maxBlur),
                               range: HeldBackHintLook.blurRange, step: 0.5, unit: "pt")
        }
    }

    @ViewBuilder private var emojiRows: some View {
        Toggle(isOn: model.bind(\.emoji.enabled)) {
            SettingLabel("Emoji suggestions", info: emojiLanguagesNote)
        }
        .searchAnchor("suggestions.emoji")
        Picker("Skin tone", selection: model.bind(\.emoji.skinTone)) {
            Text("Default (yellow)").tag("none")
            Text("Light").tag("light")
            Text("Medium-light").tag("mediumLight")
            Text("Medium").tag("medium")
            Text("Medium-dark").tag("mediumDark")
            Text("Dark").tag("dark")
        }
        .searchAnchor("suggestions.skinTone")
        .dependentRow(enabled: model.settings.emoji.enabled)
        Toggle("Also offer yellow", isOn: model.bind(\.emoji.includeNeutral))
        .searchAnchor("suggestions.alsoYellow")
        .dependentRow(enabled: model.settings.emoji.enabled)
        Picker("People", selection: model.bind(\.emoji.gender)) {
            Text("Gender-neutral").tag("neutral")
            Text("Female").tag("female")
            Text("Male").tag("male")
        }
        .searchAnchor("suggestions.emojiPeople")
        .dependentRow(enabled: model.settings.emoji.enabled)
    }

    static let chatShorthandInfo = "In a chat Hunch reads as casual, suggestions use the shorthand you "
        + "usually type, like \u{201C}rn\u{201D} for \u{201C}right now\u{201D}. Only shorthand you type at least as often "
        + "as the full words, and no more of it than your own messages hold. Needs "
        + "\u{201C}\(SettingsLinks.md("Learn words and phrases", "personalization.learnWords"))\u{201D} on."

    @ViewBuilder private var advancedRows: some View {
        Toggle(isOn: model.bind(\.dynamicLength)) {
            SettingLabel("Dynamic length", info: GeneralPane.dynamicLengthInfo)
        }
        .searchAnchor("suggestions.dynamicLength")
        // Dynamic length replaces the fixed length, so the slider goes while it's on.
        if !model.settings.dynamicLength {
            StopSlider(title: "Suggestion length",
                       detail: "\(model.settings.length.minWords)–\(model.settings.length.maxWords) words per suggestion.",
                       count: LengthPreset.allCases.count,
                       index: Binding(
                           get: { LengthPreset.allCases.firstIndex(of: model.settings.length) ?? 0 },
                           set: { model.set(\.length, to: LengthPreset.allCases[$0]) }),
                       value: GeneralPane.lengthName(model.settings.length))
            .searchAnchor("suggestions.length")
        }
        StopSlider(title: "Start suggesting after",
                   detail: GeneralPane.startDetail(model.settings.minWordsBeforeSuggesting),
                   count: GeneralPane.startStopCount,
                   index: Binding(
                       get: { GeneralPane.startIndex(model.settings.minWordsBeforeSuggesting) },
                       set: { model.set(\.minWordsBeforeSuggesting, to: GeneralPane.startValue($0)) }),
                   value: GeneralPane.startLabel(model.settings.minWordsBeforeSuggesting))
        .searchAnchor("suggestions.startAfter")
        LabeledContent {
            HStack {
                // Evenly spaced stops over uneven values: fine steps under 100 ms (GPU
                // savings), then 500 ms and 1 s for "only when I stop to think".
                Slider(value: Binding(
                    get: { Double(GeneralPane.pauseStopIndex(model.settings.suggestionPauseMs)) },
                    set: { i in
                        let stops = HunchSettings.suggestionPauseStops
                        model.set(\.suggestionPauseMs, to: stops[min(max(Int(i.rounded()), 0), stops.count - 1)])
                    }),
                       in: 0...Double(HunchSettings.suggestionPauseStops.count - 1), step: 1)
                Text(GeneralPane.pauseLabel(model.settings.suggestionPauseMs))
                    .monospacedDigit().frame(width: 60, alignment: .trailing)
            }
            .frame(maxWidth: 260)
        } label: {
            SettingLabel("Wait for pause",
                         info: "A short wait skips suggestions for keys typed in quick succession, saving GPU "
                             + "and battery. A suggestion that still matches what you type stays without waiting.")
        }
        .searchAnchor("suggestions.pause")
        Toggle(isOn: model.bind(\.showWhileWriting)) {
            SettingLabel("Stream suggestions", info: "The first words appear sooner. The finished suggestion can still change or remove them.")
        }
        .searchAnchor("suggestions.stream")
        Toggle(isOn: model.bind(\.suggestionsUseChatShorthand)) {
            SettingLabel("Use my chat shorthand", info: Self.chatShorthandInfo)
        }
        .searchAnchor("suggestions.chatShorthand")
        Picker(selection: model.bind(\.suggestionConfidence)) {
            ForEach(SuggestionConfidence.allCases, id: \.self) { level in
                Text(GeneralPane.confidenceLabel(level)).tag(level)
            }
        } label: {
            SettingLabel("Suggestion confidence",
                         info: "How sure the model must be of the next word before a suggestion shows at the "
                             + "start of a word. Higher hides more unsure guesses; Off shows them all. "
                             + "Completions of a word you're typing aren't affected.")
        }
        .searchAnchor("suggestions.confidence")
        LabeledContent {
            HStack(spacing: 8) {
                Slider(value: screenTokens,
                       in: Double(HunchSettings.screenContextTokenRange.lowerBound)...Double(HunchSettings.screenContextTokenRange.upperBound),
                       step: 100)
                Text("\(model.settings.screenContextTokenLimit) tokens")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 80, alignment: .trailing)
            }
        } label: {
            SettingLabel("Screen text amount", info: "How much on-screen text a suggestion can use, nearest to the cursor first. More helps when the whole window is one topic (an email, a document); less keeps busy chats from crowding out your own writing. Needs \(SettingsLinks.md("Screen awareness", "personalization.screenAwareness")) on.")
        }
        .searchAnchor("suggestions.screenAmount")
        .disabled(!model.settings.screenContextEnabled)
        .opacity(model.settings.screenContextEnabled ? 1 : 0.45)
    }

    private var screenTokens: Binding<Double> {
        Binding(
            get: { Double(model.settings.screenContextTokenLimit) },
            set: { model.set(\.screenContextTokenLimit, to: Int(($0 / 100).rounded()) * 100) })
    }

    // MARK: Hidden tuning

    /// The held-back placeholder's delay, fade-in and blur sliders are hidden (the user, 2026-12-02);
    /// flip this to bring them back. The saved values still apply while hidden.
    private static let showsHeldBackLookSliders = false

    /// Auto start's early-line sliders are hidden now that the bars are tuned (job 58, 2026-11-30); flip this
    /// to bring them back. The saved values still apply while hidden.
    private static let showsEarlyLineSliders = false

    /// Auto start's early-line floors, for the first three words of a line (temporary, for tuning).
    @ViewBuilder private var earlyLineSliders: some View {
        let base = model.settings.suggestionConfidence.wordStartMinFirstLogProb
        let raises: [(Int, WritableKeyPath<HunchSettings, Double> & Sendable)] =
            [(1, \.earlyLineTuning.raise1), (2, \.earlyLineTuning.raise2), (3, \.earlyLineTuning.raise3)]
        let mids: [(Int, WritableKeyPath<HunchSettings, Double> & Sendable)] =
            [(1, \.earlyLineTuning.midWord1), (2, \.earlyLineTuning.midWord2), (3, \.earlyLineTuning.midWord3)]
        ForEach(raises, id: \.0) { word, key in
            HeldBackLookSlider(title: "Word \(word): next word",
                               info: "With \(GeneralPane.wordsLabel(word)) on the line, how much stricter than Suggestion "
                                   + "confidence the next word must be. Beside it: the bar this gives.",
                               value: model.bind(key), range: EarlyLineTuning.raiseRange, step: 0.05,
                               format: { raise in base.map { GeneralPane.barLabel($0 + Float(raise)) } ?? "off" })
        }
        ForEach(mids, id: \.0) { word, key in
            HeldBackLookSlider(title: "Word \(word): finishing a word",
                               info: "While you type word \(word) of the line, how sure the model must be, on "
                                   + "average per token, of a suggestion that finishes the word and goes on. "
                                   + "Later words use \(GeneralPane.barLabel(DecodeConfig.defaultMidWordMinMeanLogProb)).",
                               value: model.bind(key), range: EarlyLineTuning.midWordRange, step: 0.05,
                               format: { GeneralPane.barLabel(Float($0)) })
        }
    }

    /// Which languages emoji names can be typed in (the macOS emoji picker's names for the
    /// user's macOS languages; changing languages takes effect on the next launch).
    private var emojiLanguagesNote: String {
        let names = ["English"] + EmojiIndex.shared.nameLanguages.compactMap {
            Locale.current.localizedString(forIdentifier: $0)
        }
        let list = ListFormatter.localizedString(byJoining: names)
        return "Names work in \(list), from your macOS languages. A full-width colon (：) works too, so you can search without switching input methods."
    }
}

/// Settings → Dictation: dictation on or off, its cleanup, and voice instructions for Write for me.
struct DictationPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section("Dictation") {
                DictationGeneralRows(model: model)
            }
            Section("Voice instructions") {
                Toggle(isOn: model.bind(\.experimentalVoiceInstructions)) {
                    SettingLabel("Voice instructions for Write for me", info: "Hold or tap the voice instruction shortcut and say what you want: with text selected it is applied to the selection (\u{201C}make this shorter\u{201D}, \u{201C}translate to Chinese\u{201D}); with nothing selected it describes what to write; with Write for me open it refines the draft. What you say is never typed into the text box. Uses dictation's speech model.")
                }
                .searchAnchor("dictation.voiceInstructions")
                VoiceInstructionShortcutRow(model: model)
            }
            Section {
                ConversationRows(model: model)
            } header: {
                Text("Voice conversation (experimental)")
            } footer: {
                if model.settings.conversation.enabled {
                    FooterText("Tips: Wear headphones so the mic doesn\u{2019}t hear the voice. Esc also ends a conversation while Hunch is listening.")
                }
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("dictation")
    }
}
