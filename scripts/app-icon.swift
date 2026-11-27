#!/usr/bin/env swift
// Draws Base's app icon and writes the asset catalog's icon set:
//   swift scripts/app-icon.swift [output folder]   (default: Base/Resources/Assets.xcassets/AppIcon.appiconset)
// A lowercase "b" in white, a sidebar's bar and a round page, on the violet of the first space, with
// the film grain spaces can have. Drawn on macOS's icon grid: an 824-point rounded square, with its
// shadow, in a 1024-point canvas.

import AppKit
import CoreGraphics

let canvas = 1024.0
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)

/// macOS's icon shape: a rounded square whose corners ease into the sides (continuous corners, as
/// Apple draws them), corner radius 185.4 on the 824-point square.
func squircle(in rect: CGRect, radius r: Double = 185.4) -> CGPath {
    // One corner, from the edge before it to the edge after it: (along the edge before, along the
    // edge after), in radii from the corner. The same for each corner, turned.
    let start = (1.52866483, 0.0)
    let segments: [(to: (Double, Double), c1: (Double, Double)?, c2: (Double, Double)?)] = [
        ((0.66993427, 0.06549600), (1.08849323, 0), (0.86840689, 0.02185451)),
        ((0.63149399, 0.07491100), nil, nil),
        ((0.07491176, 0.63149399), (0.37282392, 0.16905899), (0.16906013, 0.37282401)),
        ((0, 1.52866483), (0.02185451, 0.86840701), (0, 1.08849299)),
    ]
    // Each corner, going round: where it is, the way back along the edge before, the way along the edge after.
    let corners: [(CGPoint, CGVector, CGVector)] = [
        (CGPoint(x: rect.maxX, y: rect.minY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1)),
        (CGPoint(x: rect.maxX, y: rect.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0)),
        (CGPoint(x: rect.minX, y: rect.maxY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1)),
        (CGPoint(x: rect.minX, y: rect.minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0)),
    ]
    let path = CGMutablePath()
    for (index, (corner, back, along)) in corners.enumerated() {
        func point(_ p: (Double, Double)) -> CGPoint {
            CGPoint(x: corner.x + (p.0 * back.dx + p.1 * along.dx) * r, y: corner.y + (p.0 * back.dy + p.1 * along.dy) * r)
        }
        if index == 0 {
            path.move(to: point(start))
        } else {
            path.addLine(to: point(start))
        }
        for segment in segments {
            if let c1 = segment.c1, let c2 = segment.c2 {
                path.addCurve(to: point(segment.to), control1: point(c1), control2: point(c2))
            } else {
                path.addLine(to: point(segment.to))
            }
        }
    }
    path.closeSubpath()
    return path
}

struct DrawingFailed: Error {
    let what: String
}

/// The value, or an error naming what couldn't be made.
func need<Value>(_ value: Value?, _ what: String) throws -> Value {
    guard let value else { throw DrawingFailed(what: what) }
    return value
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(
        srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255, alpha: alpha
    )
}

/// The same grain as the app's (`GrainTexture`): a fixed pattern, so every run draws the same icon.
func grain(size: Int) throws -> CGImage {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for index in 0 ..< size * size {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        let light = state & 1 == 0
        let alpha = UInt8(truncatingIfNeeded: state >> 8 & 0x3F)
        let value: UInt8 = light ? 255 : 0
        // Premultiplied.
        let v = UInt8(Int(value) * Int(alpha) / 255)
        pixels[index * 4 ..< index * 4 + 4] = [v, v, v, alpha]
    }
    let provider = try need(CGDataProvider(data: Data(pixels) as CFData), "grain data")
    return try need(CGImage(
        width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
        space: sRGB,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ), "grain image")
}

func drawIcon(_ context: CGContext) throws {
    let shape = squircle(in: plate)

    // The shadow under the plate, as on macOS's grid.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.3))
    context.addPath(shape)
    context.setFillColor(color(0x5B3FE0))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let space = sRGB
    // Violet, from deep at the bottom to light at the top.
    let base = try need(CGGradient(
        colorsSpace: space, colors: [color(0x3B1FB8), color(0x6A4BFF), color(0x9C86FF)] as CFArray,
        locations: [0, 0.55, 1]
    ), "gradient")
    context.drawLinearGradient(
        base, start: CGPoint(x: 300, y: plate.minY), end: CGPoint(x: 724, y: plate.maxY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    // A warm glow from the lower right and a cool one from the upper left, as a space's color pad.
    let warm = try need(CGGradient(colorsSpace: space, colors: [color(0xFF6FA8, 0.85), color(0xFF6FA8, 0)] as CFArray, locations: [0, 1]), "glow")
    context.drawRadialGradient(
        warm, startCenter: CGPoint(x: 860, y: 160), startRadius: 0, endCenter: CGPoint(x: 860, y: 160), endRadius: 560, options: []
    )
    let cool = try need(CGGradient(colorsSpace: space, colors: [color(0x5FD4FF, 0.55), color(0x5FD4FF, 0)] as CFArray, locations: [0, 1]), "glow")
    context.drawRadialGradient(
        cool, startCenter: CGPoint(x: 170, y: 880), startRadius: 0, endCenter: CGPoint(x: 170, y: 880), endRadius: 520, options: []
    )
    // Grain over the color.
    context.setAlpha(0.16)
    context.interpolationQuality = .none
    let tile = try grain(size: 256)
    for x in stride(from: 0.0, to: canvas, by: 512) {
        for y in stride(from: 0.0, to: canvas, by: 512) {
            context.draw(tile, in: CGRect(x: x, y: y, width: 512, height: 512))
        }
    }
    context.setAlpha(1)
    // A thin light edge along the top, as light catching it.
    context.addPath(shape)
    context.setStrokeColor(color(0xFFFFFF, 0.25))
    context.setLineWidth(4)
    context.strokePath()
    context.restoreGState()

    // The "b": a bar (the sidebar) and a ring (the page), stroked as one shape so they join
    // cleanly. 368 points wide and 536 high, in the middle of the canvas (y goes up).
    let stroke = 104.0
    let ringRadius = 132.0
    let top = 780.0, bottom = 244.0
    let ring = CGPoint(x: 512, y: bottom + ringRadius + stroke / 2)
    let barX = ring.x - ringRadius
    let glyph = CGMutablePath()
    glyph.addEllipse(in: CGRect(x: ring.x - ringRadius, y: ring.y - ringRadius, width: 2 * ringRadius, height: 2 * ringRadius))
    glyph.move(to: CGPoint(x: barX, y: ring.y))
    glyph.addLine(to: CGPoint(x: barX, y: top - stroke / 2))
    let outline = glyph.copy(strokingWithWidth: stroke, lineCap: .round, lineJoin: .round, miterLimit: 10)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x1A0B5E, 0.35))
    context.addPath(outline)
    context.setFillColor(color(0xFFFFFF))
    context.fillPath(using: .winding)
    context.restoreGState()
}

func render(size: Int) throws -> Data {
    let context = try need(CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), "canvas")
    context.interpolationQuality = .high
    context.scaleBy(x: Double(size) / canvas, y: Double(size) / canvas)
    try drawIcon(context)
    let rep = NSBitmapImageRep(cgImage: try need(context.makeImage(), "image"))
    return try need(rep.representation(using: .png, properties: [:]), "PNG")
}

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Base/Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(size: points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: output.appendingPathComponent("Contents.json"))
FileHandle.standardOutput.write(Data("Wrote \(output.path)\n".utf8))
