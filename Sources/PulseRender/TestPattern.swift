import Foundation
import CoreText
import CoreGraphics
import Metal
import PulseCore

/// Everything needed to draw one screen's identification pattern. The pattern replaces the screen's *content*, so
/// output rotation, wall tiles and the preview treat it exactly like the show. It has no time or audio input, so it
/// cannot flash.
struct TestPatternSpec: Equatable {
    /// 1-based position in the show's screen list, as shown in the app.
    var number: Int
    var screen: ScreenConfig
    /// Set when the screen shows a patch of the stage.
    var stage: StageSettings?
    /// Grid spacing in stage pixels (mapped) or content pixels.
    var cell: Double
    var blackout: Bool

    init(number: Int, screen: ScreenConfig, show: Show) {
        self.number = number
        self.screen = screen
        blackout = show.fx.blackout
        if show.stage.enabled, screen.stageRegion != nil {
            stage = show.stage
            cell = TestPatternLayout.stageCell(show)
        } else {
            cell = TestPatternLayout.cell(width: Double(max(16, screen.width)), height: Double(max(16, screen.height)))
        }
    }

    private var columns: Int { screen.wall.enabled ? max(1, screen.wall.columns) : 1 }
    private var rows: Int { screen.wall.enabled ? max(1, screen.wall.rows) : 1 }
    private var quarterTurns: Int { stage == nil ? 0 : TestPatternLayout.quarterTurns(regionAngle: screen.stageRegion?.angle ?? 0) }

    /// Shader uniforms for content of `size` pixels.
    func uniforms(size: (width: Int, height: Int)) -> PatternU {
        let w = Double(size.width), h = Double(size.height)
        var u = PatternU()
        u.res = SIMD2(Float(w), Float(h))
        // Tile pitch and size in content pixels (the whole content when it is not a wall).
        var tw = w, th = h
        u.tile = SIMD4(Float(w), Float(h), Float(w), Float(h))
        if screen.wall.enabled {
            func rect(_ c: Int, _ r: Int) -> CGRect {
                WallLayout.tileRect(column: c, row: r, tileWidth: max(16, screen.width), tileHeight: max(16, screen.height), wall: screen.wall)
            }
            let one = rect(0, 0), next = rect(1, 1)
            tw = one.width * w; th = one.height * h
            u.tile = SIMD4(Float(next.minX * w), Float(next.minY * h), Float(tw), Float(th))
        }
        u.columns = Int32(columns)
        u.rows = Int32(rows)

        // Content uv → grid space, origin in the middle of the stage / canvas / screen.
        if let stage, let region = screen.stageRegion {
            let m = StageLayout.uvTransform(region: region, stage: stage)
            let sw = Float(max(stage.width, 1)), sh = Float(max(stage.height, 1))
            u.m = SIMD4(m[0] * sw, m[1] * sh, m[2] * sw, m[3] * sh)
            u.t = SIMD2((m[4] - 0.5) * sw, (m[5] - 0.5) * sh)
            u.half = SIMD2(sw / 2, sh / 2)
        } else {
            u.m = SIMD4(Float(w), 0, 0, Float(h))
            u.t = SIMD2(Float(-w / 2), Float(-h / 2))
            u.half = SIMD2(Float(w / 2), Float(h / 2))
        }
        u.shared = stage != nil || screen.wall.enabled ? 1 : 0
        u.cell = Float(cell)
        u.quarter = Int32(quarterTurns)
        u.magenta = number % 2 == 0 ? 1 : 0
        u.gain = blackout ? 0 : 1

        // Label plate, in the tile's upright frame: under the centre cross, or beside it on banner-shaped screens.
        let up = quarterTurns % 2 == 0 ? (w: tw, h: th) : (w: th, h: tw)
        let plate: (w: Double, h: Double)
        if up.w > 2.5 * up.h {
            plate = (1.5 * up.h, 0.75 * up.h)
            u.plate = SIMD4(Float(plate.w / 2 + 0.1 * up.h), 0, Float(plate.w), Float(plate.h))
        } else {
            let width = min(0.72 * up.w, 0.7 * up.h)
            plate = (width, width / 2)
            u.plate = SIMD4(0, Float(plate.h / 2 + 0.05 * up.h), Float(plate.w), Float(plate.h))
        }
        return u
    }

    // MARK: Label

    struct LabelKey: Equatable {
        var number: Int
        var magenta: Bool
        /// Name, resolution and details, one entry per tile.
        var lines: [[String]]
        var width: Int
        var height: Int
    }

