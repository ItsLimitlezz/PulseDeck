import XCTest
import CoreGraphics
import simd
@testable import PulseCore

final class ProjectionMappingTests: XCTestCase {
    private let leaning = [CGPoint(x: 0.2, y: 0.1), CGPoint(x: 0.9, y: 0.3), CGPoint(x: 0.8, y: 0.7), CGPoint(x: 0.1, y: 0.95)]

    private func assertNear(_ a: CGPoint?, _ b: CGPoint, _ tolerance: Double = 1e-9, _ message: String = "", line: UInt = #line) throws {
        let a = try XCTUnwrap(a, message, line: line)
        XCTAssertEqual(Double(a.x), Double(b.x), accuracy: tolerance, message, line: line)
        XCTAssertEqual(Double(a.y), Double(b.y), accuracy: tolerance, message, line: line)
    }

    private func grid(_ n: Int) -> [CGPoint] {
        (0...n).flatMap { j in (0...n).map { i in CGPoint(x: Double(i) / Double(n), y: Double(j) / Double(n)) } }
    }

    // MARK: Corner pin

    func testHomographyHitsItsCornersAndComesBack() throws {
        let h = try XCTUnwrap(Homography(unitSquareTo: leaning)), back = try XCTUnwrap(h.inverse)
        for (from, to) in zip(PinQuad.full, leaning) { try assertNear(h.apply(from), to) }
        for p in grid(7) { try assertNear(back.apply(try XCTUnwrap(h.apply(p))), p) }
        let same = h * back
        let k = same.r2.z
        try assertNear(same.apply(CGPoint(x: 0.3, y: 0.6)), CGPoint(x: 0.3, y: 0.6))
        XCTAssertGreaterThan(abs(k), 1e-12)
        XCTAssertEqual(Homography(unitSquareTo: PinQuad.full), .identity)
    }

