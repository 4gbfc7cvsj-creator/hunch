import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

/// Opt-in visual check for the edge chip (crunch job 34): a mock message box whose send and mic
/// buttons sit past the field's right edge, the caret just before them, and the real ghost panel
/// drawn over it offscreen (works with the display asleep). Light and dark, chip on and off.
/// Run with `HUNCH_VISUAL_CHECK=<folder> swift test --filter EdgeChipVisualCheck`; skipped otherwise.
@Suite struct EdgeChipVisualCheck {
    static let folder = ProcessInfo.processInfo.environment["HUNCH_VISUAL_CHECK"]

    @MainActor
    @Test(.enabled(if: folder != nil)) func pressesAtTheEdge() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: Self.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let screen = try #require(NSScreen.screens.first)
        let visible = screen.visibleFrame
        for dark in [false, true] {
            for (name, text, struck) in [("presses", " presses the button", nil as String?),
                                         ("struck", " presses the button", "pres" as String?),
                                         ("chinese", "我們明天見面吧", nil as String?),
                                         // Job 49: caret right on the field's edge (as Claude desktop reports it).
                                         ("on-edge", " some apps don't fade in or materialize correctly", nil as String?)] {
                try render(dir: dir, visible: visible, dark: dark, name: name, text: text, struck: struck,
                           caretInset: name == "on-edge" ? 1 : 14)
            }
        }
    }

    @MainActor
    private func render(dir: URL, visible: CGRect, dark: Bool, name: String, text: String, struck: String?,
                        caretInset: CGFloat = 14) throws {
        let size: CGFloat = 14
        let font = NSFont.systemFont(ofSize: size)
        let ink = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.1, alpha: 1)
        let fieldBack = dark ? NSColor(white: 0.17, alpha: 1) : NSColor.white
        let typed = "Then she walks over to the door and"
        // The box: 440 wide; the text field inside stops 64 before the box's right end (buttons).
        let box = CGRect(x: visible.midX - 220, y: visible.midY - 22, width: 440, height: 44)
        let field = CGRect(x: box.minX + 12, y: box.minY + 6, width: box.width - 12 - 64, height: 32)
        let typedWidth = ceil((typed as NSString).size(withAttributes: [.font: font]).width)
        let caretX = field.maxX - caretInset
        let typedX = caretX - typedWidth
        let caret = CGRect(x: caretX, y: field.midY - 9, width: 1, height: 18)
        let rgba = { (c: NSColor) -> RGBAColor in
            let s = c.usingColorSpace(.sRGB)!
            return RGBAColor(red: s.redComponent, green: s.greenComponent, blue: s.blueComponent)
        }
        let hint = FontHint(pointSize: size, textColor: rgba(ink))
        let geometry = CaretGeometry(caretRect: caret, fieldFrame: field, font: hint, quality: .exact)
        var presentation = GhostPresentation(text: text, geometry: geometry, mode: .inline)
        presentation.struckText = struck

        let presenter = GhostOverlayPresenter()
        presenter.appearance = AppearanceSettings(animation: .none)
        presenter.present(presentation)
        defer { presenter.hide() }
        // Nothing drawn (today's cut of the Chinese case with the chip off): the bare box.
        let panel = NSApp.windows.first { $0.isVisible && $0.className.contains("GhostPanel") }
        let ghost = panel.flatMap { panel -> NSImage? in
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return nil }
            content.cacheDisplay(in: content.bounds, to: rep)
            let image = NSImage(size: content.bounds.size)
            image.addRepresentation(rep)
            return image
        }

        // The scene: 20 points around the box.
        let scene = box.insetBy(dx: -20, dy: -20)
        let image = NSImage(size: scene.size)
        image.lockFocus()
        (dark ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        CGRect(origin: .zero, size: scene.size).fill()
        let local = { (r: CGRect) in r.offsetBy(dx: -scene.minX, dy: -scene.minY) }
        fieldBack.setFill()
        NSBezierPath(roundedRect: local(box), xRadius: 12, yRadius: 12).fill()
        let baseline = caret.minY + 4 - scene.minY
        (typed as NSString).draw(at: CGPoint(x: typedX - scene.minX, y: baseline + font.descender),
                                 withAttributes: [.font: font, .foregroundColor: ink])
        ink.setFill()
        local(caret).fill()
        for (i, symbol) in ["mic", "arrow.up.circle.fill"].enumerated() {
            guard let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .regular)) else { continue }
            let tinted = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let x = field.maxX + 6 + CGFloat(i) * 28 - scene.minX
            tinted.draw(at: CGPoint(x: x, y: box.midY - icon.size.height / 2 - scene.minY), from: .zero,
                        operation: .sourceOver, fraction: 1)
        }
        if let ghost, let panel {
            ghost.draw(at: CGPoint(x: panel.frame.minX - scene.minX, y: panel.frame.minY - scene.minY), from: .zero,
                       operation: .sourceOver, fraction: 1)
        }
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let file = "edge-chip-\(name)-\(dark ? "dark" : "light")-\(GhostOverlayPresenter.edgeChipEnabled ? "on" : "off").png"
        try png.write(to: dir.appendingPathComponent(file))
    }
}
