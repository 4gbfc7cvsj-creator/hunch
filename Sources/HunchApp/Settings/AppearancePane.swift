import AppKit
import HunchCore
import HunchOverlay
import HunchSettingsStore
import SwiftUI

/// Appearance: how suggestions pop in, their color and strength, with a live preview.
struct AppearancePane: View {
    let model: SettingsModel
    /// Bumped to replay the preview's pop-in.
    @State private var replay = 0
    /// The selected style's sliders are open (closed again when another style is picked).
    @State private var adjusting = false

    private var appearance: AppearanceSettings { model.settings.appearance }

    var body: some View {
        Form {
            Section {
                EffectsGrid(styles: styles, selected: appearance.animation, appearance: appearance) { style in
                    if style != appearance.animation { adjusting = false }
                    model.set(\.appearance.animation, to: style)
                    replay += 1
                }
                AppearancePreview(appearance: appearance, replay: replay)
                    .searchAnchor("appearance.preview")
                    .onTapGesture { replay += 1 }
                let style = appearance.animation
                // Custom is its sliders, so they always show; other effects open them with Adjust.
                if style != .none, style != .custom {
                    LabeledContent(Self.name(style)) {
                        Button(adjusting ? "Done" : "Adjust") { adjusting.toggle() }
                    }
                }
                if style != .none, adjusting || style == .custom {
                    tuning(style)
                }
            } header: {
                HStack {
                    Text("Effects").searchAnchor("appearance.effects")
                    Spacer()
                    Button("Replay preview") { replay += 1 }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            } footer: {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, appearance.animation != .none {
                    FooterText("Reduce Motion is on in Accessibility settings, so every animation plays as a plain fade.")
                }
            }

            Section {
                Picker(selection: model.bind(\.appearance.color)) {
                    Text("Follow effect").tag(SuggestionColorChoice.followEffect)
                    Text("Match text").tag(SuggestionColorChoice.matchText)
                    Text("Grey").tag(SuggestionColorChoice.grey)
                    Text("Accent").tag(SuggestionColorChoice.accent)
                    Text("Custom").tag(SuggestionColorChoice.custom)
                } label: {
                    SettingLabel("Color", info: "Follow effect settles in the chosen effect\u{2019}s final color (set in its "
                                 + "sliders), or matches the text when it has none. Match text uses the color of the "
                                 + "text you\u{2019}re typing.")
                }
                .searchAnchor("appearance.color")
                .pickerStyle(.segmented)
                .onChange(of: appearance.color) { replay += 1 }
                if appearance.color == .custom {
                    ColorPicker("Custom color", selection: customColor, supportsOpacity: false)
                        .dependentRow()
                }
                LabeledContent("Strength") {
                    HStack {
                        Slider(value: model.bind(\.appearance.opacity),
                               in: AppearanceSettings.opacityRange, step: 0.05)
                        Text("\(Int((appearance.clampedOpacity * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                .searchAnchor("appearance.strength")
                if appearance.clampedOpacity != 0.5 || appearance.color != .followEffect {
                    Button("Restore default look") {
                        model.set(\.appearance.color, to: .followEffect)
                        model.set(\.appearance.opacity, to: 0.5)
                    }
                }
            } header: {
                Text("Color")
            } footer: {
                FooterText("Tips: Apps, websites and categories with an \u{201C}Own look\u{201D} in "
                           + SettingsLinks.md("Apps & Sites", "apps.look") + " use that instead.")
            }

            Section {
                Toggle(isOn: model.bind(\.effectsForDictation)) {
                    SettingLabel("In dictation", info: "Dictated text plays the effect at the caret, then is pasted when it settles.")
                }
                .searchAnchor("appearance.dictation")
                Toggle(isOn: model.bind(\.effectsForWriteForMe)) {
                    SettingLabel("In Write for me", info: "The draft plays the effect as the words come in.")
                }
                .searchAnchor("appearance.writeForMe")
                Toggle(isOn: model.bind(\.effectsForQuickReplies)) {
                    SettingLabel("In quick replies", info: "Replies play the effect as they appear.")
                }
                .searchAnchor("appearance.quickReplies")
            } header: {
                Text("Also use the effect")
            }

            IconsSection(model: model)
        }
        .formStyle(.grouped)
        .searchScrollTarget("appearance")
    }

    /// Testing aid: the selected style's sliders, a copy-values button and a reset.
    @ViewBuilder private func tuning(_ style: PopInAnimation) -> some View {
        PopInRecipeEditor(recipe: recipeBinding(style), buildYourOwn: style == .custom) { replay += 1 }
        HStack {
            Button("Copy values") {
                let line = "\(Self.name(style)): \(PopInRecipeEditor.summary(appearance.recipe(for: style)))"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line, forType: .string)
            }
            if style != .custom, appearance.presetTuning[style.rawValue] != nil {
                Button("Reset to default") {
                    var a = appearance
                    a.presetTuning[style.rawValue] = nil
                    model.set(\.appearance, to: a)
                    replay += 1
                }
            }
            if style == .custom, appearance.customRecipe != .customDefault {
                Button("Start over") {
                    model.set(\.appearance.customRecipe, to: .customDefault)
                    replay += 1
                }
            }
        }
        .padding(.leading, 12)
    }

    private func recipeBinding(_ style: PopInAnimation) -> Binding<PopInRecipe> {
        Binding(get: { appearance.recipe(for: style) }, set: { recipe in
            var a = appearance
            if style == .custom {
                a.customRecipe = recipe
            } else {
                a.presetTuning[style.rawValue] = recipe == .preset(style) ? nil : recipe
            }
            model.set(\.appearance, to: a)
        })
    }

    private var customColor: Binding<Color> {
        Binding(get: {
            let c = appearance.customColor
            return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
        }, set: { color in
            guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
            model.set(\.appearance.customColor, to: StoredColor(red: Double(ns.redComponent),
                                                                 green: Double(ns.greenComponent),
                                                                 blue: Double(ns.blueComponent)))
        })
    }

    /// The styles on offer, in order. Fade + slide, Float up and Wiggle left the list (their effects
    /// are in Custom); one saved from an earlier build still shows while it's selected.
    static let effects: [PopInAnimation] = [.none, .fade, .materialize, .typewriter, .spooky, .decode, .neon, .ocean,
                                            .stardust, .ember, .wisteria, .autumn, .winter, .cyberpunk, .paws, .custom]

    /// The effects shown: `effects`, plus an older saved style while it's selected (before Custom).
    private var styles: [PopInAnimation] {
        var styles = Self.effects
        if !styles.contains(appearance.animation) { styles.insert(appearance.animation, at: styles.count - 1) }
        return styles
    }

    static func name(_ style: PopInAnimation) -> String {
        switch style {
        case .none: "None"
        case .fade: "Fade in"
        case .fadeSlide: "Fade + slide"
        case .typewriter: "Typewriter"
        case .floatUp: "Float up"
        case .wiggle: "Wiggle"
        case .materialize: "Materialize"
        case .decode: "Matrix"
        case .wisteria: "Wisteria"
        case .autumn: "Autumn"
        case .winter: "Winter"
        case .neon: "Neon"
        case .ocean: "Ocean"
        case .stardust: "Stardust"
        case .ember: "Ember"
        case .spooky: "Spooky"
        case .paws: "Paws"
        case .cyberpunk: "Cyberpunk"
        case .custom: "Custom"
        }
    }

    static func blurb(_ style: PopInAnimation) -> String {
        switch style {
        case .none: "Appears at once."
        case .fade: "A quick, soft fade."
        case .fadeSlide: "Fades in while gliding out of the cursor."
        case .typewriter: "Types itself out, letter by letter."
        case .floatUp: "Rises from below the line, bobs once and settles."
        case .wiggle: "Fades in with a few wobbles that die down."
        case .materialize: "Sharpens out of a blur."
        case .decode: "Code rains down and turns into the words."
        case .wisteria: "Letters open from a growing vine, then its petals fall one at a time."
        case .autumn: "The words start under a heap of leaves, and a breeze carries the leaves away."
        case .winter: "Each letter falls like a snowflake and settles, with quiet snow around it."
        case .neon: "Words strike on like a neon sign in hot pink, with one letter that catches late."
        case .ocean: "A low swell carries the words in, then ebbs while a few bubbles rise."
        case .stardust: "A comet flies along the line, lighting each letter gold and trailing stardust."
        case .ember: "A burning edge crosses the line, and the words cool from white-hot to orange behind it."
        case .spooky: "Each letter ripples into place, from pale green to lavender, while ghosts rise behind."
        case .paws: "Calico paws walk along the line, stamping the words into the page."
        case .cyberpunk: "Tears apart in hot cyan and snaps together in yellow, then glitches once more."
        case .custom: "Mix your own effects."
        }
    }
}

/// A sample text field with a suggestion that plays the chosen pop-in (drawn in SwiftUI to match
/// the overlay's timings, not by the overlay itself).
struct AppearancePreview: View {
    let appearance: AppearanceSettings
    let replay: Int
    @Environment(\.colorScheme) private var scheme

    private static let typed = "Thanks for the update, I\u{2019}ll take a look "
    private static let ghost = "before our meeting tomorrow"

    private var recipe: PopInRecipe {
        PopIn.effective(appearance.currentRecipe,
                        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(Self.typed).foregroundStyle(.primary)
            Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 16)
            EffectText(text: Self.ghost, recipe: recipe, color: Self.ghostColor(appearance, onLight: scheme == .light),
                       strength: appearance.clampedOpacity, trigger: replay)
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    /// The overlay's colors: grey solid from 50% up, everything else at the chosen strength.
    static func ghostColor(_ appearance: AppearanceSettings, onLight: Bool) -> Color {
        let strength = appearance.clampedOpacity
        var choice = appearance.color
        if choice == .followEffect {
            if let c = appearance.effectColor(onLight: onLight) {
                return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: appearance.effectOpacity)
            }
            choice = .matchText
        }
        switch choice {
        case .matchText, .followEffect: return Color.primary.opacity(strength)
        case .grey: return Color(.sRGB, white: PopIn.grey.red, opacity: min(1, strength * 2))
        case .accent: return Color.accentColor.opacity(strength)
        case .custom:
            let c = appearance.customColor
            return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: strength)
        }
    }
}
