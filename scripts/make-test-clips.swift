#!/usr/bin/env swift
// Generates two short test clips for PulseDeck (no copyrighted content):
//   build/testclips/bars_h264.mov   1920×1080, H.264, moving colour bars + frame counter
//   build/testclips/orbs_hevc.mov   1920×1080, HEVC, drifting orbs
// Usage: swift scripts/make-test-clips.swift [outdir]
import AVFoundation
import CoreGraphics
import CoreVideo
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/testclips")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func makeClip(name: String, codec: AVVideoCodecType, seconds: Double, draw: (CGContext, Int, Int, Int) -> Void) throws {
    let url = outDir.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let w = 1920, h = 1080, fps = 30
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: codec, AVVideoWidthKey: w, AVVideoHeightKey: h,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let frames = Int(seconds * Double(fps))
    for i in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        guard let buf = pb else { fatalError("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buf, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        draw(ctx, i, w, h)
        CVPixelBufferUnlockBaseAddress(buf, [])
        adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
    print(writer.status == .completed ? "✓ \(url.path)" : "✗ \(name): \(String(describing: writer.error))")
}

func label(_ ctx: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat) {
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .heavy),
        .foregroundColor: NSColor.white,
    ]
    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
}

try makeClip(name: "bars_h264.mov", codec: .h264, seconds: 8) { ctx, i, w, h in
    let n = 12
    for b in 0..<n {
        let hue = (CGFloat(b) / CGFloat(n) + CGFloat(i) * 0.004).truncatingRemainder(dividingBy: 1)
        ctx.setFillColor(NSColor(hue: hue, saturation: 0.85, brightness: 0.95, alpha: 1).cgColor)
        let bw = CGFloat(w) / CGFloat(n)
        let x = (CGFloat(b) * bw + CGFloat(i) * 6).truncatingRemainder(dividingBy: CGFloat(w))
        ctx.fill(CGRect(x: x, y: 0, width: bw + 1, height: CGFloat(h)))
        ctx.fill(CGRect(x: x - CGFloat(w), y: 0, width: bw + 1, height: CGFloat(h)))
    }
    ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
    ctx.fill(CGRect(x: CGFloat(w) / 2 - 260, y: CGFloat(h) / 2 - 90, width: 520, height: 180))
    label(ctx, String(format: "BARS %03d", i), x: CGFloat(w) / 2 - 230, y: CGFloat(h) / 2 - 55, size: 110)
}

try makeClip(name: "orbs_hevc.mov", codec: .hevc, seconds: 8) { ctx, i, w, h in
    ctx.setFillColor(NSColor(calibratedRed: 0.02, green: 0.0, blue: 0.08, alpha: 1).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let t = Double(i) / 30
    for k in 0..<9 {
        let fx = 0.5 + 0.4 * sin(t * 0.7 + Double(k) * 1.3)
        let fy = 0.5 + 0.35 * cos(t * 0.9 + Double(k) * 2.1)
        let r = 120.0 + 60 * sin(t * 2 + Double(k))
        let c = NSColor(hue: CGFloat(k) / 9, saturation: 0.9, brightness: 1, alpha: 0.85).cgColor
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [c, NSColor.clear.cgColor] as CFArray, locations: [0, 1])!
        let p = CGPoint(x: fx * Double(w), y: fy * Double(h))
        ctx.drawRadialGradient(grad, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
    }
    label(ctx, String(format: "ORBS %03d", i), x: 60, y: 60, size: 72)
}