    func testPerspectiveKeepsLinesStraightAndMeetsAtTheDiagonals() throws {
        // A wall seen from the side: the middle of the picture lies where the diagonals cross, not halfway.
        let wall = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0.25), CGPoint(x: 1, y: 0.75), CGPoint(x: 0, y: 1)]
        let h = try XCTUnwrap(Homography(unitSquareTo: wall))
        // y = x·0.75 and y = 1 − x·0.75 … cross at x = 2/3.
        try assertNear(h.apply(CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 2.0 / 3, y: 0.5))
        let g = try XCTUnwrap(Homography(unitSquareTo: leaning))
        let a = try XCTUnwrap(g.apply(CGPoint(x: 0.1, y: 0.2))), b = try XCTUnwrap(g.apply(CGPoint(x: 0.5, y: 0.45))), c = try XCTUnwrap(g.apply(CGPoint(x: 0.9, y: 0.7)))
        XCTAssertEqual(Double((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)), 0, accuracy: 1e-12)
    }

    func testBadCornersAreRefused() {
        let crossed = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
        let dented = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0, y: 1)]
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.7, y: 0)]
        var nan = PinQuad.full, far = PinQuad.full
        nan[2].x = .nan
        far[1].x = 1e9
        for q in [crossed, dented, line, nan, far, [], Array(repeating: CGPoint(x: 0.5, y: 0.5), count: 4)] {
            XCTAssertFalse(PinQuad.isUsable(q), "\(q)")
            XCTAssertNil(Homography(unitSquareTo: q))
            XCTAssertNil(SurfaceWarp(corners: q, mesh: WarpMesh()))
        }
        // Mirrored, and corners outside the output, are fine.
        XCTAssertNotNil(Homography(unitSquareTo: [PinQuad.full[1], PinQuad.full[0], PinQuad.full[3], PinQuad.full[2]]))
        XCTAssertNotNil(Homography(unitSquareTo: [CGPoint(x: -0.5, y: -0.5), CGPoint(x: 1.5, y: -0.2), CGPoint(x: 1.2, y: 1.4), CGPoint(x: -0.1, y: 1)]))
    }

    func testMovingACornerStopsBeforeTheShapeBreaks() {
        let q = PinQuad.moved(PinQuad.full, corner: 0, to: CGPoint(x: 0.9, y: 0.9))
        XCTAssertTrue(PinQuad.isUsable(q))
        XCTAssertEqual(Double(q[0].x), 0.5, accuracy: 0.03)          // the diagonal between its neighbours
        XCTAssertEqual(Array(q[1...]), Array(PinQuad.full[1...]))
        XCTAssertEqual(PinQuad.moved(PinQuad.full, corner: 0, to: CGPoint(x: Double.nan, y: 0)), PinQuad.full)
        XCTAssertEqual(PinQuad.moved(PinQuad.full, corner: 9, to: .zero), PinQuad.full)
        let far = PinQuad.translated(PinQuad.full, dx: 100, dy: -100)
        XCTAssertEqual(far[1].x, 3); XCTAssertEqual(far[0].y, -2)
        XCTAssertTrue(PinQuad.isUsable(far))
    }

    // MARK: Curves

    private var bent: WarpMesh {
        var m = WarpMesh(columns: 4, rows: 3)
        m.setPoint(column: 1, row: 0, to: CGPoint(x: 0.3, y: -0.12))
        m.setPoint(column: 2, row: 0, to: CGPoint(x: 0.7, y: -0.1))
        m.setPoint(column: 1, row: 1, to: CGPoint(x: 0.35, y: 0.42))
        m.setPoint(column: 2, row: 2, to: CGPoint(x: 0.66, y: 0.9))
        return m
    }

    func testTheCurvePassesThroughEveryPointAndIsSmooth() throws {
        let m = bent
        for r in 0..<3 {
            for c in 0..<4 { try assertNear(m.position(Double(c) / 3, Double(r) / 2), try XCTUnwrap(m.point(column: c, row: r))) }
        }
        // No kink at a control point: the slopes on both sides agree.
        let h = 1e-5, x = 1.0 / 3
        let left = Double(m.position(x, 0).y - m.position(x - h, 0).y) / h, right = Double(m.position(x + h, 0).y - m.position(x, 0).y) / h
        XCTAssertEqual(left, right, accuracy: 1e-3)
        // The corner pin's points never move.
        var fixed = m
        fixed.setPoint(column: 0, row: 0, to: CGPoint(x: 0.4, y: 0.4))
        fixed.setPoint(column: 1, row: 1, to: CGPoint(x: Double.nan, y: 0))
        XCTAssertEqual(fixed, m)
    }

    func testAFlatGridOfAnySizeIsTheIdentity() throws {
        for n in WarpMesh.sizes {
            let m = WarpMesh(columns: n, rows: 9 - max(n, 2) < 2 ? 2 : 9 - n)
            XCTAssertTrue(m.isFlat)
            XCTAssertEqual(m.segments.columns, 1)
            for p in grid(6) { try assertNear(m.position(Double(p.x), Double(p.y)), p) }
        }
        XCTAssertEqual(WarpMesh(columns: 99, rows: -4).columns, 8)
        XCTAssertEqual(WarpMesh(columns: 99, rows: -4).rows, 2)
    }

    func testAnotherGridKeepsTheShape() throws {
        let m = bent
        let finer = m.resized(columns: 7, rows: 5)      // contains the lines of 4 × 3
        for p in grid(20) { try assertNear(finer.position(Double(p.x), Double(p.y)), m.position(Double(p.x), Double(p.y)), 1e-9) }
        let other = m.resized(columns: 8, rows: 8)      // doesn't
        for p in grid(20) { try assertNear(other.position(Double(p.x), Double(p.y)), m.position(Double(p.x), Double(p.y)), 0.01) }
        XCTAssertEqual(m.resized(columns: 4, rows: 3), m)
        XCTAssertTrue(WarpMesh().resized(columns: 5, rows: 4).isFlat)
        let sampled = m.sampled(5, 3)
        try assertNear(sampled[1 * 5 + 2], m.position(0.5, 0.5))
    }

    func testCurveAndCornersCombineAndInvert() throws {
        let warp = try XCTUnwrap(SurfaceWarp(corners: leaning, mesh: bent))
        for (uv, corner) in zip(PinQuad.full, leaning) { try assertNear(warp.output(uv), corner) }
        for p in grid(9) { try assertNear(warp.picture(at: try XCTUnwrap(warp.output(p))), p, 1e-5, "\(p)") }
        XCTAssertNil(warp.picture(at: CGPoint(x: Double.nan, y: 0)))
        let flat = try XCTUnwrap(SurfaceWarp(corners: PinQuad.full, mesh: WarpMesh()))
        try assertNear(flat.picture(at: CGPoint(x: 1.5, y: -0.25)), CGPoint(x: 1.5, y: -0.25))
    }

    // MARK: Handles

    func testHandlesGoWhereTheyAreDragged() throws {
        var s = MappingSurface(name: "S")
        s.corners = leaning
        s.mesh = WarpMesh(columns: 3, rows: 3)
        let mask = MappingMask()
        s.masks = [mask]
        XCTAssertEqual(s.handles(mask: nil).count, 9)
        XCTAssertEqual(s.handles(mask: mask.id).count, 4)
        for h in s.handles(mask: nil) + s.handles(mask: mask.id) {
            let p = try XCTUnwrap(s.position(of: h)), goal = CGPoint(x: Double(p.x) + 0.02, y: Double(p.y) - 0.015)
            s.move(h, to: goal)
            try assertNear(s.position(of: h), goal, 1e-5, "\(h)")
        }
        XCTAssertNil(s.position(of: .corner(4)))
        XCTAssertNil(s.position(of: .mesh(column: 3, row: 0)))
        XCTAssertNil(s.position(of: .mask(mask.id, 4)))
        XCTAssertNil(s.position(of: .mask(UUID(), 0)))
    }

    func testMasksFollowAndGainPoints() throws {
        var s = MappingSurface(name: "S")
        var mask = MappingMask()
        s.masks = [mask]
        s.translate(mask: mask.id, dx: 0.1, dy: 0)
        try assertNear(s.masks[0].points[0], CGPoint(x: 0.35, y: 0.25))
        s.translate(mask: mask.id, dx: 50, dy: 0)       // the whole shape stops together
        XCTAssertEqual(Double(s.masks[0].points[1].x), 1.5, accuracy: 1e-9)
        XCTAssertEqual(Double(s.masks[0].points[0].x), 1.0, accuracy: 1e-9)
        s.masks = [mask]
        XCTAssertEqual(s.insertMaskPoint(mask: mask.id, near: CGPoint(x: 0.76, y: 0.5)), .mask(mask.id, 2))
        try assertNear(s.masks[0].points[2], CGPoint(x: 0.75, y: 0.5))
        XCTAssertEqual(s.insertMaskPoint(mask: mask.id, near: CGPoint(x: 0.2, y: 0.5)), .mask(mask.id, 5))
        mask.points = MappingMask.ellipse(points: 32)
        s.masks = [mask]
        XCTAssertNil(s.insertMaskPoint(mask: mask.id, near: .zero))
        XCTAssertEqual(MappingSurface(name: "").outline().count, 4)
    }

    // MARK: Masks

    func testMaskModes() {
        let k = SIMD2(1.0, 1.0), inside = CGPoint(x: 0.5, y: 0.5), outside = CGPoint(x: 0.1, y: 0.5)
        let hole = MappingMask(mode: .subtract, points: MappingMask.rectangle.map { CGPoint(x: 0.4 + ($0.x - 0.25) * 0.4, y: 0.4 + ($0.y - 0.25) * 0.4) })
        func see(_ m: [MappingMask], _ p: CGPoint) -> Double { MappingMask.visibility(m, at: p, proportions: k) }
        XCTAssertEqual(see([], outside), 1)
        XCTAssertEqual(see([MappingMask()], inside), 1); XCTAssertEqual(see([MappingMask()], outside), 0)
        XCTAssertEqual(see([MappingMask(mode: .subtract)], inside), 0); XCTAssertEqual(see([MappingMask(mode: .subtract)], outside), 1)
        XCTAssertEqual(see([MappingMask(), hole], inside), 0)                      // a frame
        XCTAssertEqual(see([MappingMask(), hole], CGPoint(x: 0.3, y: 0.3)), 1)
        XCTAssertEqual(see([hole, MappingMask()], inside), 1)                      // order matters
        var off = MappingMask(), thin = MappingMask()
        off.enabled = false
        thin.points = [.zero, CGPoint(x: 1, y: 1)]
        XCTAssertEqual(see([off, thin], outside), 1)
    }

    func testSoftEdgeIsCentredAndEquallyWideBothWays() {
        var m = MappingMask()
        m.softness = 0.2
        let k = SIMD2(2.0, 1.0)         // a 2:1 picture: 0.1 of its width = 0.2 of its height
        func see(_ x: Double, _ y: Double) -> Double { MappingMask.visibility([m], at: CGPoint(x: x, y: y), proportions: k) }
        XCTAssertEqual(see(0.25, 0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(see(0.5, 0.25), 0.5, accuracy: 1e-9)
        XCTAssertEqual(see(0.25 + 0.025, 0.5), see(0.5, 0.25 + 0.05), accuracy: 1e-9)
        XCTAssertEqual(see(0.25 + 0.051, 0.5), 1, accuracy: 1e-9)
        XCTAssertEqual(see(0.25 - 0.051, 0.5), 0, accuracy: 1e-9)
    }

    // MARK: Edge blend

    func testTwoProjectorsAddUpToConstantLight() {
        for curve in [1.0, 1.7, 2, 4] {
            for gamma in [1.0, 2.2, 3] {
                var a = EdgeBlend(), b = EdgeBlend()
                a.right = 0.25; b.left = 0.25
                a.curve = curve; b.curve = curve; a.gamma = gamma; b.gamma = gamma
                for i in 0...40 {
                    let x = Double(i) / 40 * 0.25
                    let sum = pow(a.gain(0.75 + x, 0.5), gamma) + pow(b.gain(x, 0.5), gamma)
                    XCTAssertEqual(sum, 1, accuracy: 1e-9, "curve \(curve) gamma \(gamma) at \(x)")
                }
                XCTAssertEqual(a.gain(0.5, 0.5), 1); XCTAssertEqual(a.gain(1, 0.5), 0); XCTAssertEqual(b.gain(0, 0.5), 0)
            }
        }
        // Four projectors around one corner.
        var sum = 0.0
        let x = 0.1, y = 0.07
        for (left, top) in [(true, true), (false, true), (true, false), (false, false)] {
            var e = EdgeBlend()
            if left { e.right = 0.3 } else { e.left = 0.3 }
            if top { e.bottom = 0.3 } else { e.top = 0.3 }
            sum += e.light(left ? 0.7 + x : x, top ? 0.7 + y : y)
        }
        XCTAssertEqual(sum, 1, accuracy: 1e-9)
        XCTAssertFalse(EdgeBlend().isActive)
        XCTAssertEqual(EdgeBlend().gain(0, 0), 1)
    }

    func testBlackLevelIsEvenAcrossTheOverlap() {
        var a = EdgeBlend()
        a.right = 0.2; a.bottom = 0.2; a.blackLevel = 0.05
        let black = pow(0.05, a.gamma)      // one projector's own black light
        // Projectors that shine there, plus what is added.
        for (u, v, n) in [(0.5, 0.5, 1.0), (0.9, 0.5, 2), (0.5, 0.9, 2), (0.9, 0.9, 4)] {
            XCTAssertEqual(pow(a.lift(u, v), a.gamma) + n * black, 4 * black, accuracy: 1e-12)
        }
        XCTAssertEqual(EdgeBlend().lift(0.5, 0.5), 0)
    }

    func testBlendWidthsFromTheStage() throws {
        var s = Show.makeDefault()
        var a = ScreenConfig(name: "A", width: 1000, height: 500), b = ScreenConfig(name: "B", width: 1000, height: 500), c = ScreenConfig(name: "C", width: 1000, height: 500)
        a.stageRegion = StageRegion(x: 0, y: 0, width: 1000, height: 500)
        b.stageRegion = StageRegion(x: 800, y: 0, width: 1000, height: 500)
        c.stageRegion = StageRegion(x: 0, y: 450, width: 1000, height: 500)
        s.screens = [a, b, c]
        XCTAssertNil(EdgeBlend.stageOverlap(of: a.id, in: s))       // the stage is off
        s.stage.enabled = true
        let o = try XCTUnwrap(EdgeBlend.stageOverlap(of: a.id, in: s))
        XCTAssertEqual(o.right, 0.2, accuracy: 1e-9); XCTAssertEqual(o.bottom, 0.1, accuracy: 1e-9)
        XCTAssertEqual(o.left, 0); XCTAssertEqual(o.top, 0)
        XCTAssertEqual(try XCTUnwrap(EdgeBlend.stageOverlap(of: b.id, in: s)).left, 0.2, accuracy: 1e-9)
        s.screens[1].stageRegion?.angle = 10
        s.screens[2].stageRegion?.y = 500
        XCTAssertNil(EdgeBlend.stageOverlap(of: a.id, in: s))
        // Both turned: the overlap is still on A's own right side.
        s.screens[0].stageRegion = StageRegion(x: 0, y: 0, width: 1000, height: 500, angle: 90)
        s.screens[1].stageRegion = StageRegion(x: 0, y: 900, width: 1000, height: 500, angle: 90)
        XCTAssertEqual(try XCTUnwrap(EdgeBlend.stageOverlap(of: a.id, in: s)).right, 0.1, accuracy: 1e-9)
    }

    // MARK: Files

    private func mapped(_ show: Show) -> ProjectionMapping {
        var a = MappingSurface(name: "Front"), b = MappingSurface(name: "Side")
        a.corners = leaning
        a.mesh = bent
        a.masks = [MappingMask(), MappingMask(mode: .subtract, points: MappingMask.ellipse())]
        a.blend.left = 0.2; a.blend.blackLevel = 0.03
        a.crop = CropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
        b.source = .layers
        b.layerIDs = [show.layers[1].id, show.layers[3].id]
        var p = ProjectionMapping()
        p.surfaces = [a, b]
        return p
    }

    func testRoundTripAndOldFiles() throws {
        var s = Show.makeDefault()
        s.screens[0].projection = mapped(s)
        XCTAssertEqual(s.normalized().screens[0].projection, s.screens[0].projection, "a valid mapping must not be touched")
        XCTAssertEqual(try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(s)).screens[0].projection, s.screens[0].projection)
        let old = try OldShow.load()
        XCTAssertFalse(old.screens.isEmpty)
        XCTAssertTrue(old.screens.allSatisfy { $0.projection == nil && $0.activeProjection == nil })
    }

    func testDamagedMappingsLoadAsSomethingSensible() throws {
        func screen(_ projection: String) throws -> ScreenConfig {
            var s = Show.makeDefault()
            s.screens = [try JSONDecoder().decode(ScreenConfig.self, from: Data(#"{"name":"S","width":640,"height":360,"projection":\#(projection)}"#.utf8))]
            return s.normalized().screens[0]
        }
        XCTAssertNil(try screen(#""nonsense""#).projection)
        XCTAssertEqual(try screen("{}").projection, ProjectionMapping())
        XCTAssertNil(try screen("{}").activeProjection)
        let s = try screen(#"""
            {"surfaces":[{"name":"A","source":"hologram","corners":[[0,0],[1,1],[1,0],[0,1]],"crop":{"x":5,"y":0,"width":0,"height":2},
              "mesh":{"columns":3,"rows":3,"points":[[0,0]]},"blend":{"left":7,"gamma":0},
              "masks":[{"mode":"xor","points":[[9,9],[0,0],[1,0]],"softness":-1}]}]}
            """#)
        let a = try XCTUnwrap(s.projection?.surfaces.first)
        XCTAssertEqual(a.source, .output)
        XCTAssertEqual(a.corners, PinQuad.full)
        XCTAssertEqual(a.crop, CropRect(x: 0.98, y: 0, width: CropRect.minSize, height: 1))
        XCTAssertTrue(a.mesh.isFlat); XCTAssertEqual(a.mesh.columns, 3)
        XCTAssertEqual(a.blend.left, 0.5); XCTAssertEqual(a.blend.gamma, 1); XCTAssertEqual(a.blend.curve, 2)
        XCTAssertEqual(a.masks[0].mode, .add); XCTAssertEqual(a.masks[0].softness, 0); XCTAssertEqual(a.masks[0].points[0], CGPoint(x: 1.5, y: 1.5))
    }

    func testNothingInAMappingCanBreakSaving() throws {
        var s = MappingSurface(name: "S")
        s.mesh = WarpMesh(columns: 3, rows: 3)
        for h in s.handles(mask: nil) { s.move(h, to: CGPoint(x: Double.infinity, y: .nan)) }
        s.crop = CropRect(x: .nan, y: 0, width: 1, height: 1)
        s.blend.left = .nan; s.blend.curve = .infinity
        s.masks = [MappingMask(points: [CGPoint(x: Double.nan, y: 0), .zero])]
        s.masks[0].softness = .nan
        var p = ProjectionMapping()
        p.surfaces = Array(repeating: s, count: 40)
        let clean = p.sanitized()
        XCTAssertNoThrow(try JSONEncoder().encode(clean))
        XCTAssertEqual(clean.surfaces.count, ProjectionMapping.maxSurfaces)
        XCTAssertEqual(Set(clean.surfaces.map(\.id)).count, clean.surfaces.count)
        XCTAssertEqual(clean.sanitized(), clean)
    }

    // MARK: Layers and venues

    func testLayerChoicesSurviveAddingAndRemovingLayers() throws {
        var s = Show.makeDefault()
        s.screens[0].projection = mapped(s)
        let keep = s.layers[3].id
        XCTAssertNotNil(s.addLayer())
        func mask() throws -> [Bool] { try XCTUnwrap(s.screens[0].projection?.surfaces[1]).layerMask(in: s) }
        XCTAssertEqual(try mask(), [false, true, false, true, false])
        XCTAssertTrue(s.removeLayer(at: 1, bar: 0))
        XCTAssertEqual(try mask(), [false, false, true, false])
        XCTAssertEqual(s.screens[0].projection?.surfaces[1].layerIDs, [keep])
    }

    func testVenueLayoutsCarryTheMappingButNotTheLayers() throws {
        var s = Show.makeDefault()
        s.screens[0].projection = mapped(s)
        let v = VenueLayout(name: "Club", show: s, savedAt: Date(timeIntervalSince1970: 1_000))   // files keep whole seconds
        let saved = try XCTUnwrap(v.screens[0].projection)
        XCTAssertEqual(saved.surfaces[1].source, .output)
        XCTAssertTrue(saved.surfaces.allSatisfy(\.layerIDs.isEmpty))
        XCTAssertEqual(saved.surfaces[0].corners, leaning)
        XCTAssertEqual(try VenueLayoutFile.decode(VenueLayoutFile.encode([v])), [v])

        // The same show gets its own layer choice back with the saved shape.
        var changed = s
        changed.screens[0].projection?.surfaces[0].corners = PinQuad.full
        XCTAssertEqual(v.apply(to: changed, displays: []).show.screens[0].projection, s.screens[0].projection)
        // Another show gets the shapes and shows its own picture on them.
        var other = s
        other.screens[0].projection = nil
        XCTAssertEqual(v.apply(to: other, displays: []).show.screens[0].projection, saved)
        other.screens = []
        let added = v.apply(to: other, displays: []).show.screens
        XCTAssertEqual(added.first?.projection, saved)
    }

    func testLayoutsWithoutMappingClearItAndOlderOnesLeaveIt() throws {
        var s = Show.makeDefault()
        var v = VenueLayout(name: "Plain", show: s)
        s.screens[0].projection = mapped(s)
        XCTAssertNil(v.apply(to: s, displays: []).show.screens[0].projection)
        for i in v.screens.indices { v.screens[i].projection = nil }     // saved by an earlier version
        XCTAssertEqual(v.apply(to: s, displays: []).show.screens[0].projection, s.screens[0].projection)
    }

    func testActiveOnlyWithSomethingToDraw() {
        var s = ScreenConfig(name: "S", width: 16, height: 16)
        XCTAssertNil(s.activeProjection)
        s.projection = ProjectionMapping()
        XCTAssertNil(s.activeProjection)
        s.projection?.surfaces = [MappingSurface(name: "A")]
        XCTAssertNotNil(s.activeProjection)
        s.projection?.enabled = false
        XCTAssertNil(s.activeProjection)
        XCTAssertFalse(MappingAlignment(screen: s.id).isVisible, "opening the editor must not change an output")
    }
}
