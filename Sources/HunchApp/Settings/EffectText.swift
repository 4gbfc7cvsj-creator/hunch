import AppKit
import HunchCore
import HunchOverlay
import SwiftUI

/// A short run of text that plays a pop-in recipe each time `trigger` changes (and once on appear for
/// the per-letter, typewriter and particle parts), drawn in SwiftUI to match the overlay's timings.
/// The Appearance preview's suggestion and the effect tiles' names both use it.
struct EffectText: View {
    let text: String
    /// Already passed through `PopIn.effective` (Reduce Motion).
    let recipe: PopInRecipe
    let color: Color
    /// The suggestion strength `color` carries; the Bright color fade lifts it back to full.
    var strength: Double = 1
    var fontSize: CGFloat = 14
    var weight: Font.Weight = .regular
    var trigger: Int = 0
    /// Particle effects keep shedding a few after the letters land (as the overlay does).
    var trickle = true
    /// Plays the per-letter, typewriter and particle parts when first shown, before any trigger.
    var playOnAppear = true

    @State private var revealed = Int.max
    @State private var typing: Task<Void, Never>?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var environment

    private struct Frame {
        var opacity: Double = 1
        var dx: Double = 0
        var dy: Double = 0
        var blur: Double = 0
        var scale: Double = 1
    }

    /// Any change to the trigger or the effects replays.
    private struct Trigger: Equatable {
        let trigger: Int
        let recipe: PopInRecipe
    }

    private var replayTrigger: Trigger { Trigger(trigger: trigger, recipe: recipe) }

    /// The preview's drawing was laid out for 14 pt; everything scales from there.
    private var k: CGFloat { fontSize / 14 }
    private var unit: Double { Double(fontSize) / 13 }
    private var font: Font { .system(size: fontSize, weight: weight) }
    private var nsFont: NSFont { NSFont.systemFont(ofSize: fontSize, weight: Self.nsWeight(weight)) }

