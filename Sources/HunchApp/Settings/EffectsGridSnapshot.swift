import AppKit
import HunchCore
import HunchSettingsStore
import SwiftUI

/// Opt-in, for looking at Appearance → Effects without the app running: with
/// `GT_SNAPSHOT_EFFECTS_GRID=<folder>` set, the app writes the Appearance pane as PNGs (light and dark,
/// a few moments into the tiles' first play and once they've settled, plus a narrow window and Custom
/// selected), and exits.
@MainActor
enum EffectsGridSnapshot {
    static func writeIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["GT_SNAPSHOT_EFFECTS_GRID"] else { return }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cases: [(String, PopInAnimation, CGSize, [Double])] = [
            ("neon", .neon, pane, [0.55, 0.9, 1.6, 3.5]),
            ("ember", .ember, pane, [0.4, 0.8]),
            ("autumn", .autumn, pane, [0.6, 1.1]),
            ("cyberpunk", .cyberpunk, pane, [0.15, 0.3, 0.45, 2.5, 4.95]),
            ("narrow", .paws, CGSize(width: 460, height: 760), [1.15, 3.5]),
            ("custom", .custom, CGSize(width: 680, height: 1100), [3.5]),
        ]
        for (name, style, size, moments) in cases {
            for dark in [false, true] {
                let file = dir.appendingPathComponent("settings-\(name)-\(dark ? "dark" : "light").json")
                try? FileManager.default.removeItem(at: file)
                let store = JSONSettingsStore(fileURL: file)
                try? store.update { $0.appearance.animation = style }
                render(AppearancePane(model: SettingsModel(store: store)), size: size, moments: moments,
                       to: { dir.appendingPathComponent("effects-\(name)-\(dark ? "dark" : "light")-\($0).png") },
                       dark: dark)
            }
        }
        exit(0)
    }

    /// The Settings window's content area beside the sidebar.
    private static let pane = CGSize(width: 680, height: 760)

    private static func render<V: View>(_ view: V, size: CGSize, moments: [Double], to url: (String) -> URL,
                                        dark: Bool) {
        let page = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: page)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        // Off the screens but ordered in, so animations run.
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        window.orderFrontRegardless()
        let start = Date()
        for t in moments {
            RunLoop.main.run(until: start.addingTimeInterval(t))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url(String(format: "%.2fs", t)))
        }
        window.orderOut(nil)
    }
}
