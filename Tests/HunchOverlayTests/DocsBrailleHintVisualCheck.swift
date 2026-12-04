import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

/// Opt-in render of the Docs braille hint card (crunch job 70), light and dark, offscreen (works
/// with the display asleep). `HUNCH_VISUAL_CHECK=<folder> swift test --filter DocsBrailleHintVisualCheck`.
@Suite struct DocsBrailleHintVisualCheck {
    static let folder = ProcessInfo.processInfo.environment["HUNCH_VISUAL_CHECK"]

    @MainActor
    @Test(.enabled(if: folder != nil)) func card() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: Self.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = DocsBrailleHintPanel().makeContent()
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.layoutSubtreeIfNeeded()
            let size = view.fittingSize
            let backdrop = NSView(frame: CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40))
            backdrop.wantsLayer = true
            backdrop.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.97, alpha: 1)).cgColor
            backdrop.appearance = view.appearance
            view.frame = CGRect(x: 20, y: 20, width: size.width, height: size.height)
            backdrop.addSubview(view)
            let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = backdrop
            window.appearance = view.appearance
            backdrop.layoutSubtreeIfNeeded()
            backdrop.display()
            let rep = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("docs-braille-hint-\(dark ? "dark" : "light").png"))
        }
    }
}