    var body: some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { textSize = $0 }
            .foregroundStyle(color)
            .keyframeAnimator(initialValue: Frame(), trigger: replayTrigger) { content, f in
                content.opacity(f.opacity)
                    .scaleEffect(f.scale, anchor: .bottomLeading)
                    .offset(x: f.dx, y: f.dy)
                    .blur(radius: f.blur)
            } keyframes: { _ in
                keyframes
            }
            .overlay {
                ParticleHost(emitter: particles, room: particleRoom)
                    .padding(-particleRoom)
                    .allowsHitTesting(false)
            }
            .onChange(of: replayTrigger, initial: playOnAppear) { startTypewriter(); startDecode(); startGlitch(); startScene(); startParticles() }
            // Off screen mid-effect: show the whole name again and stop the decode timeline, so the tile
            // isn't blank or cut (or still animating) when it scrolls back.
            .onDisappear {
                typing?.cancel(); decodeEnd?.cancel(); particles.clear()
                revealed = .max
                decodeStart = nil
                glitchEnd?.cancel()
                glitchStart = nil; glitchMoving = false
                sceneEnd?.cancel()
                sceneStart = nil
            }
    }

    private static func nsWeight(_ w: Font.Weight) -> NSFont.Weight {
        switch w {
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .light: .light
        default: .regular
        }
    }

    /// The overlay's recipe in SwiftUI. SwiftUI's y grows downward and the overlay's upward, so
    /// vertical offsets are flipped. Each part jumps to its start and eases out to its end, as the overlay's
    /// `easeOut` animations do. (A cubic keyframe after a 1 ms jump kept the jump's speed and overshot far
    /// past the end values: Fade in and Materialize stayed invisible, then popped in at the end.)
    @KeyframesBuilder<Frame> private var keyframes: some Keyframes<Frame> {
        let r = recipe
        KeyframeTrack(\Frame.opacity) {
            if r.fadeOn {
                MoveKeyframe(0)
                LinearKeyframe(1, duration: r.fadeMs / 1000, timingCurve: .easeOut)
            } else {
                LinearKeyframe(1, duration: 0.001)
            }
        }
        KeyframeTrack(\Frame.dx) {
            if r.slideOn {
                MoveKeyframe(r.slideDistance)
                LinearKeyframe(0, duration: r.slideMs / 1000, timingCurve: .easeOut)
            } else {
                LinearKeyframe(0, duration: 0.001)
            }
        }
        KeyframeTrack(\Frame.dy) {
            // Rise and wiggle add up, as in the overlay.
            for (value, time) in Self.verticalPath(r) {
                LinearKeyframe(value, duration: time)
            }
        }
        KeyframeTrack(\Frame.blur) {
            if r.blurOn {
                MoveKeyframe(r.blurRadius)
                LinearKeyframe(0, duration: r.blurMs / 1000, timingCurve: .easeOut)
            } else {
                LinearKeyframe(0, duration: 0.001)
            }
        }
        KeyframeTrack(\Frame.scale) {
            if r.growOn {
                MoveKeyframe(max(0.05, r.growFromPercent / 100))
                LinearKeyframe(1, duration: r.growMs / 1000, timingCurve: .easeOut)
            } else {
                LinearKeyframe(1, duration: 0.001)
            }
        }
    }

    /// Rise and wiggle sampled on one timeline (SwiftUI offset, down = positive), as
    /// (value, seconds since the previous sample).
    private static func verticalPath(_ r: PopInRecipe) -> [(Double, Double)] {
        guard r.riseOn || r.wiggleOn else { return [(0, 0.001)] }
        let rise = r.riseOn ? PopIn.riseKeyframes(distance: r.riseDistance, bob: r.bobDistance) : nil
        let wiggle = r.wiggleOn ? PopIn.wiggleKeyframes(height: r.wiggleHeight, count: r.wiggleCount) : nil
        let total = max(r.riseOn ? r.riseMs : 0, r.wiggleOn ? r.wiggleMs : 0) / 1000
        let steps = 60
        func sample(_ k: (values: [Double], times: [Double])?, ms: Double, at t: Double) -> Double {
            guard let k else { return 0 }
            let p = min(1, t / (ms / 1000))
            guard let i = k.times.lastIndex(where: { $0 <= p }), i < k.times.count - 1 else { return k.values.last ?? 0 }
            let span = k.times[i + 1] - k.times[i]
            let f = span > 0 ? (p - k.times[i]) / span : 1
            let eased = f * f * (3 - 2 * f)
            return k.values[i] + (k.values[i + 1] - k.values[i]) * eased
        }
        var out: [(Double, Double)] = []
        for i in 0...steps {
            let t = total * Double(i) / Double(steps)
            let up = sample(rise, ms: r.riseMs, at: t) + sample(wiggle, ms: r.wiggleMs, at: t)
            out.append((-up, i == 0 ? 0.001 : total / Double(steps)))
        }
        return out
    }

    // MARK: Particles

    @State private var particles = ParticleEmitter()
    @State private var textSize = CGSize.zero

    private var particleRoom: CGFloat { recipe.particlesOn ? CGFloat(max(5, recipe.particleRoom) * unit) : 0 }

    /// The text's size, before the first layout from the font.
    private var measuredSize: CGSize {
        if textSize.height > 0 { return textSize }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: nsFont]))
        return CGSize(width: CTLineGetTypographicBounds(line, nil, nil, nil), height: ceil(fontSize * 1.2))
    }

    /// The letters' middles in the particle view's coords (AppKit: y up, `particleRoom` margin).
    private func particleCenters() -> [CGPoint] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: nsFont]))
        let utf16 = (text as NSString).length
        let room = particleRoom
        let y = room + measuredSize.height / 2
        var index = 0
        return text.map { ch in
            let a = CTLineGetOffsetForStringIndex(line, min(index, utf16), nil)
            index += ch.utf16.count
            let b = CTLineGetOffsetForStringIndex(line, min(index, utf16), nil)
            return CGPoint(x: room + (a + b) / 2, y: y)
        }
    }

    private func startParticles() {
        particles.stopTrickle()
        let r = recipe
        guard r.particlesOn else { particles.clear(); return }
        let count = text.count
        let rate = PopIn.sweepRate(r, characters: count)
        let land = PopIn.landDelay(r)
        let u = unit
        particles.shed(r, text: text, centers: particleCenters(),
                       delays: (0..<count).map { PopIn.letterStart(r, index: $0, rate: rate) + PopIn.letterLandDelay(r, index: $0) },
                       unit: u)
        guard trickle else { return }
        let room = particleRoom
        let size = measuredSize
        particles.startTrickle(r, unit: u, after: rate * Double(count) + land) {
            CGRect(x: room, y: room, width: size.width, height: size.height)
        }
    }

    // MARK: Decode

    @State private var decodeStart: Date?
    @State private var decodeEnd: Task<Void, Never>?
    /// Room above and below the letters for Hang.
    private var hangRoom: CGFloat { 30 * k }

    /// The text, torn into slices while Glitch runs and with its lasting edge after.
    @ViewBuilder private var content: some View {
        if recipe.sceneOn {
            if let start = sceneStart {
                TimelineView(.animation) { context in
                    sceneCanvas(elapsed: context.date.timeIntervalSince(start))
                }
            } else {
                sceneCanvas(elapsed: .infinity)
            }
        } else if recipe.glitchOn {
            TimelineView(.animation(paused: !glitchMoving)) { context in
                glitchCanvas(elapsed: glitchStart.map { context.date.timeIntervalSince($0) } ?? .infinity,
                             letters: decodeStart.map { context.date.timeIntervalSince($0) })
            }
        } else {
            letters
        }
    }

    /// The text: plain, typed out, or mid-scramble / color fade / hang.
    @ViewBuilder private var letters: some View {
        if let start = decodeStart, PopIn.isPerLetter(recipe) {
            TimelineView(.animation) { context in
                decodeCanvas(elapsed: context.date.timeIntervalSince(start))
            }
        } else {
            Text(String(text.prefix(revealed))).font(font)
        }
    }

    // MARK: Scene

    /// Set while the scene plays.
    @State private var sceneStart: Date?
    @State private var sceneEnd: Task<Void, Never>?

    private func startScene() {
        sceneEnd?.cancel()
        guard recipe.sceneOn else { sceneStart = nil; return }
        sceneStart = Date()
        let length = SceneTimeline(text, recipe: recipe).end
        sceneEnd = Task { @MainActor in
            try? await Task.sleep(for: .seconds(length + 0.05))
            if !Task.isCancelled { sceneStart = nil }
        }
    }

    /// One frame of the scene, drawn by the overlay's own renderer; the plain text once it's over.
    @ViewBuilder private func sceneCanvas(elapsed: TimeInterval) -> some View {
        let r = recipe
        let rest = color.resolve(in: environment).rgba
        let own = r.finalColor(onLight: scheme == .light)
        let look = SceneRenderer.Look(
            effect: own.map { RGBAColor(red: $0.red, green: $0.green, blue: $0.blue) }
                ?? RGBAColor(red: rest.red, green: rest.green, blue: rest.blue),
            rest: rest, onLight: scheme == .light, keepsHalo: true, unit: unit)
        let timeline = SceneTimeline(text, recipe: r)
        if elapsed >= timeline.end, !SceneRenderer.staysLit(r, look) {
            letters
        } else {
            let font = nsFont, room = sceneRoom
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let at = min(elapsed, timeline.end)
            Canvas { context, size in
                context.withCGContext { g in
                    // The renderer's y runs up, the canvas's down. The line's box is centered in the frame.
                    g.translateBy(x: 0, y: size.height)
                    g.scaleBy(x: 1, y: -1)
                    let baseline = size.height / 2 - (font.ascender + font.descender) / 2
                    SceneRenderer.draw(timeline, recipe: r, elapsed: at, look: look, font: font,
                                       origin: CGPoint(x: room, y: baseline), in: g)
                }
            }
            .frame(width: ceil(width) + 2 * room, height: 18 * k + 2 * room)
            .padding(-room)
        }
    }

    private var sceneRoom: CGFloat {
        PopIn.margin(recipe, unit: unit, size: CGSize(width: 0, height: 18 * k))
    }

    // MARK: Glitch

    @State private var glitchStart: Date?
    /// Something is moving now: the arrival, or the later tear.
    @State private var glitchMoving = false
    @State private var glitchEnd: Task<Void, Never>?

    private func startGlitch() {
        glitchEnd?.cancel()
        let r = recipe
        guard r.glitchOn else { glitchStart = nil; glitchMoving = false; return }
        glitchStart = Date()
        glitchMoving = true
        let perLetter = PopIn.isPerLetter(r) ? PopIn.perLetterDuration(r, characters: text.count) : 0
        let arrival = max(r.glitchMs / 1000, perLetter) + 0.05
        glitchEnd = Task { @MainActor in
            try? await Task.sleep(for: .seconds(arrival))
            if Task.isCancelled { return }
            glitchMoving = false
            // Like the trickle: a tile's name settles, the preview shows the later tear.
            guard trickle, r.glitchLaterMs > 0, r.glitchLaterLengthMs > 0 else { return }
            try? await Task.sleep(for: .seconds(max(0, (r.glitchMs + r.glitchLaterMs) / 1000 - arrival)))
            if Task.isCancelled { return }
            glitchMoving = true
            try? await Task.sleep(for: .seconds(r.glitchLaterLengthMs / 1000 + 0.05))
            if !Task.isCancelled { glitchMoving = false }
        }
    }

    /// One Glitch frame, as the overlay draws it. `letters` is how far the per-letter effects are, nil
    /// when none is running.
    private func glitchCanvas(elapsed: TimeInterval, letters: TimeInterval?) -> some View {
        let r = recipe
        let frame = elapsed.isFinite ? GlitchFrame.at(elapsed, r) : nil
        let shown = String(text.prefix(revealed))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: shown, attributes: [.font: nsFont]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let light = scheme == .light, unit = self.unit, color = self.color, strength = self.strength
        func swiftUI(_ c: StoredColor) -> Color { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) }
        let glitch = swiftUI(GlitchFrame.readable(r.glitchColor, onLight: light))
        let hot = glitch.mix(with: .white, by: light ? 0.2 : 0.85)
        let solid = color.opacity(1 / max(0.2, strength))
        let own = r.finalColor(onLight: light).map(swiftUI) ?? solid
        let room = glitchRoom
        let plain = Text(shown).font(font)
        let edge = max(0, r.glitchEdge) * unit
        return Canvas { context, size in
            let mid = CGPoint(x: size.width / 2, y: size.height / 2)
            @MainActor func text(_ c: GraphicsContext) {
                if let letters, PopIn.isPerLetter(r) {
                    var inner = c
                    inner.translateBy(x: room, y: 0)
                    drawLetters(elapsed: letters, height: size.height, in: inner)
                } else {
                    c.draw(plain.foregroundColor(color), at: mid, anchor: .center)
                }
            }
            /// The text's shape in one color.
            @MainActor func inked(_ ink: Color, _ c: GraphicsContext) {
                c.drawLayer { l in
                    guard letters != nil, PopIn.isPerLetter(r) else {
                        l.draw(plain.foregroundColor(ink), at: mid, anchor: .center)
                        return
                    }
                    text(l)
                    l.blendMode = .sourceAtop
                    l.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ink))
                }
            }
            guard let frame else {
                if edge > 0 {
                    // Only beside the letters, as the overlay: what the see-through text covers is cut out.
                    context.drawLayer { l in
                        var e = l
                        e.opacity = strength * 0.8
                        e.translateBy(x: edge, y: edge)
                        inked(glitch, e)
                        l.blendMode = .destinationOut
                        inked(.black, l)
                    }
                }
                text(context)
                return
            }
            func ink(_ i: GlitchFrame.Ink) -> (Color, Double) {
                switch i {
                case .text: (solid.mix(with: own, by: frame.vivid), strength + (max(0.85, strength) - strength) * frame.vivid)
                case .glitch: (glitch, max(0.85, strength))
                case .hot: (hot, 1)
                }
            }
            let fs = Double(fontSize)
            // The baseline sits about 0.35 of the size below the middle of the line.
            let top = mid.y + fs * (0.35 - GlitchFrame.boxTop), height = fs * GlitchFrame.boxHeight
            for layer in frame.layers {
                let (c, alpha) = ink(layer.ink)
                for s in layer.slices {
                    var slice = context
                    // Cut on whole pixels, or neighbors show a seam.
                    func cut(_ at: Double) -> Double { ((top + height * at) * 2).rounded() / 2 }
                    let from = s.from <= 0 ? 0 : cut(s.from)
                    let to = s.to >= 1 ? size.height : cut(s.to)
                    slice.clip(to: Path(CGRect(x: 0, y: from, width: size.width, height: to - from)))
                    slice.translateBy(x: s.dx * unit, y: 0)
                    slice.opacity = alpha * layer.alpha
                    if layer.glow > 0.2 {
                        slice.addFilter(.shadow(color: ink(layer.halo).0, radius: layer.glow * unit / 2))
                    }
                    inked(c, slice)
                }
            }
            for s in frame.streaks {
                context.fill(Path(CGRect(x: room + width * s.x, y: top + height * s.y, width: s.length * unit,
                                         height: max(1, 0.7 * unit))),
                             with: .color(ink(s.ink).0.opacity(s.alpha)))
            }
        }
        .frame(width: ceil(width) + 2 * room, height: 18 * k + 2 * room)
        .padding(-room)
    }

    /// Room around the text for torn slices and the halo.
    private var glitchRoom: CGFloat {
        CGFloat(max(hangRoom, PopIn.margin(recipe, unit: unit, size: CGSize(width: 0, height: 18 * k))))
    }

    /// One scramble / color fade frame, each character centered in the real one's slot (as the
    /// overlay draws it).
    private func decodeCanvas(elapsed: TimeInterval) -> some View {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: String(text.prefix(revealed)), attributes: [.font: nsFont]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return Canvas { context, size in
            drawLetters(elapsed: elapsed, height: size.height, in: context)
        }
        .frame(width: ceil(width), height: 18 * k + 2 * hangRoom)
        .padding(.vertical, -hangRoom)
    }

    private func drawLetters(elapsed: TimeInterval, height: CGFloat, in context: GraphicsContext) {
        let r = recipe
        let shown = String(text.prefix(revealed))
        let rate = PopIn.sweepRate(r, characters: shown.count)
        let locked = elapsed / max(0.0001, rate)
        let frame = r.decodeOn
            ? PopIn.decodeFrame(shown, locked: locked, tick: Int(elapsed / max(0.005, r.decodeScrambleMs / 1000)),
                                pool: r.decodeCharacters.pool)
            : Array(shown)
        let fadeMs = PopIn.letterFadeMs(r)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: shown, attributes: [.font: nsFont]))
        let utf16 = (shown as NSString).length
        var slots: [(CGFloat, CGFloat)] = []
        var index = 0
        for ch in shown {
            let a = CTLineGetOffsetForStringIndex(line, min(index, utf16), nil)
            index += ch.utf16.count
            slots.append((a, CTLineGetOffsetForStringIndex(line, min(index, utf16), nil)))
        }
        let fadeColor: Color = switch r.colorFadeColor {
        case .bright: color.opacity(1 / max(0.2, strength))
        case .green: Color(.sRGB, red: 0.2, green: 0.95, blue: 0.4)
        case .custom:
            Color(.sRGB, red: r.colorFadeCustom.red, green: r.colorFadeCustom.green, blue: r.colorFadeCustom.blue)
        }
        let flash: Color? = r.colorFadeOn ? fadeColor : nil
        let font = self.font, k = self.k, unit = self.unit, color = self.color
        for (i, ch) in frame.enumerated() where !ch.isWhitespace && i < slots.count {
            let (a, b) = slots[i]
            var t = Text(String(ch)).font(font)
            let tint = PopIn.decodeTint(index: i, locked: locked, rate: rate, fadeMs: fadeMs,
                                        delay: PopIn.letterFadeDelay(r, index: i) + PopIn.letterLag(r, index: i, rate: rate))
            if let flash, tint > 0 { t = t.foregroundColor(color.mix(with: flash, by: tint)) }
            var c = context
            let at = CGPoint(x: (a + b) / 2, y: height / 2)
            if PopIn.hasLetterPose(r) {
                // As the overlay; SwiftUI's y and turns run the other way.
                let pose = PopIn.letterPose(r, index: i, t: elapsed - PopIn.letterStart(r, index: i, rate: rate))
                guard pose.alpha > 0 || pose.echoAlpha > 0 else { continue }
                c.opacity = pose.alpha
                c.translateBy(x: pose.dx * unit, y: -pose.dy * unit)
                if pose.tilt != 0 {
                    // Hinged at the letter's top.
                    let pivot = CGPoint(x: at.x, y: at.y - 7 * k)
                    c.translateBy(x: pivot.x, y: pivot.y)
                    c.rotate(by: .degrees(-pose.tilt))
                    c.translateBy(x: -pivot.x, y: -pivot.y)
                }
                if pose.spin != 0 {
                    c.translateBy(x: at.x, y: at.y)
                    c.rotate(by: .degrees(-pose.spin))
                    c.translateBy(x: -at.x, y: -at.y)
                }
                if pose.scaleX != 1 || pose.scaleY != 1 {
                    // About the middle of the letter's baseline.
                    let base = CGPoint(x: at.x, y: at.y + 4 * k)
                    c.translateBy(x: base.x, y: base.y)
                    c.scaleBy(x: pose.scaleX, y: pose.scaleY)
                    c.translateBy(x: -base.x, y: -base.y)
                }
                if pose.inset > 0.01, pose.alpha > 0 {
                    // Pressed in, as the overlay: a light edge below and a darker letter.
                    var e = c
                    e.opacity = pose.alpha * 0.75 * pose.inset
                    e.draw(Text(String(ch)).font(font).foregroundColor(.white),
                           at: CGPoint(x: at.x, y: at.y + 0.8 * unit), anchor: .center)
                    let base = tint > 0 && flash != nil ? color.mix(with: flash!, by: tint) : color
                    t = t.foregroundColor(base.mix(with: .black, by: 0.3 * pose.inset))
                }
                if pose.echoAlpha > 0, pose.echo > 0 {
                    drawEchoes(ch, pose: pose, recipe: r, base: t, at: at, in: c)
                }
                guard pose.alpha > 0 else { continue }
                let rippled = pose.ripple > 0.05
                if pose.glow > 0 {
                    let gc = Color(.sRGB, red: r.glowColor.red, green: r.glowColor.green, blue: r.glowColor.blue)
                    var g = c
                    g.addFilter(.shadow(color: gc.opacity(min(1, pose.glow * 1.2)),
                                        radius: r.glowRadius * unit * pose.glow / 2))
                    g.opacity = pose.alpha * pose.glow
                    let hot = Text(String(ch)).font(font).foregroundColor(gc)
                    for _ in 0..<2 {
                        if rippled {
                            // Warped like the letter, as one layer so the halo isn't cut into bands.
                            g.drawLayer { drawRippled(hot, pose: pose, waves: r.rippleWaves, at: at, in: $0) }
                        } else {
                            g.draw(hot, at: at, anchor: .center)
                        }
                    }
                }
                if rippled {
                    drawRippled(t, pose: pose, waves: r.rippleWaves, at: at, in: c)
                    continue
                }
            }
            c.draw(t, at: at, anchor: .center)
        }
        drawPaws(PopIn.pawPrints(r, characters: shown.count, shift: 0, elapsed: elapsed, rate: rate),
                 slots: slots, recipe: r, mid: height / 2, in: context)
    }

    /// Paw walk's prints, as the overlay draws them (SwiftUI's y and turns run the other way).
    private func drawPaws(_ paws: [PopIn.PawPrint], slots: [(CGFloat, CGFloat)], recipe r: PopInRecipe, mid: CGFloat,
                          in context: GraphicsContext) {
        let s = max(1, r.pawSize) * unit
        let pads = PopIn.pawPads(size: s)
        let rim = max(0.8, s * 0.11)
        func color(_ c: RGBAColor) -> Color { Color(.sRGB, red: c.red, green: c.green, blue: c.blue) }
        for paw in paws where paw.alpha > 0.01 && paw.last < slots.count {
            let x = (slots[paw.first].0 + slots[paw.last].1) / 2
            let y = paw.above ? mid - 9 * k - s * 0.15 : mid + 7 * k + s * 0.15
            var outer = context
            outer.opacity = paw.alpha * 0.92
            // One layer, faded as a whole: overlapping fur and pads don't show through each other.
            outer.drawLayer { c in
            var c = c
            c.translateBy(x: x, y: y)
            c.rotate(by: .degrees(90 - paw.tilt))
            c.scaleBy(x: paw.scale, y: paw.scale)
            func ellipses(_ grow: Double) -> Path {
                var path = Path()
                for p in pads {
                    path.addEllipse(in: CGRect(x: p.x - p.rx - grow, y: -p.y - p.ry - grow,
                                               width: 2 * (p.rx + grow), height: 2 * (p.ry + grow)))
                }
                return path
            }
            c.fill(Path(ellipseIn: CGRect(x: -0.36 * s, y: -0.20 * s, width: 0.72 * s, height: 0.62 * s)),
                   with: .color(color(PopIn.pawColors[paw.color % PopIn.pawColors.count])))
            c.fill(ellipses(rim), with: .color(color(PopIn.pawColors[paw.color % PopIn.pawColors.count])))
            c.fill(ellipses(0), with: .color(color(PopIn.beanPink)))
            }
        }
    }

    /// Phase's afterimages, as the overlay draws them: outer ones larger, fainter and softer.
    private func drawEchoes(_ ch: Character, pose: PopIn.LetterPose, recipe r: PopInRecipe, base: Text, at: CGPoint,
                            in context: GraphicsContext) {
        let n = max(1, Int(r.phaseEchoes.rounded()))
        let halo: Color = r.glowOn
            ? Color(.sRGB, red: r.glowColor.red, green: r.glowColor.green, blue: r.glowColor.blue) : color
        for i in (1...n).reversed() {
            let f = Double(i) / Double(n)
            let scale = 1 + (max(1, r.phaseScale / 100) - 1) * pose.echo * f
            var e = context
            // The pose's own opacity is the letter's; the echoes have theirs.
            e.opacity = pose.echoAlpha * (0.6 - 0.3 * f)
            let blur = max(0, r.phaseBlur) * unit * pose.echo * f
            e.addFilter(.shadow(color: halo.opacity(min(1, e.opacity * 1.6)), radius: 1 + blur * scale))
            e.addFilter(.blur(radius: blur * 0.6))
            e.translateBy(x: at.x, y: at.y)
            e.scaleBy(x: scale, y: scale)
            e.translateBy(x: -at.x, y: -at.y)
            e.draw(base, at: at, anchor: .center)
        }
    }

    /// Ripple, as the overlay draws it: thin bands of the letter pushed sideways along a sine wave.
    private func drawRippled(_ text: Text, pose: PopIn.LetterPose, waves: Double, at: CGPoint,
                             in context: GraphicsContext) {
        let bands = 14, height = 20.0 * k
        let band = height / Double(bands)
        let top = at.y - height / 2
        let strength = pose.ripple * unit
        for j in 0..<bands {
            // SwiftUI's y runs down; the wave runs up the letter as in the overlay.
            let along = 1 - (Double(j) + 0.5) / Double(bands)
            let dx = strength * sin(pose.ripplePhase + waves * 2 * .pi * along)
            var c = context
            c.clip(to: Path(CGRect(x: at.x - 20 * k, y: top + Double(j) * band - 0.25, width: 40 * k, height: band + 0.5)))
            c.draw(text, at: CGPoint(x: at.x + dx, y: at.y), anchor: .center)
        }
    }

    private func startDecode() {
        decodeEnd?.cancel()
        guard PopIn.isPerLetter(recipe) else { decodeStart = nil; return }
        decodeStart = Date()
        let duration = PopIn.perLetterDuration(recipe, characters: text.count)
        decodeEnd = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.05))
            if !Task.isCancelled { decodeStart = nil }
        }
    }

    private func startTypewriter() {
        typing?.cancel()
        guard recipe.typewriterOn, !text.isEmpty else { revealed = .max; return }
        let count = text.count
        let step = PopIn.typewriterDuration(recipe, characters: count) / Double(count)
        revealed = 0
        typing = Task { @MainActor in
            for i in 1...count {
                try? await Task.sleep(for: .seconds(step))
                if Task.isCancelled { return }
                revealed = i
            }
        }
    }
}

/// Hosts a `ParticleEmitter`'s view, keeping it the size SwiftUI gives this view.
struct ParticleHost: NSViewRepresentable {
    let emitter: ParticleEmitter
    let room: CGFloat

    func makeNSView(context: Context) -> NSView {
        let v = LayoutView()
        v.addSubview(emitter.view)
        v.onLayout = { [weak emitter] bounds in
            emitter?.place(frame: bounds, screenOrigin: .zero, edge: max(4, room * 0.5))
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? LayoutView)?.onLayout = { [weak emitter] bounds in
            emitter?.place(frame: bounds, screenOrigin: .zero, edge: max(4, room * 0.5))
        }
        nsView.needsLayout = true
    }

    final class LayoutView: NSView {
        var onLayout: ((CGRect) -> Void)?
        override func layout() {
            super.layout()
            onLayout?(bounds)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private extension Color.Resolved {
    var rgba: RGBAColor {
        RGBAColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity))
    }
}
