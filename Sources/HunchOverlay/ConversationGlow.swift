import AppKit
import QuartzCore

/// Voice conversation's state indicator: a soft glowing ridge (thin at both ends, a gentle rise with
/// curved shoulders in the middle) along the bottom edge of the chat's text box (the edge that stays
/// put while the box grows upward), its color and pulse saying what Hunch is doing. While waiting,
/// summarizing or typing the bump drifts slowly from side to side; while Hunch reads aloud or the user
/// speaks, parts of it rise and fall like a loose sound wave (with the user's voice, on their turn). Never takes focus or clicks. Spec: docs/features/voice-conversation.md
@MainActor
public final class ConversationGlow {
    public enum State: Equatable, Sendable {
        /// Waiting for a reply: soft gray, slow breathing.
        case waiting
        /// Summarizing a long reply: purple shimmer.
        case summarizing
        /// Reading aloud: blue, steady pulse.
        case reading
        /// The mic is on: red, brighter with the voice (`setLevel`).
        case listening
        /// Typing the user's words into the box: amber.
        case typing
        /// Sent: a quick green flash (then the caller shows the next state).
        case sent

        /// The states in the order Settings' color key lists them, with their names there.
        public static let key: [(state: State, name: String)] = [
            (.waiting, "Waiting"), (.summarizing, "Summarizing"), (.reading, "Reading"),
            (.listening, "Your turn"), (.typing, "Typing"), (.sent, "Sent"),
        ]

        public var color: NSColor {
            switch self {
            case .waiting: NSColor(white: 0.62, alpha: 1)
            case .summarizing: NSColor(srgbRed: 0.66, green: 0.42, blue: 1.0, alpha: 1)
            case .reading: NSColor(srgbRed: 0.15, green: 0.6, blue: 1.0, alpha: 1)
            case .listening: .systemRed
            case .typing: NSColor(srgbRed: 1.0, green: 0.7, blue: 0.1, alpha: 1)
            case .sent: .systemGreen
            }
        }

        /// One full pulse, seconds; nil holds steady.
        var period: Double? {
            switch self {
            case .waiting: 2.4
            case .summarizing: 0.9
            case .reading: 1.4
            case .listening: nil
            case .typing: 0.6
            case .sent: nil
            }
        }

        /// How dim the pulse gets (opacity at its low point).
        var low: Float {
            switch self {
            case .waiting: 0.25
            case .summarizing, .typing: 0.45
            case .reading: 0.5
            case .listening, .sent: 1
            }
        }
    }

    /// The panel: room above the baseline for the ridge to rise and for its feathered glow.
    public static let height: CGFloat = 26
    /// The ridge's baseline, from the panel's bottom, and how far inside the box's bottom edge it sits.
    public static let baseline: CGFloat = 8
    public static let insideBox: CGFloat = 7
    /// The ridge's height at rest and at the loudest voice.
    public static let restHeight: CGFloat = 4
    public static let loudHeight: CGFloat = 11

    private let panel: NSPanel
    private let ridge = CAShapeLayer()
    public private(set) var state: State?
    private var box: CGRect = .zero
    private var width: CGFloat = 0
    /// The voice level, smoothed (0...1), and the raw target it moves toward.
    private var level: CGFloat = 0
    private var levelTarget: CGFloat = 0
    private var timer: Timer?
    private let started = Date()

