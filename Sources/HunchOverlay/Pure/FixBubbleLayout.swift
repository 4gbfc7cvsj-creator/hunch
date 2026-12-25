import CoreGraphics

/// Where the bubble over an underlined word goes and how many words fit in it
/// (`docs/features/autocorrect-underline.md`). Pure; `FixUnderlinePresenter` draws it.
public enum FixBubbleLayout {
    /// Most other words offered.
    public static let maxWords = 3
    /// Widest the bubble gets.
    public static let maxWidth: CGFloat = 380
    /// Between the bubble and the word.
    static let gap: CGFloat = 5
    static let screenMargin: CGFloat = 4

    /// How many of the words (their `widths`, likeliest first) fit beside the last button (`trailing`
    /// wide): the weaker ones are left out first, one always stays. `wraps`: that one is too wide by
    /// itself and goes on a second line.
    public static func fit(widths: [CGFloat], trailing: CGFloat, maxWidth: CGFloat = maxWidth) -> (count: Int, wraps: Bool) {
        var total = trailing, count = 0
        for w in widths.prefix(maxWords) {
            total += w
            guard total <= maxWidth else { break }
            count += 1
        }
        guard count == 0, !widths.isEmpty else { return (count, false) }
        return (1, true)
    }

    /// The bubble's origin (AppKit, y up): just above the word with its start in line, below where the
    /// screen (`visible`) has no room above, and never off its sides.
    public static func origin(size: CGSize, word: CGRect, visible: CGRect) -> CGPoint {
        var y = word.maxY + gap
        if y + size.height > visible.maxY - screenMargin { y = word.minY - gap - size.height }
        let x = min(max(word.minX - 6, visible.minX + screenMargin), visible.maxX - size.width - screenMargin)
        return CGPoint(x: max(x, visible.minX + screenMargin), y: y)
    }
}
