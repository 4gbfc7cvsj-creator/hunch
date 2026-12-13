import Foundation

/// One key per emoji for counting the user's own emoji: skin tones, variation selectors and a
/// trailing gender sign are dropped, so "👍🏽" and "👍", or "🤦‍♀️" and "🤦", count as one.
public enum EmojiKey {
    /// The counting key of one emoji (a single Character).
    public static func key(_ emoji: String) -> String {
        var scalars = Array(emoji.unicodeScalars).filter { s in
            !(0x1F3FB...0x1F3FF).contains(s.value) && s.value != 0xFE0F && s.value != 0xFE0E
        }
        // "<person> ZWJ ♀/♂" → "<person>".
        if scalars.count >= 3, let last = scalars.last, last.value == 0x2640 || last.value == 0x2642,
           scalars[scalars.count - 2].value == 0x200D {
            scalars.removeLast(2)
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Whether `c` is an emoji (not a plain digit, "#" or "*", and not a text symbol like "©"
    /// unless it carries the emoji variation selector).
    public static func isEmoji(_ c: Character) -> Bool {
        guard let first = c.unicodeScalars.first, first.value > 0x7F else { return false }
        if c.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        return first.properties.isEmoji && c.unicodeScalars.contains { $0.value == 0xFE0F }
    }

    /// The counting keys of the emoji in `text`, in order (repeats kept).
    public static func keys(in text: String) -> [String] {
        text.filter(isEmoji).map { key(String($0)) }
    }
}
