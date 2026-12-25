import AppKit
import HunchCore
import HunchHistory
import HunchSettingsStore
import SwiftUI

/// Opt-in, for reviewing Settings without the window on screen: with `GT_SNAPSHOT_SETTINGS=<folder>` set,
/// the app writes each simple pane, with a new install's settings, as PNGs (light and dark) and exits.
/// Tall enough that nothing scrolls. Sample settings only; the user's settings file is never read.
@MainActor
enum SettingsPanesSnapshot {
    /// Sample rows for the Chat shorthand list in Learned data.
    static func sampleShorthand() -> LearningPaneModel {
        var h = ShorthandHabits()
        let t = Date()
        for m in ["omw rn", "busy rn", "rn tbh", "idk", "rn"] { h.add(ShorthandSwap.count(m), at: t) }
        h.addCustom(short: "gl", long: "good luck", now: t)
        h.makeMine("tbh", now: t)
        h.setBlocked("idk", true)
        let learning = LearningPaneModel()
        learning.showSampleShorthand(h.rows(now: t))
        return learning
    }

    static func writeIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["GT_SNAPSHOT_SETTINGS"] else { return }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("settings-sample.json")
        try? FileManager.default.removeItem(at: file)
        let store = JSONSettingsStore(fileURL: file)
        try? store.update { $0 = HunchSettings.firstLaunch }
        let model = SettingsModel(store: store)
        let models = ModelsPaneModel()
        models.languageModelIsBase = true
        let panes: [(String, AnyView)] = [
            ("general", AnyView(GeneralPane(model: model))),
            ("suggestions", AnyView(SuggestionsPane(model: model))),
            ("dictation", AnyView(DictationPane(model: model))),
            ("personalization", AnyView(PersonalizationPane(model: model, learning: LearningPaneModel(),
                                                             screen: ScreenPaneModel(settings: model), models: models))),
            ("autocorrect", AnyView(AutocorrectPane(model: model))),
            ("macros", AnyView(MacrosPane(model: model))),
            ("appearance", AnyView(AppearancePane(model: model))),
            ("shortcuts", AnyView(ShortcutsPane(model: model))),
            ("privacy", AnyView(PrivacyDataPane(model: model))),
            ("troubleshooting", AnyView(TroubleshootingSheet())),
        ]
        for (name, view) in panes {
            for dark in [false, true] {
                render(view, to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        // Learned data's sheet is wider than a pane.
        for dark in [false, true] {
            render(AnyView(ChatShorthandEditor(learning: sampleShorthand()).padding(20)),
                   to: dir.appendingPathComponent("chat-shorthand-\(dark ? "dark" : "light").png"), dark: dark,
                   size: CGSize(width: 720, height: 460))
        }
        try? FileManager.default.removeItem(at: file)
        exit(0)
    }

    private static func render(_ view: AnyView, to url: URL, dark: Bool, size: CGSize = CGSize(width: 620, height: 2200)) {
        let page = view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: page)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
