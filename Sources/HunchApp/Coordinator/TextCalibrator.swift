import Foundation
import HunchCore
import HunchScreen
import HunchSession

/// Measures the host's painted text per line style (app + caret height + font size) for the
/// coordinator, so ghosts sit on the host's baseline in its face and size. One line style in one app:
/// chat boxes get a new field identity per message, so keying by field would start every message
/// unmeasured. Measurements are saved (`CalibrationStore`) and used until this session measures again.
@MainActor
final class TextCalibrator {
    typealias Key = CalibrationStore.Key

    struct Hooks {
        /// The text before the caret in the field last read.
        var latestBefore: () -> (field: FieldID, before: String)? = { nil }
        /// A new measurement for `key` is in: redraw a ghost drawn in that line style.
        var measured: (Key) -> Void = { _ in }
    }

    var hooks = Hooks()

    private let probe = TextCalibrationProbe()
    /// Measured in this session. Saved measurements (`store`) are used until then.
    private var calibrations: [Key: TextCalibration] = [:]
    private let store: CalibrationStore
    private var attempts: [Key: CalibrationRetry] = [:]
    /// Line styles whose last measurement suggested a size correction not yet confirmed: measured
    /// once more this session.
    private var confirmingSize: Set<Key> = []
    private var calibrating: Task<Void, Never>?

    init(store: CalibrationStore) {
        self.store = store
    }

    /// The line style `ghost` is drawn in; nil until its caret is at least derived.
    static func key(for ghost: GhostState) -> Key? {
        key(bundleID: ghost.app.bundleID, geometry: ghost.geometry)
    }

    static func key(bundleID: String, geometry: CaretGeometry) -> Key? {
        guard geometry.quality >= .derived else { return nil }
        let size = geometry.font?.pointSize ?? 0
        return Key(bundleID: bundleID, caretHeight: Int(geometry.caretRect.height.rounded()),
                   fontSize: Int((size * 2).rounded()), fontTag: FaceChoiceBook.fontTag(geometry.font))
    }

    /// This session's measurement for `key`, else the saved one.
    func calibration(for key: Key) -> TextCalibration? {
        calibrations[key] ?? store.calibration(for: key)
    }

    func measuredThisSession(_ key: Key) -> Bool {
        calibrations[key] != nil
    }

    /// A saved measurement is drawn with right away and still re-measured once per session (twice
    /// when a size correction needs confirming).
    func wantsMeasuring(_ key: Key) -> Bool {
        calibrations[key] == nil || confirmingSize.contains(key)
    }

    /// Measures the host's painted text once per line style per session (bursts of 3 tries 2 s
    /// apart, a new burst 30 s after a failed one; `CalibrationRetry`), saves it, then redraws.
    func calibrate(_ ghost: GhostState, key: Key) {
        guard calibrating == nil else { DrawDebugLog.note("calibrate waiting: previous still running"); return }
        // Not enough typed text inside the field yet: wait without spending an attempt.
        guard TextCalibrationProbe.hasRoom(caretRect: ghost.geometry.caretRect, fieldFrame: ghost.geometry.fieldFrame)
        else { return }
        // The typed text on the caret's line: what the capture should show (match and verify).
        guard let before = hooks.latestBefore(), before.field == ghost.field else { return }
        let lineText = String(before.before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        guard lineText.contains(where: { !$0.isWhitespace }) else { return }
        var retry = attempts[key] ?? CalibrationRetry()
        guard retry.begin(at: .now) else { return }
        if attempts.count > 256 { attempts.removeAll() }
        attempts[key] = retry
        let probe = self.probe
        let caret = ghost.geometry.caretRect
        let fieldFrame = ghost.geometry.fieldFrame
        let pid = ghost.app.pid
        let font = ghost.geometry.font
        calibrating = Task { [weak self] in
            let measured = await probe.measure(pid: pid, caretRect: caret, fieldFrame: fieldFrame,
                                             lineText: lineText, font: font,
                                             ownPid: ProcessInfo.processInfo.processIdentifier)
            guard let self else { return }
            self.calibrating = nil
            guard let measured else { return }
            let previous = self.calibration(for: key)
            let result = measured.decided(previous: previous)
            self.noteFaceChange(app: ghost.app.bundleID, key: key, from: previous?.faceChoice ?? .none, to: result)
            if result.needsConfirmation { self.confirmingSize.insert(key) } else { self.confirmingSize.remove(key) }
            if self.calibrations.count > 256 { self.calibrations.removeAll() }
            self.calibrations[key] = result
            self.store.save(result, for: key)
            self.hooks.measured(key)
        }
    }

    /// Alignment check log: a face pick or size correction applied or cleared for a line style.
    private func noteFaceChange(app: String, key: Key, from old: FaceChoice, to new: TextCalibration) {
        let choice = new.faceChoice
        let size = String(format: "%.1f", Double(key.fontSize) / 2)
        let host = new.hostXHeight.map { String(format: "%.2f", $0) } ?? "nil"
        let logKey = "change|\(app)|\(key.fontSize)"
        if old != choice {
            AlignmentCheckLog.note("correction app=\(app) size=\(size) face=\(old.family ?? "default")→\(choice.family ?? "default") "
                + String(format: "sizeFactor=%.3f→%.3f", old.sizeFactor, choice.sizeFactor) + " x(host)=\(host)", key: logKey)
        } else if new.needsConfirmation, let s = new.sizeSuggestion {
            AlignmentCheckLog.note("pending app=\(app) size=\(size) suggests sizeFactor=" + String(format: "%.3f", s)
                + " x(host)=\(host), measuring again to confirm", key: logKey)
        }
    }
}
