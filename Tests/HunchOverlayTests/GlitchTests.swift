import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

@Suite struct GlitchTests {
    let r = PopInRecipe.preset(.cyberpunk)

    @Test func arrivesThenStandsStill() throws {
        #expect(!r.isEmpty && r.glitchMs == 700)
        // Streaks, a strip through the middle, then the burst.
        #expect(try #require(GlitchFrame.at(0.01, r)).layers.isEmpty)
        let strip = try #require(GlitchFrame.at(0.1, r))
        #expect(strip.layers.count == 1 && strip.layers[0].slices.count == 1 && strip.layers[0].ink == .text)
        #expect(try #require(GlitchFrame.at(0.2, r)).layers[0].ink == .hot)
        #expect(GlitchFrame.at(0.71, r) == nil)
        // Slices close in on their places, and the color on the settled one.
        func reach(_ t: Double) -> Double { GlitchFrame.at(t, r)?.layers.flatMap(\.slices).map { abs($0.dx) }.max() ?? 0 }
        #expect(reach(0.2) > 5 && reach(0.68) < 0.5)
        #expect(try #require(GlitchFrame.at(0.69, r)).vivid < 0.1)
        for t in stride(from: 0.0, to: 0.7, by: 0.01) { #expect(reach(t) <= r.glitchTear) }
    }

    @Test func laterTearFollowsItsSlider() {
        // 4 s after settling by default.
        #expect(GlitchFrame.at(4.6, r) == nil && GlitchFrame.at(4.8, r) != nil && GlitchFrame.at(5.2, r) == nil)
        var later = r
        later.glitchLaterMs = 1500
        #expect(GlitchFrame.at(2.3, later) != nil && GlitchFrame.at(4.8, later) == nil)
        later.glitchLaterMs = 0
        for t in stride(from: 0.75, to: 12, by: 0.1) { #expect(GlitchFrame.at(t, later) == nil) }
        // It isn't part of the arrival, so dictated text doesn't wait for it.
        #expect(PopIn.totalDuration(r, characters: 20) == 0.7)
    }

    @Test func drawsOnlyWhileSomethingMoves() throws {
        #expect(try #require(GlitchFrame.nextDraw(after: 0.3, r)) < 0.02)
        let wait = try #require(GlitchFrame.nextDraw(after: 0.7, r))
        #expect(abs(wait - 4.001) < 0.001)
        #expect(GlitchFrame.at(0.7 + wait, r) != nil)
        #expect(GlitchFrame.nextDraw(after: 5.2, r) == nil)
        var never = r
        never.glitchLaterMs = 0
        #expect(GlitchFrame.nextDraw(after: 0.7, never) == nil)
    }

    @Test func reduceMotionIsAPlainFade() {
        let still = PopIn.effective(r, reduceMotion: true)
        #expect(still.fadeOn && !still.glitchOn)
    }

    @Test func roomForTornSlices() {
        #expect(PopIn.margin(r, unit: 1, size: CGSize(width: 100, height: 18)) >= CGFloat(r.glitchTear))
    }

    @Test func darkerColorOnLightFields() {
        let a = AppearanceSettings(animation: .cyberpunk)
        #expect(a.effectColor(onLight: false) == StoredColor(hex: 0xFCEE0A))
        #expect(a.effectColor(onLight: true) == StoredColor(hex: 0x806B00))
        #expect(a.signatureColor(onLight: true) == StoredColor(hex: 0x806B00))
        // Effects with one color use it everywhere.
        var one = AppearanceSettings(animation: .custom)
        one.customRecipe.finalColorOn = true
        #expect(one.effectColor != nil && one.effectColor(onLight: true) == one.effectColor)
    }

    @MainActor @Test func aFieldIsLightWhenItsTextIsDark() {
        #expect(GhostOverlayPresenter.onLight(RGBAColor(red: 0.1, green: 0.1, blue: 0.1)))
        #expect(!GhostOverlayPresenter.onLight(RGBAColor(red: 0.9, green: 0.9, blue: 0.9)))
    }

    @Test func savesAndLoads() throws {
        var changed = r
        changed.glitchLaterMs = 2500
        changed.finalColorLightOn = false
        #expect(try JSONDecoder().decode(PopInRecipe.self, from: JSONEncoder().encode(changed)) == changed)
        // Saved before Glitch existed.
        let old = try JSONDecoder().decode(PopInRecipe.self, from: Data(#"{"fadeOn": true}"#.utf8))
        #expect(!old.glitchOn && !old.finalColorLightOn)
    }

    /// An app's own look has no sliders: it plays the effect as tuned in Settings → Appearance, whatever
    /// copy of the sliders was saved with it.
    @MainActor @Test func ownLookFollowsTheMainSliders() {
        var main = AppearanceSettings(animation: .fade)
        main.presetTuning["cyberpunk"] = r
        main.presetTuning["cyberpunk"]?.glitchMs = 200
        main.presetTuning["cyberpunk"]?.glitchLaterMs = 400
        var own = AppearanceSettings(animation: .cyberpunk, opacity: 0.8)
        own.presetTuning["cyberpunk"] = r
        let look = GhostTweaks(appearance: own).look(main: main)
        #expect(look.animation == .cyberpunk && look.opacity == 0.8)
        #expect(look.currentRecipe.glitchLaterMs == 400)
        #expect(GhostTweaks().look(main: main) == main)

        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 600, height: 60), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let ghost = GhostOverlayPresenter(embeddedIn: window.contentView!)
        ghost.appearance = main
        let start = Date()
        ghost.present(GhostPresentation(text: "before our meeting", geometry: CaretGeometry(
            caretRect: CGRect(x: -8990, y: -8980, width: 1, height: 18), quality: .exact), mode: .inline,
            tweaks: GhostTweaks(appearance: own)))
        RunLoop.main.run(until: start.addingTimeInterval(0.4))
        #expect(ghost.glitchShowing == nil)
        RunLoop.main.run(until: start.addingTimeInterval(0.8))
        #expect(ghost.glitchShowing == 0)
        ghost.hide()
    }

    /// The live ghost (drawn in an off-screen window): the clock runs on through typing, words that
    /// stream in late tear on their own, and new text or hiding ends it.
    @MainActor @Test func liveGhostKeepsTime() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 600, height: 60), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let ghost = GhostOverlayPresenter(embeddedIn: window.contentView!)
        var a = AppearanceSettings(animation: .custom)
        a.customRecipe = r
        a.customRecipe.glitchMs = 200
        a.customRecipe.glitchLaterMs = 400
        a.customRecipe.glitchLaterLengthMs = 200
        ghost.appearance = a
        func show(_ text: String) {
            let caret = CGRect(x: -8990, y: -8980, width: 1, height: 18)
            ghost.present(GhostPresentation(text: text, geometry: CaretGeometry(caretRect: caret, quality: .exact), mode: .inline))
        }
        let start = Date()
        func wait(_ t: TimeInterval) { RunLoop.main.run(until: start.addingTimeInterval(t)) }
        // Reduce Motion plays a fade instead.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        show("before our meeting")
        #expect(ghost.glitchShowing == 0)
        wait(0.35)
        #expect(ghost.glitchShowing == nil)
        // Typed through: the later tear still comes at its time.
        ghost.hide()
        show("fore our meeting")
        #expect(ghost.glitchShowing == nil)
        wait(0.7)
        #expect(ghost.glitchShowing == 0)
        wait(1.0)
        #expect(ghost.glitchShowing == nil)
        show("fore our meeting tomorrow")
        #expect(ghost.glitchShowing == 16)
        a.animation = .none
        ghost.appearance = a
        show("something else")
        #expect(ghost.glitchShowing == nil)
        ghost.hide()
    }

    /// Opt-in: the overlay's own frames, on dark and light (`HUNCH_VISUAL_CHECK=<folder>`).
    @MainActor
    @Test(.enabled(if: PopInVisualCheck.folder != nil)) func frames() throws {
        let dir = URL(fileURLWithPath: PopInVisualCheck.folder!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = AppearanceSettings(animation: .cyberpunk)
        for dark in [true, false] {
            let c = try #require(a.effectColor(onLight: !dark))
            let ink = NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 0.5)
            for size in [CGFloat(13), 26] {
                let field = dark ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1) : .white
                let frames = [0.02, 0.1, 0.18, 0.24, 0.32, 0.42, 0.55, 0.65, 0.8, 4.85].compactMap {
                    GhostOverlayPresenter.snapshot("before our meeting tomorrow", recipe: r, elapsed: $0, fontSize: size, color: ink,
                                                   background: field, scale: 2)
                }
                let w = frames.map(\.pixelsWide).max() ?? 1, h = frames.map(\.pixelsHigh).reduce(0, +)
                let sheet = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
                // The ghost clears its own box, so the field goes behind it here too.
                field.setFill()
                CGRect(x: 0, y: 0, width: w, height: h).fill()
                var y = h
                for f in frames {
                    y -= f.pixelsHigh
                    f.draw(in: CGRect(x: 0, y: y, width: f.pixelsWide, height: f.pixelsHigh), from: .zero,
                           operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                }
                NSGraphicsContext.restoreGraphicsState()
                try sheet.representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("glitch-\(dark ? "dark" : "light")-\(Int(size)).png"))
            }
        }
    }
}
