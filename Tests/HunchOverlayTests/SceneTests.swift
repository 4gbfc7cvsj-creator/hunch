import AppKit
import Foundation
import HunchCore
import Testing
@testable import HunchOverlay

@Suite struct SceneTests {
    static let styles: [(PopInAnimation, EffectScene)] = [(.decode, .rain), (.neon, .neon), (.stardust, .comet), (.ember, .burn),
                                                             (.ocean, .swell), (.wisteria, .vine), (.autumn, .leaves), (.winter, .snow),
                                                             (.spooky, .ghosts)]

    @Test func presets() throws {
        for (style, scene) in Self.styles {
            let r = PopInRecipe.preset(style)
            #expect(r.sceneOn && r.scene == scene && !r.isEmpty && !PopIn.isPerLetter(r) && !r.particlesOn)
            // Bright on dark fields, darker on light ones.
            #expect(r.finalColor(onLight: false) != r.finalColor(onLight: true))
            #expect(try JSONDecoder().decode(PopInRecipe.self, from: JSONEncoder().encode(r)) == r)
            let still = PopIn.effective(r, reduceMotion: true)
            #expect(still.fadeOn && !still.sceneOn)
        }
        #expect(try !JSONDecoder().decode(PopInRecipe.self, from: Data(#"{"fadeOn": true}"#.utf8)).sceneOn)
    }

    /// Slider edits saved for the effect a scene replaced don't bring the old effect back.
    @Test func oldTuningIsLeftBehind() {
        var a = AppearanceSettings(animation: .decode)
        var old = PopInRecipe()
        old.decodeOn = true
        a.presetTuning = ["decode": old, "fade": old]
        #expect(a.currentRecipe == .preset(.decode))
        #expect(a.recipe(for: .fade) == old)
        var tuned = PopInRecipe.preset(.decode)
        tuned.sceneSpeed = 50
        a.presetTuning["decode"] = tuned
        #expect(a.currentRecipe == tuned)
    }

    @Test func settlesCloseToFullStrength() {
        var a = AppearanceSettings(animation: .ember)
        #expect(a.effectOpacity > 0.9 && a.effectOpacity < 1)
        a.opacity = 0.2
        #expect(a.effectOpacity > 0.4 && a.effectOpacity < 0.7)
        a.opacity = 1
        #expect(a.effectOpacity == 1)
        a.animation = .cyberpunk
        a.opacity = 0.5
        #expect(a.effectOpacity == 0.5)
    }

    @Test func timing() {
        for (style, scene) in Self.styles {
            var r = PopInRecipe.preset(style)
            for n in [1, 5, 27, 200] {
                let t = SceneTiming(scene, letters: n, words: max(1, n / 5))
                #expect(t.sweep <= t.settle && t.settle <= t.end)
                // Readable soon, however long the text.
                #expect(t.settle < 1700, "\(scene) \(n)")
            }
            let normal = PopIn.totalDuration(r, characters: 27)
            #expect(normal > 0.5)
            r.sceneSpeed = 200
            #expect(abs(PopIn.totalDuration(r, characters: 27) - normal / 2) < 0.001)
            #expect(EffectWrap.sweep(r, characters: 27) > 0 && EffectWrap.linger(r) > 0)
        }
    }

    @Test func typedThroughAndGrown() {
        let r = PopInRecipe.preset(.stardust)
        var t = SceneTimeline("before our", recipe: r)
        t.update("fore our", shift: 2, now: 0.1)
        #expect(t.lead == "be" && String(t.full) == "before our" && t.runs.count == 1)
        // Backspaced: the letters come back.
        t.update("efore our", shift: -1, now: 0.2)
        #expect(t.lead == "b" && String(t.full) == "before our")
        // Words arriving late wait their turn, or start at once when the scene is long over.
        t.update("efore our meeting", shift: 0, now: 0.25)
        #expect(t.runs.count == 2 && t.runs[1].first == 10 && t.runs[1].count == 8 && t.runs[1].begin >= 0.25)
        let end = t.end
        t.update("efore our meeting tomorrow", shift: 0, now: end + 5)
        #expect(t.runs.count == 3 && t.runs[2].begin == end + 5)
        // Backspaced further than anything typed: those letters are simply there.
        t.update("xbefore our meeting tomorrow", shift: -2, now: end + 5)
        #expect(t.lead.isEmpty && t.runs[0].begin == SceneTimeline.settled && t.runs[0].count == 1 && t.runs[1].first == 1)
    }

