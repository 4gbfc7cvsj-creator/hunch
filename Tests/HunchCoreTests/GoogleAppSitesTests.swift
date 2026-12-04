import Testing
@testable import HunchCore

@Test func googleAppsGetTheirOwnSites() {
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/document/d/abc/edit") == "docs.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/spreadsheets/d/abc/edit") == "sheets.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/presentation/d/abc/edit") == "slides.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/forms/d/e/abc/viewform") == "forms.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/a/example.com/spreadsheets/d/abc") == "sheets.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/spreadsheets/u/1/d/abc") == "sheets.google.com")
    #expect(GoogleAppSites.site(host: "docs.google.com", path: "/") == "docs.google.com")
    #expect(GoogleAppSites.site(host: "mail.google.com", path: "/spreadsheets/") == "mail.google.com")
}
