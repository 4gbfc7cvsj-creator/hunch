import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

/// Opt-in render of the pick list (crunch job 130), emoji and macros, light and dark, offscreen.
/// `HUNCH_VISUAL_CHECK=<folder> swift test --filter PickListVisualCheck`.
@Suite struct PickListVisualCheck {
    static let folder = ProcessInfo.processInfo.environment["HUNCH_VISUAL_CHECK"]

    @MainActor
    @Test(.enabled(if: folder != nil)) func lists() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: Self.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let emoji = [PickRow(icon: "🔥", title: ":fire:", detail: ""),
                     PickRow(icon: "🎆", title: ":fireworks:", detail: ""),
                     PickRow(icon: "🧯", title: ":fire_extinguisher:", detail: ""),
                     PickRow(icon: "🚒", title: ":fire_engine:", detail: "")]
        let macros = [PickRow(title: "/sig", detail: "Best, …"),
                      PickRow(title: "/signoff", detail: "Cheers"),
                      PickRow(title: "/shorter", detail: "Make shorter"),
                      PickRow(title: "/mysig", detail: "— Alex Morgan")]
        for (name, rows, selected) in [("emoji", emoji, 0), ("macros", macros, 1)] {
            for dark in [false, true] {
                let view = PickListPanel().makeContent(rows: rows, selected: selected)
                view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let size = view.frame.size
                let backdrop = NSView(frame: CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40))
                backdrop.wantsLayer = true
                backdrop.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.97, alpha: 1)).cgColor
                backdrop.appearance = view.appearance
                view.frame.origin = CGPoint(x: 20, y: 20)
                backdrop.addSubview(view)
                let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = backdrop
                window.appearance = view.appearance
                backdrop.display()
                let rep = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
                backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("pick-list-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
