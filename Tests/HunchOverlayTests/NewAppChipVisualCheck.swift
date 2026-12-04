import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

/// Opt-in render of the new-app chip (both switches, and one), light and dark, offscreen (works
/// with the display asleep). `HUNCH_VISUAL_CHECK=<folder> swift test --filter NewAppChipVisualCheck`.
@Suite struct NewAppChipVisualCheck {
    static let folder = ProcessInfo.processInfo.environment["HUNCH_VISUAL_CHECK"]

    @MainActor
    @Test(.enabled(if: folder != nil)) func chip() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: Self.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cases: [(String, NewAppChipPanel.Content)] = [
            ("app", .init(placeName: "Notes", suggestions: true, autocorrect: true)),
            ("site", .init(placeName: "mail.example.com", suggestions: true, autocorrect: nil)),
            ("off", .init(placeName: "Notes", suggestions: true, autocorrect: false)),
        ]
        for (name, content) in cases { for dark in [false, true] {
            let view = NewAppChipPanel().makeContent(content)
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
            try png.write(to: dir.appendingPathComponent("new-app-chip-\(name)-\(dark ? "dark" : "light").png"))
        } }
    }
}
