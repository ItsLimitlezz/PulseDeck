import Foundation
import CoreGraphics
import simd

// MARK: - Projection mapping
//
// An output with a `ProjectionMapping` draws one or more surfaces instead of its plain picture. Positions on the
// output are 0...1 from the top left of the picture as the audience sees it, before output rotation; for a wall, of
// the whole canvas. Everything on a surface (masks, edge blend, crop) is measured on its own flat picture, 0...1, so
// it stays with the surface when the corners move.

public struct ProjectionMapping: Codable, Sendable, Equatable {
    public static let maxSurfaces = 16

    public var enabled = true
    /// Drawn in order: later surfaces cover earlier ones.
    public var surfaces: [MappingSurface] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        surfaces = try c.decodeIfPresent([MappingSurface].self, forKey: .surfaces) ?? []
    }

    /// Repairs everything a file could get wrong and forgets layers that are gone. Changes nothing when all is well.
    public func sanitized(layers: Set<UUID>? = nil) -> ProjectionMapping {
        var m = self
        if m.surfaces.count > Self.maxSurfaces { m.surfaces = Array(m.surfaces.prefix(Self.maxSurfaces)) }
        var seen = Set<UUID>()
        for i in m.surfaces.indices {
            if !seen.insert(m.surfaces[i].id).inserted { m.surfaces[i].id = UUID() }
            m.surfaces[i].sanitize(layers: layers)
        }
        return m
    }

    /// Without the choices that only make sense in one show (see `VenueLayout`).
    public var withoutLayerChoices: ProjectionMapping {
        var m = self
        for i in m.surfaces.indices {
            m.surfaces[i].layerIDs = []
            if m.surfaces[i].source == .layers { m.surfaces[i].source = .output }
        }
        return m
    }
}

/// Which picture a surface shows.
public enum SurfaceSource: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The output's own picture (its patch of the stage when it is on the stage).
    case output
    /// The whole stage canvas. Shows the output's own picture while the stage is off.
    case stage
    /// Only the layers in `MappingSurface.layerIDs`, with the master FX and the output's fit, pan and zoom.
    case layers
    public var id: String { rawValue }
}

/// The part of the source a surface shows, 0...1.
public struct CropRect: Codable, Sendable, Equatable {
    public static let minSize = 0.02
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isFull: Bool { self == CropRect() }

    public var sanitized: CropRect {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return CropRect() }
        let w = min(max(width, Self.minSize), 1), h = min(max(height, Self.minSize), 1)
        return CropRect(x: min(max(x, 0), 1 - w), y: min(max(y, 0), 1 - h), width: w, height: h)
    }
}

public struct MappingSurface: Codable, Sendable, Equatable, Identifiable {
    public static let maxMasks = 8

    public var id = UUID()
    public var name: String
    public var enabled = true
    public var source = SurfaceSource.output
    /// For `.layers`. By id, so adding, removing or renaming layers never shifts the choice.
    public var layerIDs: [UUID] = []
    public var crop = CropRect()
    /// Top-left, top-right, bottom-right, bottom-left on the output.
    public var corners = PinQuad.full
    public var mesh = WarpMesh()
    public var masks: [MappingMask] = []
    public var blend = EdgeBlend()

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Surface")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        // A source this version doesn't know (a newer show file) falls back to the output's picture.
        source = (try? c.decodeIfPresent(SurfaceSource.self, forKey: .source)) ?? .output
        layerIDs = try c.decodeIfPresent([UUID].self, forKey: .layerIDs) ?? []
        crop = try c.decodeIfPresent(CropRect.self, forKey: .crop) ?? CropRect()
        corners = try c.decodeIfPresent([CGPoint].self, forKey: .corners) ?? PinQuad.full
        mesh = try c.decodeIfPresent(WarpMesh.self, forKey: .mesh) ?? WarpMesh()
        masks = try c.decodeIfPresent([MappingMask].self, forKey: .masks) ?? []
        blend = try c.decodeIfPresent(EdgeBlend.self, forKey: .blend) ?? EdgeBlend()
    }

    mutating func sanitize(layers: Set<UUID>?) {
        if !PinQuad.isUsable(corners) { corners = PinQuad.full }
        let c = crop.sanitized
        if c != crop { crop = c }
        if let layers, !layerIDs.allSatisfy(layers.contains) { layerIDs.removeAll { !layers.contains($0) } }
        if masks.count > Self.maxMasks { masks = Array(masks.prefix(Self.maxMasks)) }
        var seen = Set<UUID>()
        for i in masks.indices {
            if !seen.insert(masks[i].id).inserted { masks[i].id = UUID() }
            masks[i].sanitize()
        }
        blend.sanitize()
    }

    /// Which of `show`'s layers a `.layers` surface shows, bottom first.
    public func layerMask(in show: Show) -> [Bool] {
        let ids = Set(layerIDs)
        return show.layers.map { ids.contains($0.id) }
    }

    /// The picture's width and height relative to its shorter side, from the average edge lengths on an output of
    /// `width` × `height` pixels. Soft edges are measured with it so they are equally wide in both directions.
    public func proportions(width: Double, height: Double) -> SIMD2<Double> {
        func length(_ a: Int, _ b: Int) -> Double {
            guard corners.count == 4 else { return 1 }
            return hypot(Double(corners[a].x - corners[b].x) * width, Double(corners[a].y - corners[b].y) * height)
        }
        let w = max((length(0, 1) + length(3, 2)) / 2, 1e-6), h = max((length(0, 3) + length(1, 2)) / 2, 1e-6)
        guard w.isFinite, h.isFinite else { return SIMD2(1, 1) }
        return SIMD2(w, h) / min(w, h)
    }
}