    func labelKey(plate: SIMD4<Float>) -> LabelKey {
        // Pixel-exact where it can be; smaller for big walls, which need one label per tile.
        let limit = columns * rows > 4 ? 640.0 : 2048
        let k = min(1, limit / Double(max(plate.z, 1)))
        var details: [String] = []
        if screen.rotation != .r0 { details.append("Output rotated \(screen.rotation.rawValue)°") }
        if stage != nil { details.append("On the stage") }
        if !screen.wall.enabled, let s = screen.physicalSize, s.isValid {
            details.append("\(Int(s.widthMM.rounded())) × \(Int(s.heightMM.rounded())) mm")
        }
        let lines = (0..<columns * rows).map { i -> [String] in
            var l = [screen.name, "\(screen.width) × \(screen.height)"]
            if screen.wall.enabled { l.append("Tile \(i % columns + 1),\(i / columns + 1)") }
            return l + details
        }
        return LabelKey(number: number, magenta: number % 2 == 0, lines: lines,
                        width: max(8, Int((Double(plate.z) * k).rounded())), height: max(4, Int((Double(plate.w) * k).rounded())))
    }

    /// One slice per tile: big number on the left, name / resolution / details on the right.
    static func makeLabels(_ key: LabelKey, device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DArray
        desc.pixelFormat = GPUContext.pixelFormat
        desc.width = key.width
        desc.height = key.height
        desc.arrayLength = key.lines.count
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let tex = device.makeTexture(descriptor: desc) else { return nil }
        let w = CGFloat(key.width), h = CGFloat(key.height), pad = h * 0.09
        let ink = CGColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
        let accent = key.magenta ? CGColor(srgbRed: 1, green: 0, blue: 184 / 255, alpha: 1)
                                 : CGColor(srgbRed: 57 / 255, green: 231 / 255, blue: 1, alpha: 1)
        for (slice, lines) in key.lines.enumerated() {
            guard let ctx = CGContext(data: nil, width: key.width, height: key.height, bitsPerComponent: 8, bytesPerRow: key.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            ctx.setFillColor(CGColor(srgbRed: 11 / 255, green: 12 / 255, blue: 14 / 255, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let numberWidth = w * 0.3
            draw("\(key.number)", in: ctx, x: pad, centerY: h / 2, size: h * 0.85, maxWidth: numberWidth, color: accent)
            // Sizes per line; the block is centred vertically.
            let sizes: [CGFloat] = lines.indices.map { h * ($0 == 0 ? 0.2 : ($0 == 1 ? 0.15 : 0.1)) }
            let leading: CGFloat = 1.3
            var y = h / 2 + sizes.reduce(0, +) * leading / 2
            let x = pad + numberWidth + pad
            for (line, size) in zip(lines, sizes) {
                y -= size * leading / 2
                draw(line, in: ctx, x: x, centerY: y, size: size, maxWidth: w - x - pad, color: ink)
                y -= size * leading / 2
            }
            guard let data = ctx.data else { return nil }
            tex.replace(region: MTLRegionMake2D(0, 0, key.width, key.height), mipmapLevel: 0, slice: slice, withBytes: data,
                        bytesPerRow: key.width * 4, bytesPerImage: key.width * key.height * 4)
        }
        return tex
    }

    /// Draws one line, vertically centred on its capitals; shrinks to fit, then truncates.
    private static func draw(_ text: String, in ctx: CGContext, x: CGFloat, centerY: CGFloat, size: CGFloat, maxWidth: CGFloat, color: CGColor) {
        func line(_ size: CGFloat) -> (CTLine, CTFont) {
            var font = CTFontCreateWithName("SpaceGroteskLight-Bold" as CFString, size, nil)
            if CTFontCopyPostScriptName(font) as String != "SpaceGroteskLight-Bold" {   // run outside the app bundle
                font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? font
            }
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as [CFString: Any]
            return (CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!), font)
        }
        var (l, font) = line(size)
        let width = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        if width > maxWidth { (l, font) = line(max(size * 0.5, size * maxWidth / width)) }
        let dots = CFAttributedStringCreate(nil, "…" as CFString, [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as [CFString: Any] as CFDictionary)!
        l = CTLineCreateTruncatedLine(l, Double(maxWidth) + 1, .end, CTLineCreateWithAttributedString(dots)) ?? l
        ctx.textPosition = CGPoint(x: x, y: centerY - CTFontGetCapHeight(font) / 2)
        CTLineDraw(l, ctx)
    }
}
