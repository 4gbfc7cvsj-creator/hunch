/// Holds the user's key presses while Hunch edits text behind the caret (autocorrect catch-up,
/// automatic fixes) or puts an accepted suggestion in, then hands them back in order to be posted again ("replayed").
///
/// Pure bookkeeping, generic over the event so it is testable without posting anything. Every held
/// press gets an order number; a replayed press carries it back to the tap, so presses typed while
/// earlier ones are still on their way are held too (`draining`) and posted after them, and a new
/// hold that starts mid-replay keeps everything in typing order.
public struct KeyHoldQueue<Event> {
    public enum Mode: Equatable, Sendable {
        case idle
        /// Holding until released, or until `deadline` (nanoseconds of uptime) at the latest.
        case holding(deadline: UInt64)
        /// Replays posted; new presses wait until the one numbered `lastOrder` has passed the tap.
        case draining(lastOrder: Int, since: UInt64)
    }

    /// The most a hold may last; the caller gives up its edit before this.
    public static var maxHoldNanoseconds: UInt64 { 1_500_000_000 }
    /// Replays that never come back (another tap ate one) stop the draining after this.
    public static var maxDrainNanoseconds: UInt64 { 1_000_000_000 }

    /// What the keys wait for. The two can overlap: keys are posted once neither needs them held.
    public enum Holder: Hashable, Sendable {
        /// Autocorrect changing text behind the caret.
        case edit
        /// An accepted suggestion (or other ghost) on its way in.
        case accept
    }

    public private(set) var mode: Mode = .idle
    /// Who holds now, each with its own deadline (empty unless `mode` is `.holding`).
    private var holders: [Holder: UInt64] = [:]
    private var queue: [(order: Int, event: Event)] = []
    private var nextOrder = 1

    public init() {}

    /// Keys are being held or replayed: the consuming tap must stay on.
    public var isActive: Bool { mode != .idle }
    public var heldCount: Int { queue.count }

    /// The most an accept holds keys: an insert is posted within milliseconds unless the main thread is busy.
    public static var maxAcceptHoldNanoseconds: UInt64 { 1_000_000_000 }

    /// Starts (or extends) a hold. Presses already waiting stay in the queue, in order.
    public mutating func begin(_ holder: Holder = .edit, now: UInt64, maxDuration: UInt64 = Self.maxHoldNanoseconds) {
        holders[holder] = now &+ min(maxDuration, Self.maxHoldNanoseconds)
        updateDeadline()
    }

    public func isHeld(by holder: Holder) -> Bool { holders[holder] != nil }

    private mutating func updateDeadline() {
        if let latest = holders.values.max() { mode = .holding(deadline: latest) }
    }

    /// A key press from the user. True when it is held (the tap consumes it).
    public mutating func userKey(_ event: Event) -> Bool {
        guard mode != .idle else { return false }
        queue.append((nextOrder, event))
        nextOrder += 1
        return true
    }

    /// A number in typing order for a press the tap consumed itself (Command+Z taken for Hunch's undo),
    /// so it can go back among the held presses later (`insert`) in the place it was typed.
    public mutating func reserveOrder() -> Int {
        defer { nextOrder += 1 }
        return nextOrder
    }

    /// Puts a consumed press with a reserved `order` back among the held ones, ahead of every press
    /// typed after it. True when held (posted with the rest on release); false when no hold is running
    /// (the caller posts it itself).
    public mutating func insert(order: Int, event: Event) -> Bool {
        guard case .holding = mode else { return false }
        let index = queue.firstIndex { $0.order > order } ?? queue.endIndex
        queue.insert((order, event), at: index)
        return true
    }

    /// A replayed press (numbered `order`) reached the tap. True when it is held again (a new hold
    /// began while it was on its way): the tap consumes it.
    public mutating func replayArrived(order: Int, event: Event) -> Bool {
        guard case .holding = mode else { return false }
        let index = queue.firstIndex { $0.order > order } ?? queue.endIndex
        queue.insert((order, event), at: index)
        return true
    }

    /// After the tap handled a replayed press it let through: when it was the last one on its way,
    /// presses typed meanwhile are posted next (returned, numbered) or the queue goes idle.
    public mutating func replayPassed(order: Int, now: UInt64) -> [(order: Int, event: Event)] {
        guard case .draining(let last, _) = mode, order >= last else { return [] }
        return flush(now: now)
    }

    /// The edit or accept is done (or abandoned): the held presses to post, in order, unless the other
    /// one still needs them held. Safe to call when idle.
    public mutating func release(_ holder: Holder = .edit, now: UInt64) -> [(order: Int, event: Event)] {
        guard holders.removeValue(forKey: holder) != nil else { return [] }
        guard holders.isEmpty else {
            updateDeadline()
            return []
        }
        return flush(now: now)
    }

    /// Timer check: a hold past its deadline is released; a drain whose last replay never came back
    /// posts what is waiting and ends.
    public mutating func tick(now: UInt64) -> [(order: Int, event: Event)] {
        switch mode {
        case .idle:
            return []
        case .holding:
            holders = holders.filter { now < $0.value }
            guard holders.isEmpty else {
                updateDeadline()
                return []
            }
            return flush(now: now)
        case .draining(_, let since):
            guard now &- since >= Self.maxDrainNanoseconds else { return [] }
            let out = queue
            queue = []
            mode = .idle
            return out
        }
    }

    private mutating func flush(now: UInt64) -> [(order: Int, event: Event)] {
        let out = queue
        queue = []
        if let last = out.last {
            mode = .draining(lastOrder: last.order, since: now)
        } else {
            mode = .idle
        }
        return out
    }
}