// MARK: - Masks

public enum MaskMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Shows the picture inside the shape.
    case add
    /// Hides the picture inside the shape.
    case subtract
    public var id: String { rawValue }
}

/// A closed shape on a surface's picture. Masks work in list order on what is visible so far: nothing when the first
/// one adds, the whole picture when it subtracts.
public struct MappingMask: Codable, Sendable, Equatable, Identifiable {
    public static let maxPoints = 32
    public static let pointRange: ClosedRange<Double> = -0.5...1.5
    public static let maxSoftness = 0.5

    public var id = UUID()
    public var enabled = true
    public var mode = MaskMode.add
    public var points: [CGPoint]
    /// Width of the soft edge, centred on the line, as a fraction of the picture's shorter side.
    public var softness = 0.0

    public init(mode: MaskMode = .add, points: [CGPoint] = MappingMask.rectangle) {
        self.mode = mode
        self.points = points
    }

    public static let rectangle = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25), CGPoint(x: 0.75, y: 0.75), CGPoint(x: 0.25, y: 0.75)]

    /// An ellipse that is round on a picture with these `proportions`.
    public static func ellipse(points n: Int = 16, proportions p: SIMD2<Double> = SIMD2(1, 1)) -> [CGPoint] {
        let count = min(max(n, 3), maxPoints)
        return (0..<count).map { i in
            let a = 2 * Double.pi * Double(i) / Double(count)
            return CGPoint(x: 0.5 + 0.3 * cos(a) / p.x, y: 0.5 + 0.3 * sin(a) / p.y)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mode: (try? c.decodeIfPresent(MaskMode.self, forKey: .mode)) ?? .add,
                  points: try c.decodeIfPresent([CGPoint].self, forKey: .points) ?? [])
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? 0
    }

    mutating func sanitize() {
        let p = Array(points.compactMap { PinQuad.clamped($0, to: Self.pointRange) }.prefix(Self.maxPoints))
        if p != points { points = p }
        let s = softness.isFinite ? min(max(softness, 0), Self.maxSoftness) : 0
        if s != softness { softness = s }
    }

    /// Off, or too few points to enclose anything.
    public var isActive: Bool { enabled && points.count >= 3 }

    /// Distance to the outline in units of `proportions`, negative inside. Works for dented and self-crossing shapes.
    public func distance(_ uv: CGPoint, proportions k: SIMD2<Double>) -> Double {
        guard points.count >= 3 else { return .infinity }
        let v = points.map { SIMD2(Double($0.x), Double($0.y)) * k }, p = SIMD2(Double(uv.x), Double(uv.y)) * k
        var d = Double.infinity, inside = false
        var j = v.count - 1
        for i in v.indices {
            let e = v[j] - v[i], w = p - v[i]
            let b = w - e * min(max(simd_dot(w, e) / max(simd_dot(e, e), 1e-12), 0), 1)
            d = min(d, simd_dot(b, b))
            if (v[i].y > p.y) != (v[j].y > p.y), p.x < (v[j].x - v[i].x) * (p.y - v[i].y) / (v[j].y - v[i].y) + v[i].x { inside.toggle() }
            j = i
        }
        return (inside ? -1 : 1) * d.squareRoot()
    }

    /// Visibility (0...1) of a picture point behind `masks`. The shader does the same; `pixel` is the size of an
    /// output pixel in the same units as `distance` and keeps hard edges from looking jagged.
    public static func visibility(_ masks: [MappingMask], at uv: CGPoint, proportions: SIMD2<Double>, pixel: Double = 0) -> Double {
        let active = masks.filter(\.isActive)
        guard let first = active.first else { return 1 }
        var a = first.mode == .add ? 0.0 : 1.0
        for m in active {
            let x = min(max(0.5 - m.distance(uv, proportions: proportions) / max(m.softness, pixel, 1e-6), 0), 1)
            let s = x * x * (3 - 2 * x)
            a = m.mode == .add ? max(a, s) : min(a, 1 - s)
        }
        return a
    }
}

