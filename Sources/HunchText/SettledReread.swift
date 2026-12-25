/// The text Strong's last correction left in the field: one visible correction per pause
/// (`docs/features/strong-rescan.md`). Hunch's own edit comes back as a new read, and a sentence with
/// no end yet is always sent again whole (`RewriteTarget.find`), so without this a second correction
/// could follow the first with nothing typed. Pure.
public struct SettledReread<Field: Equatable & Sendable>: Sendable {
    private var text: (field: Field, before: String)?

    public init() {}

    /// A pass read `original` and went in on `fresh`, leaving `after`. Words typed while it worked were
    /// never read, so then the next pause rereads.
    public mutating func passApplied(field: Field, original: String, fresh: String, after: String) {
        text = original == fresh ? (field, after) : nil
    }

    /// Another change of Hunch's own (an instant fix, an undo) turned `before` into `after`: nothing was
    /// typed, so text that was settled stays so.
    public mutating func ownEdit(field: Field, before: String, after: String) {
        guard holds(field: field, before: before) else { return }
        text = (field, after)
    }

    /// Nothing was typed since the last correction: no reread. Quotes and dashes the host turned into its
    /// own style are not typing.
    public func holds(field: Field, before: String) -> Bool {
        guard let text, text.field == field else { return false }
        return CatchUpPlan.unchanged(before: FieldMarks.plain(before), originalBefore: FieldMarks.plain(text.before))
    }

    public mutating func reset() { text = nil }
}
