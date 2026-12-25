import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchText

/// The faint lines under fixed words that can still be put back, and the dotted ones under words found
/// wrong and left as typed (`openWords`), for `AutocorrectFollowUp`: placed
/// where the host gives the words' bounds (none at all where it doesn't), one refresh at a time,
/// held steady between reads (`FixMarkSteadier`).
@MainActor
final class FixMarks {
    private let history: () -> FixHistory<FieldID>
    private let openWords: () -> FixHistory<FieldID>
    private let visibleArea: (FieldID) async -> CGRect?
    /// A fix is being applied: no refresh meanwhile.
    private let busy: () -> Bool
    private let readNow: (FieldID) async -> TextContext?
    private let wordBounds: (FieldID, _ textToCaret: String, _ word: String) async -> Result<CGRect, BehindCaret.BoundsMiss>
    private let boundsBehindCaret: (FieldID, _ back: Int, _ length: Int) async -> Result<CGRect, BehindCaret.BoundsMiss>
    private let show: ([FixMark]) -> Void

    init(history: @escaping () -> FixHistory<FieldID>, openWords: @escaping () -> FixHistory<FieldID>,
         visibleArea: @escaping (FieldID) async -> CGRect?, busy: @escaping () -> Bool,
         readNow: @escaping (FieldID) async -> TextContext?,
         wordBounds: @escaping (FieldID, String, String) async -> Result<CGRect, BehindCaret.BoundsMiss>,
         boundsBehindCaret: @escaping (FieldID, Int, Int) async -> Result<CGRect, BehindCaret.BoundsMiss>,
         show: @escaping ([FixMark]) -> Void) {
        self.history = history
        self.openWords = openWords
        self.visibleArea = visibleArea
        self.busy = busy
        self.readNow = readNow
        self.wordBounds = wordBounds
        self.boundsBehindCaret = boundsBehindCaret
        self.show = show
    }

    /// Lines are drawn now.
    var isShowing: Bool { isShown }

    /// The read just handled, to place the marks without another read.
    func noteRead(_ context: TextContext) {
        lastRead = (context.field, context.before, context.after, context.selectionLength)
    }

    /// An own edit changed the text: the next refresh reads the field again.
    func forgetRead() {
        lastRead = nil
    }

    /// Most fixed words marked at once (the newest).
    static let maxMarks = 5
    /// Most dotted lines at once (the nearest to the caret).
    static let maxOpenMarks = 12
    static let marksDelay: Duration = .milliseconds(150)
    private var isShown = false
    private var task: Task<Void, Never>?
    /// Bumped by every new refresh and every clear: a refresh task works only while it holds the newest.
    private var generation = 0
    private var dirty = false
    /// The field a missing-marks line was logged for (once per field).
    private var missLogged: FieldID?
    /// The last read handled, to place the marks without another read (nil after an own edit).
    private var lastRead: (field: FieldID, before: String, after: String, selection: Int)?

    /// Places the faint lines under the fixed words still in the field, where the host gives their
    /// bounds (none at all where it doesn't). One refresh at a time; reads meanwhile ask for another.
    func refresh(field: FieldID) {
        guard !busy() else { return }
        guard task == nil else {
            dirty = true
            return
        }
        self.generation &+= 1
        let generation = self.generation
        task = Task { @MainActor in
            // Cancelled (focus left, an own edit) or replaced by a newer refresh: draws nothing and
            // leaves the newer task's handle alone.
            @MainActor func current() -> Bool {
                if Task.isCancelled { return false }
                return self.generation == generation
            }
            repeat {
                dirty = false
                // Typing bursts settle first: the bounds lookups share the Accessibility thread with reads.
                try? await Task.sleep(for: Self.marksDelay)
                guard current() else { return }
                let lookups = await currentMarks(field: field)
                guard current(), !busy(), [history(), openWords()].contains(where: { $0.trackedField == field }) else { break }
                // Nil: this read can't place them (a lagging read): the lines stay as they are.
                guard let lookups else { continue }
                let text = Self.text(history(), openWords())
                let marks = steadier.place(lookups, textUnchanged: text != nil && text == placedText)
                placedText = text
                showMarks(marks)
            } while dirty && current()
            if self.generation == generation { task = nil }
        }
    }

