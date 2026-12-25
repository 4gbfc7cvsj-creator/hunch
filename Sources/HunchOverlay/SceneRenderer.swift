import CoreGraphics
import CoreText
import Foundation
import HunchCore

/// Draws a scene (`EffectScene`): one event that crosses the whole line and leaves the words behind it.
/// The overlay and the Settings preview both draw with this.
public struct SceneRenderer {
    public struct Look {
        /// The effect's own color, at full strength.
        public var effect: RGBAColor
        /// What the letters settle in, with its strength.
        public var rest: RGBAColor
        public var onLight: Bool
        /// Neon keeps a small halo on dark fields once settled.
        public var keepsHalo: Bool
        /// Text-size scale for distances (1 at 13 pt).
        public var unit: Double
        /// Shadow blur units per point: 1 in a view, the pixel scale in a bitmap.
        public var shadowScale: Double

        public init(effect: RGBAColor, rest: RGBAColor, onLight: Bool, keepsHalo: Bool, unit: Double, shadowScale: Double = 1) {
            self.effect = effect
            self.rest = rest
            self.onLight = onLight
            self.keepsHalo = keepsHalo
            self.unit = unit
            self.shadowScale = shadowScale
        }
    }

    /// Whether the settled text still needs this renderer.
    public static func staysLit(_ r: PopInRecipe, _ look: Look) -> Bool {
        r.scene == .neon && look.keepsHalo && !look.onLight && r.sceneGlow > 0
    }

    /// Draws the timeline's text `elapsed` seconds in, its baseline starting at `origin` (y up).
    public static func draw(_ timeline: SceneTimeline, recipe r: PopInRecipe, elapsed: TimeInterval, look: Look,
                            font: CTFont, kern: CGFloat = 0, origin: CGPoint, in g: CGContext) {
        let letters = timeline.full, whole = String(letters)
        guard !letters.isEmpty else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: whole, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTKernAttributeName as String): kern]))
        var edges: [Double] = [0]
        var index = 0
        for ch in letters {
            index += ch.utf16.count
            edges.append(Double(CTLineGetOffsetForStringIndex(line, index, nil)))
        }
        let lead = min(timeline.lead.count, letters.count)
        g.saveGState()
        g.textMatrix = .identity
        g.translateBy(x: origin.x - edges[lead], y: origin.y)
        g.scaleBy(x: 1, y: -1)
        if lead > 0 {
            // What was typed through is the app's own text now.
            let far = 10_000.0
            g.clip(to: CGRect(x: edges[lead] - 1, y: -far, width: 2 * far, height: 2 * far))
        }
        let size = Double(CTFontGetSize(font))
        for run in timeline.runs {
            let last = min(letters.count, run.first + run.count)
            guard run.first < last, elapsed >= run.begin else { continue }
            let pen = Pen(g: g, letters: letters, first: run.first, last: last, visible: lead, edges: edges, font: font, fs: size,
                          u: look.unit, dark: !look.onLight, C: Ink(look.effect), rest: Ink(look.rest),
                          glow: max(0, r.sceneGlow / 100), amount: max(0, r.sceneParticles / 100),
                          shadowScale: look.shadowScale, words: SceneTimeline.words(run, in: letters))
            let ms = SceneTiming.ms(elapsed - run.begin, r)
            switch r.scene {
            case .rain: pen.rain(ms)
            case .neon: pen.neon(ms, halo: look.keepsHalo)
            case .comet: pen.comet(ms)
            case .burn: pen.burn(ms)
            case .swell: pen.swell(ms)
            case .vine: pen.vine(ms)
            case .leaves: pen.leaves(ms)
            case .snow: pen.snow(ms)
            case .ghosts: pen.ghosts(ms)
            }
        }
        g.restoreGState()
    }
}

/// An sRGB color (0...1) that blends with its strength.
private struct Ink {
    var r, g, b: Double
    var a = 1.0
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r / 255; self.g = g / 255; self.b = b / 255; self.a = a }
    init(_ c: RGBAColor) { r = Double(c.red); g = Double(c.green); b = Double(c.blue); a = Double(c.alpha) }
    static let white = Ink(255, 255, 255)

    func mix(_ o: Ink, _ k: Double) -> Ink {
        let k = clamp(k)
        var m = self
        m.r += (o.r - r) * k; m.g += (o.g - g) * k; m.b += (o.b - b) * k; m.a += (o.a - a) * k
        return m
    }

    func cg(_ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: clamp(r), green: clamp(g), blue: clamp(b), alpha: clamp(a * alpha))
    }
}

private func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
private func smooth(_ x: Double) -> Double { let x = clamp(x); return x * x * (3 - 2 * x) }
/// The same scatter every time, so a redraw doesn't jump.
private func rnd(_ n: Int) -> Double { let x = sin(Double(n) * 127.1 + 11.7) * 43758.5453; return x - floor(x) }
private func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }

