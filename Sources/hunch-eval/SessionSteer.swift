// Steering as the app steers: the judged text after the writer types one or two more letters comes
// from the app's own `SuggestionSession` (the pure state machine the coordinator drives), not from a
// fresh request at every step. When the typed letters match the start of the shown suggestion the
// session keeps it (type-through) and the writer sees the rest of it, plus a refill when fewer than
// `SuggestionSession.refillBelowWords` words are left; when they don't match (or the ghost runs
// out) it asks again at that point, and the writer, pausing to look, sees that request's result.
import CoreGraphics
import Foundation
import HunchCore
import HunchSession

enum SessionSteer {
    /// How the writer came to see a steering step's text.
    enum How: String, Codable, Sendable {
        /// The typed letters matched: the rest of the shown suggestion.
        case typeThrough
        /// Matched, but few words were left: the session asked for a refill, whose result replaces the rest.
        case refill
        /// The letters didn't match (or the suggestion ran out, or nothing was shown): a new request there.
        case request
    }

    struct Outcome: Equatable, Sendable {
        var how: How
        /// The text shown after the letters; nil when nothing is shown (a request that came back empty).
        var text: String?
    }

    private static let app = AppIdentity(bundleID: "eval.steer", pid: 1, localizedName: nil)
    private static let field = FieldID(pid: 1, elementHash: 1, generation: 1)
    private static let geometry = CaretGeometry(caretRect: CGRect(x: 0, y: 0, width: 1, height: 14), quality: .exact)

    private static func context(_ before: String, surface: SurfaceKind) -> TextContext {
        var hasher = Hasher()
        hasher.combine(before)
        return TextContext(app: app, field: field, before: before, after: "", selectionLength: 0, hasMarkedText: false,
                           caretAtLineEnd: true, metadata: FieldMetadata(surface: surface),
                           contentSignature: UInt64(bitPattern: Int64(hasher.finalize())))
    }

    /// The text the writer sees after typing `typed` at `before`, where `shown` was on screen (nil:
    /// nothing was). `fresh` is the shown result of a request at `before + typed` (the probe at that
    /// point), used when the session asks again, for a refill or after a mismatch.
    ///
    /// The letters go in one context per character, as the app reads the field after each key. A
    /// refill asked for on an earlier letter than the last is taken as the request at the end point
    /// (its result would come back as that point's suggestion minus what was typed since).
    static func step(before: String, shown: String?, typed: String, fresh: String?,
                     surface: SurfaceKind = .unknown) -> Outcome {
        var session = SuggestionSession()
        let now = ContinuousClock.now
        func visible(_ s: String?) -> String? { s.flatMap { $0.contains(where: { !$0.isWhitespace }) ? $0 : nil } }
        guard let shown = visible(shown) else { return Outcome(how: .request, text: visible(fresh)) }
        let start = context(before, surface: surface)
        let first = session.handle(.context(start, geometry, midLineEnabled: true), now: now)
        guard let id = first.compactMap({ c -> RequestID? in
            if case let .request(id, _, _) = c { return id } else { return nil }
        }).first else { return Outcome(how: .request, text: visible(fresh)) }
        _ = session.handle(.result(id: id, text: shown, requestContext: start), now: now)
        guard session.visibleGhost != nil else { return Outcome(how: .request, text: visible(fresh)) }

        var text = before, refilled = false
        for ch in typed {
            text.append(ch)
            for command in session.handle(.context(context(text, surface: surface), geometry, midLineEnabled: true), now: now) {
                guard case let .request(_, _, refill) = command else { continue }
                if !refill { return Outcome(how: .request, text: visible(fresh)) }
                refilled = true
            }
        }
        if refilled { return Outcome(how: .refill, text: visible(fresh) ?? visible(session.visibleGhost?.remaining)) }
        guard let rest = visible(session.visibleGhost?.remaining) else { return Outcome(how: .request, text: visible(fresh)) }
        return Outcome(how: .typeThrough, text: rest)
    }

    static func selfTest(_ check: (Bool, String) -> Void) {
        let before = "Thanks for the update, I will"
        // Match: the rest of the same suggestion, no request.
        let match = step(before: before, shown: " send the report tomorrow morning", typed: " s", fresh: " see it later")
        check(match == Outcome(how: .typeThrough, text: "end the report tomorrow morning"), "steer: type-through keeps the rest")
        // Mismatch: a new request at that point.
        let miss = step(before: before, shown: " send the report tomorrow", typed: " c", fresh: "all you later")
        check(miss == Outcome(how: .request, text: "all you later"), "steer: mismatch asks again")
        // Short rest (fewer than refillBelowWords words left): a refill, whose result is shown.
        let short = step(before: before, shown: " send", typed: " s", fresh: "end it over tonight")
        check(short == Outcome(how: .refill, text: "end it over tonight"), "steer: short rest refills")
        // Nothing shown: the request's result.
        let none = step(before: before, shown: nil, typed: " s", fresh: "ee you")
        check(none == Outcome(how: .request, text: "ee you"), "steer: nothing shown asks")
        // Typed through the whole suggestion: it ran out, so a new request.
        let out = step(before: before, shown: " go", typed: " go", fresh: " now")
        check(out.how != .typeThrough, "steer: exhausted ghost doesn't type through")
        // Chinese, no spaces.
        let zh = step(before: "我們明天", shown: "下午三點見面", typed: "下", fresh: "早上")
        check(zh == Outcome(how: .typeThrough, text: "午三點見面"), "steer: Chinese type-through")
    }
}
