import Foundation
import CoreGraphics

// MARK: - Stage mapping
//
// The Stage is one big virtual canvas that several screens map onto. Content
// (layers + master FX) is rendered ONCE at stage resolution; every screen with
// a `stageRegion` shows its own patch of it. Screens can have different sizes
// and orientations and can sit anywhere on the stage (even at an angle), so a
// tunnel, a laser sweep or a light chase flows from one screen to the next.
//
// Coordinates: stage pixels, origin top-left, +y down. A region is the
// rectangle the screen covers, rotated by `angle` degrees (clockwise) around
// its centre.

public struct StageSettings: Codable, Sendable, Equatable {
    public var enabled: Bool = false
    /// The renderer caps the canvas's longest side here.
    public static let maxSide = 8192

    /// Canvas size in pixels (longest side: see `maxSide`).
    public var width: Int = 3640
    public var height: Int = 1920
    /// Content placement on the canvas (same meaning as on a screen).
    public var fit: FitMode = .cover
    public var panX: Float = 0
    public var panY: Float = 0
    public var zoom: Float = 1
    /// Which layers the stage shows.
    public var layerMask: [Bool] = Array(repeating: true, count: Show.layerCount)
    /// Distance between neighbouring screens in mm, used by `RealWorldLayout`.
    public var gapMM: Double = 0
    /// Pairs whose gap differs from `gapMM`.
    public var gaps: [StageGap] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StageSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? d.height
        fit = try c.decodeIfPresent(FitMode.self, forKey: .fit) ?? d.fit
        panX = try c.decodeIfPresent(Float.self, forKey: .panX) ?? d.panX
        panY = try c.decodeIfPresent(Float.self, forKey: .panY) ?? d.panY
        zoom = try c.decodeIfPresent(Float.self, forKey: .zoom) ?? d.zoom
        layerMask = try c.decodeIfPresent([Bool].self, forKey: .layerMask) ?? d.layerMask
        gapMM = try c.decodeIfPresent(Double.self, forKey: .gapMM) ?? d.gapMM
        gaps = try c.decodeIfPresent([StageGap].self, forKey: .gaps) ?? d.gaps
    }

    public var aspect: Double { Double(width) / Double(max(height, 1)) }
}

public struct StageRegion: Codable, Sendable, Equatable, Hashable {
    /// Top-left corner (of the unrotated rect) in stage pixels.
    public var x: Double
    public var y: Double
    /// Size in stage pixels. Usually the same aspect as the screen's width×height.
    public var width: Double
    public var height: Double
    /// Clockwise rotation in degrees around the region centre (−180...180).
    public var angle: Double = 0

    public init(x: Double, y: Double, width: Double, height: Double, angle: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.angle = angle
    }

    public var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// The 4 corners in stage pixels (TL, TR, BR, BL), rotation applied.
    public var corners: [CGPoint] {
        let c = center
        let a = angle * .pi / 180
        let ca = cos(a), sa = sin(a)
        return [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)].map { (u, v) in
            let dx = u * width, dy = v * height
            return CGPoint(x: c.x + dx * ca - dy * sa, y: c.y + dx * sa + dy * ca)
        }
    }
}

public enum StageLayout {
    /// Maps a screen-local UV (0...1, top-left origin) to a stage UV (0...1) for
    /// `region` on `stage`. Renderers use the equivalent affine transform in a shader.
    @inline(__always)
    public static func stageUV(local u: Double, _ v: Double, region: StageRegion, stage: StageSettings) -> CGPoint {
        let a = region.angle * .pi / 180
        let ca = cos(a), sa = sin(a)
        let dx = (u - 0.5) * region.width, dy = (v - 0.5) * region.height
        let c = region.center
        let px = c.x + dx * ca - dy * sa
        let py = c.y + dx * sa + dy * ca
        return CGPoint(x: px / Double(max(stage.width, 1)), y: py / Double(max(stage.height, 1)))
    }

