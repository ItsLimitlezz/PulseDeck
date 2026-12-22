import Foundation
import CoreGraphics

// MARK: - Physical size

/// The visible picture area of a screen in millimetres, in content orientation
/// (what the audience sees: a sideways panel showing portrait content is taller than wide).
public struct PhysicalSize: Codable, Sendable, Equatable, Hashable {
    public var widthMM: Double
    public var heightMM: Double

    public init(widthMM: Double, heightMM: Double) {
        self.widthMM = widthMM
        self.heightMM = heightMM
    }

    public var isValid: Bool { widthMM.isFinite && heightMM.isFinite && widthMM > 0 && heightMM > 0 }
    public var rotated: PhysicalSize { PhysicalSize(widthMM: heightMM, heightMM: widthMM) }

    /// The size a display reports, or nil when it cannot be trusted. Projectors and LED processors often report
    /// nothing, a placeholder, or the size of some other panel, so this only accepts numbers that fit the picture.
    public static func plausible(widthMM: Double, heightMM: Double, pixelWidth: Int, pixelHeight: Int) -> PhysicalSize? {
        let size = PhysicalSize(widthMM: widthMM, heightMM: heightMM)
        guard size.isValid, pixelWidth > 0, pixelHeight > 0, min(widthMM, heightMM) >= 60 else { return nil }
        // Aspect ratios written into the size fields (16 × 9 cm and friends) are not sizes.
        let long = max(widthMM, heightMM), short = min(widthMM, heightMM)
        let placeholders: [(Double, Double)] = [(160, 90), (160, 100), (1600, 900), (1600, 1000)]
        if placeholders.contains(where: { abs($0.0 - long) < 1 && abs($0.1 - short) < 1 }) { return nil }
        let dpiX = Double(pixelWidth) / widthMM * 25.4, dpiY = Double(pixelHeight) / heightMM * 25.4
        // Roughly square pixels at a density a real screen can have.
        guard (10...400).contains(dpiX), abs(dpiX / dpiY - 1) < 0.08 else { return nil }
        // Exactly 72 dpi is what macOS makes up when the display reports no size.
        if abs(dpiX - 72) < 0.3, abs(dpiY - 72) < 0.3 { return nil }
        return size
    }
}

extension ScreenConfig {
    public enum SizeSource: Sendable, Equatable { case entered, display, wall }

    /// Pixel size of the content: the resolution, or the whole canvas for a wall.
    public var contentPixelSize: (width: Int, height: Int) {
        wall.enabled ? WallLayout.canvasSize(tileWidth: width, tileHeight: height, wall: wall) : (width, height)
    }

    /// The picture this output makes on `display`, from the size the display reports. Accounts for output rotation
    /// and for the black bars when the output's shape is not the display's.
    public func reportedSize(on display: DisplayInfo?) -> PhysicalSize? {
        guard let display, let panel = display.panelSize, display.pixelWidth > 0, display.pixelHeight > 0 else { return nil }
        let out = outputPixelSize
        let k = min(Double(display.pixelWidth) / Double(max(out.width, 1)), Double(display.pixelHeight) / Double(max(out.height, 1)))
        let size = PhysicalSize(widthMM: Double(out.width) * k * panel.widthMM / Double(display.pixelWidth),
                                heightMM: Double(out.height) * k * panel.heightMM / Double(display.pixelHeight))
        return rotation.swapsAxes ? size.rotated : size
    }

    /// The size used for real-world matching: a wall's own panel sizes, else what was typed in, else what the
    /// assigned display reports. nil = unknown.
    public func realWorldSize(displays: [DisplayInfo]) -> (size: PhysicalSize, source: SizeSource)? {
        if wall.enabled {
            let c = Double(max(1, wall.columns)), r = Double(max(1, wall.rows))
            let s = PhysicalSize(widthMM: c * Double(wall.panelWidthMM) + (c - 1) * Double(wall.bezelMM),
                                 heightMM: r * Double(wall.panelHeightMM) + (r - 1) * Double(wall.bezelMM))
            return s.isValid ? (s, .wall) : nil
        }
        if let s = physicalSize, s.isValid { return (s, .entered) }
        return reportedSize(on: assignedDisplay(in: displays)).map { ($0, .display) }
    }
}

