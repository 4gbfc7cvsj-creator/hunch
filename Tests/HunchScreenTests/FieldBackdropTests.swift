import CoreGraphics
import HunchCore
import Testing
@testable import HunchScreen

@Test func dominantColorIgnoresPlaceholderInk() {
    // 80% Discord-dark fill, 20% light gray placeholder text.
    var bytes: [UInt8] = []
    for i in 0..<100 { bytes += i < 80 ? [34, 36, 40, 255] : [140, 142, 148, 255] }
    let c = FieldBackdrop.dominant(bytes, count: 100)
    #expect(c != nil)
    #expect(abs((c?.red ?? 0) - 34.0 / 255) < 0.01)
    #expect((c?.luminance ?? 1) < 0.2)
}

@Test func noDominantColorInBusyPixels() {
    var bytes: [UInt8] = []
    for i in 0..<100 { bytes += [UInt8(i * 2), UInt8(255 - i * 2), 0, 255] }
    #expect(FieldBackdrop.dominant(bytes, count: 100) == nil)
}
