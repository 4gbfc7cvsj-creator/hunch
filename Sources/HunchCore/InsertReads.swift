import Foundation

/// Whether macros run in a place (typed or spoken, every kind). Never where Hunch is off for the app or
/// site (its Suggestions switch, its category's, or a pause in the app), whatever its own Macros switch
/// says (the user's rule, 2026-12-21). The general Suggestions switch doesn't stop them: they have
/// their own in Settings → Macros.
public enum MacroGate {
    public static func allows(settings: HunchSettings, policy: AppPolicy) -> Bool {
        settings.macros.enabled && policy.enabled && (policy.macrosEnabled ?? true)
    }
}

/// Which reads of the focused field an insert may wait on: Write for me's accepted draft, an Ask a
/// Model answer, a model command's result. Macros (Ask and model commands included) work with the
/// general Suggestions switch off, so their inserts must see the field there too; a field read only
/// for autocorrect, with no macros there, is nobody's insert material.
public enum InsertReadGate {
    public static func allows(settings: HunchSettings, policy: AppPolicy) -> Bool {
        if settings.enabled && policy.enabled { return true }
        return MacroGate.allows(settings: settings, policy: policy)
    }
}

/// A model command putting its result straight in (no panel) waits on the field it came from. The
/// field must stay as it was: any other read (another field, the caret moved, typing, a selection)
/// means the user moved on, and the command is cancelled rather than land somewhere unexpected.
public enum DirectCommandWatch {
    /// Same element (a refocus may bump the generation), same text around the caret, nothing selected
    /// or being composed.
    public static func stillWaiting(started: TextContext, read: TextContext) -> Bool {
        read.field.pid == started.field.pid && read.field.elementHash == started.field.elementHash
            && read.before == started.before && read.after == started.after
            && read.selectionLength == 0 && !read.hasMarkedText
    }
}