// MARK: - Gaps

/// Distance between the picture areas of two neighbouring screens. Negative = they overlap.
public struct StageGap: Codable, Sendable, Equatable {
    public var a: UUID
    public var b: UUID
    public var mm: Double

    public init(_ a: UUID, _ b: UUID, mm: Double) {
        self.a = a
        self.b = b
        self.mm = mm
    }

    public func joins(_ x: UUID, _ y: UUID) -> Bool { (a == x && b == y) || (a == y && b == x) }
}

extension StageSettings {
    public static let gapRange: ClosedRange<Double> = -20_000...100_000

    public func gap(between a: UUID, and b: UUID) -> Double {
        gaps.first { $0.joins(a, b) }?.mm ?? gapMM
    }

    /// Sets the gap of one pair (nil = back to the common gap).
    public mutating func setGap(between a: UUID, and b: UUID, mm: Double?) {
        gaps.removeAll { $0.joins(a, b) }
        guard let mm, mm.isFinite else { return }
        gaps.append(StageGap(a, b, mm: min(max(mm, Self.gapRange.lowerBound), Self.gapRange.upperBound)))
    }
}

// MARK: - Real-world layout

/// Lays screens out on the stage at one common scale (stage pixels per millimetre), so something 10 cm wide on one
/// screen is 10 cm wide on every other, whatever their pixel density.
///
/// Which screen is next to which, and how their edges line up, comes from the current regions; the distance between
/// them comes from the gaps. Angled screens are placed by their bounding boxes.
public enum RealWorldLayout {
    public struct Item: Sendable {
        public var id: UUID
        /// Content pixels (see `ScreenConfig.contentPixelSize`).
        public var pixelWidth: Int
        public var pixelHeight: Int
        /// Where the screen is now. Only its relation to the others matters, not its scale.
        public var region: StageRegion
        public var size: PhysicalSize?

        public init(id: UUID, pixelWidth: Int, pixelHeight: Int, region: StageRegion, size: PhysicalSize?) {
            self.id = id
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.region = region
            self.size = size
        }
    }

    public struct Result: Sendable, Equatable {
        public var regions: [UUID: StageRegion]
        public var width: Int
        public var height: Int
        public var pixelsPerMM: Double
        /// Screens without a size: the average pixel density of the others was assumed.
        public var assumed: [UUID]
        /// The sharpest screen could not keep its native resolution because of the canvas limit.
        public var limitedByCanvas: Bool
        /// Screens that end up closer than their gap (the gaps and sizes contradict each other).
        public var conflicts: Bool
    }

    public struct Pair: Sendable, Hashable {
        public var a: UUID
        public var b: UUID
    }

    /// Pairs of screens that are directly next to each other (nothing in between), in item order.
    public static func neighbours(_ items: [Item]) -> [Pair] {
        let boxes = items.map { bounds($0.region.corners) }
        var out: [Pair] = []
        for i in items.indices {
            for j in items.indices where j > i && areNeighbours(i, j, boxes) { out.append(Pair(a: items[i].id, b: items[j].id)) }
        }
        return out
    }

    /// nil when no screen has a size.
    public static func arrange(_ items: [Item], stage: StageSettings, maxSide: Int = StageSettings.maxSide) -> Result? {
        // Real sizes can change which screens are next to each other, and with that which gaps apply. Repeat until it
        // settles, so that running it again changes nothing.
        guard var result = pass(items, stage: stage, maxSide: maxSide) else { return nil }
        var items = items
        for _ in 0..<8 {
            for i in items.indices { items[i].region = result.regions[items[i].id] ?? items[i].region }
            guard let next = pass(items, stage: stage, maxSide: maxSide) else { break }
            let settled = next.regions.allSatisfy { id, r in
                guard let o = result.regions[id] else { return false }
                return max(abs(r.x - o.x), abs(r.y - o.y), abs(r.width - o.width), abs(r.height - o.height)) < 1e-3
            }
            if settled { break }
            result = next
        }
        return result
    }

