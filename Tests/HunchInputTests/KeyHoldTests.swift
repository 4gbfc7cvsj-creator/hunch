import Foundation
import HunchCore
import Testing
@testable import HunchInput

// Holding the user's keys while a fix goes in, and the catch-up shortcut's consume rule.

@Test func heldKeysComeBackInOrder() {
    var q = KeyHoldQueue<String>()
    let r1 = q.userKey("a")
    #expect(!r1)                      // idle: nothing held
    q.begin(now: 0)
    let r2 = q.userKey("a")
    #expect(r2)
    let r3 = q.userKey("b")
    #expect(r3)
    let out = q.release(now: 10)
    #expect(out.map(\.event) == ["a", "b"])
    #expect(q.mode == .draining(lastOrder: out.last!.order, since: 10))
    // Typed while the replays are on their way: held until the last one passed.
    let r4 = q.userKey("c")
    #expect(r4)
    let r5 = q.replayPassed(order: out[0].order, now: 11)
    #expect(r5.isEmpty)
    let next = q.replayPassed(order: out[1].order, now: 12)
    #expect(next.map(\.event) == ["c"])
    let r6 = q.replayPassed(order: next[0].order, now: 13)
    #expect(r6.isEmpty)
    #expect(q.mode == .idle)
}

@Test func releaseWithNothingHeldGoesIdle() {
    var q = KeyHoldQueue<String>()
    q.begin(now: 0)
    let r7 = q.release(now: 1)
    #expect(r7.isEmpty)
    #expect(q.mode == .idle)
    let r8 = q.release(now: 2)
    #expect(r8.isEmpty)            // releasing twice is harmless
}

@Test func holdNeverOutlastsItsLimit() {
    var q = KeyHoldQueue<String>()
    q.begin(now: 0, maxDuration: 10_000_000_000)  // asked for 10 s, capped
    _ = q.userKey("a")
    let r9 = q.tick(now: KeyHoldQueue<String>.maxHoldNanoseconds - 1)
    #expect(r9.isEmpty)
    let r10 = q.tick(now: KeyHoldQueue<String>.maxHoldNanoseconds)
    #expect(r10.map(\.event) == ["a"])
    // A replay that never comes back doesn't keep keys forever.
    _ = q.userKey("b")
    let r11 = q.tick(now: KeyHoldQueue<String>.maxHoldNanoseconds * 3)
    #expect(r11.map(\.event) == ["b"])
    #expect(q.mode == .idle)
}

@Test func aHoldStartedMidReplayKeepsTypingOrder() {
    var q = KeyHoldQueue<String>()
    q.begin(now: 0)
    _ = q.userKey("k")    // the catch-up key pressed again while the first fix ran
    _ = q.userKey("x")
    let out = q.release(now: 1)
    // The replayed "k" starts a new hold; "x" is still on its way and comes back held.
    q.begin(now: 2)
    let r12 = q.userKey("y")
    #expect(r12)
    let r13 = q.replayArrived(order: out[1].order, event: "x")
    #expect(r13)
    let r14 = q.release(now: 3)
    #expect(r14.map(\.event) == ["x", "y"])
}

