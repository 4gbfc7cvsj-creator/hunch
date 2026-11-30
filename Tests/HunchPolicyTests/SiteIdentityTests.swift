import Foundation
import Testing
@testable import HunchPolicy

struct SiteIdentityTests {
    let base = URL(string: "https://docs.example.com/")!

    @Test func labelsWrapAtDotsWithoutWwwOrWildcard() {
        #expect(SiteIdentity.label(forPattern: "docs.google.com") == "docs.\u{200B}google.\u{200B}com")
        #expect(SiteIdentity.label(forPattern: "www.example.com") == "example.\u{200B}com")
        #expect(SiteIdentity.label(forPattern: "*.example.com") == "example.\u{200B}com")
        // "www.com" is the whole host, not a prefix.
        #expect(SiteIdentity.label(forPattern: "www.com") == "www.\u{200B}com")
    }

    @Test func hostOfPattern() {
        #expect(SiteIdentity.host(ofPattern: "*.Example.com") == "example.com")
        #expect(SiteIdentity.host(ofPattern: "github.com") == "github.com")
        #expect(SiteIdentity.host(ofPattern: "localhost") == nil)
    }

    @Test func hostilePatternsAreNotHosts() {
        for bad in ["good.com@evil.com", "a.com#x", "a.com?x=1", "a.com:8080", "a.com\\b", "..com", "a..com",
                    "-a.com", "a-.com", "a.com.", ".a.com", "a b.com", "a.com/x"] {
            #expect(SiteIdentity.host(ofPattern: bad) == nil, "\(bad)")
            #expect(KnownPlacesStore.siteKey(fromInput: bad) == nil, "\(bad)")
        }
        #expect(SiteIdentity.host(ofPattern: "b\u{FC}cher.de") == "b\u{FC}cher.de")
        #expect(SiteIdentity.host(ofPattern: "my-site.co.uk") == "my-site.co.uk")
    }

    @Test func privateHostsAreNotFetched() {
        for local in ["localhost", "printer.local", "nas.lan", "10.0.0.2", "192.168.1.1", "172.20.0.1", "127.0.0.1",
                      "169.254.3.4", "100.100.1.1", "router.home.arpa"] {
            #expect(!SiteIdentity.isPublicHost(local), "\(local)")
        }
        for site in ["example.com", "8.8.8.8", "172.32.0.1", "docs.google.com"] {
            #expect(SiteIdentity.isPublicHost(site), "\(site)")
        }
    }

    @Test func readsIconsManifestAndShortName() {
        let html = """
        <html><head>
        <link rel="icon" href="/favicon-32.png" sizes="32x32">
        <LINK REL='apple-touch-icon' HREF='/touch.png'>
        <link rel="icon" type="image/svg+xml" href="/logo.svg">
        <link rel="manifest" href="/app.webmanifest">
        <meta name="apple-mobile-web-app-title" content="Docs">
        <meta property="og:site_name" content="Example Docs &amp; Sheets">
        </head><body><link rel="icon" href="/late.png"></body></html>
        """
        let page = SiteIdentity.parsePage(html, base: base)
        #expect(page.manifest == URL(string: "https://docs.example.com/app.webmanifest"))
        #expect(page.icons == [
            .init(url: URL(string: "https://docs.example.com/favicon-32.png")!, size: 32),
            .init(url: URL(string: "https://docs.example.com/touch.png")!, size: 180),
        ])
        #expect(page.shortName == "Docs")
    }

    @Test func siteNameFallsBackAndRejectsLongTitles() {
        let og = SiteIdentity.parsePage(#"<meta property="og:site_name" content="GitHub">"#, base: base)
        #expect(og.shortName == "GitHub")
        let long = SiteIdentity.parsePage(
            #"<meta name="application-name" content="The best place to write documents together">"#, base: base)
        #expect(long.shortName == nil)
    }

    @Test func manifestShortNameAndIcons() {
        let json = """
        {"name": "Example Documents Online", "short_name": "Docs",
         "icons": [{"src": "i/192.png", "sizes": "192x192"}, {"src": "i/48.png", "sizes": "48x48"},
                   {"src": "i/any.svg", "sizes": "any", "type": "image/svg+xml"}]}
        """
        let manifest = SiteIdentity.parseManifest(Data(json.utf8), base: URL(string: "https://docs.example.com/m/app.json")!)
        #expect(manifest.shortName == "Docs")
        #expect(manifest.icons.map(\.url.absoluteString) == ["https://docs.example.com/m/i/192.png",
                                                            "https://docs.example.com/m/i/48.png"])
        let nameOnly = SiteIdentity.parseManifest(Data(#"{"name": "Slack"}"#.utf8), base: base)
        #expect(nameOnly.shortName == "Slack")
    }

    @Test func triesTheBestSizeFirstThenFavicon() {
        let c: [SiteIdentity.IconCandidate] = [
            .init(url: URL(string: "https://a.com/16.png")!, size: 16),
            .init(url: URL(string: "https://a.com/unknown.png")!, size: nil),
            .init(url: URL(string: "https://a.com/512.png")!, size: 512),
            .init(url: URL(string: "https://a.com/180.png")!, size: 180),
            .init(url: URL(string: "https://a.com/32.png")!, size: 32),
        ]
        #expect(SiteIdentity.iconsToTry(c, host: "a.com").map(\.lastPathComponent)
                == ["180.png", "512.png", "32.png", "16.png", "unknown.png", "favicon.ico"])
    }
}
