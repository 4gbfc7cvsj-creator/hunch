import Foundation

/// An emoji shortcode (":smi") or a slash command ("/tom") still being typed at the end of the text.
/// Strong's reread waits while one is: the model reads it as noise and "tidies" the words before it
/// ("and :smile" lost its "and", 2026-12-24), and retyping the text would disturb the open list, Hunch's
/// or the app's own. Told from the text alone, so it holds in every app. Pure.
public enum OpenShortcode {
    public static func isOpen(before: String) -> Bool {
        let chunk = before.suffix(while: { !$0.isWhitespace })
        // "/tom", "/usr/local"; a lone "/" or "and/or" is not one.
        if chunk.first == "/" { return chunk.dropFirst().first?.isLetter == true }
        // ":smi" (also the full-width colon): two characters or more, so ":D" and ":p" are not held.
        let name = chunk.suffix(while: { $0.isLetter || $0.isNumber || "_+-".contains($0) })
        guard name.count >= 2, name.contains(where: { $0.isLetter || $0 == "+" || $0 == "-" }) else { return false }
        let lead = chunk.dropLast(name.count)
        guard let colon = lead.last, colon == ":" || colon == "：" else { return false }
        // "note:this", "10:30pm" and "a::b" are not shortcodes.
        guard let previous = lead.dropLast().last else { return true }
        return !(previous.isLetter || previous.isNumber || ":/\\_".contains(previous))
    }
}

private extension StringProtocol {
    /// The longest end of the text whose characters all pass.
    func suffix(while passes: (Character) -> Bool) -> SubSequence {
        var start = endIndex
        while start > startIndex, passes(self[index(before: start)]) { start = index(before: start) }
        return self[start...]
    }
}