@Test func catchUpKeyIsConsumedOnlyWhileAFixWaits() {
    let chord = KeyChord(keyCode: 3, modifiers: 0x100000 | 0x80000)
    var bindings = AcceptBindings()
    bindings.catchUp = chord
    #expect(ArbiterRules.shortcut(for: chord, bindings: bindings) == .catchUp)
    #expect(TapRules.globalShortcutChords(bindings).contains(chord))
    let waiting = TapRules.decide(ghostVisible: false, editableFocus: true, chord: chord, snapshot: nil,
                                  bindings: bindings, now: 0, maxAgeTicks: 1, catchUpWaiting: true)
    #expect(waiting == .shortcut(.catchUp))
    let idle = TapRules.decide(ghostVisible: false, editableFocus: true, chord: chord, snapshot: nil,
                               bindings: bindings, now: 0, maxAgeTicks: 1, catchUpWaiting: false)
    #expect(idle == .passThrough)  // nothing waiting: the key reaches the app
    #expect(TapRules.gate(waiting, catchUpWaiting: true) == .shortcut(.catchUp))
    #expect(TapRules.gate(waiting, catchUpWaiting: false) == .passThrough)
    #expect(TapRules.shortcutConsumed(.catchUp, editableFocus: true, catchUpWaiting: true))
    #expect(!TapRules.shortcutConsumed(.catchUp, editableFocus: true, catchUpWaiting: false))
    #expect(!TapRules.shortcutConsumed(.catchUp, editableFocus: false, catchUpWaiting: true))
}

@Test func catchUpIsUnsetAndDroppedOnLoad() throws {
    #expect(AcceptBindings().catchUp == nil)
    let old = try JSONDecoder().decode(AcceptBindings.self, from: Data(#"{"word":null}"#.utf8))
    #expect(old.catchUp == nil)
    var b = AcceptBindings()
    b.catchUp = KeyChord(keyCode: 3, modifiers: 0x100000)
    let back = try JSONDecoder().decode(AcceptBindings.self, from: JSONEncoder().encode(b))
    #expect(back.catchUp == nil)  // retired: a saved key is ignored
}

@Test func revertKeyIsConsumedOnlyWhileAFixCanBePutBack() {
    let chord = KeyChord.controlShiftZ
    let bindings = AcceptBindings(revertFix: chord)  // retired: unbound by default
    #expect(ArbiterRules.shortcut(for: chord, bindings: bindings) == .revertFix)
    #expect(TapRules.globalShortcutChords(bindings).contains(chord))
    let waiting = TapRules.decide(ghostVisible: false, editableFocus: true, chord: chord, snapshot: nil,
                                  bindings: bindings, now: 0, maxAgeTicks: 1, revertWaiting: true)
    #expect(waiting == .shortcut(.revertFix))
    let idle = TapRules.decide(ghostVisible: false, editableFocus: true, chord: chord, snapshot: nil,
                               bindings: bindings, now: 0, maxAgeTicks: 1, catchUpWaiting: true, revertWaiting: false)
    #expect(idle == .passThrough)
    #expect(TapRules.gate(.shortcut(.revertFix), catchUpWaiting: false, revertWaiting: false) == .passThrough)
    #expect(!TapRules.shortcutConsumed(.revertFix, editableFocus: false, revertWaiting: true))
}

@Test func revertKeySurvivesSavingAndClearing() throws {
    var b = AcceptBindings()
    b.revertFix = nil
    let back = try JSONDecoder().decode(AcceptBindings.self, from: JSONEncoder().encode(b))
    #expect(back.revertFix == nil)  // cleared stays cleared
    let old = try JSONDecoder().decode(AcceptBindings.self, from: Data("{}".utf8))
    #expect(old.revertFix == nil)  // retired: unbound by default
}

@Test func backspaceUndoGateSinglePress() {
    var g = BackspaceUndoGate()
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 0) == .none)   // not armed
    g.arm(true)
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 0) == .undo)
    #expect(g.decide(plainBackspace: false, autorepeat: false, now: 0) == .none)
    g.apply(.none, now: 0)
    #expect(!g.armed)
}

@Test func backspaceUndoGateDoubleTap() {
    let ms: UInt64 = 1_000_000
    var g = BackspaceUndoGate()
    g.arm(true, doubleTapMilliseconds: 300)
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 1000 * ms) == .firstTap)
    g.apply(.firstTap, now: 1000 * ms)
    #expect(g.armed)
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 1250 * ms) == .undo)
    #expect(g.decide(plainBackspace: true, autorepeat: true, now: 1250 * ms) == .none)   // held down
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 1301 * ms) == .none)  // too slow
    g.apply(.none, now: 1301 * ms)
    #expect(!g.armed)

    g.arm(true, doubleTapMilliseconds: 300)
    g.apply(.firstTap, now: 0)
    g.apply(.undo, now: 100 * ms)
    #expect(!g.armed)
}

