import Foundation
import CoreGraphics
import simd

// MARK: - Perspective

/// A projective transform of the plane: (x, y, 1) → (X, Y, W), point = (X / W, Y / W).
public struct Homography: Sendable, Equatable {
    public var r0: SIMD3<Double>
    public var r1: SIMD3<Double>
    public var r2: SIMD3<Double>

    public init(_ r0: SIMD3<Double>, _ r1: SIMD3<Double>, _ r2: SIMD3<Double>) {
        self.r0 = r0
        self.r1 = r1
        self.r2 = r2
    }

    public static let identity = Homography(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))

    /// Scales by (sx, sy), then moves by (tx, ty).
    public static func scale(_ sx: Double, _ sy: Double, move tx: Double, _ ty: Double) -> Homography {
        Homography(SIMD3(sx, 0, tx), SIMD3(0, sy, ty), SIMD3(0, 0, 1))
    }

    /// Unit square (top-left, top-right, bottom-right, bottom-left) → `quad` in the same order, with W > 0 everywhere
    /// inside the square. nil when `PinQuad.isUsable` says no.
    public init?(unitSquareTo quad: [CGPoint]) {
        guard PinQuad.isUsable(quad) else { return nil }
        let (p0, p1, p2, p3) = (quad[0], quad[1], quad[2], quad[3])
        let dx1 = Double(p1.x - p2.x), dx2 = Double(p3.x - p2.x), sx = Double(p0.x - p1.x + p2.x - p3.x)
        let dy1 = Double(p1.y - p2.y), dy2 = Double(p3.y - p2.y), sy = Double(p0.y - p1.y + p2.y - p3.y)
        let den = dx1 * dy2 - dx2 * dy1
        guard abs(den) > 1e-12 else { return nil }
        let g = (sx * dy2 - dx2 * sy) / den, h = (dx1 * sy - sx * dy1) / den
        guard g.isFinite, h.isFinite, 1 + g > 1e-6, 1 + h > 1e-6, 1 + g + h > 1e-6 else { return nil }
        let x0 = Double(p0.x), y0 = Double(p0.y), x1 = Double(p1.x), y1 = Double(p1.y), x3 = Double(p3.x), y3 = Double(p3.y)
        self.init(SIMD3(x1 - x0 + g * x1, x3 - x0 + h * x3, x0),
                  SIMD3(y1 - y0 + g * y1, y3 - y0 + h * y3, y0),
                  SIMD3(g, h, 1))
    }

    /// nil for points on or behind the horizon.
    public func apply(_ p: CGPoint) -> CGPoint? {
        let q = SIMD3(Double(p.x), Double(p.y), 1)
        let w = simd_dot(r2, q)
        guard w > 1e-9 else { return nil }
        let x = simd_dot(r0, q) / w, y = simd_dot(r1, q) / w
        return x.isFinite && y.isFinite ? CGPoint(x: x, y: y) : nil
    }

    public var determinant: Double { simd_dot(r0, simd_cross(r1, r2)) }

    public var inverse: Homography? {
        let d = determinant
        guard d.isFinite, abs(d) > 1e-15 else { return nil }
        let c0 = simd_cross(r1, r2) / d, c1 = simd_cross(r2, r0) / d, c2 = simd_cross(r0, r1) / d
        return Homography(SIMD3(c0.x, c1.x, c2.x), SIMD3(c0.y, c1.y, c2.y), SIMD3(c0.z, c1.z, c2.z))
    }

    /// `b` first, then `a`.
    public static func * (a: Homography, b: Homography) -> Homography {
        func row(_ r: SIMD3<Double>) -> SIMD3<Double> { r.x * b.r0 + r.y * b.r1 + r.z * b.r2 }
        return Homography(row(a.r0), row(a.r1), row(a.r2))
    }
}

/// The four corners of a surface on its output: top-left, top-right, bottom-right, bottom-left. Usable means strictly
/// convex (in either direction, so a mirrored picture works); crossed, dented and flat shapes have no perspective.
public enum PinQuad {
    public static let full = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    /// How far corners may leave the output (0...1).
    public static let range: ClosedRange<Double> = -2...3

