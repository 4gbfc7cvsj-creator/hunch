import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

/// Opt-in render of the GIF grid's states, light and dark, offscreen (no network: colored stand-ins).
/// `HUNCH_VISUAL_CHECK=<folder> swift test --filter GIFGridVisualCheck`.
@Suite struct GIFGridVisualCheck {
    static let folder = ProcessInfo.processInfo.environment["HUNCH_VISUAL_CHECK"]

    @MainActor static func swatch(_ hue: CGFloat) -> NSImage {
        NSImage(size: CGSize(width: 220, height: 160), flipped: false) { rect in
            NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            rect.fill()
            NSColor.white.withAlphaComponent(0.6).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 70, dy: 40)).fill()
            return true
        }
    }

    @MainActor
    @Test(.enabled(if: folder != nil)) func grids() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: Self.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let images: [NSImage?] = (0..<8).map { $0 == 6 ? nil : Self.swatch(CGFloat($0) / 8) }
        let states: [(String, GIFGridState)] = [
            ("results", .results(query: "happy dance", titles: [], images: images, selected: 5, above: true, below: true)),
            ("consent", .consent(query: "happy dance")),
            ("loading", .loading(query: "happy dance")),
            ("empty", .empty(query: "zzqx")),
        ]
        for (name, state) in states {
            for dark in [false, true] {
                let view = GIFGridPanel().makeContent(state)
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
                try png.write(to: dir.appendingPathComponent("gif-grid-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
