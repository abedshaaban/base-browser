import AppKit
import SwiftUI

/// Film grain, tiled over a space's color (`SpaceTheme.grain`) and over the color picker's pad.
/// Fine specks of light and dark, so it reads the same on pale and deep colors.
struct GrainTexture: View {
    /// 0 is none, 1 the most a theme takes.
    var amount: Double

    var body: some View {
        if amount > 0 {
            Image(nsImage: Self.tile)
                .resizable(resizingMode: .tile)
                .opacity(min(max(amount, 0), 1) * 0.55)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Made once: the same pattern every time, so it doesn't shimmer as views are redrawn.
    @MainActor static let tile: NSImage = makeTile(side: 128)

    private static func makeTile(side: Int) -> NSImage {
        var seed: UInt32 = 0x9E37_79B9
        func next() -> UInt32 {
            // xorshift: quick, and the same specks on every launch.
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            return seed
        }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let random = next()
            let isLight = random & 1 == 0
            // Most specks faint, a few stronger: grain rather than static.
            let alpha = UInt8(min(255, Double((random >> 8) & 0xFF) * Double((random >> 16) & 0xFF) / 255 * 0.5))
            let value: UInt8 = isLight ? alpha : 0
            pixels[index] = value
            pixels[index + 1] = value
            pixels[index + 2] = value
            pixels[index + 3] = alpha
        }
        let image = pixels.withUnsafeMutableBytes { bytes -> CGImage? in
            CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
        guard let image else { return NSImage(size: NSSize(width: side, height: side)) }
        // At 2× so a speck is one pixel on a Retina screen.
        return NSImage(cgImage: image, size: NSSize(width: Double(side) / 2, height: Double(side) / 2))
    }
}
