import Testing
@testable import HunchFocus

@Test func smartComposeSuggestionIsFound() {
    // Live 2026-12-02 (signature made up).
    let after = " questions\ntab\n--\nAlex Morgan"
    let n = GmailSmartCompose.leakedLength(after: after, host: "mail.google.com")
    #expect(n.map { String(after.dropFirst($0)) } == "--\nAlex Morgan")
    #expect(GmailSmartCompose.leakedLength(after: " questions\ntab", host: "mail.google.com") == 14)
}

@Test func ordinaryTextAfterTheCaretStays() {
    #expect(GmailSmartCompose.leakedLength(after: "\n--\nAlex Morgan", host: "mail.google.com") == nil)
    #expect(GmailSmartCompose.leakedLength(after: " rest of my line\nnext line", host: "mail.google.com") == nil)
    #expect(GmailSmartCompose.leakedLength(after: "", host: "mail.google.com") == nil)
    // Another site: a line that happens to read "tab" is the user's.
    #expect(GmailSmartCompose.leakedLength(after: " questions\ntab\n", host: "docs.google.com") == nil)
}
