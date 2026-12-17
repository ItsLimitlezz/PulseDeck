#!/usr/bin/env swift
// Draws the PulseDeck app icon and writes Resources/AppIcon.icns (via iconutil).
//
// The LIMITLEZZ ZZ mark over a spectrum that bleeds off the bottom edge, one bar "on air" in magenta.
// Brand rules it follows: flat colour only (no gradient, no glow), the mark is always cyan, a quarter of its
// diameter stays clear around it, and the solid disc replaces the ring where the ring would get lost.
//
//   swift scripts/make-icon.swift              # writes Resources/AppIcon.icns
//   swift scripts/make-icon.swift preview.png  # also writes the 1024 px artwork
import AppKit

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let void = rgb(0x04070C), gridLine = rgb(0x0B1821), line = rgb(0x222B34), cyan = rgb(0x39E7FF), magenta = rgb(0xFF00B8)

/// The ZZ mark on its 240-unit grid, scaled so its outer diameter is `d`.
func drawMark(center: NSPoint, diameter d: CGFloat, disc: Bool) {
    let k = d / 197
    let r = disc ? d / 2 : 94 * k
    let circle = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
    if disc {
        cyan.setFill(); circle.fill()
    } else {
        circle.lineWidth = 9 * k
        cyan.setStroke(); circle.stroke()
    }
    (disc ? void : cyan).setFill()
    let z: [(CGFloat, CGFloat)] = [(66, 85), (114, 85), (114, 99), (80, 141), (114, 141), (114, 155), (66, 155), (66, 141), (100, 99), (66, 99)]
    for dx in [CGFloat(0), 60] {
        let path = NSBezierPath()
        for (i, p) in z.enumerated() {
            let q = NSPoint(x: center.x + (p.0 + dx - 120) * k, y: center.y - (p.1 - 120) * k)
            if i == 0 { path.move(to: q) } else { path.line(to: q) }
        }
        path.close(); path.fill()
    }
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let small = px <= 32
    let inset = s * 0.09, w = s - 2 * inset
    let plate = NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: w, height: w), xRadius: s * 0.2, yRadius: s * 0.2)
    plate.addClip()
    void.setFill(); plate.fill()
    if px >= 128 {
        gridLine.setFill()
        let t = max(1, s * 0.0025)
        for k in 1..<8 {
            let g = inset + w * CGFloat(k) / 8
            NSRect(x: g, y: inset, width: t, height: w).fill()
            NSRect(x: inset, y: g, width: w, height: t).fill()
        }
    }
    // Spectrum: the tallest bar is the one on air.
    let bars: [CGFloat] = small ? [0.13, 0.22, 0.28, 0.17, 0.22] : [0.10, 0.16, 0.21, 0.14, 0.25, 0.18, 0.12, 0.20, 0.15]
    let gap = small ? max(1, (w * 0.04).rounded()) : w * 0.022
    let bw = (w - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count)
    for (k, h) in bars.enumerated() {
        (h == bars.max() ? magenta : cyan).setFill()
        NSRect(x: inset + CGFloat(k) * (bw + gap), y: inset, width: bw, height: w * h).fill()
    }
    drawMark(center: NSPoint(x: s / 2, y: inset + w * 0.635), diameter: w * (small ? 0.6 : 0.52), disc: px <= 64)
    if px >= 128 {   // hairline so the plate keeps its edge on a black desktop
        plate.lineWidth = s * 0.006
        line.setStroke(); plate.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PulseDeck.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try draw(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
if CommandLine.arguments.count > 1 { try draw(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ Resources/AppIcon.icns" : "✗ iconutil failed")