@Test func backspaceUndoGateTripleTap() {
    let ms: UInt64 = 1_000_000
    var g = BackspaceUndoGate()
    g.arm(true, doubleTapMilliseconds: 300, followUps: 1)
    g.apply(.firstTap, now: 0)
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 200 * ms) == .undo)
    g.apply(.undo, now: 200 * ms)
    #expect(g.armed)                                                          // a third press may follow
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 450 * ms) == .undo)  // within 300 of the 2nd
    #expect(g.decide(plainBackspace: true, autorepeat: false, now: 600 * ms) == .none)
    g.apply(.undo, now: 450 * ms)
    #expect(!g.armed)

    g.arm(true, doubleTapMilliseconds: 0, followUps: 1)                      // single press: no stages
    #expect(g.followUps == 0)
}

@Test func givenBackCommandZGoesAheadOfKeysTypedAfterIt() {
    // Command+Z taken (keys held since), then "a" typed; the undo can't run: the app must see
    // Command+Z first, or it would undo the "a" (review 5 U2).
    var q = KeyHoldQueue<String>()
    q.begin(now: 0)
    let z = q.reserveOrder()
    let heldA = q.userKey("a")
    #expect(heldA)
    let heldZ = q.insert(order: z, event: "cmd-z")
    #expect(heldZ)
    let out = q.release(now: 5)
    #expect(out.map(\.event) == ["cmd-z", "a"])
    // No hold running: not held, the caller posts it.
    var idle = KeyHoldQueue<String>()
    let o = idle.reserveOrder()
    let heldIdle = idle.insert(order: o, event: "cmd-z")
    #expect(!heldIdle)
}

@Test func keysWaitForBothTheAcceptAndTheEdit() {
    var q = KeyHoldQueue<String>()
    q.begin(.accept, now: 0)
    let held = q.userKey(",")
    #expect(held)
    // Autocorrect letting go of a hold it doesn't have changes nothing.
    #expect(q.release(.edit, now: 1).isEmpty)
    #expect(q.isHeld(by: .accept) && !q.isHeld(by: .edit))
    q.begin(.edit, now: 2)
    #expect(q.release(.accept, now: 3).isEmpty)   // the edit still needs them
    #expect(q.isHeld(by: .edit))
    #expect(q.release(.edit, now: 4).map(\.event) == [","])
}

@Test func anExpiredAcceptHoldLeavesTheEditsHold() {
    var q = KeyHoldQueue<String>()
    q.begin(.accept, now: 0, maxDuration: 100)
    q.begin(.edit, now: 50, maxDuration: 200)
    _ = q.userKey("a")
    #expect(q.tick(now: 120).isEmpty)
    #expect(!q.isHeld(by: .accept) && q.isHeld(by: .edit))
    #expect(q.tick(now: 250).map(\.event) == ["a"])
    #expect(!q.isHeld(by: .edit))
}

@Test func quickTabsAndACommaStayInTypingOrder() {
    // Tab (accepted), then Tab and "," before its text is in.
    var q = KeyHoldQueue<String>()
    q.begin(.accept, now: 0)
    _ = q.userKey("tab")
    _ = q.userKey(",")
    let out = q.release(.accept, now: 1)
    #expect(out.map(\.event) == ["tab", ","])
    // The replayed Tab accepts the next word: "," waits for that one too.
    q.begin(.accept, now: 2)
    #expect(q.replayPassed(order: out[0].order, now: 2).isEmpty)
    let again = q.replayArrived(order: out[1].order, event: ",")
    #expect(again)
    #expect(q.release(.accept, now: 3).map(\.event) == [","])
}
