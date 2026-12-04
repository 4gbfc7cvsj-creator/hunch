import AppKit
import HunchCore
import HunchPolicy
import HunchSettingsStore
import HunchOverlay
import SwiftUI

/// Opt-in, for looking at the Apps & Sites grid without the app running: with
/// `GT_SNAPSHOT_APPS_GRID=<folder>` set, the app writes the grid (main view, an open folder, a search,
/// the settings sheet) as PNGs in light and dark, from a sample set of apps and sites, and exits.
@MainActor
enum AppsGridSnapshot {
    static func writeIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["GT_SNAPSHOT_APPS_GRID"] else { return }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = sampleModel(in: dir)
        let states: [(String, String?, String, CGSize)] = [
            ("main", nil, "", pane),
            ("folder-writing", "Writing", "", pane),
            ("folder-ai", CategoryNames.ai, "", pane),
            ("folder-empty", "Travel", "", pane),
            ("search", nil, "no", pane),
            ("narrow", nil, "", CGSize(width: 460, height: 560)),
        ]
        for (name, open, search, size) in states {
            for dark in [false, true] {
                render(AppsPane(model: model, snapshot: (open, search)), size: size,
                       to: dir.appendingPathComponent("grid-\(name)-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        // `GT_SNAPSHOT_APPS_GRID_FETCH=1`: really fetch the sample sites' icons (contacts them), then the
        // main grid and a folder again.
        if ProcessInfo.processInfo.environment["GT_SNAPSHOT_APPS_GRID_FETCH"] == "1" {
            var done = false
            let sites = model.sites.compactMap { if case .domain(let p) = $0 { p } else { nil } }
            Task { @MainActor in
                let got = await model.siteIcons.fetch(patterns: sites)
                print("fetched icons for \(got) of \(sites.count):",
                      sites.map { "\($0)=\(model.siteIcons.shortName(forPattern: $0) ?? "-")" }.joined(separator: " "))
                done = true
            }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            for (name, open) in [("main-fetched", nil), ("folder-ai-fetched", CategoryNames.ai as String?),
                                 ("folder-writing-fetched", "Writing")] {
                for dark in [false, true] {
                    render(AppsPane(model: model, snapshot: (open, "")), size: pane,
                           to: dir.appendingPathComponent("grid-\(name)-\(dark ? "dark" : "light").png"), dark: dark)
                }
            }
        }
        // `GT_SNAPSHOT_AUTOCORRECT_SHEET=1`: Notes' sheet with Autocorrect open (its per-app switches).
        if ProcessInfo.processInfo.environment["GT_SNAPSHOT_AUTOCORRECT_SHEET"] == "1" {
            model.selection = .app(bundleID: "com.apple.Notes")
            AppsToneSnapshot.renderAutocorrect(model: model, to: dir) { view, size, url, dark in
                render(view, size: size, to: url, dark: dark)
            }
        }
        // `GT_SNAPSHOT_DOCS_SCREEN=1`: Docs' sheet with screen context off (job 121's warning).
        if ProcessInfo.processInfo.environment["GT_SNAPSHOT_DOCS_SCREEN"] == "1" {
            model.selection = .domain(pattern: "docs.google.com")
            AppsToneSnapshot.render(model: model, to: dir, name: "apps-docs-context") { view, size, url, dark in
                render(view, size: size, to: url, dark: dark)
            }
        }
        if ProcessInfo.processInfo.environment["GT_SNAPSHOT_TONE"] == "1" {
            model.selection = .app(bundleID: "com.apple.mail")
            model.setCategory(CategoryNames.work, for: .app(bundleID: "com.apple.mail"))
            AppsToneSnapshot.render(model: model, to: dir) { view, size, url, dark in render(view, size: size, to: url, dark: dark) }
            // The tour page and the style keys hint card.
            let settingsFile = dir.appendingPathComponent("settings-sample.json")
            try? FileManager.default.removeItem(at: settingsFile)
            let store = JSONSettingsStore(fileURL: settingsFile)
            try? store.update { $0 = HunchSettings.firstLaunch }
            let settingsModel = SettingsModel(store: store)
            for dark in [false, true] {
                render(PersonalizePage(settings: settingsModel).padding(30), size: CGSize(width: 700, height: 600),
                       to: dir.appendingPathComponent("tour-personalize-\(dark ? "dark" : "light").png"), dark: dark)
            }
            let card = StyleKeysHintPanel().makeContent(body: StyleKeysHint.body(next: settingsModel.settings.bindings.styleNext?.displayName,
                                                                            previous: settingsModel.settings.bindings.stylePrevious?.displayName))
            card.layoutSubtreeIfNeeded()
            let cardSize = card.fittingSize
            card.frame = CGRect(origin: .zero, size: cardSize)
            if let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
                card.cacheDisplay(in: card.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("style-keys-hint.png"))
            }
            try? FileManager.default.removeItem(at: settingsFile)
            exit(0)
        }
        model.selection = .app(bundleID: "com.apple.Notes")
        // The sheet in the default-size window and in a big one (it grows with the pane).
        for (name, pane) in [("", pane), ("-tall", CGSize(width: 900, height: 1000))] {
            let size = AppsPane.sheetSize(pane: pane)
            for dark in [false, true] {
                render(AppsPane(model: model, sheetOnly: true, sheetPane: pane), size: size,
                       to: dir.appendingPathComponent("grid-sheet\(name)-\(dark ? "dark" : "light").png"), dark: dark)
            }
        }
        exit(0)
    }

    /// The Settings window's content area beside the sidebar.
    private static let pane = CGSize(width: 680, height: 600)

    /// About 20 apps and a few sites: built-in categories (AI, Chats, Work, Terminals), a category of the
    /// user's own (Writing) and an empty one (Travel), apps Hunch added by itself under No category
    /// (they start off), apps added by hand, and one the user switched off.
    private static func sampleModel(in dir: URL) -> AppsModel {
        let policyFile = dir.appendingPathComponent("policies.json")
        let placesFile = dir.appendingPathComponent("places.json")
        try? FileManager.default.removeItem(at: policyFile)
        try? FileManager.default.removeItem(at: placesFile)
        let store = JSONPolicyStore(fileURL: policyFile)
        let places = KnownPlacesStore(fileURL: placesFile)
        let icons = dir.appendingPathComponent("SiteIcons")
        try? FileManager.default.removeItem(at: icons)
        let automatic = ["com.apple.mail", "com.apple.MobileSMS", "com.apple.FaceTime", "com.hnc.Discord",
                         "com.anthropic.claudefordesktop", "com.todesktop.230313mzl4w4u92", "com.apple.Terminal",
                         "com.googlecode.iterm2", "com.tinyspeck.slackmacgap", "com.apple.Safari", "com.google.Chrome",
                         // Unknown to Hunch: under No category, everything off.
                         "com.apple.Music", "com.apple.finder", "com.apple.Preview"]
        for id in automatic { places.noteUsed(.app(bundleID: id)) }
        for id in ["com.apple.Notes", "com.apple.TextEdit", "md.obsidian", "com.apple.dt.Xcode", "com.apple.iCal",
                   "com.apple.reminders", "com.apple.freeform"] {
            places.add(.app(bundleID: id))
        }
        for site in ["claude.ai", "chatgpt.com", "discord.com", "mail.google.com", "docs.google.com", "github.com",
                     "www.notion.so", "*.atlassian.net", "web.whatsapp.com", "stackoverflow.com"] {
            places.noteUsed(.domain(pattern: site))
        }
        let model = AppsModel(store: store, places: places, general: { HunchSettings() },
                              siteIcons: SiteIconStore(folder: icons))
        for id in ["com.apple.Notes", "com.apple.TextEdit", "md.obsidian"] {
            model.setCategory("Writing", for: .app(bundleID: id))
        }
        model.setCategory("Writing", for: .domain(pattern: "docs.google.com"))
        _ = model.createCategory("Travel")
        model.edit(.app(bundleID: "com.apple.dt.Xcode")) { $0.enabled = false; $0.autocorrectEnabled = false }
        model.selection = nil
        model.reloadApps()
        return model
    }

    private static func render<V: View>(_ view: V, size: CGSize, to url: URL, dark: Bool) {
        let page = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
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
