#!/usr/bin/env swift
// Draws the PulseDeck app icon and writes Resources/AppIcon.icns (via iconutil).
//
// Two stage beams, cyan and magenta, cross and turn white where they meet: two clips mixed on one screen.
//
//   swift scripts/make-icon.swift              # writes Resources/AppIcon.icns
//   swift scripts/make-icon.swift preview.png  # also writes the 1024 px artwork
import AppKit
import SwiftUI

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func context(_ px: Int) -> CGContext {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}

func plate(inset: CGFloat) -> CGPath {
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824).insetBy(dx: inset, dy: inset)
    return RoundedRectangle(cornerRadius: 185 - inset, style: .continuous).path(in: rect).cgPath
}

func fill(_ c: CGContext, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    c.drawLinearGradient(gradient, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

/// A beam from a 52-unit wide lamp at `lamp` down to the floor between x = `left` and x = `right`.
func beam(_ c: CGContext, lamp: CGPoint, left: CGFloat, right: CGFloat, floor: CGFloat = 950, _ bright: Int, _ dim: Int) {
    c.saveGState()
    c.addLines(between: [CGPoint(x: lamp.x - 26, y: lamp.y), CGPoint(x: left, y: floor),
                         CGPoint(x: right, y: floor), CGPoint(x: lamp.x + 26, y: lamp.y)])
    c.closePath()
    c.clip()
    fill(c, [color(bright), color(bright), color(dim)], from: lamp, to: CGPoint(x: (left + right) / 2, y: floor))
    c.restoreGState()
}

/// The 1024 px artwork, on Apple's icon grid (824 px plate), y down.
let artwork: CGImage = {
    let c = context(1024)
    c.translateBy(x: 0, y: 1024)
    c.scaleBy(x: 1, y: -1)
    c.saveGState()
    c.addPath(plate(inset: 0))
    c.clip()
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(c, [color(0x1B1230), color(0x07070D)], from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924))
    c.setBlendMode(.screen)   // light adds up: white where the beams cross
    beam(c, lamp: CGPoint(x: 250, y: 90), left: 470, right: 1010, 0x39E7FF, 0x299AAB)
    beam(c, lamp: CGPoint(x: 774, y: 90), left: 14, right: 554, 0xFF00B8, 0xAA047C)
    c.endTransparencyLayer()
    c.restoreGState()
    // Hairline, so the plate keeps its edge on a black desktop.
    c.addPath(plate(inset: 2))
    c.setLineWidth(4)
    c.setStrokeColor(color(0xFFFFFF, 0.16))
    c.strokePath()
    return c.makeImage()!
}()

func png(_ px: Int) -> Data {
    let c = context(px)
    c.draw(artwork, in: CGRect(x: 0, y: 0, width: px, height: px))
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PulseDeck.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try png(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
if CommandLine.arguments.count > 1 { try png(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ Resources/AppIcon.icns" : "✗ iconutil failed")
exit(p.terminationStatus)
