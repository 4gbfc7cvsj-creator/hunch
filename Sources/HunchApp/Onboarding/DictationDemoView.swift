import HunchCore
import HunchOverlay
import SwiftUI

extension View {
    /// The tour demos' text box: looks like `PracticeField`, takes no focus and no clicks.
    func demoBox(height: CGFloat) -> some View {
        frame(height: height)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.2)))
            .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
            .allowsHitTesting(false)
    }
}

/// The Dictation page's demo: live words appear like a suggestion while the glow along the box's edge
/// moves with the voice, then the cleaned-up sentence takes their place. The glow and the clean-up
/// sweep are the app's own (`ConversationGlow.ridgePath`, `ProcessingSweep`). With Reduce Motion it
/// shows what was said and what Hunch writes instead.
struct DictationDemoView: View {
    let appearance: AppearanceSettings
    /// Show the demo at this time instead of running; for snapshots.
    var frozen: Double?

    @State private var began = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private static let height: CGFloat = 64

    var body: some View {
        Group {
            if let frozen {
                box(at: frozen)
            } else if reduceMotion {
                staticBody
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    box(at: context.date.timeIntervalSince(began))
                }
            }
        }
        .font(.system(size: 16))
        .lineLimit(1)
        .demoBox(height: Self.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dictation demo: \u{201C}\(DictationDemo.phrases.joined())\u{201D} becomes "
            + "\u{201C}\(DictationDemo.cleaned)\u{201D}")
    }

    private func box(at time: Double) -> some View {
        let frame = DictationDemo.frame(at: time)
        return HStack(spacing: 0) {
            Text(DictationDemo.typed)
            if frame.phase == .inserted { Text(DictationDemo.cleaned) }
            Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 19)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .leading) {
            HStack(spacing: 0) {
                Text(DictationDemo.typed).hidden()
                Text(frame.live)
                    .foregroundStyle(AppearancePreview.ghostColor(appearance, onLight: scheme == .light))
                    .mask { SweepMask(time: frame.processingTime) }
                    .opacity(frame.liveOpacity)
                    .padding(.leading, 2)
            }
        }
        .opacity(frame.textOpacity)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .bottom) { DemoGlow(frame: frame, time: time) }
    }

    private var staticBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DictationDemo.typed + DictationDemo.phrases.joined()).foregroundStyle(.secondary)
            Label(DictationDemo.typed + DictationDemo.cleaned, systemImage: "arrow.turn.down.right")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The clean-up band over one line of text; opaque while `time` is nil.
private struct SweepMask: View {
    let time: Double?

    var body: some View {
        if let time {
            GeometryReader { geometry in
                let width = Double(geometry.size.width)
                let sweep = ProcessingSweep(lineWidths: [width])
                let steps = 40
                LinearGradient(stops: (0...steps).map { i in
                    let at = Double(i) / Double(steps)
                    return .init(color: .black.opacity(sweep.alpha(line: 0, x: at * width, at: time)), location: at)
                }, startPoint: .leading, endPoint: .trailing)
            }
        } else {
            Rectangle()
        }
    }
}

/// The glow along the box's bottom edge: red with the voice while listening, amber while cleaning up.
private struct DemoGlow: View {
    let frame: DictationDemo.Frame
    let time: Double

    var body: some View {
        if frame.phase == .listening || frame.phase == .processing {
            let listening = frame.phase == .listening
            let state: ConversationGlow.State = listening ? .listening : .typing
            let level = CGFloat(frame.level)
            let color = Color(nsColor: state.color)
            GeometryReader { geometry in
                let height = listening
                    ? ConversationGlow.restHeight + (ConversationGlow.loudHeight - ConversationGlow.restHeight) * level
                    : ConversationGlow.restHeight + 1
                // The app's path has its origin at the bottom left.
                Path(ConversationGlow.ridgePath(width: geometry.size.width, height: height, time: time,
                                                motion: listening ? .wave : .drift))
                    .applying(CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -ConversationGlow.height))
                    .fill(color)
                    .shadow(color: color, radius: listening ? 3 + 4 * level : 3.5)
            }
            .frame(height: ConversationGlow.height)
            .opacity(listening ? 0.55 + 0.45 * frame.level : 0.725 + 0.275 * cos(2 * .pi * time / 0.6))
            .padding(.horizontal, 18)
            .offset(y: ConversationGlow.baseline - ConversationGlow.insideBox)
        }
    }
}