    public init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: Self.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        panel.contentView = view
        // Feathered edges: the shape glows in its own color.
        ridge.shadowOpacity = 1
        ridge.shadowRadius = 3.5
        ridge.shadowOffset = .zero
        view.layer?.addSublayer(ridge)
        panel.setAccessibilityElement(false)
    }

    /// How the ridge moves.
    public enum Motion: Sendable {
        /// One bump drifting slowly side to side.
        case drift
        /// Several lobes rising and falling and wandering, like a loose sound wave.
        case wave
    }

    static func motion(for state: State) -> Motion {
        switch state {
        case .listening, .reading: .wave
        case .waiting, .summarizing, .typing, .sent: .drift
        }
    }

    private static func bell(_ t: CGFloat, _ center: CGFloat, _ width: CGFloat) -> CGFloat {
        exp(-pow((t - center) / width, 2))
    }

    /// The ridge's height (0...1 of its full height) at `t` (0...1 across) at `time` seconds. Zero at
    /// both ends (a sine envelope), whatever the motion.
    static func profile(_ t: CGFloat, time: Double, motion: Motion) -> CGFloat {
        let envelope = pow(sin(.pi * t), 0.6)
        let shape: CGFloat
        switch motion {
        case .drift:
            // A gentle rise plus a crest (the "double curve"), wandering about a tenth either way.
            let c = 0.5 + 0.09 * sin(2 * .pi * time / 7) + 0.04 * sin(2 * .pi * time / 3.3)
            shape = 0.45 * bell(t, 0.5 + (c - 0.5) * 0.5, 0.3) + 0.55 * bell(t, c, 0.14)
        case .wave:
            // A low base, and three lobes that each wander and swell at their own pace.
            var lobes: CGFloat = 0
            let lobe: [(period: Double, swing: CGFloat, swell: Double, phase: Double, width: CGFloat)] = [
                (2.9, 0.16, 0.83, 0.0, 0.065), (3.7, 0.2, 1.13, 2.1, 0.055), (2.3, 0.13, 0.67, 4.2, 0.06),
            ]
            for l in lobe {
                let center = 0.5 + l.swing * CGFloat(sin(2 * .pi * time / l.period + l.phase))
                let amp = 0.35 + 0.65 * CGFloat(0.5 + 0.5 * sin(2 * .pi * time / l.swell + l.phase * 1.7))
                lobes += amp * bell(t, center, l.width)
            }
            shape = 0.3 * bell(t, 0.5, 0.3) + 0.62 * lobes
        }
        // Peaks that would pass the top are rounded off rather than flattened.
        let soft = shape < 0.8 ? shape : 0.8 + 0.2 * tanh((shape - 0.8) / 0.2)
        return soft * envelope
    }

    /// The ridge's outline across `width`, `height` tall at its highest, on a flat base. Also drawn by
    /// the welcome tour's dictation demo.
    public static func ridgePath(width: CGFloat, height: CGFloat, time: Double = 0, motion: Motion = .drift) -> CGPath {
        let path = CGMutablePath()
        let steps = max(24, Int(width / 5))
        path.move(to: CGPoint(x: 0, y: baseline))
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            path.addLine(to: CGPoint(x: t * width, y: baseline + height * profile(t, time: time, motion: motion)))
        }
        // A hairline under the base, so the thin ends still show as a line.
        for i in stride(from: steps, through: 0, by: -1) {
            let t = CGFloat(i) / CGFloat(steps)
            path.addLine(to: CGPoint(x: t * width, y: baseline - 0.6 * pow(sin(.pi * t), 0.6)))
        }
        path.closeSubpath()
        return path
    }

    /// Shows `state` along the bottom edge of `box` (screen coordinates, bottom-left origin); nil keeps
    /// the last box.
    public func show(_ state: State, box: CGRect? = nil) {
        if let box, !box.isEmpty { self.box = box }
        guard !self.box.isEmpty else { return }
        let changed = state != self.state
        self.state = state
        place()
        if changed { style() }
        panel.orderFrontRegardless()
        startTimer()
        if state == .sent {
            // One bright flash that fades: the caller moves on to the next state.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0.3
            fade.duration = 0.8
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            ridge.add(fade, forKey: "pulse")
        }
    }

    /// Moves the ridge when the box moved (the window was dragged or resized).
    public func follow(box: CGRect) {
        guard !box.isEmpty, box != self.box, state != nil else { return }
        self.box = box
        place()
    }

    /// The mic level (0...1) while listening: the wave rises and brightens with the voice.
    public func setLevel(_ level: Float) {
        guard state == .listening else { return }
        levelTarget = CGFloat(min(1, max(0, level)))
    }

    public func hide() {
        state = nil
        level = 0
        levelTarget = 0
        timer?.invalidate()
        timer = nil
        ridge.removeAllAnimations()
        panel.orderOut(nil)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    /// One frame: the shape at this moment, at the height the state (and voice) gives it.
    private func tick() {
        guard let state, width > 0 else { return }
        let time = Date().timeIntervalSince(started)
        let motion = Self.motion(for: state)
        let height: CGFloat
        switch state {
        case .listening:
            // Quick to rise, slower to fall, so it moves with words rather than flickering.
            level = levelTarget > level ? level + (levelTarget - level) * 0.6 : level * 0.88 + levelTarget * 0.12
            height = Self.restHeight + (Self.loudHeight - Self.restHeight) * level
        case .reading:
            // No level from the voice that reads: a steady middle height that breathes a little.
            height = Self.restHeight + (Self.loudHeight - Self.restHeight) * CGFloat(0.4 + 0.12 * sin(time * 2.4))
        default:
            height = Self.restHeight + 1
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ridge.path = Self.ridgePath(width: width, height: height, time: time, motion: motion)
        if state == .listening {
            ridge.opacity = Float(0.55 + 0.45 * level)
            ridge.shadowRadius = 3 + 4 * level
        }
        CATransaction.commit()
    }

    private func place() {
        // Across the box, in from its rounded corners; the base a little inside its bottom edge.
        let inset = min(18, box.width / 8)
        let frame = NSRect(x: box.minX + inset, y: box.minY + Self.insideBox - Self.baseline,
                           width: max(20, box.width - inset * 2), height: Self.height)
        panel.setFrame(frame, display: false)
        guard frame.width != width else { return }
        width = frame.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ridge.frame = CGRect(x: 0, y: 0, width: frame.width, height: Self.height)
        CATransaction.commit()
        tick()
    }

    private func style() {
        guard let state else { return }
        ridge.removeAllAnimations()
        level = 0
        levelTarget = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ridge.fillColor = state.color.cgColor
        ridge.shadowColor = state.color.cgColor
        ridge.opacity = state == .listening ? 0.55 : 1
        ridge.shadowRadius = 3.5
        CATransaction.commit()
        tick()
        guard let period = state.period else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = state.low
        pulse.duration = period / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ridge.add(pulse, forKey: "pulse")
    }
}