// MARK: - Edge blend

/// Fades the edges of a surface where another projector shows the same part of the picture, so the light of both adds
/// up to one even picture.
public struct EdgeBlend: Codable, Sendable, Equatable {
    public static let maxWidth = 0.5
    public static let curveRange: ClosedRange<Double> = 1...4
    public static let gammaRange: ClosedRange<Double> = 1...3
    public static let maxBlackLevel = 0.3

    /// Width of the overlap on each side as a fraction of the picture, 0 = no blend.
    public var left = 0.0
    public var right = 0.0
    public var top = 0.0
    public var bottom = 0.0
    /// Shape of the fade: 1 is straight, higher is steeper in the middle and gentler at the ends.
    public var curve = 2.0
    /// How the projector turns signal into light.
    public var gamma = 2.2
    /// Brightens the picture outside the overlap to the double black light inside it (projectors never go fully black).
    public var blackLevel = 0.0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) throws -> Double { try c.decodeIfPresent(Double.self, forKey: k) ?? d }
        left = try v(.left, 0)
        right = try v(.right, 0)
        top = try v(.top, 0)
        bottom = try v(.bottom, 0)
        curve = try v(.curve, 2)
        gamma = try v(.gamma, 2.2)
        blackLevel = try v(.blackLevel, 0)
    }

    mutating func sanitize() {
        func fit(_ x: Double, _ r: ClosedRange<Double>, _ d: Double) -> Double { x.isFinite ? min(max(x, r.lowerBound), r.upperBound) : d }
        left = fit(left, 0...Self.maxWidth, 0)
        right = fit(right, 0...Self.maxWidth, 0)
        top = fit(top, 0...Self.maxWidth, 0)
        bottom = fit(bottom, 0...Self.maxWidth, 0)
        curve = fit(curve, Self.curveRange, 2)
        gamma = fit(gamma, Self.gammaRange, 2.2)
        blackLevel = fit(blackLevel, 0...Self.maxBlackLevel, 0)
    }

    public var isActive: Bool { max(left, right, top, bottom) > 0 }

    /// Share of the light at `x` (0 = outer edge, 1 = end of the overlap). `ramp(x) + ramp(1 − x)` is always 1.
    public func ramp(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t < 0.5 ? 0.5 * pow(2 * t, curve) : 1 - 0.5 * pow(2 * (1 - t), curve)
    }

    /// Share of the light this projector gives at a picture point.
    public func light(_ u: Double, _ v: Double) -> Double {
        func side(_ d: Double, _ w: Double) -> Double { w > 0 ? ramp(d / w) : 1 }
        return side(u, left) * side(1 - u, right) * side(v, top) * side(1 - v, bottom)
    }

    /// The factor for the (gamma-encoded) signal that gives `light`.
    public func gain(_ u: Double, _ v: Double) -> Double { pow(light(u, v), 1 / gamma) }

    /// Signal added for the black level: the more projectors overlap somewhere, the less.
    public func lift(_ u: Double, _ v: Double) -> Double {
        let across = left > 0 || right > 0 ? 2.0 : 1, down = top > 0 || bottom > 0 ? 2.0 : 1
        let here = (u < left || 1 - u < right ? 2.0 : 1) * (v < top || 1 - v < bottom ? 2.0 : 1)
        return blackLevel * pow(max(0, across * down - here), 1 / gamma)
    }

    /// The overlaps of an output with its neighbours on the stage, as blend widths. nil when it overlaps none.
    /// Neighbours at another angle are left out: their overlap is not a straight band.
    public static func stageOverlap(of id: UUID, in show: Show) -> (left: Double, right: Double, top: Double, bottom: Double)? {
        guard show.stage.enabled, let me = show.screens.first(where: { $0.id == id })?.stageRegion, me.width > 0, me.height > 0 else { return nil }
        var out = (left: 0.0, right: 0.0, top: 0.0, bottom: 0.0)
        let a = me.angle * .pi / 180
        for s in show.screens where s.id != id && s.enabled {
            guard let r = s.stageRegion, abs(remainder(r.angle - me.angle, 360)) < 0.5 else { continue }
            // The neighbour's centre and size in this picture's own frame, 0...1.
            let dx = Double(r.center.x - me.center.x), dy = Double(r.center.y - me.center.y)
            let cx = (dx * cos(a) + dy * sin(a)) / me.width, cy = (dy * cos(a) - dx * sin(a)) / me.height
            let hw = r.width / me.width / 2, hh = r.height / me.height / 2
            let w = min(0.5, cx + hw) - max(-0.5, cx - hw), h = min(0.5, cy + hh) - max(-0.5, cy - hh)
            guard w > 1e-4, h > 1e-4 else { continue }
            if w <= h {
                if cx < 0 { out.left = max(out.left, min(w, maxWidth)) } else { out.right = max(out.right, min(w, maxWidth)) }
            } else {
                if cy < 0 { out.top = max(out.top, min(h, maxWidth)) } else { out.bottom = max(out.bottom, min(h, maxWidth)) }
            }
        }
        return max(out.left, out.right, out.top, out.bottom) > 0 ? out : nil
    }
}

