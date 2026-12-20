import Foundation

/// When to look on screen for the caret of a field that reports no text positions
/// (`SuggestionCoordinator.locateTypedTextIfNeeded`, `locateDocsLineIfNeeded`): right away
/// (`minimumGap` apart) while nothing places the caret, else at most every `relocateInterval` while
/// typing, each once the text has sat still `settle` (hosts report text before they paint it, and a
/// capture of older text finds nothing).
public enum LookSchedule {
    /// Re-checked at most this often while typing, once something places the caret (or after misses).
    public static let relocateInterval: Duration = .milliseconds(1500)
    /// How long the text must sit still before a look.
    public static let settle: Duration = .milliseconds(120)
    /// Fewest time between two looks of a field whose caret nothing places.
    public static let minimumGap: Duration = .milliseconds(150)
    /// A missed look is retried once per text after this long.
    public static let retryDelay: Duration = .milliseconds(300)
    /// Docs: while an anchor holds and its alignment is known, the page is looked at again this
    /// often anyway (it may have scrolled).
    public static let docsRefreshInterval: Duration = .seconds(4)
    /// Misses in a row after which a field waits `relocateInterval` between looks (a field whose
    /// text never shows on screen isn't captured on every keystroke).
    public static let missesBeforeSlowing = 2

    /// How long to wait before the next look (zero: look now).
    /// - `sinceLastLook`: time since this field's last look (nil: none yet).
    /// - `placed`: something places the caret now (a look or a saved line start).
    /// - `hasLiveLook`: the field has a look's caret (`TypedCaret`).
    /// - `misses`: looks in a row that found nothing in this field.
    /// - `sinceTyped`: time since the field's text last changed (nil: unknown).
    public static func delay(sinceLastLook: Duration?, placed: Bool, hasLiveLook: Bool, misses: Int,
                             sinceTyped: Duration?) -> Duration {
        var delay: Duration = .zero
        if !placed || !hasLiveLook, misses < missesBeforeSlowing {
            if let since = sinceLastLook, since < minimumGap { delay = minimumGap - since }
        } else if let since = sinceLastLook, since < relocateInterval {
            delay = relocateInterval - since
        }
        if let typed = sinceTyped, typed < settle { delay = max(delay, settle - typed) }
        return delay
    }

    /// Docs: whether a look at the page is due. `settled`: the line's anchor holds and its alignment
    /// is known (a line whose alignment isn't known yet is looked at again sooner: a centered one
    /// drifts by half of what is typed until a second look shows it).
    public static func docsLookDue(sinceLastLook: Duration?, settled: Bool) -> Bool {
        guard let since = sinceLastLook else { return true }
        return since >= (settled ? docsRefreshInterval : relocateInterval)
    }
}