    @Test func words() {
        let letters = Array("a bc  def")
        #expect(SceneTimeline.words(.init(first: 0, count: 9, begin: 0), in: letters) == [0..<1, 2..<4, 6..<9])
        #expect(SceneTimeline.words(.init(first: 3, count: 6, begin: 0), in: letters) == [3..<4, 6..<9])
        #expect(SceneTimeline.words(.init(first: 0, count: 0, begin: 0), in: []) == [])
    }

    @MainActor private func pixels(_ r: PopInRecipe, _ t: TimeInterval, dark: Bool = true) throws -> Data {
        let c = try #require(r.finalColor(onLight: !dark))
        let rep = try #require(GhostOverlayPresenter.snapshot(
            "before our meeting tomorrow", recipe: r, elapsed: t, color: NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 0.9),
            background: dark ? NSColor(white: 0.12, alpha: 1) : .white, scale: 2))
        return Data(bytes: try #require(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
    }

    /// The scene's last frame is the plain text (Neon keeps its halo on dark), so nothing jumps.
    @MainActor @Test func endsAsPlainText() throws {
        _ = NSApplication.shared
        for (style, scene) in Self.styles {
            for dark in [true, false] {
                let r = PopInRecipe.preset(style)
                let end = SceneTimeline("before our meeting tomorrow", recipe: r).end
                let last = try pixels(r, end - 0.0005, dark: dark), after = try pixels(r, end + 0.01, dark: dark)
                #expect(last.count == after.count)
                let worst = zip(last, after).map { abs(Int($0) - Int($1)) }.max() ?? 0
                #expect(worst <= 40, "\(scene) dark \(dark): \(worst)")
            }
        }
    }

    /// The live ghost (drawn in an off-screen window) keeps the clock through typing and lets go of the
    /// scene when it's over, hidden or replaced.
    @MainActor @Test func liveGhost() {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 600, height: 60), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let ghost = GhostOverlayPresenter(embeddedIn: window.contentView!)
        var a = AppearanceSettings(animation: .custom)
        a.customRecipe = .preset(.ember)
        a.customRecipe.sceneSpeed = 400
        ghost.appearance = a
        func show(_ text: String) {
            let caret = CGRect(x: -8990, y: -8980, width: 1, height: 18)
            ghost.present(GhostPresentation(text: text, geometry: CaretGeometry(caretRect: caret, quality: .exact), mode: .inline))
        }
        func wait(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        show("see you")
        #expect(ghost.sceneShowing?.runs.count == 1)
        show("ee you")
        #expect(ghost.sceneShowing?.lead == "s")
        wait(0.9)
        #expect(ghost.sceneShowing == nil)
        show("ee you soon")
        #expect(ghost.sceneShowing?.runs.count == 2)
        show("something else")
        #expect(ghost.sceneShowing?.runs.count == 1 && ghost.sceneShowing?.text == "something else")
        a.animation = .fade
        ghost.appearance = a
        show("no scene now")
        #expect(ghost.sceneShowing == nil)
        ghost.hide()
    }

    /// Opt-in contact sheets, one per scene and background: `GT_SCENE_SHEETS=<folder>`.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["GT_SCENE_SHEETS"] != nil)) func sheets() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GT_SCENE_SHEETS"]!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let times = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.85, 1.0, 1.3, 1.7, 2.4]
        for (style, scene) in Self.styles {
            for dark in [true, false] {
                let r = PopInRecipe.preset(style)
                let c = try #require(r.finalColor(onLight: !dark))
                let frames = times.compactMap {
                    GhostOverlayPresenter.snapshot("before our meeting tomorrow", recipe: r, elapsed: $0, fontSize: 16,
                                                   color: NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 0.91),
                                                   background: dark ? NSColor(white: 0.12, alpha: 1) : .white, scale: 2)
                }
                let w = try #require(frames.first).size.width, h = frames[0].size.height
                let sheet = NSImage(size: NSSize(width: w * 2, height: h * 6))
                sheet.lockFocus()
                // The ghost clears its own box, so the field goes behind it here too.
                (dark ? NSColor(white: 0.12, alpha: 1) : .white).setFill()
                CGRect(origin: .zero, size: sheet.size).fill()
                for (i, f) in frames.enumerated() {
                    f.draw(in: CGRect(x: CGFloat(i % 2) * w, y: h * CGFloat(5 - i / 2), width: w, height: h), from: .zero,
                           operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                }
                sheet.unlockFocus()
                let tiff = try #require(sheet.tiffRepresentation)
                let png = try #require(NSBitmapImageRep(data: tiff))
                try png.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(scene)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