// MARK: - Output

extension ScreenConfig {
    /// The mapping to draw, nil when the output shows its plain picture.
    public var activeProjection: ProjectionMapping? {
        guard let p = projection, p.enabled, !p.surfaces.isEmpty else { return nil }
        return p
    }

    /// Edge blends belong to one projector, so they are left out on a wall of several displays.
    public var supportsEdgeBlend: Bool { !wall.enabled }
}

// MARK: - Aligning

/// A point that can be dragged or nudged.
public enum MappingHandle: Sendable, Equatable, Hashable {
    /// 0...3: top-left, top-right, bottom-right, bottom-left.
    case corner(Int)
    case mesh(column: Int, row: Int)
    case mask(UUID, Int)
}

/// Pictures that replace the content of blended surfaces, to match two projectors.
public enum BlendHelper: String, CaseIterable, Sendable, Identifiable {
    case off
    /// The overlap with a line at each end: they must lie on the other projector's lines.
    case lines
    /// Even gray through the blend: the overlap must not stand out.
    case gray
    /// Black with the black level: the same, for the dark parts.
    case black
    public var id: String { rawValue }
}

/// Alignment aids on the outputs. Live state only: never part of a show, so a show can't open with one on. They are
/// still pictures and only change when the user moves something; blackout hides them.
public struct MappingAlignment: Sendable, Equatable {
    public var screen: UUID
    /// The surface being worked on.
    public var surface: UUID?
    /// The mask being worked on (nil = the shape).
    public var mask: UUID?
    public var handle: MappingHandle?
    /// Draw the outline and handles on the real output.
    public var showsOutline = false
    /// Show the test pattern through this output's mapping.
    public var showsPattern = false
    /// On every output with an edge blend, so neighbours can be compared.
    public var helper = BlendHelper.off

    public init(screen: UUID, surface: UUID? = nil) {
        self.screen = screen
        self.surface = surface
    }

    public var isVisible: Bool { showsOutline || showsPattern || helper != .off }
}

extension MappingSurface {
    /// The picture position of a handle, before the warp.
    private func picturePoint(_ h: MappingHandle) -> CGPoint? {
        switch h {
        case .corner(let i): return PinQuad.full.indices.contains(i) ? PinQuad.full[i] : nil
        case .mesh(let c, let r):
            guard mesh.point(column: c, row: r) != nil else { return nil }
            return CGPoint(x: Double(c) / Double(mesh.columns - 1), y: Double(r) / Double(mesh.rows - 1))
        case .mask(let id, let i):
            guard let m = masks.first(where: { $0.id == id }), m.points.indices.contains(i) else { return nil }
            return m.points[i]
        }
    }

    /// Where a handle is on the output (0...1); nil when it doesn't exist (any more).
    public func position(of h: MappingHandle) -> CGPoint? {
        if case .corner(let i) = h { return corners.indices.contains(i) ? corners[i] : nil }
        return picturePoint(h).flatMap { SurfaceWarp(self)?.output($0) }
    }