private func ramp(_ stops: [(Double, Ink)], _ x: Double) -> Ink {
    for i in stops.indices.dropFirst() where x < stops[i].0 {
        return stops[i - 1].1.mix(stops[i].1, (x - stops[i - 1].0) / (stops[i].0 - stops[i - 1].0))
    }
    return stops[stops.count - 1].1
}

/// One run of letters being drawn, x from the line's start and y down from the baseline. Distances in
/// `u` are points at 13 pt text.
private struct Pen {
    let g: CGContext
    let letters: [Character]
    let first, last: Int
    /// Letters before this one were typed through.
    let visible: Int
    let edges: [Double]
    let font: CTFont
    let fs, u: Double
    let dark: Bool
    let C, rest: Ink
    let glow, amount, shadowScale: Double
    let words: [Range<Int>]

    var n: Int { last - first }
    var x0: Double { edges[first] }
    var W: Double { edges[last] - edges[first] }
    func cx(_ i: Int) -> Double { (edges[i] + edges[i + 1]) / 2 }
    /// The letters to draw, spaces left out.
    var shown: [Int] { (max(first, visible)..<max(last, visible)).filter { $0 < last && !letters[$0].isWhitespace } }
    func count(_ n: Int) -> Int { Int((Double(n) * amount).rounded()) }

    // MARK: Pieces

    /// `turn` (clockwise) and the scale hinge on the letter's middle, `hinge` text sizes off the baseline.
    func glyph(_ ch: Character, _ i: Int, _ c: Ink, a: Double = 1, dx: Double = 0, dy: Double = 0, sx: Double = 1, sy: Double = 1,
               turn: Double = 0, hinge: Double = -0.35, blur: Double = 0, halo: Ink? = nil, twice: Bool = false, centered: Bool = false) {
        guard a > 0.004 else { return }
        g.saveGState()
        g.translateBy(x: cx(i) + dx, y: dy)
        // Not for a hair of a turn, which would only make the resting text a little softer.
        let turn = abs(turn) < 0.0005 ? 0 : turn
        if sx != 1 || sy != 1 || turn != 0 {
            g.translateBy(x: 0, y: fs * hinge)
            g.rotate(by: turn)
            g.scaleBy(x: sx, y: sy)
            g.translateBy(x: 0, y: -fs * hinge)
        }
        g.scaleBy(x: 1, y: -1)
        if blur > 0.1 {
            g.setShadow(offset: .zero, blur: blur * shadowScale, color: (halo ?? c).cg())
        }
        g.setFillColor(c.cg(a))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
        // A letter starts where it does in the whole line (kerning included), so nothing shifts once the
        // plain text takes over.
        let x = centered ? -CTLineGetTypographicBounds(line, nil, nil, nil) / 2 : edges[i] - cx(i)
        for _ in 0..<(twice && blur > 0.1 ? 2 : 1) {
            g.textPosition = CGPoint(x: x, y: 0)
            CTLineDraw(line, g)
        }
        g.restoreGState()
    }

