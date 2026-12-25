import AppKit
import HunchCore
import QuartzCore

/// Draws `ProcessingSweep` on a view: a mask over its layer that dims the text and lets a soft band of
/// full brightness move through it line by line. All of it is Core Animation, one linear move per line,
/// all with the same duration and the same begin time, so the window server plays it on one clock:
/// it stays smooth while the main thread is busy, and never restarts per line or per piece (Write for
/// me's effects played in chunks because they were started a piece at a time from a 0.1 s timer).
@MainActor
enum SweepMask {
    /// Masks `view` (layer-backed, not flipped) with the sweep over `lines`: each line's rect in the
    /// view's own coordinates, in reading order. With `reduceMotion`, a steady dim instead.
    /// `keepRest`: everything outside `lines` stays as it is (the sweep covers only part of the text).
    /// `begin`: when the sweep started (`CACurrentMediaTime`), so a mask made again for new text carries
    /// on where the last one was instead of starting over.
    static func apply(to view: NSView, lines: [CGRect], reduceMotion: Bool, keepRest: Bool = false,
                      begin: CFTimeInterval? = nil) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let lines = lines.filter { $0.width > 0 && $0.height > 0 }
        guard !lines.isEmpty else { return remove(from: view) }
        let sweep = ProcessingSweep(lineWidths: lines.map { Double($0.width) })
        let mask = CALayer()
        mask.frame = layer.bounds
        let now = begin ?? CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if keepRest {
            // Full strength everywhere but the lines: the bounds with the lines cut out (even-odd).
            let rest = CAShapeLayer()
            rest.frame = mask.bounds
            let path = CGMutablePath()
            path.addRect(mask.bounds)
            for rect in lines { path.addRect(rect) }
            rest.path = path
            rest.fillRule = .evenOdd
            rest.fillColor = NSColor.white.cgColor
            mask.addSublayer(rest)
        }
        for (i, rect) in lines.enumerated() {
            let line = CALayer()
            line.frame = rect
            line.masksToBounds = true
            let dim = reduceMotion ? ProcessingSweep.steadyAlpha : ProcessingSweep.dimAlpha
            line.backgroundColor = NSColor(white: 1, alpha: dim).cgColor
            mask.addSublayer(line)
            guard !reduceMotion, !sweep.isEmpty else { continue }
            let band = CAGradientLayer()
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            let stops = ProcessingSweep.gradientStops()
            band.colors = stops.map { NSColor(white: 1, alpha: $0.alpha).cgColor }
            band.locations = stops.map { NSNumber(value: $0.location) }
            let travel = sweep.lineTravel(i)
            band.bounds = CGRect(x: 0, y: 0, width: 2 * ProcessingSweep.edge, height: rect.height)
            band.position = CGPoint(x: travel.from, y: rect.height / 2)
            let move = CAKeyframeAnimation(keyPath: "position.x")
            move.values = [travel.from, travel.to, travel.to]
            move.keyTimes = [0, NSNumber(value: sweep.sweepDuration / sweep.cycle), 1]
            move.calculationMode = .linear
            move.duration = sweep.cycle
            move.repeatCount = .infinity
            move.beginTime = now
            move.isRemovedOnCompletion = false
            band.add(move, forKey: "sweep")
            line.addSublayer(band)
        }
        layer.mask = mask
        CATransaction.commit()
    }

    static func remove(from view: NSView) {
        view.layer?.mask = nil
    }
}
