#!/usr/bin/env swift
// Draws the PulseDeck app icon and writes Resources/AppIcon.icns (via iconutil).
import AppKit

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PulseDeck.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.2, yRadius: s * 0.2)
    NSGradient(colors: [NSColor(red: 0.06, green: 0.02, blue: 0.14, alpha: 1),
                        NSColor(red: 0.01, green: 0.01, blue: 0.03, alpha: 1)])!.draw(in: path, angle: -90)
    // Concentric beat rings
    for k in 0..<4 {
        let r = s * (0.13 + CGFloat(k) * 0.075)
        let ring = NSBezierPath(ovalIn: NSRect(x: s / 2 - r, y: s / 2 - r, width: 2 * r, height: 2 * r))
        ring.lineWidth = s * 0.018
        NSColor(hue: 0.83 - CGFloat(k) * 0.09, saturation: 0.9, brightness: 1, alpha: 1 - CGFloat(k) * 0.2).setStroke()
        ring.stroke()
    }
    // Pulse line
    let line = NSBezierPath()
    line.lineWidth = s * 0.035
    line.lineCapStyle = .round
    line.lineJoinStyle = .round
    let y = s / 2
    line.move(to: NSPoint(x: s * 0.2, y: y))
    line.line(to: NSPoint(x: s * 0.4, y: y))
    line.line(to: NSPoint(x: s * 0.46, y: y + s * 0.2))
    line.line(to: NSPoint(x: s * 0.54, y: y - s * 0.2))
    line.line(to: NSPoint(x: s * 0.6, y: y))
    line.line(to: NSPoint(x: s * 0.8, y: y))
    NSColor(red: 0.3, green: 1, blue: 0.9, alpha: 1).setStroke()
    line.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try draw(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ Resources/AppIcon.icns" : "✗ iconutil failed")
