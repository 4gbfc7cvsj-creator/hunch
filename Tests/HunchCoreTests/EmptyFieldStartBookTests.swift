import CoreGraphics
import Testing
@testable import HunchCore

/// The empty-field starts kept per app or site and field shape (`EmptyFieldStartBook`).
struct EmptyFieldStartBookTests {
    private func start(_ left: CGFloat, top: CGFloat = 6, height: CGFloat = 16, fromHost: Bool? = nil) -> EmptyFieldStart {
        var s = EmptyFieldStart(left: left, top: top, caretHeight: height)
        s.fromHost = fromHost
        return s
    }

    /// Whether `book` keeps `start` for `key` (`note` is mutating, so not inside `#expect`).
    private func kept(_ book: inout EmptyFieldStartBook, _ start: EmptyFieldStart, for key: String) -> Bool {
        book.note(start, for: key)
    }

    @Test func keyIsAppSiteAndShape() {
        let composer = CGRect(x: 0, y: 0, width: 600, height: 40)
        let search = CGRect(x: 0, y: 0, width: 200, height: 24)
        #expect(EmptyFieldStartBook.key(bundleID: "com.example.chat", urlHost: nil, field: composer)
            == "com.example.chat||15x3")
        #expect(EmptyFieldStartBook.key(bundleID: "com.example.browser", urlHost: "example.com", field: search)
            == "com.example.browser|example.com|5x2")
    }

    @Test func keepsANewStart() {
        var book = EmptyFieldStartBook()
        let k = kept(&book, start(8), for: "a")
        #expect(k)
        #expect(book["a"] == start(8))
    }

    @Test func aMoveUnderAPointIsNotKept() {
        var book = EmptyFieldStartBook(["a": start(8)])
        let small = kept(&book, start(8.5, top: 6.5, height: 16.5), for: "a")
        #expect(!small)
        #expect(book["a"] == start(8))
        let left = kept(&book, start(9), for: "a")
        let top = kept(&book, start(9, top: 8), for: "a")
        let height = kept(&book, start(9, top: 8, height: 18), for: "a")
        #expect(left && top && height)
    }

    @Test func aMeasuredStartNeverReplacesTheHosts() {
        var book = EmptyFieldStartBook(["a": start(8, fromHost: true)])
        let measured = kept(&book, start(20, fromHost: false), for: "a")
        let unknown = kept(&book, start(20), for: "a")
        let host = kept(&book, start(20, fromHost: true), for: "a")
        #expect(!measured && !unknown && host)
        // A host's start replaces a measured one.
        var other = EmptyFieldStartBook(["b": start(8, fromHost: false)])
        let replaced = kept(&other, start(20, fromHost: true), for: "b")
        #expect(replaced)
    }

    @Test func fullBookForgetsOneOtherStart() {
        var starts: [String: EmptyFieldStart] = [:]
        for i in 0...EmptyFieldStartBook.capacity { starts["k\(i)"] = start(8) }
        var book = EmptyFieldStartBook(starts)
        #expect(book.starts.count == EmptyFieldStartBook.capacity + 1)
        let added = kept(&book, start(30), for: "new")
        #expect(added)
        #expect(book.starts.count == EmptyFieldStartBook.capacity + 1)
        #expect(book["new"] == start(30))
        // Updating a start already kept still makes room first, as the app always did.
        var full = EmptyFieldStartBook(starts)
        let updated = kept(&full, start(30), for: "k0")
        #expect(updated)
        #expect(full.starts.count == EmptyFieldStartBook.capacity)
    }
}