    /// Affine transform (stageUV = M · [u, v, 1]) as 6 floats, column-major
    /// 2×3: [m00, m10, m01, m11, m02, m12], ready to pass to a shader.
    public static func uvTransform(region: StageRegion, stage: StageSettings) -> [Float] {
        let sw = Double(max(stage.width, 1)), sh = Double(max(stage.height, 1))
        let a = region.angle * .pi / 180
        let ca = cos(a), sa = sin(a)
        let c = region.center
        // p = c + R · ((u − .5)·w, (v − .5)·h)
        let m00 = ca * region.width / sw, m01 = -sa * region.height / sw
        let m10 = sa * region.width / sh, m11 = ca * region.height / sh
        let m02 = (c.x - 0.5 * (ca * region.width - sa * region.height)) / sw
        let m12 = (c.y - 0.5 * (sa * region.width + ca * region.height)) / sh
        return [Float(m00), Float(m10), Float(m01), Float(m11), Float(m02), Float(m12)]
    }

    /// A region for `screen` at `origin`, sized to the screen's own pixel size
    /// (1 screen pixel = 1 stage pixel; the whole canvas for a wall), keeping its aspect.
    public static func defaultRegion(for screen: ScreenConfig, at origin: CGPoint) -> StageRegion {
        let size = screen.contentPixelSize
        return StageRegion(x: origin.x, y: origin.y, width: Double(size.width), height: Double(size.height))
    }

    /// Places screens left-to-right, bottom-aligned, at native pixel size, and
    /// returns the stage size that fits them.
    public static func sideBySide(_ screens: [ScreenConfig], gap: Double = 0) -> (regions: [UUID: StageRegion], width: Int, height: Int) {
        let maxH = screens.map { Double($0.contentPixelSize.height) }.max() ?? 1080
        var x = 0.0
        var out: [UUID: StageRegion] = [:]
        for s in screens {
            let r = defaultRegion(for: s, at: CGPoint(x: x, y: maxH - Double(s.contentPixelSize.height)))
            out[s.id] = r
            x += r.width + gap
        }
        return (out, Int(max(1, x - gap).rounded()), Int(maxH.rounded()))
    }

    /// Lays screens out like the macOS display arrangement (System Settings →
    /// Displays). Screens assigned to a display use that display's position;
    /// each region is scaled so 1 screen pixel ≈ 1 stage pixel. Screens without
    /// a display are appended to the right. Returns regions + a fitting stage size.
    public static func fromDisplayArrangement(_ screens: [ScreenConfig], displays: [DisplayInfo]) -> (regions: [UUID: StageRegion], width: Int, height: Int) {
        // One shared stage-pixels-per-point scale for every display, so displays
        // that touch in macOS also touch on the stage (mixing Retina and
        // non-Retina displays must not make regions overlap). The scale is the
        // largest screen-pixels-per-point among assigned screens, so no screen is
        // undersampled.
        var assigned: [(ScreenConfig, DisplayInfo)] = []
        var unassigned: [ScreenConfig] = []
        for s in screens {
            if let d = s.assignedDisplay(in: displays) {
                assigned.append((s, d))
            } else {
                unassigned.append(s)
            }
        }
        let k = assigned.map { Double($0.0.width) / Double(max($0.1.frame.width, 1)) }.max() ?? 1
        // Display frames use a bottom-left origin; flip to top-left.
        let placed: [(UUID, CGRect)] = assigned.map { s, d in
            (s.id, CGRect(x: d.frame.minX * k, y: -d.frame.maxY * k, width: d.frame.width * k, height: d.frame.height * k))
        }
        var bounds = placed.reduce(CGRect.null) { $0.union($1.1) }
        if bounds.isNull { bounds = .zero }
        var regions: [UUID: StageRegion] = [:]
        for (id, r) in placed {
            regions[id] = StageRegion(x: r.minX - bounds.minX, y: r.minY - bounds.minY, width: r.width, height: r.height)
        }
        var x = bounds.width
        var h = bounds.height
        for s in unassigned {
            let r = defaultRegion(for: s, at: CGPoint(x: x, y: 0))
            regions[s.id] = r
            x += r.width
            h = max(h, r.height)
        }
        return (regions, Int(max(1, x).rounded()), Int(max(1, h).rounded()))
    }

    /// Bounding box of all regions (rotation included), useful for "fit stage to screens".
    public static func boundingSize(of regions: [StageRegion]) -> (width: Int, height: Int) {
        let pts = regions.flatMap { $0.corners }
        let maxX = pts.map(\.x).max() ?? 1920, maxY = pts.map(\.y).max() ?? 1080
        return (Int(maxX.rounded(.up)), Int(maxY.rounded(.up)))
    }
}