    func orb(_ x: Double, _ y: Double, _ radius: Double, _ c: Ink, _ a: Double) {
        guard a > 0.004, radius > 0,
              let fall = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                    colors: [c.cg(a), c.cg(a * 0.45), c.cg(0)] as CFArray, locations: [0, 0.4, 1]) else { return }
        let at = CGPoint(x: x, y: y)
        g.drawRadialGradient(fall, startCenter: at, startRadius: 0, endCenter: at, endRadius: radius, options: [])
    }

    func dot(_ x: Double, _ y: Double, _ radius: Double, _ c: Ink, _ a: Double) {
        g.setFillColor(c.cg(a))
        g.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
    }

    /// A four-pointed star.
    func star(_ x: Double, _ y: Double, _ s: Double, _ c: Ink, _ a: Double, turn: Double = 0) {
        guard a > 0.004, s > 0 else { return }
        let p = CGMutablePath()
        for i in 0...4 {
            let t = turn + Double(i) * .pi / 2
            let tip = CGPoint(x: x + cos(t) * s, y: y + sin(t) * s)
            if i == 0 { p.move(to: tip) } else { p.addQuadCurve(to: tip, control: CGPoint(x: x, y: y)) }
        }
        g.addPath(p)
        g.setFillColor(c.cg(a))
        g.fillPath()
    }

    /// One of the particle shapes, `flip` its width while it tumbles.
    func shape(_ kind: ParticleShape, _ x: Double, _ y: Double, _ size: Double, _ c: Ink, _ a: Double, turn: Double = 0,
               flip: Double = 1, blur: Double = 0, vein: Ink? = nil) {
        guard a > 0.004, size > 0 else { return }
        g.saveGState()
        g.translateBy(x: x, y: y)
        g.rotate(by: turn)
        g.scaleBy(x: flip, y: -1)
        if blur > 0.1 { g.setShadow(offset: .zero, blur: blur * shadowScale, color: c.cg()) }
        g.setFillColor(c.cg(a))
        g.addPath(ParticleEmitter.path(kind, size: size))
        g.fillPath(using: .evenOdd)
        if let vein {
            g.setStrokeColor(vein.cg(a * 0.55))
            g.setLineWidth(0.5 * u)
            g.move(to: CGPoint(x: 0, y: -size * 0.42))
            g.addLine(to: CGPoint(x: 0, y: size * 0.36))
            g.strokePath()
        }
        g.restoreGState()
    }

    /// How much of a full-length line this run is: shorter ones play quicker, with fewer particles.
    var share: Double { SceneTiming.share(n) }

    // MARK: Matrix

    private static let kana: [Character] = Array("アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワン0123456789")
    private func code(_ seed: Int) -> Character { Self.kana[Int(rnd(seed) * Double(Self.kana.count)) % Self.kana.count] }

    /// Code falls down a column onto each letter; its bright head lands and turns into the letter.
    func rain(_ ms: Double) {
        let hot = dark ? Ink(225, 255, 235) : Ink(0, 70, 25)
        let row = fs * 0.86, fall = SceneTiming.rainFall, rows = 3, step = SceneTiming.rainStep(n)
        for i in shown {
            let start = Double(i - first) * step + rnd(i + 5) * 130
            // k rows above the line; -1 runs on past it.
            for k in (rnd(i + 40) > 0.55 ? -1 : 0)..<rows where k != 0 && !(k > 1 && i % 2 == 1) && amount > 0 {
                let t = ms - (start + fall * Double(rows - k) / Double(rows))
                guard t >= 0 else { continue }
                let fresh = t < 45
                let a = fresh ? 1 : 0.75 * (1 - smooth((t - 45) / (k < 0 ? 230 : 330)))
                guard a > 0.004 else { continue }
                glyph(code(i * 9 + k * 4 + Int(ms / 70)), i, fresh ? hot : C,
                      a: a * clamp(1.15 - Double(abs(k)) * 0.22) * min(1, amount), dy: -Double(k) * row, sx: 0.74, sy: 0.8,
                      blur: fresh ? 5 * u * glow : 0, halo: C, centered: true)
            }
            let t = ms - start - fall
            guard t >= 0 else { continue }
            let heat = 1 - smooth((t - 60) / 420), coded = t < 110
            glyph(coded ? code(i * 3 + Int(ms / 35)) : letters[i], i, rest.mix(hot, heat), sx: coded ? 0.74 : 1,
                  blur: 9 * u * heat * glow, halo: C, twice: heat > 0.4, centered: coded)
        }
    }

    // MARK: Neon

    /// Unlit tubes; then each word strikes on white-hot, one letter catching late with a few sparks.
    func neon(_ ms: Double, halo keepsHalo: Bool) {
        let step = SceneTiming.wordStep(words.count), lastStart = 110 + step * Double(max(1, words.count) - 1)
        let tubes = 0.55 * smooth(ms / 90) * (1 - smooth((ms - lastStart - 210) / 400))
        if tubes > 0.004 {
            g.saveGState()
            g.setTextDrawingMode(.stroke)
            g.setLineWidth(0.55 * u)
            g.setStrokeColor((dark ? Ink(120, 82, 112) : Ink(190, 150, 182)).cg(tubes))
            for i in shown { tube(i) }
            g.restoreGState()
        }
        // The middle letter of the last word, when there are words before it.
        let faulty = words.count > 1 ? words.last.flatMap { $0.count > 2 ? $0.lowerBound + $0.count / 2 : nil } : nil
        let core = dark ? Ink(255, 235, 252) : C
        for (w, word) in words.enumerated() {
            for i in word where i >= visible {
                let t = ms - 110 - Double(w) * step
                var on = strike(t), since = t - 215
                if i == faulty, t >= 0 {
                    let b = t - 70
                    on = b < 0 ? (rnd(Int(ms / 38) + 3) > 0.62 ? 0.55 : 0.06) : b < 60 ? 1 : b < 130 ? 0.1 : 1
                    since = b - 130
                }
                guard on > 0 else { continue }
                let surge = since > 0 ? 1 - smooth(since / 420) : on
                if dark {
                    // Dictated and drafted text ends as the app's own, so there the halo dies with the surge.
                    let lasting = keepsHalo ? 1 : surge
                    glyph(letters[i], i, C, a: on * (0.35 * lasting + 0.5 * surge), blur: (9 + 9 * surge) * u * glow, twice: true)
                    glyph(letters[i], i, C, a: on * lasting, blur: 3.2 * u * glow)
                    let settled = keepsHalo ? rest.mix(Ink(255, 255, 255, rest.a), 0.42) : rest
                    glyph(letters[i], i, settled.mix(core, surge), a: on)
                } else {
                    glyph(letters[i], i, C, a: on * surge * 0.85, blur: (4 + 7 * surge) * u * glow, halo: Ink(255, 80, 215))
                    glyph(letters[i], i, rest.mix(Ink(255, 60, 205), surge * 0.7), a: on)
                }
            }
        }
        guard let faulty, faulty >= visible else { return }
        let t = (ms - lastStart - 200) / 1000
        guard t > 0, t < 0.45 else { return }
        g.setLineWidth(0.9 * u)
        g.setStrokeColor((dark ? Ink.white : C).cg(1 - t / 0.45))
        for k in 0..<count(9) {
            let a = -Double.pi * rnd(k + 3), v = (38 + 60 * rnd(k + 9)) * u
            let x = cx(faulty) + cos(a) * v * t, y = -fs * 0.4 + sin(a) * v * t + 170 * u * t * t
            g.move(to: CGPoint(x: x, y: y))
            g.addLine(to: CGPoint(x: x - cos(a) * 3.2 * u, y: y - (sin(a) * 3.2 + t * 9) * u))
        }
        g.strokePath()
    }

    /// Flash, dark, flash, dark, then on for good.
    private func strike(_ t: Double) -> Double {
        t < 0 ? 0 : t < 45 ? 0.9 : t < 100 ? 0 : t < 135 ? 0.6 : t < 215 ? 0.08 : 1
    }

    private func tube(_ i: Int) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(letters[i]), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
        g.saveGState()
        g.translateBy(x: edges[i], y: 0)
        g.scaleBy(x: 1, y: -1)
        g.textPosition = .zero
        CTLineDraw(line, g)
        g.restoreGState()
    }

    // MARK: Stardust

    /// A comet arcs along the line, lighting each letter as it passes and shedding dust that twinkles.
    func comet(_ ms: Double) {
        let run = SceneTiming(.comet, letters: n, words: 1).sweep
        func at(_ t: Double) -> (Double, Double) {
            let p = clamp(t / run), k = 0.3 * p + 0.7 * smooth(p)
            return (x0 - 8 * u + (W + 26 * u) * k, -fs * 0.42 - sin(k * .pi) * fs * 0.55 + fs * 0.25 * (1 - k))
        }
        let gold = dark ? Ink.white : Ink(225, 150, 0), pale = dark ? Ink(255, 250, 225) : Ink(235, 170, 20)
        let (hx, hy) = at(ms)
        for i in shown {
            let d = (hx - cx(i)) / u
            guard d >= 0 else { continue }
            let heat = (1 - smooth(d / 95)) * (ms > run ? 1 - smooth((ms - run) / 350) : 1)
            glyph(letters[i], i, rest.mix(gold, heat), a: smooth(d / 9), dy: -2.2 * u * heat * smooth(d / 9),
                  blur: 9 * u * heat * glow, halo: Ink(255, 196, 60), twice: heat > 0.5)
        }
        let head = 1 - smooth((ms - run) / 160)
        if head > 0 {
            for k in stride(from: 26, through: 0, by: -1) where ms >= Double(k) * 7 {
                let (x, y) = at(ms - Double(k) * 7), f = 1 - Double(k) / 27
                orb(x, y, f * 6.5 * u, dark ? Ink(255, 205, 90) : Ink(245, 170, 20), 0.34 * head * f * min(1.5, glow))
            }
            orb(hx, hy, 14 * u, Ink(255, 214, 110), 0.75 * head * min(1.3, glow))
            orb(hx, hy, 4.5 * u, dark ? .white : Ink(255, 190, 40), head)
            star(hx, hy, 9 * u, dark ? .white : Ink(230, 150, 0), 0.95 * head, turn: ms * 0.004)
        }
        let dust = count(max(8, Int(34 * SceneTiming.share(n))))
        for k in 0..<dust {
            let b = Double(k) * run / Double(dust), t = (ms - b) / 1000, life = 0.45 + 0.5 * rnd(k + 3)
            guard t >= 0, t <= life else { continue }
            let (px, py) = at(b), shine = abs(sin(t * 9 + Double(k)))
            star(px + (rnd(k + 11) - 0.65) * 26 * u * t, py + (rnd(k + 21) - 0.5) * 7 * u + (4 + 17 * rnd(k + 31)) * u * t,
                 (1 + 2.6 * rnd(k + 41)) * u * (0.45 + 0.55 * shine), pale, (1 - t / life) * (0.35 + 0.65 * shine))
        }
        guard amount > 0 else { return }
        for (part, late) in [(0.08, 0.0), (0.42, 90), (0.76, 170), (0.99, 240)] {
            let t = (ms - run - late) / 330, i = first + Int(part * Double(n))
            guard t > 0, t < 1, i >= visible, i < last else { continue }
            star(cx(i) + 3 * u, -fs * 0.68, 6 * u * sin(t * .pi), gold, 1, turn: t * 0.8)
        }
    }

    // MARK: Ember

    /// A ragged burning edge crosses the line; letters cool behind it from white-hot through red.
    func burn(_ ms: Double) {
        let run = SceneTiming(.burn, letters: n, words: 1).sweep
        let p = clamp(ms / run), front = x0 - 6 * u + (W + 14 * u) * (0.6 * p + 0.4 * smooth(p)), cool = max(0, ms - run) * 0.2
        let heat: [(Double, Ink)] = dark
            ? [(0, Ink(255, 252, 225)), (14, Ink(255, 225, 110)), (38, Ink(255, 140, 30)), (80, Ink(225, 60, 15)), (150, rest)]
            : [(0, Ink(255, 190, 0)), (14, Ink(255, 150, 0)), (38, Ink(240, 95, 0)), (80, Ink(170, 30, 0)), (150, rest)]
        // Small flames where it's hot.
        for i in shown where amount > 0 {
            let d = (front - cx(i)) / u + cool
            guard d >= -1, d <= 62 else { continue }
            let h = 1 - d / 62
            for k in 0..<3 {
                let c = (ms / 260 + rnd(i * 5 + k)).truncatingRemainder(dividingBy: 1)
                orb(cx(i) + (rnd(i + k * 9) - 0.5) * 7 * u + sin(ms * 0.018 + Double(i + k)) * 1.6 * u * c,
                    -fs * (0.2 + c * 1.5 * h), (8.6 - 5 * c) * u * (0.5 + 0.5 * h),
                    c < 0.4 ? (dark ? Ink(255, 190, 60) : Ink(255, 165, 20)) : Ink(255, 85, 15),
                    (dark ? 0.8 : 0.5) * h * (1 - c) * min(1, glow))
            }
        }
        g.saveGState()
        if ms < run + 80 {
            let edge = CGMutablePath()
            let top = -fs * 1.6 - 20 * u, bottom = fs * 0.7 + 20 * u
            edge.move(to: CGPoint(x: x0 - 40 * u, y: top))
            for j in 0...9 {
                let ragged = (rnd(j * 3 + Int(ms / 42)) - 0.5) * 7 * u
                let y = j == 0 ? top : j == 9 ? bottom : -fs * 1.6 + fs * 2.3 * Double(j) / 9
                // Past the last letter once it has crossed, so nothing is left cut.
                edge.addLine(to: CGPoint(x: front + ragged + (ms > run ? 20 * u : 0), y: y))
            }
            edge.addLine(to: CGPoint(x: x0 - 40 * u, y: bottom))
            edge.closeSubpath()
            g.addPath(edge)
            g.clip()
        }
        for i in shown {
            let d = max(0, (front - cx(i)) / u) + cool, hot = 1 - smooth(d / 75)
            glyph(letters[i], i, ramp(heat, d), blur: 8 * u * hot * glow, halo: Ink(255, 110, 20), twice: hot > 0.55)
        }
        g.restoreGState()
        let sparks = count(max(8, Int(30 * SceneTiming.share(n))))
        for k in 0..<sparks {
            let b = 30 + Double(k) * run / Double(max(1, sparks - 2)), t = (ms - b) / 1000, life = 0.4 + 0.5 * rnd(k + 3)
            guard t >= 0, t <= life else { continue }
            let q = min(1, b / run), bx = x0 + W * (0.6 * q + 0.4 * smooth(q)), f = t / life
            let x = bx + (8 + 22 * rnd(k + 5)) * u * t + sin(t * 11 + Double(k) * 2) * 2.6 * u
            let y = -fs * 0.6 - (26 + 34 * rnd(k + 6)) * u * t, size = (0.55 + 0.85 * rnd(k + 7)) * u
            orb(x, y, size * 3.4, Ink(255, 120, 30), 0.4 * (1 - f))
            dot(x, y, size, ramp([(0, dark ? Ink(255, 240, 170) : Ink(255, 150, 0)), (0.5, Ink(255, 130, 30)),
                                  (1, Ink(200, 40, 10))], f), 1 - f * f)
        }
    }
    // MARK: Ocean

    /// A low swell carries the letters in; then the water lies calm and slowly ebbs, a few bubbles rising.
    func swell(_ ms: Double) {
        let run = SceneTiming.swellRun * share, bottom = fs * 0.42
        let front = x0 - 22 * u + (W + 120 * u) * (0.35 * clamp(ms / run) + 0.65 * smooth(ms / run))
        let ebb = 1 - smooth((ms - run + 80) / 1500)
        func height(_ x: Double) -> Double {
            let d = (front - x) / u, ends = smooth((x - x0 + 3 * u) / (26 * u)) * (1 - smooth((x - x0 - W + 4 * u) / (30 * u)))
            return ends * ebb * smooth((d + 16) / 44)
                * (fs * 0.62 + fs * 0.34 * exp(-pow((d - 34) / 38, 2)) + sin(x / u * 0.075 - ms * 0.0032) * 1.3 * u)
        }
        if ebb > 0 {
            let from = x0 - 3 * u, to = x0 + W + 28 * u
            let top = stride(from: from, through: to, by: max(1, 1.5 * u)).map { CGPoint(x: $0, y: bottom - height($0)) }
            g.saveGState()
            g.move(to: CGPoint(x: from, y: bottom))
            for p in top { g.addLine(to: p) }
            g.addLine(to: CGPoint(x: to, y: bottom))
            g.closePath()
            g.clip()
            let water = dark ? [Ink(100, 195, 245).cg(0.5 * ebb), Ink(16, 74, 150).cg(0.35 * ebb)]
                : [Ink(80, 175, 235).cg(0.5 * ebb), Ink(170, 222, 250).cg(0.35 * ebb)]
            if let fill = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: water as CFArray, locations: [0, 1]) {
                g.drawLinearGradient(fill, start: CGPoint(x: 0, y: bottom - fs), end: CGPoint(x: 0, y: bottom),
                                     options: [.drawsBeforeStartLocation])
            }
            g.restoreGState()
            g.setStrokeColor((dark ? Ink(205, 238, 255) : Ink(60, 150, 215)).cg(0.55 * ebb))
            g.setLineWidth(0.8 * u)
            let surface = top.filter { Double($0.x) <= front + 8 * u }
            if surface.count > 1 {
                g.addLines(between: surface)
                g.strokePath()
            }
        }
        for i in shown {
            let d = (front - cx(i)) / u
            guard d >= -2 else { continue }
            let place = Double(i - first) * 0.32
            glyph(letters[i], i, rest.mix(dark ? Ink(205, 238, 255) : Ink(0, 70, 140), (1 - smooth(d / 110)) * 0.8 * (ebb < 1 ? ebb : 1)),
                  a: smooth((d + 2) / 14), dy: -height(cx(i)) * 0.16 + sin(ms * 0.0042 - place) * 0.9 * u * ebb * clamp(d / 40),
                  turn: sin(ms * 0.0036 - place) * 0.035 * ebb)
        }
        let bubbles = count(max(3, Int(8 * share)))
        for k in 0..<bubbles {
            let t = (ms - 250 - Double(k) * 1050 * share / Double(bubbles) - rnd(k + 5) * 250) / 1000
            guard t >= 0, t <= 2.4 else { continue }
            shape(.bubble, x0 + W * (Double(k) + 0.2 + 0.6 * rnd(k + 2)) / Double(bubbles) + sin(t * 2.4 + Double(k)) * 2.2 * u,
                  -fs * 0.1 - (4 * t + 4 * t * t) * u, (3.4 + 2.6 * rnd(k + 8)) * u, dark ? Ink(190, 232, 255) : Ink(60, 150, 215),
                  0.75 * min(1, t / 0.3) * (1 - smooth((t - 1.5) / 0.9)))
        }
    }

    // MARK: Wisteria

    /// A vine grows along the top of the line and the letters open from it; then the petals let go one at
    /// a time and fall slowly.
    func vine(_ ms: Double) {
        let run = SceneTiming.vineRun * share, gone = 1 - smooth((ms - run - 780) / 1100)
        func height(_ x: Double) -> Double { -fs * 1.02 + sin((x - x0) / u * 0.05) * 1.5 * u }
        func reach(_ x: Double) -> Double { run * (1 - pow(1 - clamp((x - x0) / max(1, W)), 1.0 / 3)) }
        func breeze(_ x: Double) -> Double {
            sin(ms * 0.0021 - (x - x0) / max(1, W) * 1.6) * 0.045 * smooth((ms - run + 20) / 500) * (1 - smooth((ms - run - 980) / 900))
        }
        if gone > 0 {
            let from = x0 - 4 * u, tip = from + (W + 8 * u) * easeOut(ms / run)
            let stem = stride(from: from, through: tip, by: max(1, 1.5 * u)).map { CGPoint(x: $0, y: height($0)) }
            if stem.count > 1 {
                g.saveGState()
                g.setLineCap(.round)
                g.setLineWidth(1.05 * u)
                g.setStrokeColor((dark ? Ink(134, 150, 112) : Ink(96, 116, 72)).cg(gone))
                g.addLines(between: stem)
                g.strokePath()
                g.restoreGState()
            }
            let buds = max(3, Int(9 * share))
            for k in 0..<buds {
                let x = x0 + W * (Double(k) + 0.4) / Double(buds), t = ms - reach(x) - 40
                guard t > 0 else { continue }
                let size = easeOut(t / 420) * 5 * u
                g.saveGState()
                g.translateBy(x: x, y: height(x))
                g.rotate(by: (k % 2 == 1 ? 0.7 : -0.7) - 0.5)
                g.setFillColor((dark ? Ink(122, 148, 98) : Ink(110, 140, 80)).cg(gone))
                g.fillEllipse(in: CGRect(x: 0, y: -size * 0.28, width: size * 1.4, height: size * 0.56))
                g.restoreGState()
            }
        }
        for i in shown {
            let t = ms - reach(cx(i))
            guard t >= 0 else { continue }
            let p = t / 430, open = easeOut(p)
            glyph(letters[i], i, (dark ? Ink(240, 228, 255) : Ink(176, 128, 240)).mix(rest, smooth(p * 1.1 - 0.1)), a: smooth(p / 0.25),
                  sx: 0.75 + 0.25 * open, sy: 0.3 + 0.7 * open, turn: sin(p * 4) * exp(-p * 1.7) * 0.14 - breeze(cx(i)), hinge: -0.98)
        }
        let petals = count(max(5, Int(18 * share)))
        for k in 0..<petals {
            // They don't let go in order.
            let order = petals % 7 == 0 ? k : k * 7 % petals
            let x1 = x0 + W * (Double(k) + 0.5) / Double(petals), t = ms - reach(x1) - 60
            guard t >= 0 else { continue }
            let f = max(0, ms - run - 230 - Double(order) * 85) / 1000
            guard f <= 2.3 else { continue }
            let x = x1 + (5 + 5 * rnd(k + 9)) * u * f + sin(f * 2.3 + Double(k)) * 3 * u * clamp(f * 1.5)
            let y = height(x1) + 1.5 * u + (6 + 4 * rnd(k + 5)) * u * f + 2.4 * u * f * f
            let light = dark ? Ink(238, 224, 255) : Ink(186, 146, 242), deep = dark ? Ink(158, 112, 232) : Ink(122, 69, 201)
            shape(k % 3 == 0 ? .blossom : .petal, x, y, (4.2 + 2.6 * rnd(k + 7)) * u * easeOut(t / 450), light.mix(deep, rnd(k + 1)),
                  1 - smooth((f - 1.2) / 1.1), turn: Double(k) * 2 + f * 0.8 * (k % 2 == 1 ? 1 : -1))
        }
    }

    // MARK: Autumn

    /// The line starts under a heap of leaves; a breeze from the left lifts them off and carries them away.
    func leaves(_ ms: Double) {
        let run = SceneTiming.windRun * share
        func wind(_ x: Double) -> Double { SceneTiming.windStart + run * clamp((x - x0) / max(1, W)) }
        let deep = rest.mix(dark ? Ink(120, 60, 20) : Ink(90, 40, 0), 0.35)
        for i in shown {
            let t = ms - wind(cx(i)) - 70
            guard t > 0 else { continue }
            let p = smooth(t / 420)
            glyph(letters[i], i, deep.mix(rest, p), a: p, dx: -1.5 * u * (1 - easeOut(t / 420)),
                  turn: sin(t * 0.011) * 0.05 * (1 - smooth(t / 700)))
        }
        let colors = dark ? [Ink(214, 74, 40), Ink(232, 128, 38), Ink(238, 178, 62), Ink(176, 52, 40), Ink(196, 104, 44)]
            : [Ink(205, 62, 28), Ink(226, 122, 20), Ink(222, 162, 30), Ink(164, 38, 32), Ink(184, 92, 30)]
        let heap = max(1, Int((W / (fs * 0.24)).rounded()))
        for k in 0..<heap where rnd(k + 23) < amount {
            // Not left to right, so neighbors overlap both ways.
            let j = heap % 7 == 0 ? k : k * 7 % heap
            let hx = x0 + W * (Double(j) + 0.5) / Double(heap) + (rnd(j + 3) - 0.5) * fs * 0.25
            let hy = -fs * (0.62 - 0.32 * Double(j % 3)) + (rnd(j + 5) - 0.5) * fs * 0.16
            let landed = smooth((ms - rnd(j + 1) * 110) / 170), off = (ms - wind(hx) - rnd(j + 11) * 170) / 1000
            let life = 1.25 + 0.55 * rnd(j + 13)
            guard landed > 0, off < life else { continue }
            let b = max(0, off), lift = (10 + 14 * rnd(j + 15)) * u, way = (16 + 16 * rnd(j + 17)) * u
            let x = hx + way * b * (1.7 * b + 0.5)
            let y = hy - (1 - landed) * 4 * u - lift * b * (1.5 - 0.55 * b) + sin(b * 3.4 + Double(j)) * 2.6 * u * clamp(b * 2)
            let rustle = sin(ms * 0.03 + Double(j)) * 0.07 * smooth((off + 0.22) / 0.22)
            let c = colors[Int(rnd(j + 21) * 5) % 5]
            // Out before it reaches the edge of the room around the line.
            let edge = 1 - smooth((x - x0 - W - 30 * u) / (24 * u))
            shape(.leaf, x, y, fs * (0.8 + 0.32 * rnd(j + 7)), c, landed * (1 - smooth((b - life * 0.45) / (life * 0.55))) * edge,
                  turn: rnd(j + 9) * 2 * .pi + (off < 0 ? rustle : (rnd(j + 19) - 0.3) * 2.6 * b),
                  flip: off < 0 ? 1 : 0.72 + 0.28 * cos(b * 2.6), vein: c.mix(Ink(60, 20, 10), 0.55))
        }
    }

    // MARK: Winter

    /// Every letter falls like a snowflake, swaying on its own path, with quiet snow behind.
    func snow(_ ms: Double) {
        let flakes = count(max(5, Int(14 * share)))
        for k in 0..<flakes {
            let t = (ms - Double(k) * 1680 * share / Double(flakes)) / 1000
            guard t >= 0, t <= 2.8 else { continue }
            let near = rnd(k + 4), slot = flakes % 5 == 0 ? k * 3 % flakes : k * 5 % flakes
            let x = x0 + W * (Double(slot) + rnd(k + 2)) / Double(flakes) + sin(t * 1.5 + Double(k)) * 4 * u
            let y = -fs * 1.75 + (7 + 6 * near) * u * t, a = (0.4 + 0.4 * near) * smooth(t / 0.5) * (1 - smooth((t - 1.7) / 1.1))
            if k % 3 == 0 {
                shape(.snowflake, x, y, (5 + 2 * near) * u, dark ? Ink(215, 247, 255) : Ink(70, 170, 205), a, turn: Double(k) + t * 0.35)
            } else {
                orb(x, y, (1.3 + 1.6 * near) * u, dark ? .white : Ink(95, 185, 215), a)
            }
        }
        let ice = dark ? Ink(245, 253, 255) : Ink(84, 176, 210), step = SceneTiming.snowStep(n)
        for i in shown {
            let t = ms - Double(i - first) * step - rnd(i + 5) * SceneTiming.snowScatter * share, fall = 780 + 140 * rnd(i + 7)
            guard t > 0 else { continue }
            let p = clamp(t / fall), left = pow(1 - p, 1.35), side = rnd(i + 9) > 0.5 ? 1.0 : -1, phase = rnd(i + 11) * 2
            glyph(letters[i], i, ice.mix(rest, smooth((t - fall) / 700)), a: smooth(p / 0.3),
                  dx: sin(p * 5.2 + phase) * side * 7 * u * left, dy: -fs * (1.2 + 0.65 * rnd(i + 13)) * left,
                  sx: 0.82 + 0.18 * smooth(p), sy: 0.82 + 0.18 * smooth(p), turn: sin(p * 4.4 + phase) * side * 0.42 * left,
                  blur: 3.5 * u * (1 - smooth((t - fall * 0.8) / 700)) * glow, halo: dark ? Ink(170, 238, 255) : Ink(150, 215, 240))
        }
    }

    // MARK: Spooky

    /// Letters ripple into place from pale green, while a few ghosts rise slowly behind them in the mist.
    func ghosts(_ ms: Double) {
        let puffs = count(max(2, Int(6 * share)))
        for k in 0..<puffs {
            let t = (ms - 200 - Double(k) * 1380 * share / Double(puffs)) / 1000
            guard t >= 0, t <= 2.6 else { continue }
            let slot = puffs % 5 == 0 ? k : k * 5 % puffs
            orb(x0 + W * (Double(slot) + 0.5) / Double(puffs) + sin(t + Double(k)) * 3 * u, -fs * 0.35 - (2 * t + 1.6 * t * t) * u,
                (8 + 4 * t) * u, dark ? Ink(150, 136, 255) : Ink(150, 135, 230), 0.2 * smooth(t / 0.6) * (1 - smooth((t - 1.2) / 1.4)))
        }
        let company: [(at: Double, late: Double, size: Double)] = [(0.2, 260, 12), (0.83, 620, 14), (0.52, 1050, 10)]
        for (k, ghost) in company.prefix(count(share > 0.85 ? 3 : share > 0.5 ? 2 : 1)).enumerated() {
            let t = (ms - ghost.late) / 1000
            guard t >= 0, t <= 2.8 else { continue }
            let c = dark ? Ink(244, 241, 255) : Ink(122, 106, 208)
            shape(.wisp, x0 + W * ghost.at + sin(t * 1.7 + Double(k) * 2) * 2.6 * u, -fs * 0.75 - (2.5 * t + 2.2 * t * t) * u,
                  ghost.size * u, c, 0.85 * smooth(t / 0.6) * (1 - smooth((t - 1.5) / 1.3)), turn: 0.16 * sin(t * 1.9 + Double(k)),
                  blur: ghost.size * 0.3 * u)
        }
        let flash = dark ? Ink(148, 222, 152) : Ink(62, 150, 78), step = SceneTiming.rippleStep(n), bands = 14
        for i in shown {
            let t = ms - Double(i - first) * step
            guard t > 0 else { continue }
            let p = min(1, t / 800), warp = 2 * pow(1 - p, 1.5) * u, phase = rnd(i + 11) * 2 * .pi + 5 * .pi * p
            let halo = p >= 1 ? 0 : p < 0.12 ? smooth(p / 0.12) : 1 - smooth((p - 0.12) / 0.88)
            let c = flash.mix(rest, smooth(t / 900)), a = smooth(p / 0.25)
            func letter(_ dx: Double) {
                if halo > 0.01, glow > 0 {
                    glyph(letters[i], i, Ink(122, 107, 255), a: a * halo, dx: dx, blur: 5 * u * halo * glow, twice: true)
                }
                glyph(letters[i], i, c, a: a, dx: dx)
            }
            guard warp > 0.05 else { letter(0); continue }
            let top = -fs * 1.05, band = fs * 1.5 / Double(bands)
            for j in 0..<bands {
                g.saveGState()
                g.clip(to: CGRect(x: cx(i) - 3 * fs, y: top + Double(j) * band, width: 6 * fs, height: band + 0.3))
                letter(warp * sin(phase + 3 * .pi * (1 - (Double(j) + 0.5) / Double(bands))))
                g.restoreGState()
            }
        }
    }
}
