import CoreGraphics
import Foundation
import HunchCore

/// The color a text box is filled with, read off the screen, for hosts that report no colors (the
/// new Discord's empty box): chips drawn over the box then match it, dark on a dark box, instead of
/// following the system's light or dark setting.
public enum FieldBackdrop {
    /// The box's dominant color: `field` (AppKit global) captured from the window of `pid`. Nil
    /// without screen recording, a fitting window, or one clear majority color.
    public static func sample(pid: pid_t, field: CGRect, ownPid: pid_t) async -> RGBAColor? {
        // A band through the box's middle, inset from the rounded corners and border.
        let inset = field.insetBy(dx: min(12, field.width / 4), dy: min(8, field.height / 4))
        guard inset.width >= 24, inset.height >= 4,
              let strip = await TextCalibrationProbe.capture(pid: pid, strip: inset, anchor: CGPoint(x: inset.midX, y: inset.midY),
                                                             ownPid: ownPid, minWidth: 24, label: "backdrop", clipToWindow: true),
              let pixels = TextCalibrationProbe.rgba(strip.image) else { return nil }
        return dominant(pixels.bytes, count: pixels.width * pixels.height)
    }

    /// The most common color in RGBX pixels (sRGB), grouped in steps of 8 per channel, when it covers
    /// at least `minShare` of them (placeholder text and icons are the minority); the average of
    /// that group.
    public static func dominant(_ bytes: [UInt8], count: Int, minShare: Double = 0.4) -> RGBAColor? {
        guard count > 0, bytes.count >= count * 4 else { return nil }
        var groups: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        for i in 0..<count {
            let r = Int(bytes[i * 4]), g = Int(bytes[i * 4 + 1]), b = Int(bytes[i * 4 + 2])
            let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
            let old = groups[key] ?? (0, 0, 0, 0)
            groups[key] = (old.n + 1, old.r + r, old.g + g, old.b + b)
        }
        guard let top = groups.values.max(by: { $0.n < $1.n }), Double(top.n) >= Double(count) * minShare else { return nil }
        let n = CGFloat(top.n) * 255
        return RGBAColor(red: CGFloat(top.r) / n, green: CGFloat(top.g) / n, blue: CGFloat(top.b) / n)
    }
}
