import CoreGraphics

/// Keeps the faint lines under fixed words steady while the user types on: a line goes only when
/// its word is gone, not when one lookup of its bounds misses, and an edit Hunch makes at the
/// caret leaves the lines under earlier words in place.
public struct FixMarkSteadier: Sendable {
    /// One fixed word's lookup in a refresh: its bounds, nil when the lookup missed.
    public struct Lookup: Sendable, Equatable {
        public var id: Int
        public var typed: String
        public var rect: CGRect?
        /// Not fixed yet: a dotted line.
        public var isOpen: Bool

        public init(id: Int, typed: String, rect: CGRect?, isOpen: Bool = false) {
            self.id = id
            self.typed = typed
            self.rect = rect
            self.isOpen = isOpen
        }
    }

    /// Refreshes in a row a shown line keeps its place while its lookup misses (a busy host, keys
    /// typed meanwhile); after that it goes.
    public static let keptMisses = 1

    public private(set) var shown: [FixMark] = []
    private var misses: [Int: Int] = [:]

    public init() {}

    /// The marks to draw after a refresh, `lookups` in the order to draw (words no longer fixed are
    /// left out of it and go). `textUnchanged`: only the caret moved since the last placement (a click into
    /// the text, where some hosts give no bounds for words after the caret): a miss moves nothing.
    public mutating func place(_ lookups: [Lookup], textUnchanged: Bool = false) -> [FixMark] {
        var marks: [FixMark] = []
        var nextMisses: [Int: Int] = [:]
        for lookup in lookups {
            if let rect = lookup.rect {
                marks.append(FixMark(id: lookup.id, rect: rect, typed: lookup.typed, isOpen: lookup.isOpen))
            } else if let old = shown.first(where: { $0.id == lookup.id }),
                      textUnchanged || misses[lookup.id, default: 0] < Self.keptMisses {
                marks.append(old)
                nextMisses[lookup.id] = misses[lookup.id, default: 0] + (textUnchanged ? 0 : 1)
            }
        }
        shown = marks
        misses = nextMisses
        return marks
    }

    /// Hunch is about to change the text: only the lines under `ids` (words before the change) stay.
    public mutating func keep(_ ids: Set<Int>) -> [FixMark] {
        shown = shown.filter { ids.contains($0.id) }
        misses = misses.filter { ids.contains($0.key) }
        return shown
    }

    public mutating func clear() {
        shown = []
        misses = [:]
    }
}