    public static func isUsable(_ q: [CGPoint]) -> Bool {
        guard q.count == 4, q.allSatisfy({ $0.x.isFinite && $0.y.isFinite && range.contains(Double($0.x)) && range.contains(Double($0.y)) }) else { return false }
        var sign = 0.0
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4]
            let ux = Double(b.x - a.x), uy = Double(b.y - a.y), vx = Double(c.x - b.x), vy = Double(c.y - b.y)
            let cross = ux * vy - uy * vx
            guard abs(cross) > 1e-5, abs(cross) > 0.01 * hypot(ux, uy) * hypot(vx, vy) else { return false }
            if sign == 0 { sign = cross } else if sign * cross < 0 { return false }
        }
        return true
    }

    /// Moves one corner as far towards `target` as the shape allows.
    public static func moved(_ q: [CGPoint], corner: Int, to target: CGPoint) -> [CGPoint] {
        guard q.indices.contains(corner), isUsable(q), let end = clamped(target) else { return q }
        let start = q[corner]
        func at(_ t: Double) -> [CGPoint] {
            var out = q
            out[corner] = CGPoint(x: Double(start.x) + (Double(end.x) - Double(start.x)) * t, y: Double(start.y) + (Double(end.y) - Double(start.y)) * t)
            return out
        }
        var goal = q
        goal[corner] = end
        if isUsable(goal) { return goal }
        var lo = 0.0, hi = 1.0
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if isUsable(at(mid)) { lo = mid } else { hi = mid }
        }
        return lo == 0 ? q : at(lo)
    }

    /// Moves the whole shape, stopping at `range`.
    public static func translated(_ q: [CGPoint], dx: Double, dy: Double) -> [CGPoint] {
        guard isUsable(q), dx.isFinite, dy.isFinite else { return q }
        let xs = q.map { Double($0.x) }, ys = q.map { Double($0.y) }
        let mx = min(max(dx, range.lowerBound - xs.min()!), range.upperBound - xs.max()!)
        let my = min(max(dy, range.lowerBound - ys.min()!), range.upperBound - ys.max()!)
        let out = q.map { CGPoint(x: min(max(Double($0.x) + mx, range.lowerBound), range.upperBound),
                                  y: min(max(Double($0.y) + my, range.lowerBound), range.upperBound)) }
        return isUsable(out) ? out : q
    }

    static func clamped(_ p: CGPoint, to r: ClosedRange<Double> = range) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite else { return nil }
        return CGPoint(x: min(max(Double(p.x), r.lowerBound), r.upperBound), y: min(max(Double(p.y), r.lowerBound), r.upperBound))
    }
}

// MARK: - Curves

/// Natural cubic spline over evenly spaced knots on 0...1. Straight lines stay straight, and adding knots between the
/// existing ones (3 → 5, 4 → 7) changes nothing at all.
struct NaturalSpline {
    let count: Int
    /// `bend[i][k]`: how much value `k` bends the curve at knot `i`.
    private let bend: [[Double]]

    init(count n: Int) {
        count = n
        var rows = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        if n > 2 {
            // m[i-1] + 4 m[i] + m[i+1] = y[i-1] − 2 y[i] + y[i+1], m = 0 at both ends (Thomas algorithm).
            var c = Array(repeating: 0.0, count: n)
            for i in 1..<(n - 1) {
                let den = 4 - c[i - 1]
                c[i] = 1 / den
                for k in 0..<n {
                    let d = k == i ? -2.0 : (abs(k - i) == 1 ? 1.0 : 0.0)
                    rows[i][k] = (d - rows[i - 1][k]) / den
                }
            }
            for i in stride(from: n - 3, through: 1, by: -1) {
                for k in 0..<n { rows[i][k] -= c[i] * rows[i + 1][k] }
            }
        }
        bend = rows
    }