    private static func pass(_ items: [Item], stage: StageSettings, maxSide: Int) -> Result? {
        let known = items.compactMap { i in i.size.flatMap { $0.isValid ? (i, $0) : nil } }
        guard !known.isEmpty else { return nil }
        let mmPerPixel = known.map { ($1.widthMM / Double(max($0.pixelWidth, 1)) + $1.heightMM / Double(max($0.pixelHeight, 1))) / 2 }
            .reduce(0, +) / Double(known.count)
        var assumed: [UUID] = []
        let sizes: [PhysicalSize] = items.map { i in
            if let s = i.size, s.isValid { return s }
            assumed.append(i.id)
            return PhysicalSize(widthMM: Double(max(i.pixelWidth, 1)) * mmPerPixel, heightMM: Double(max(i.pixelHeight, 1)) * mmPerPixel)
        }

        // Bounding boxes now (stage pixels) and the size of the new ones (mm).
        let old = items.map { bounds($0.region.corners) }
        let extent = items.indices.map { i in
            let r = StageRegion(x: 0, y: 0, width: sizes[i].widthMM, height: sizes[i].heightMM, angle: items[i].region.angle)
            return bounds(r.corners).size
        }

        // Grow outwards from the top-left screen, always adding the closest neighbour of what is already placed.
        var placed: [Int: CGRect] = [:]
        let first = items.indices.min { (old[$0].minX, old[$0].minY) < (old[$1].minX, old[$1].minY) }!
        placed[first] = CGRect(origin: .zero, size: extent[first])
        while placed.count < items.count {
            var best: (parent: Int, child: Int, key: (Int, Double, Double))?
            for p in placed.keys.sorted() {
                for c in items.indices where placed[c] == nil {
                    let rel = Relation(old[p], old[c])
                    let key = (areNeighbours(p, c, old) ? 0 : 1, rel.distance.rounded(), -rel.shared)
                    if best == nil || key < best!.key { best = (p, c, key) }
                }
            }
            guard let (p, c, _) = best else { break }
            var box = place(c, nextTo: p, at: placed[p]!, old: old, extent: extent[c], gap: stage.gap(between: items[p].id, and: items[c].id))
            // Keep the gap to every other neighbour that is already there too.
            for q in placed.keys.sorted() where q != p && areNeighbours(q, c, old) {
                let gap = stage.gap(between: items[q].id, and: items[c].id), other = placed[q]!
                switch Relation(old[q], old[c]).side {
                case .right: box.origin.x = max(box.minX, other.maxX + gap)
                case .left: box.origin.x = min(box.minX, other.minX - gap - box.width)
                case .below: box.origin.y = max(box.minY, other.maxY + gap)
                case .above: box.origin.y = min(box.minY, other.minY - gap - box.height)
                }
            }
            placed[c] = box
        }

        var conflicts = false
        for i in items.indices {
            for j in items.indices where j > i {
                let allowed = areNeighbours(i, j, old) ? stage.gap(between: items[i].id, and: items[j].id) : min(0, stage.gapMM)
                if Relation(placed[i]!, placed[j]!).separation < allowed - 0.5 { conflicts = true }
            }
        }

        // One scale for all: the sharpest screen keeps its native resolution, unless the canvas gets too big.
        let all = placed.values.reduce(CGRect.null) { $0.union($1) }
        let native = known.map { max(Double($0.pixelWidth) / $1.widthMM, Double($0.pixelHeight) / $1.heightMM) }.max()!
        let limit = Double(maxSide) / max(all.width, all.height)
        let k = min(native, limit)
        var regions: [UUID: StageRegion] = [:]
        for i in items.indices {
            let box = placed[i]!, w = sizes[i].widthMM * k, h = sizes[i].heightMM * k
            regions[items[i].id] = StageRegion(x: (box.midX - all.minX) * k - w / 2, y: (box.midY - all.minY) * k - h / 2,
                                               width: w, height: h, angle: items[i].region.angle)
        }
        func side(_ mm: CGFloat) -> Int { min(maxSide, max(16, Int((Double(mm) * k - 1e-6).rounded(.up)))) }
        return Result(regions: regions, width: side(all.width), height: side(all.height), pixelsPerMM: k, assumed: assumed,
                      limitedByCanvas: native > limit * (1 + 1e-9), conflicts: conflicts)
    }

