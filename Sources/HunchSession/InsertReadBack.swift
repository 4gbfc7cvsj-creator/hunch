import HunchCore

/// Which places have shown an accepted suggestion in their text soon after it went in.
///
/// Some hosts keep reporting the old text until the next real key press, so "the field still reads as
/// before" doesn't mean the insert was lost. Giving the words back there made the next Tab type them
/// twice. Only a place that has shown an earlier insert in time is believed when it shows none.
public struct InsertReadBack: Sendable {
    private var places: Set<String> = []

    public init() {}

    private static func key(_ app: AppIdentity, _ urlHost: String?) -> String { "\(app.bundleID)|\(urlHost ?? "")" }

    /// A read right after an insert showed the inserted text.
    public mutating func noteShown(app: AppIdentity, urlHost: String?) {
        places.insert(Self.key(app, urlHost))
    }

    /// Whether an insert counts as lost. `fresh`: what a read asked for after the wait shows before the
    /// caret, nil when none came (an app too busy to answer hasn't said anything about the insert).
    public func isLost(app: AppIdentity, urlHost: String?, preBefore: String, fresh: String?) -> Bool {
        fresh == preBefore && places.contains(Self.key(app, urlHost))
    }

    /// Whether `before` shows `text`, inserted when the field read `preBefore`.
    public static func shows(_ text: String, before: String, preBefore: String) -> Bool {
        before != preBefore && before.suffix(text.count + 40).contains(text)
    }
}