    /// Weights of the knot values at `u` (0...1); they add up to 1.
    func weights(at u: Double) -> [Double] {
        let x = min(max(u.isFinite ? u : 0, 0), 1) * Double(count - 1)
        let i = min(Int(x), count - 2), t = x - Double(i), s = 1 - t
        let a = s * s * s - s, b = t * t * t - t
        var w = (0..<count).map { a * bend[i][$0] + b * bend[i + 1][$0] }
        w[i] += s
        w[i + 1] += t
        return w
    }
}

/// The curve of a surface: a grid of control points on the flat (unpinned) picture, 0...1 in both directions. The
/// corner pin is applied afterwards, so its four corners always stay at (0, 0) … (1, 1) and a 2 × 2 grid is flat.
public struct WarpMesh: Codable, Sendable, Equatable {
    public static let sizes = 2...8
    /// How far control points may leave the picture.
    static let pointRange: ClosedRange<Double> = -1...2

    public private(set) var columns: Int
    public private(set) var rows: Int
    /// Row by row from the top left.
    public private(set) var points: [CGPoint]

    public init(columns: Int = 2, rows: Int = 2) {
        self.columns = min(max(columns, Self.sizes.lowerBound), Self.sizes.upperBound)
        self.rows = min(max(rows, Self.sizes.lowerBound), Self.sizes.upperBound)
        points = Self.flatPoints(self.columns, self.rows)
    }

    /// Anything that does not fit together loads as a flat mesh.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(columns: try c.decodeIfPresent(Int.self, forKey: .columns) ?? 2, rows: try c.decodeIfPresent(Int.self, forKey: .rows) ?? 2)
        let saved = try c.decodeIfPresent([CGPoint].self, forKey: .points) ?? []
        guard saved.count == points.count else { return }
        for i in saved.indices { setPoint(column: i % columns, row: i / columns, to: saved[i]) }
    }

    private static func flatPoints(_ c: Int, _ r: Int) -> [CGPoint] {
        (0..<c * r).map { CGPoint(x: Double($0 % c) / Double(c - 1), y: Double($0 / c) / Double(r - 1)) }
    }

    public var isFlat: Bool {
        zip(points, Self.flatPoints(columns, rows)).allSatisfy { abs($0.x - $1.x) < 1e-9 && abs($0.y - $1.y) < 1e-9 }
    }

    public func isCorner(column: Int, row: Int) -> Bool { (column == 0 || column == columns - 1) && (row == 0 || row == rows - 1) }

    public func point(column: Int, row: Int) -> CGPoint? {
        (0..<columns).contains(column) && (0..<rows).contains(row) ? points[row * columns + column] : nil
    }

    /// Corners and points that are not numbers are ignored.
    public mutating func setPoint(column: Int, row: Int, to p: CGPoint) {
        guard (0..<columns).contains(column), (0..<rows).contains(row), !isCorner(column: column, row: row),
              let q = PinQuad.clamped(p, to: Self.pointRange) else { return }
        points[row * columns + column] = q
    }

    /// Where the picture point (u, v) lies on the bent picture. Smooth, and exactly on every control point.
    public func position(_ u: Double, _ v: Double) -> CGPoint {
        Self.sum(points, columns, NaturalSpline(count: columns).weights(at: u), NaturalSpline(count: rows).weights(at: v))
    }

    private static func sum(_ points: [CGPoint], _ columns: Int, _ wu: [Double], _ wv: [Double]) -> CGPoint {
        var x = 0.0, y = 0.0
        for j in wv.indices {
            for i in wu.indices {
                let w = wu[i] * wv[j], p = points[j * columns + i]
                x += w * Double(p.x)
                y += w * Double(p.y)
            }
        }
        return CGPoint(x: x, y: y)
    }

    /// Positions on an even grid of `nu` × `nv` picture points, row by row.
    public func sampled(_ nu: Int, _ nv: Int) -> [CGPoint] {
        let su = NaturalSpline(count: columns), sv = NaturalSpline(count: rows)
        let wu = (0..<nu).map { su.weights(at: Double($0) / Double(max(nu - 1, 1))) }
        let wv = (0..<nv).map { sv.weights(at: Double($0) / Double(max(nv - 1, 1))) }
        return wv.flatMap { v in wu.map { u in Self.sum(points, columns, u, v) } }
    }

    /// The same shape on another grid. Exact when the new grid contains the old one's lines, very close when it has
    /// more points; a coarser grid keeps as much of the curve as it can hold.
    public func resized(columns c: Int, rows r: Int) -> WarpMesh {
        var out = WarpMesh(columns: c, rows: r)
        guard out.columns != columns || out.rows != rows else { return self }
        for (i, p) in sampled(out.columns, out.rows).enumerated() { out.setPoint(column: i % out.columns, row: i / out.columns, to: p) }
        return out
    }

    /// Straight pieces per direction that draw the curve to well under a pixel; 1 for a flat surface.
    public var segments: (columns: Int, rows: Int) {
        guard !isFlat else { return (1, 1) }
        func pieces(_ n: Int) -> Int { Int((64 / Double(n - 1)).rounded(.up)) * (n - 1) }
        return (pieces(columns), pieces(rows))
    }
}