    /// The lookups for the lines to draw; nil when the read in hand can't place them (it isn't the
    /// text the fixes are tracked against: a read lagging behind the last edit).
    private func currentMarks(field: FieldID) async -> [FixMarkSteadier.Lookup]? {
        let lists = [(history(), Self.maxMarks), (openWords(), Self.maxOpenMarks)]
            .filter { $0.0.trackedField == field && !$0.0.isEmpty }
        guard !lists.isEmpty else { return [] }
        var read = lastRead
        if read == nil || read?.field != field, let now = await readNow(field) {
            read = (now.field, now.before, now.after, now.selectionLength)
        }
        guard let read, read.field == field, read.selection == 0 else { return [] }
        var marks: [FixMarkSteadier.Lookup] = []
        var misses: [String] = []
        var placed = false
        let visible = await visibleArea(field)
        for (fixes, most) in lists {
            // The text the caret moved back over (a click into the text): not between the word and the caret.
            guard let home = fixes.home,
                  let moved = CaretMove.text(home: home, before: read.before, after: read.after) else { continue }
            placed = true
            for fix in fixes.matching(field: field, before: home).prefix(most) {
                let result: Result<CGRect, BehindCaret.BoundsMiss>
                if moved.count <= fix.tail.count {
                    let textToCaret = String(fix.span.dropLast(moved.count))
                    result = await wordBounds(field, textToCaret, fix.replacement)
                } else {
                    // The caret is in or before the word: index ranges only.
                    result = await boundsBehindCaret(field, fix.span.utf16.count - moved.utf16.count,
                                                     fix.replacement.utf16.count)
                }
                switch result {
                case .success(let rect):
                    // Scrolled out of the field: no line over whatever is there now.
                    if let visible, !visible.insetBy(dx: -2, dy: -2).contains(CGPoint(x: rect.midX, y: rect.midY)) { continue }
                    marks.append(.init(id: fix.id, typed: fix.original, rect: rect, isOpen: fix.isOpen))
                case .failure(let miss):
                    misses.append(miss.rawValue)
                    marks.append(.init(id: fix.id, typed: fix.original, rect: nil, isOpen: fix.isOpen))
                }
            }
        }
        guard placed else { return nil }
        if !marks.contains(where: { $0.rect != nil }), !misses.isEmpty, missLogged != field {
            missLogged = field
            AutocorrectFollowUp.log("marks: none (\(Set(misses).sorted().joined(separator: ","))) in \(field.pid)")
        }
        return marks
    }

    /// Stops any refresh and takes the lines down, except those under fixed words ending at least
    /// `keepBack` UTF-16 units before the caret: an edit Hunch makes to the text after them leaves
    /// them in place (the refresh after it moves them if it did move them after all).
    /// The text scrolled: every line is looked up anew, and none keeps its old place.
    func placeAgain(field: FieldID) {
        lastRead = nil
        steadier.clear()
        placedText = nil
        drawn = []
        refresh(field: field)
    }

    /// The text the lines are tracked against.
    private static func text(_ fixes: FixHistory<FieldID>, _ open: FixHistory<FieldID>) -> String? {
        fixes.isEmpty ? open.home : fixes.home
    }

    /// The text at the last placement: while it stays the same, a line whose lookup misses stays put.
    private var placedText: String?

    func clear(keepBack: Int? = nil) {
        task?.cancel()
        task = nil
        generation &+= 1
        guard let keepBack, keepBack > 0 else {
            steadier.clear()
            showMarks([])
            return
        }
        showMarks(steadier.keep(history().ids(endingAtLeast: keepBack).union(openWords().ids(endingAtLeast: keepBack))))
    }

    private var steadier = FixMarkSteadier()
    private var drawn: [FixMark] = []

    /// Draws `marks` when they differ from what is drawn.
    private func showMarks(_ marks: [FixMark]) {
        isShown = !marks.isEmpty
        guard marks != drawn else { return }
        drawn = marks
        show(marks)
    }
}
