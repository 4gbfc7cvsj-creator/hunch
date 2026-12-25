import AppKit
import HunchCore
import HunchOverlay
import HunchSettingsStore
import SwiftUI

/// Appearance → Effects: one tile per effect, its name drawn with that effect. Every name plays once
/// when the grid appears; then the selected one replays every few seconds while the window is on
/// screen, and the others play when the pointer moves onto them (or the keyboard cursor does).
struct EffectsGrid: View {
    let styles: [PopInAnimation]
    let selected: PopInAnimation
    let appearance: AppearanceSettings
    /// Narrower tiles fit more in a row (the welcome tour's).
    var tileMinWidth = Self.defaultTileMinWidth
    /// Return picks the tile under the keyboard cursor. Off in the welcome tour, where it continues.
    var returnSelects = true
    let select: (PopInAnimation) -> Void

    /// Bumped to replay a tile's name.
    @State private var plays: [PopInAnimation: Int] = [:]
    @State private var hovered: PopInAnimation?
    /// The keyboard cursor; drawn only after an arrow key moved it.
    @State private var cursor: PopInAnimation?
    @State private var usingKeys = false
    @State private var width: CGFloat = 0
    @State private var window = WindowRef()
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    static let defaultTileMinWidth: CGFloat = 118
    static let tileHeight: CGFloat = 58
    static let spacing: CGFloat = 8
    /// Seconds between the selected tile's plays.
    static let loopSeconds: Double = 4

    private var columns: Int {
        guard width > 0 else { return 4 }
        return max(2, Int((width + Self.spacing) / (tileMinWidth + Self.spacing)))
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                  spacing: Self.spacing) {
            ForEach(styles, id: \.self) { tile($0) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.vertical, 4)
        .background(WindowReader(ref: window))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return]) { press in
            press.key == .return && !returnSelects ? .ignored : handle(press.key)
        }
        .onChange(of: focused) { if !focused { usingKeys = false } }
        .task { await playLoop() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Effects")
    }

    private func tile(_ style: PopInAnimation) -> some View {
        let isSelected = style == selected
        let recipe = PopIn.effective(appearance.recipe(for: style),
                                     reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let fill: Color = isSelected ? Color.accentColor.opacity(0.14)
            : hovered == style ? Color.primary.opacity(0.07) : Color.primary.opacity(0.035)
        return ZStack {
            shape.fill(fill)
            EffectText(text: AppearancePane.name(style), recipe: recipe, color: Self.nameColor(recipe, dark: scheme == .dark),
                       fontSize: 15, weight: .medium, trigger: plays[style, default: 0], trickle: false,
                       playOnAppear: false)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.tileHeight)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                               lineWidth: isSelected ? 2 : 1)
        }
        .overlay {
            if usingKeys, focused, cursor == style {
                shape.stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3).padding(-3)
            }
        }
        .contentShape(shape)
        .onTapGesture {
            usingKeys = false
            cursor = style
            select(style)
            play(style)
        }
        .onHover { inside in
            if inside {
                hovered = style
                play(style)
            } else if hovered == style {
                hovered = nil
            }
        }
        .help(AppearancePane.blurb(style))
        .searchAnchor(SettingsSearch.effectAnchor(style.rawValue))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppearancePane.name(style))
        .accessibilityHint(AppearancePane.blurb(style))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(style); play(style) }
    }

    /// Each effect's own color at full strength (Neon's pink, Ocean's blue), or the text color for
    /// effects without one, so the tiles show the effects whatever the Color setting. On light tiles a
    /// pale color (Winter's ice, Stardust's gold) is darkened until it reads.
    static func nameColor(_ recipe: PopInRecipe, dark: Bool) -> Color {
        guard let c = recipe.finalColor(onLight: !dark) else { return .primary }
        var (r, g, b) = (c.red, c.green, c.blue)
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if !dark, luma > maxLightLuma {
            let keep = maxLightLuma / luma
            (r, g, b) = (r * keep, g * keep, b * keep)
        }
        return Color(.sRGB, red: r, green: g, blue: b)
    }

    /// The brightest a name may be on the light tiles.
    private static let maxLightLuma = 0.5

    private func play(_ style: PopInAnimation) {
        plays[style, default: 0] += 1
    }

    /// All names once, a little apart; then the selected one on a loop while the window is on screen.
    private func playLoop() async {
        try? await Task.sleep(for: .seconds(0.25))
        for style in styles {
            guard !Task.isCancelled else { return }
            play(style)
            try? await Task.sleep(for: .seconds(0.05))
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Self.loopSeconds))
            guard !Task.isCancelled else { return }
            if window.isOnScreen, hovered != selected { play(selected) }
        }
    }

    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        let current = cursor.flatMap { styles.firstIndex(of: $0) } ?? styles.firstIndex(of: selected) ?? 0
        if key == .space || key == .return {
            guard styles.indices.contains(current) else { return .ignored }
            select(styles[current])
            play(styles[current])
            return .handled
        }
        let step = switch key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -columns
        case .downArrow: columns
        default: 0
        }
        let next = current + step
        usingKeys = true
        guard step != 0, styles.indices.contains(next) else {
            // Shows where the cursor is even when it can't move further.
            if cursor == nil { cursor = styles[current] }
            return .handled
        }
        cursor = styles[next]
        play(styles[next])
        return .handled
    }
}

/// The window a view is in, for checking it's on screen without observing anything.
@MainActor final class WindowRef {
    weak var window: NSWindow?

    var isOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
}

private struct WindowReader: NSViewRepresentable {
    let ref: WindowRef

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.ref = ref
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        var ref: WindowRef?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ref?.window = window
        }
    }
}