// MARK: - Whole surface

/// Picture position (0...1 across the surface) ↔ position on the output (0...1): the curve, then the corner pin.
public struct SurfaceWarp: Sendable {
    public let pin: Homography
    private let unpin: Homography
    public let mesh: WarpMesh

    /// nil when the corners make no usable shape; such a surface is not drawn.
    public init?(corners: [CGPoint], mesh: WarpMesh) {
        guard let h = Homography(unitSquareTo: corners), let i = h.inverse else { return nil }
        pin = h
        unpin = i
        self.mesh = mesh
    }

    public init?(_ s: MappingSurface) { self.init(corners: s.corners, mesh: s.mesh) }

    public func output(_ uv: CGPoint) -> CGPoint? { pin.apply(mesh.position(Double(uv.x), Double(uv.y))) }

    /// Position on the flat picture before the corner pin: where a mesh point has to go to appear at `p`.
    public func unpinned(_ p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite else { return nil }
        return unpin.apply(p)
    }

    /// The picture position shown at `p`. Next to a flat picture it simply continues, next to a bent one it is the
    /// nearest edge; nil beyond the horizon.
    public func picture(at p: CGPoint) -> CGPoint? {
        guard let q = unpinned(p) else { return nil }
        guard !mesh.isFlat, (-0.5...1.5).contains(Double(q.x)), (-0.5...1.5).contains(Double(q.y)) else { return q }
        // Nearest sample, then Newton steps on the smooth surface.
        let n = 17, grid = mesh.sampled(n, n)
        func distance(_ a: CGPoint) -> Double { hypot(Double(a.x - q.x), Double(a.y - q.y)) }
        let best = grid.indices.min { distance(grid[$0]) < distance(grid[$1]) } ?? 0
        var u = Double(best % n) / Double(n - 1), v = Double(best / n) / Double(n - 1)
        let h = 1e-4
        for _ in 0..<12 {
            let f = mesh.position(u, v)
            let ex = Double(q.x - f.x), ey = Double(q.y - f.y)
            if hypot(ex, ey) < 1e-9 { break }
            let hu = u > 0.5 ? -h : h, hv = v > 0.5 ? -h : h
            let fu = mesh.position(u + hu, v), fv = mesh.position(u, v + hv)
            let a = Double(fu.x - f.x) / hu, b = Double(fv.x - f.x) / hv, c = Double(fu.y - f.y) / hu, d = Double(fv.y - f.y) / hv
            let det = a * d - b * c
            guard abs(det) > 1e-9 else { break }
            u = min(max(u + (d * ex - b * ey) / det, 0), 1)
            v = min(max(v + (a * ey - c * ex) / det, 0), 1)
        }
        return CGPoint(x: u, y: v)
    }
}
