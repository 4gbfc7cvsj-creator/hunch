import Testing
@testable import HunchCore

/// "Open Docs' Settings" posts keys at the system level: they must only go to Docs (code-review-3 P1-3).
struct DocsBrailleHintSafetyTests {
    @Test func sendsOnlyToTheDocsBoxStillInFront() {
        #expect(DocsBrailleHint.maySend(frontPID: 42, docsPID: 42, stillDocsBox: true, secureInput: false))
        // Another app came to the front (Cmd-Tab to a login form) during the steps.
        #expect(!DocsBrailleHint.maySend(frontPID: 7, docsPID: 42, stillDocsBox: true, secureInput: false))
        #expect(!DocsBrailleHint.maySend(frontPID: nil, docsPID: 42, stillDocsBox: true, secureInput: false))
        // Focus left Docs' box (another field, or a secure one) in the same browser.
        #expect(!DocsBrailleHint.maySend(frontPID: 42, docsPID: 42, stillDocsBox: false, secureInput: false))
        // Something holds secure input (a password field anywhere).
        #expect(!DocsBrailleHint.maySend(frontPID: 42, docsPID: 42, stillDocsBox: true, secureInput: true))
    }

    /// The card's steps are Docs' (Tools → Accessibility): not for Slides or Drawings, which share the box.
    @Test func docsDocumentsOnly() {
        #expect(DocsBrailleHint.isDocsDocument(windowTitle: "Trip plan - Google Docs"))
        #expect(DocsBrailleHint.isDocsDocument(windowTitle: nil))
        #expect(!DocsBrailleHint.isDocsDocument(windowTitle: "Q3 review - Google Slides"))
        #expect(!DocsBrailleHint.isDocsDocument(windowTitle: "Untitled drawing - Google Drawings"))
    }
}