    /// The points that can be moved: a mask's own, or the corners and then the grid.
    public func handles(mask: UUID?) -> [MappingHandle] {
        if let mask {
            guard let m = masks.first(where: { $0.id == mask }) else { return [] }
            return m.points.indices.map { .mask(mask, $0) }
        }
        var out: [MappingHandle] = (0..<4).map { .corner($0) }
        for r in 0..<mesh.rows {
            for c in 0..<mesh.columns where !mesh.isCorner(column: c, row: r) { out.append(.mesh(column: c, row: r)) }
        }
        return out
    }

    /// Moves a handle to `p` on the output, as far as the shape allows.
    public mutating func move(_ h: MappingHandle, to p: CGPoint) {
        switch h {
        case .corner(let i): corners = PinQuad.moved(corners, corner: i, to: p)
        case .mesh(let c, let r):
            guard let q = SurfaceWarp(self)?.unpinned(p) else { return }
            mesh.setPoint(column: c, row: r, to: q)
        case .mask(let id, let i):
            guard let m = masks.firstIndex(where: { $0.id == id }), masks[m].points.indices.contains(i),
                  let q = SurfaceWarp(self)?.picture(at: p).flatMap({ PinQuad.clamped($0, to: MappingMask.pointRange) }) else { return }
            masks[m].points[i] = q
        }
    }

    /// Moves the whole surface, or one mask on it, by a distance on the output.
    public mutating func translate(mask: UUID?, dx: Double, dy: Double) {
        guard let mask else {
            corners = PinQuad.translated(corners, dx: dx, dy: dy)
            return
        }
        guard dx.isFinite, dy.isFinite, let i = masks.firstIndex(where: { $0.id == mask }), !masks[i].points.isEmpty, let warp = SurfaceWarp(self) else { return }
        let xs = masks[i].points.map { Double($0.x) }, ys = masks[i].points.map { Double($0.y) }
        // Measured in the middle of the shape, where perspective distorts the step least.
        let c = CGPoint(x: min(max((xs.min()! + xs.max()!) / 2, 0), 1), y: min(max((ys.min()! + ys.max()!) / 2, 0), 1))
        guard let from = warp.output(c), let to = warp.picture(at: CGPoint(x: Double(from.x) + dx, y: Double(from.y) + dy)) else { return }
        let r = MappingMask.pointRange
        let mx = min(max(Double(to.x - c.x), r.lowerBound - xs.min()!), r.upperBound - xs.max()!)
        let my = min(max(Double(to.y - c.y), r.lowerBound - ys.min()!), r.upperBound - ys.max()!)
        masks[i].points = masks[i].points.map { CGPoint(x: Double($0.x) + mx, y: Double($0.y) + my) }
    }

    /// The outline on the output, for drawing and hit tests: `n` pieces per side (1 when flat).
    public func outline(pieces n: Int = 24) -> [CGPoint] {
        guard let warp = SurfaceWarp(self) else { return [] }
        let k = mesh.isFlat ? 1 : max(1, n)
        var path: [CGPoint] = []
        for (from, to) in [(0, 1), (1, 2), (2, 3), (3, 0)] {
            let a = PinQuad.full[from], b = PinQuad.full[to]
            for i in 0..<k {
                let t = CGFloat(i) / CGFloat(k)
                path.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return path.compactMap(warp.output)
    }

    /// Adds a mask point where `p` (on the output) is nearest to the outline. Returns its handle.
    public mutating func insertMaskPoint(mask id: UUID, near p: CGPoint) -> MappingHandle? {
        guard let m = masks.firstIndex(where: { $0.id == id }), (2..<MappingMask.maxPoints).contains(masks[m].points.count),
              let q = SurfaceWarp(self)?.picture(at: p) else { return nil }
        let pts = masks[m].points
        var best = (distance: Double.infinity, index: 0, point: CGPoint.zero)
        for i in pts.indices {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let ex = Double(b.x - a.x), ey = Double(b.y - a.y), wx = Double(q.x - a.x), wy = Double(q.y - a.y)
            let t = min(max((wx * ex + wy * ey) / max(ex * ex + ey * ey, 1e-12), 0), 1)
            let d = hypot(wx - ex * t, wy - ey * t)
            if d < best.distance { best = (d, i + 1, CGPoint(x: Double(a.x) + ex * t, y: Double(a.y) + ey * t)) }
        }
        masks[m].points.insert(best.point, at: best.index)
        return .mask(id, best.index)
    }
}
