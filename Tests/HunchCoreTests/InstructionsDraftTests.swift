import Testing
@testable import HunchCore

/// The Tone/Notes box in Settings → Apps keeps its own draft; it must follow a saved value that changes
/// under it (restore built-in settings, reset an app) but never undo the user's typing (code-review-3 P1-2).
struct InstructionsDraftTests {
    @Test func restoreReplacesStaleDraft() {
        // Edited Notes, then "Restore built-in settings": the saved value is the preset again.
        #expect(InstructionsDraft.resync(draft: "my edited notes", own: "Preset notes.", inherited: nil) == "Preset notes.")
    }

    @Test func resetAppFollowsCategoryAgain() {
        // An app's own text removed ("Reset to built-in behavior"): show the category's text.
        #expect(InstructionsDraft.resync(draft: "app text", own: nil, inherited: "Category text") == "Category text")
        #expect(InstructionsDraft.resync(draft: "app text", own: nil, inherited: nil) == "")
    }

    @Test func typingIsNeverUndone() {
        // Each keystroke saves; the saved value then matches the draft.
        #expect(InstructionsDraft.resync(draft: "Keep it short", own: "Keep it short", inherited: nil) == nil)
        #expect(InstructionsDraft.resync(draft: "Keep it short ", own: "Keep it short ", inherited: "x") == nil)
        // Cleared box or text equal to the inherited one saves nil: the draft stays as typed.
        #expect(InstructionsDraft.resync(draft: "", own: nil, inherited: "Category text") == nil)
        #expect(InstructionsDraft.resync(draft: "Category text\n", own: nil, inherited: "Category text") == nil)
    }
}