    // MARK: Geometry

    private enum Side { case left, right, above, below }

    /// Where `b` is as seen from `a`.
    private struct Relation {
        let side: Side
        /// Distance along that side's axis (negative = overlapping).
        let separation: Double
        /// Straight distance between the boxes (0 when they touch or overlap).
        let distance: Double
        /// Length they share along the edge between them (≤ 0 = they only meet diagonally).
        let shared: Double

        init(_ a: CGRect, _ b: CGRect) {
            let sx = Double(max(b.minX - a.maxX, a.minX - b.maxX)), sy = Double(max(b.minY - a.maxY, a.minY - b.maxY))
            distance = hypot(max(sx, 0), max(sy, 0))
            if sx >= sy {
                side = b.midX >= a.midX ? .right : .left
                separation = sx
                shared = -sy
            } else {
                side = b.midY >= a.midY ? .below : .above
                separation = sy
                shared = -sx
            }
        }

        var isHorizontal: Bool { side == .left || side == .right }
    }

    private static func areNeighbours(_ i: Int, _ j: Int, _ boxes: [CGRect]) -> Bool {
        let a = boxes[i], b = boxes[j], rel = Relation(a, b), h = rel.isHorizontal
        let edge = h ? min(a.height, b.height) : min(a.width, b.width)
        guard rel.shared > 0.05 * Double(edge) else { return false }
        let lo = h ? min(a.midX, b.midX) : min(a.midY, b.midY), hi = h ? max(a.midX, b.midX) : max(a.midY, b.midY)
        return !boxes.indices.contains { k in
            guard k != i, k != j else { return false }
            let c = h ? boxes[k].midX : boxes[k].midY
            let ra = Relation(a, boxes[k]), rb = Relation(b, boxes[k])
            return c > lo && c < hi && ra.isHorizontal == h && rb.isHorizontal == h && ra.shared > 0 && rb.shared > 0
        }
    }

    private static func place(_ c: Int, nextTo p: Int, at parent: CGRect, old: [CGRect], extent: CGSize, gap: Double) -> CGRect {
        let a = old[p], b = old[c], side = Relation(a, b).side
        let y = align(a.minY, a.maxY, b.minY, b.maxY, newStart: parent.minY, newLength: parent.height, childLength: extent.height)
        let x = align(a.minX, a.maxX, b.minX, b.maxX, newStart: parent.minX, newLength: parent.width, childLength: extent.width)
        let origin = switch side {
        case .right: CGPoint(x: parent.maxX + gap, y: y)
        case .left: CGPoint(x: parent.minX - gap - extent.width, y: y)
        case .below: CGPoint(x: x, y: parent.maxY + gap)
        case .above: CGPoint(x: x, y: parent.minY - gap - extent.height)
        }
        return CGRect(origin: origin, size: extent)
    }

    /// Lines B up with A along their shared edge the way they are lined up now: edges or centres that match keep
    /// matching, otherwise the middle of the stretch they share stays the same point on both screens.
    private static func align(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double,
                              newStart: Double, newLength la: Double, childLength lb: Double) -> Double {
        let tolerance = max(1, 0.01 * min(a1 - a0, b1 - b0))
        let starts = abs(a0 - b0) <= tolerance, ends = abs(a1 - b1) <= tolerance
        if starts && ends || abs((a0 + a1) - (b0 + b1)) <= 2 * tolerance { return newStart + (la - lb) / 2 }
        if starts { return newStart }
        if ends { return newStart + la - lb }
        let scale = la / max(a1 - a0, 1e-9)
        if b0 >= a1 { return newStart + la + (b0 - a1) * scale }
        if b1 <= a0 { return newStart - (a0 - b1) * scale - lb }
        let mid = (max(a0, b0) + min(a1, b1)) / 2
        return newStart + (mid - a0) * scale - (mid - b0) / max(b1 - b0, 1e-9) * lb
    }

    private static func bounds(_ pts: [CGPoint]) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let x0 = xs.min() ?? 0, y0 = ys.min() ?? 0
        return CGRect(x: x0, y: y0, width: (xs.max() ?? 0) - x0, height: (ys.max() ?? 0) - y0)
    }
}
