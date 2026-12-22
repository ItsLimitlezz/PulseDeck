import XCTest
import Metal
import QuartzCore
import ImageIO
import UniformTypeIdentifiers
import simd
@testable import PulseRender
@testable import PulseCore

/// Offscreen only: these never open an output window. To also write PNGs, run with a folder in `PULSE_RENDER_OUT`
/// (see `testWritePNGs`).
final class ProjectionRenderTests: XCTestCase {
    // MARK: Helpers

    /// BGRA pixels, top-left origin.
    private struct Bitmap: Equatable {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init(_ texture: MTLTexture) {
            width = texture.width
            height = texture.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }

        func rgb(_ x: Int, _ y: Int) -> [Int] {
            let i = (y * width + x) * 4
            return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])]
        }

        var isBlack: Bool { stride(from: 0, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 0 && bytes[$0 + 1] == 0 && bytes[$0 + 2] == 0 } }

        /// Largest difference in any channel.
        func difference(_ o: Bitmap) -> Int {
            guard o.bytes.count == bytes.count else { return 256 }
            return zip(bytes, o.bytes).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        }
    }

    private static let cyan = [57, 231, 255], magenta = [255, 0, 184]

    private func makeCore() throws -> EngineCore {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        return try EngineCore(frames: AudioFrameBus())
    }

    /// A source picture from a function of the pixel → (r, g, b).
    private func picture(_ core: EngineCore, _ w: Int, _ h: Int, _ color: (Int, Int) -> (Int, Int, Int)) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPUContext.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        let tex = try XCTUnwrap(core.gpu.device.makeTexture(descriptor: desc))
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = color(x, y), i = (y * w + x) * 4
                bytes[i] = UInt8(c.2); bytes[i + 1] = UInt8(c.1); bytes[i + 2] = UInt8(c.0)
            }
        }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w * 4)
        return tex
    }

    /// Red runs left to right and green top to bottom, so a colour says which picture point it is.
    private func ramps(_ core: EngineCore) throws -> MTLTexture { try picture(core, 256, 256) { ($0, $1, 0) } }
    private func white(_ core: EngineCore) throws -> MTLTexture { try picture(core, 64, 64) { _, _ in (255, 255, 255) } }
    private func noise(_ core: EngineCore, _ w: Int, _ h: Int) throws -> MTLTexture {
        try picture(core, w, h) { x, y in ((x * 37 + y * 11) % 256, (x * 5 + y * 83) % 256, (x * y) % 256) }
    }

    private func target(_ core: EngineCore, _ w: Int, _ h: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPUContext.pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        return try XCTUnwrap(core.gpu.device.makeTexture(descriptor: desc))
    }

    private func screen(_ w: Int, _ h: Int, _ surfaces: [MappingSurface]) -> ScreenConfig {
        var s = ScreenConfig(name: "Projector", width: w, height: h)
        s.projection = ProjectionMapping()
        s.projection?.surfaces = surfaces
        return s
    }

    private func draw(_ core: EngineCore, _ screen: ScreenConfig, _ texture: MTLTexture, tile: Int = 0,
                      _ change: (inout ProjectionFrame) -> Void = { _ in }) throws -> Bitmap {
        let size = screen.outputPixelSize, out = try target(core, size.width, size.height)
        let cb = try XCTUnwrap(core.gpu.queue.makeCommandBuffer())
        var frame = ProjectionFrame(items: (screen.projection?.surfaces ?? []).map { .init(surface: $0, texture: texture, crop: $0.crop) }, screen: screen)
        change(&frame)
        let loop = RenderLoop(role: .output(screen.id), core: core, layers: [CAMetalLayer()], tiles: [tile])    // never started
        loop.present(mapped: frame, tile: tile, into: out, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        return Bitmap(out)
    }

    private func plain(_ core: EngineCore, _ screen: ScreenConfig, _ texture: MTLTexture, tile: Int = 0) throws -> Bitmap {
        let size = screen.outputPixelSize, out = try target(core, size.width, size.height)
        let cb = try XCTUnwrap(core.gpu.queue.makeCommandBuffer())
        let loop = RenderLoop(role: .output(screen.id), core: core, layers: [CAMetalLayer()], tiles: [tile])
        loop.present(content: texture, screen: screen, tile: tile, outlines: [], into: out, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        return Bitmap(out)
    }

    private var bent: WarpMesh {
        var m = WarpMesh(columns: 4, rows: 3)
        m.setPoint(column: 1, row: 0, to: CGPoint(x: 0.33, y: 0.12))
        m.setPoint(column: 2, row: 0, to: CGPoint(x: 0.67, y: 0.12))
        m.setPoint(column: 1, row: 1, to: CGPoint(x: 0.36, y: 0.56))
        m.setPoint(column: 1, row: 2, to: CGPoint(x: 0.33, y: 1.1))
        return m
    }
    private let leaning = [CGPoint(x: 0.2, y: 0.1), CGPoint(x: 0.9, y: 0.3), CGPoint(x: 0.8, y: 0.8), CGPoint(x: 0.1, y: 0.85)]

    // MARK: Tests

    func testUniformLayoutMatchesTheShader() {
        XCTAssertEqual(MemoryLayout<SurfaceU>.stride, 128)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.crop), 48)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.blend), 64)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.proportions), 80)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.size), 88)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.curve), 96)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.maskCount), 108)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.helper), 112)
        XCTAssertEqual(MemoryLayout<SurfaceU>.offset(of: \.rows), 124)
        XCTAssertEqual(MemoryLayout<MaskU>.stride, 16)
        XCTAssertEqual(MemoryLayout<AidV>.stride, 32)
        XCTAssertLessThanOrEqual(MappingSurface.maxMasks * MappingMask.maxPoints * MemoryLayout<SIMD2<Float>>.stride, 4096, "setFragmentBytes")
    }

    func testAFullSurfaceLooksExactlyLikeNoMapping() throws {
        let core = try makeCore()
        for rotation in OutputRotation.allCases {
            var s = screen(320, 180, [MappingSurface(name: "Full")])
            s.rotation = rotation
            let tex = try noise(core, 320, 180)
            XCTAssertLessThanOrEqual(try draw(core, s, tex).difference(plain(core, s, tex)), 1, "\(rotation)")
        }
        var wall = screen(160, 90, [MappingSurface(name: "Full")])
        wall.wall.enabled = true; wall.wall.columns = 2; wall.wall.rows = 1
        let size = ScreenRenderer.contentSize(wall), tex = try noise(core, size.width, size.height)
        for tile in 0..<2 {
            XCTAssertLessThanOrEqual(try draw(core, wall, tex, tile: tile).difference(plain(core, wall, tex, tile: tile)), 2, "tile \(tile)")
        }
    }

    /// Compares every few pixels with the maths in PulseCore.
    private func assertWarp(_ b: Bitmap, _ s: MappingSurface, tolerance: Int, line: UInt = #line) throws {
        let warp = try XCTUnwrap(SurfaceWarp(s)), outline = s.outline(pieces: 64)
        var inside = 0, outside = 0
        for y in stride(from: 3, to: b.height, by: 7) {
            for x in stride(from: 3, to: b.width, by: 7) {
                let p = CGPoint(x: (Double(x) + 0.5) / Double(b.width), y: (Double(y) + 0.5) / Double(b.height))
                // Pixels on the edge are half covered.
                let q = PinQuadDistance.distance(p, outline, width: b.width, height: b.height)
                if q.distance < 2 { continue }
                let c = b.rgb(x, y)
                if q.inside {
                    inside += 1
                    let uv = try XCTUnwrap(warp.picture(at: p), line: line)
                    let want = [min(max(Double(uv.x) * 256 - 0.5, 0), 255), min(max(Double(uv.y) * 256 - 0.5, 0), 255)]
                    XCTAssertEqual(Double(c[0]), want[0], accuracy: Double(tolerance), "x at \(x),\(y)", line: line)
                    XCTAssertEqual(Double(c[1]), want[1], accuracy: Double(tolerance), "y at \(x),\(y)", line: line)
                } else {
                    outside += 1
                    XCTAssertEqual(c, [0, 0, 0], "outside at \(x),\(y)", line: line)
                }
            }
        }
        XCTAssertGreaterThan(inside, 100, line: line)
        XCTAssertGreaterThan(outside, 20, line: line)
    }

    private enum PinQuadDistance {
        static func distance(_ p: CGPoint, _ outline: [CGPoint], width: Int, height: Int) -> (distance: Double, inside: Bool) {
            var m = MappingMask()
            m.points = outline
            let d = m.distance(p, proportions: SIMD2(Double(width), Double(height)))
            return (abs(d), d < 0)
        }
    }

    func testCornerPinIsPerspectiveCorrect() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        s.corners = leaning
        try assertWarp(draw(core, screen(400, 300, [s]), ramps(core)), s, tolerance: 2)
        s.corners = [CGPoint(x: 0.1, y: 0.05), CGPoint(x: 0.9, y: 0.4), CGPoint(x: 0.9, y: 0.6), CGPoint(x: 0.1, y: 0.95)]      // steep
        try assertWarp(draw(core, screen(400, 300, [s]), ramps(core)), s, tolerance: 3)
        s.corners = [leaning[1], leaning[0], leaning[3], leaning[2]]        // mirrored
        try assertWarp(draw(core, screen(400, 300, [s]), ramps(core)), s, tolerance: 2)
    }

    func testMeshFollowsTheCurve() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        s.corners = leaning
        s.mesh = bent
        try assertWarp(draw(core, screen(400, 300, [s]), ramps(core)), s, tolerance: 3)
    }

    func testBrokenCornersDrawNothing() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        s.corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
        XCTAssertTrue(try draw(core, screen(64, 64, [s]), white(core)).isBlack)
        s.corners[0].x = .nan
        XCTAssertTrue(try draw(core, screen(64, 64, [s]), white(core)).isBlack)
    }

    func testCornersFarOutsideTheOutputStillWork() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        s.corners = [CGPoint(x: -1.5, y: -1), CGPoint(x: 2.5, y: -1.5), CGPoint(x: 2, y: 2.5), CGPoint(x: -1, y: 2)]
        let b = try draw(core, screen(200, 200, [s]), ramps(core)), warp = try XCTUnwrap(SurfaceWarp(s))
        for (x, y) in [(5, 5), (100, 100), (190, 20), (10, 180)] {
            let uv = try XCTUnwrap(warp.picture(at: CGPoint(x: (Double(x) + 0.5) / 200, y: (Double(y) + 0.5) / 200)))
            XCTAssertEqual(Double(b.rgb(x, y)[0]), Double(uv.x) * 256 - 0.5, accuracy: 2)
            XCTAssertEqual(Double(b.rgb(x, y)[1]), Double(uv.y) * 256 - 0.5, accuracy: 2)
        }
    }

    func testCropAndOrder() throws {
        let core = try makeCore()
        var a = MappingSurface(name: "Back"), b = MappingSurface(name: "Front")
        a.crop = CropRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        b.corners = PinQuad.full.map { CGPoint(x: 0.5 + $0.x * 0.5, y: $0.y) }
        b.crop = CropRect(x: 0, y: 0, width: 0.25, height: 1)
        let out = try draw(core, screen(200, 200, [a, b]), ramps(core))
        for x in [10, 60, 90] {
            XCTAssertEqual(Double(out.rgb(x, 100)[0]), (0.5 + (Double(x) + 0.5) / 400) * 256, accuracy: 2)
            XCTAssertEqual(Double(out.rgb(x, 100)[1]), 128, accuracy: 2)
        }
        for x in [110, 150, 190] { XCTAssertEqual(Double(out.rgb(x, 100)[0]), (Double(x) + 0.5 - 100) / 400 * 256, accuracy: 2) }
        // A crop never bleeds in what lies beside it.
        var c = MappingSurface(name: "Left half")
        c.crop = CropRect(x: 0, y: 0, width: 0.5, height: 1)
        let halves = try picture(core, 64, 64) { x, _ in x < 32 ? (0, 0, 0) : (255, 255, 255) }
        XCTAssertTrue(try draw(core, screen(200, 200, [c]), halves).isBlack)
    }

    func testMasksMatchTheReference() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        var soft = MappingMask(points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.6, y: 0.5), CGPoint(x: 0.95, y: 0.9), CGPoint(x: 0.2, y: 0.8)])
        soft.softness = 0.2
        s.masks = [soft, MappingMask(mode: .subtract, points: MappingMask.ellipse(proportions: SIMD2(2, 1)))]
        let b = try draw(core, screen(200, 100, [s]), white(core)), k = s.proportions(width: 200, height: 100)
        XCTAssertEqual(k, SIMD2(2, 1))
        for y in stride(from: 1, to: 100, by: 3) {
            for x in stride(from: 1, to: 200, by: 3) {
                let uv = CGPoint(x: (Double(x) + 0.5) / 200, y: (Double(y) + 0.5) / 100)
                let want = MappingMask.visibility(s.masks, at: uv, proportions: k, pixel: 0.01) * 255
                XCTAssertEqual(Double(b.rgb(x, y)[0]), want, accuracy: 3, "at \(x),\(y)")
            }
        }
        // What a mask hides shows the surface behind it.
        var hole = MappingSurface(name: "Hole")
        hole.masks = [MappingMask(mode: .subtract)]
        let both = try draw(core, screen(200, 100, [MappingSurface(name: "Behind"), hole]), white(core)) {
            $0.items[1].texture = try! self.picture(core, 8, 8) { _, _ in (255, 0, 0) }
        }
        XCTAssertEqual(both.rgb(100, 50), [255, 255, 255])
        XCTAssertEqual(both.rgb(10, 50), [255, 0, 0])
    }

    func testBlendedProjectorsAddUpOnTheWall() throws {
        let core = try makeCore()
        var a = MappingSurface(name: "A"), b = MappingSurface(name: "B")
        a.blend.right = 0.25; b.blend.left = 0.25
        a.blend.curve = 1.6; b.blend.curve = 1.6
        let left = try draw(core, screen(400, 40, [a]), white(core)), right = try draw(core, screen(400, 40, [b]), white(core))
        for i in 0..<100 {
            let l = Double(left.rgb(300 + i, 20)[0]) / 255, r = Double(right.rgb(i, 20)[0]) / 255
            XCTAssertEqual(l, a.blend.gain(1 - (99.5 - Double(i)) / 400, 0.5), accuracy: 0.01)
            XCTAssertEqual(pow(l, 2.2) + pow(r, 2.2), 1, accuracy: 0.015, "at \(i)")
        }
        XCTAssertEqual(left.rgb(100, 20), [255, 255, 255])
        XCTAssertEqual(right.rgb(300, 20), [255, 255, 255])
    }

    func testBlackLevelHelperAndWall() throws {
        let core = try makeCore()
        var s = MappingSurface(name: "S")
        s.blend.right = 0.25; s.blend.blackLevel = 0.1
        let one = screen(400, 40, [s])
        let black = try draw(core, one, white(core)) { $0.helper = .black }
        XCTAssertEqual(Double(black.rgb(100, 20)[0]), 25.5, accuracy: 1.5)
        XCTAssertEqual(black.rgb(390, 20), [0, 0, 0])
        let gray = try draw(core, one, picture(core, 8, 8) { _, _ in (0, 0, 0) }) { $0.helper = .gray }
        XCTAssertGreaterThan(gray.rgb(100, 20)[0], 125)
        let lines = try draw(core, one, white(core)) { $0.helper = .lines }
        XCTAssertEqual(lines.rgb(300, 18), Self.cyan)               // where the overlap starts
        XCTAssertLessThan(lines.rgb(150, 18)[2], 20)
        XCTAssertEqual(try draw(core, one, white(core)) { $0.helper = .lines; $0.magenta = true }.rgb(300, 18), Self.magenta)
        // Without a blend the helper leaves the picture alone; a wall never blends.
        XCTAssertEqual(try draw(core, screen(40, 40, [MappingSurface(name: "S")]), white(core)) { $0.helper = .gray }.rgb(20, 20), [255, 255, 255])
        var wall = one
        wall.wall.enabled = true; wall.wall.columns = 1; wall.wall.rows = 1
        XCTAssertEqual(try draw(core, wall, white(core)).rgb(390, 20), [255, 255, 255])
    }

    func testRotationTurnsTheMappedPicture() throws {
        let core = try makeCore()
        // A surface in the top-left quarter of the picture lands where the projector's mounting puts that quarter.
        var s = MappingSurface(name: "S")
        s.corners = PinQuad.full.map { CGPoint(x: $0.x * 0.5, y: $0.y * 0.5) }
        let expected: [(OutputRotation, Int, Int)] = [(.r0, 0, 0), (.r90, 1, 0), (.r180, 1, 1), (.r270, 0, 1)]
        for (rotation, right, bottom) in expected {
            var sc = screen(120, 200, [s])
            sc.rotation = rotation
            let b = try draw(core, sc, white(core))
            for (r, d) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
                let c = b.rgb(b.width / 4 + r * b.width / 2, b.height / 4 + d * b.height / 2)
                XCTAssertEqual(c, r == right && d == bottom ? [255, 255, 255] : [0, 0, 0], "\(rotation) \(r),\(d)")
            }
        }
    }

    // MARK: The whole path

    private func render(_ core: EngineCore, _ show: Show, _ index: Int = 0, primary: Bool = true, time: Double = 0) throws -> (frame: ProjectionFrame, bitmap: Bitmap) {
        core.state.setShow(show)
        var ids = Set(show.screens.map(\.id))
        if show.stage.enabled { ids.insert(EngineCore.stageID) }
        core.registry.sync(ids: ids) { core.makeRenderer(id: $0) }
        let screen = show.screens[index], size = screen.outputPixelSize, out = try target(core, size.width, size.height)
        let cb = try XCTUnwrap(core.gpu.queue.makeCommandBuffer())
        let frame = core.projectionFrame(try XCTUnwrap(screen.activeProjection), screen: screen, show: show, snap: core.state.read(), cb: cb,
                                         frame: AudioFrame(), flashTime: -1e9, time: time, primary: primary)
        let loop = RenderLoop(role: .output(screen.id), core: core, layers: [CAMetalLayer()], tiles: [0])
        loop.present(mapped: frame, tile: 0, into: out, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error)
        return (frame, Bitmap(out))
    }

    private func show(_ screens: [ScreenConfig]) -> Show {
        var s = Show.makeDefault()
        s.screens = screens
        s.layers[1].activeColumn = 0
        return s
    }

    func testEqualPicturesAreRenderedOnce() throws {
        let core = try makeCore()
        var s = show([screen(320, 180, []), screen(320, 180, [])])
        let ids = s.layers.map(\.id)
        func layers(_ i: Int...) -> MappingSurface {
            var m = MappingSurface(name: "L")
            m.source = .layers
            m.layerIDs = i.map { ids[$0] }
            return m
        }
        s.screens[0].projection?.surfaces = [layers(0), layers(0), layers(1), MappingSurface(name: "Own"), layers(0, 1, 2, 3)]
        s.screens[1].projection?.surfaces = [layers(0)]
        XCTAssertEqual(core.compositionKeys(in: s).count, 2, "all layers = the output's own picture; both outputs share")
        let (a, _) = try render(core, s, 0), (b, _) = try render(core, s, 1)
        XCTAssertTrue(a.items[0].texture === a.items[1].texture)
        XCTAssertFalse(a.items[0].texture === a.items[2].texture)
        XCTAssertTrue(a.items[3].texture === a.items[4].texture)
        XCTAssertTrue(a.items[0].texture === b.items[0].texture, "the same frame for both outputs")
        XCTAssertEqual(core.compositions.count, 2)
        // Another framing needs its own; a removed one is let go.
        s.screens[1].zoom = 2
        XCTAssertEqual(core.compositionKeys(in: s).count, 3)
        s.screens[0].projection?.enabled = false
        core.compositions.keep(core.compositionKeys(in: s))
        XCTAssertEqual(core.compositions.count, 0)
    }

    func testDifferentLayersOnDifferentSurfaces() throws {
        let core = try makeCore()
        var s = show([screen(320, 180, [])])
        var a = MappingSurface(name: "Left"), b = MappingSurface(name: "Right")
        a.source = .layers; a.layerIDs = [s.layers[0].id]
        b.source = .layers                              // nothing chosen: black
        a.corners = PinQuad.full.map { CGPoint(x: $0.x * 0.5, y: $0.y) }
        b.corners = PinQuad.full.map { CGPoint(x: 0.5 + $0.x * 0.5, y: $0.y) }
        s.screens[0].projection?.surfaces = [a, b]
        s.dynamics.enabled = false                      // no music in this test: don't fade to black
        let out = try render(core, s).bitmap
        XCTAssertTrue((0..<9).contains { out.rgb(10 + $0 * 16, 90).max()! > 20 })
        XCTAssertTrue((0..<9).allSatisfy { out.rgb(170 + $0 * 16, 90) == [0, 0, 0] })
    }

    func testStageSourceAndItsFallback() throws {
        let core = try makeCore()
        var s = show([screen(320, 180, [])])
        var a = MappingSurface(name: "A")
        a.source = .stage
        a.crop = CropRect(x: 0.5, y: 0, width: 0.5, height: 1)
        s.screens[0].projection?.surfaces = [a]
        var r = try render(core, s)
        XCTAssertEqual(r.frame.items[0].texture.width, 320)
        XCTAssertTrue(r.frame.items[0].crop.isFull)
        s.stage.enabled = true; s.stage.width = 640; s.stage.height = 200
        r = try render(core, s, time: 1)
        XCTAssertEqual(r.frame.items[0].texture.width, 640)
        XCTAssertEqual(r.frame.items[0].crop, a.crop)
    }

    func testBlackoutWinsOverEverything() throws {
        let core = try makeCore()
        var m = MappingSurface(name: "S")
        m.blend.right = 0.2; m.blend.blackLevel = 0.2
        var s = show([screen(320, 180, [m])])
        var a = MappingAlignment(screen: s.screens[0].id, surface: m.id)
        a.showsOutline = true; a.showsPattern = true; a.handle = .corner(0)
        for helper in BlendHelper.allCases {
            a.helper = helper
            core.state.setAlignment(a)
            s.fx.blackout = false
            XCTAssertFalse(try render(core, s).bitmap.isBlack)
            s.fx.blackout = true
            XCTAssertTrue(try render(core, s).bitmap.isBlack, "\(helper)")
        }
    }

    func testAidsAreOnlyWhereTheyWereAskedFor() throws {
        let core = try makeCore()
        var m = MappingSurface(name: "S")
        m.source = .layers                      // black ground
        m.corners = PinQuad.full.map { CGPoint(x: 0.25 + $0.x * 0.5, y: 0.25 + $0.y * 0.5) }
        let s = show([screen(400, 400, [m]), screen(400, 400, [m])])
        var a = MappingAlignment(screen: s.screens[0].id, surface: m.id)
        a.handle = .corner(0)
        core.state.setAlignment(a)
        XCTAssertTrue(try render(core, s).bitmap.isBlack, "an open editor alone shows nothing")
        a.showsOutline = true
        core.state.setAlignment(a)
        let b = try render(core, s).bitmap
        XCTAssertEqual(b.rgb(200, 100), Self.cyan)              // top edge
        XCTAssertEqual(b.rgb(300, 200), Self.cyan)              // right edge
        XCTAssertEqual(b.rgb(100, 100), Self.magenta)           // the active corner
        XCTAssertEqual(b.rgb(80, 100), Self.magenta)            // and its crosshair
        XCTAssertEqual(b.rgb(200, 200), [0, 0, 0])
        XCTAssertTrue(try render(core, s, 1).bitmap.isBlack, "not on the other output")
        XCTAssertNil(try render(core, s, 0, primary: false).frame.aids, "not in the preview")
        core.state.setAlignment(nil)
        XCTAssertTrue(try render(core, s).bitmap.isBlack)
    }

    func testThePatternRunsThroughTheMappingOfThisOutputOnly() throws {
        let core = try makeCore()
        let s = show([screen(320, 180, [MappingSurface(name: "S")]), screen(320, 180, [])])
        var a = MappingAlignment(screen: s.screens[0].id)
        a.showsPattern = true
        core.state.setShow(s)
        core.state.setAlignment(a)
        XCTAssertNotNil(core.pattern(for: s.screens[0], in: core.state.read()))
        XCTAssertNil(core.pattern(for: s.screens[1], in: core.state.read()))
        let b = try render(core, s).bitmap
        for (g, w) in zip(b.rgb(1, 90), Self.cyan) { XCTAssertEqual(Double(g), Double(w), accuracy: 3) }
    }

    func testPreviewKeepsSurfacesInsideThePicture() throws {
        let core = try makeCore()
        var m = MappingSurface(name: "S")
        m.corners = [CGPoint(x: -1, y: -1), CGPoint(x: 2, y: -1), CGPoint(x: 2, y: 2), CGPoint(x: -1, y: 2)]
        let sc = screen(200, 100, [m]), out = try target(core, 200, 200), cb = try XCTUnwrap(core.gpu.queue.makeCommandBuffer())
        let loop = RenderLoop(role: .preview, core: core, layers: [CAMetalLayer()], tiles: [0])
        loop.present(mapped: ProjectionFrame(items: [.init(surface: m, texture: try white(core), crop: m.crop)], screen: sc), tile: 0, into: out, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        let b = Bitmap(out)
        XCTAssertEqual(b.rgb(100, 100), [255, 255, 255]); XCTAssertEqual(b.rgb(100, 51), [255, 255, 255])
        XCTAssertEqual(b.rgb(100, 48), [0, 0, 0]); XCTAssertEqual(b.rgb(100, 151), [0, 0, 0])
    }

    // MARK: PNGs to look at

    func testWritePNGs() throws {
        guard let path = ProcessInfo.processInfo.environment["PULSE_RENDER_OUT"], !path.isEmpty else {
            throw XCTSkip("Set PULSE_RENDER_OUT to a folder to write PNGs")
        }
        let core = try makeCore(), dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // The test pattern bent and pinned, with the alignment view on top.
        var curved = MappingSurface(name: "Column")
        curved.corners = [CGPoint(x: 0.12, y: 0.1), CGPoint(x: 0.85, y: 0.2), CGPoint(x: 0.9, y: 0.85), CGPoint(x: 0.08, y: 0.9)]
        curved.mesh = bent
        var s = show([screen(1920, 1080, [curved])])
        s.dynamics.enabled = false                      // no music in this test: don't fade to black
        var a = MappingAlignment(screen: s.screens[0].id, surface: curved.id)
        a.showsPattern = true
        core.state.setAlignment(a)
        try write(render(core, s).bitmap, "mapping-1-pattern", dir)
        a.showsOutline = true; a.handle = .mesh(column: 1, row: 1)
        core.state.setAlignment(a)
        try write(render(core, s).bitmap, "mapping-2-pattern-aids", dir)
        a.showsPattern = false
        core.state.setAlignment(a)
        try write(render(core, s).bitmap, "mapping-3-show-aids", dir)

        // Two faces of a box with different layers, and a round mask.
        core.state.setAlignment(nil)
        var left = MappingSurface(name: "Left"), right = MappingSurface(name: "Right"), disc = MappingSurface(name: "Disc")
        left.corners = [CGPoint(x: 0.1, y: 0.25), CGPoint(x: 0.45, y: 0.1), CGPoint(x: 0.45, y: 0.95), CGPoint(x: 0.1, y: 0.75)]
        right.corners = [CGPoint(x: 0.45, y: 0.1), CGPoint(x: 0.7, y: 0.2), CGPoint(x: 0.7, y: 0.8), CGPoint(x: 0.45, y: 0.95)]
        disc.corners = PinQuad.full.map { CGPoint(x: 0.72 + $0.x * 0.26, y: 0.3 + $0.y * 0.4) }
        left.source = .layers; left.layerIDs = [s.layers[0].id]
        right.source = .layers; right.layerIDs = [s.layers[1].id]
        disc.masks = [MappingMask(points: MappingMask.ellipse(points: 32, proportions: disc.proportions(width: 1920, height: 1080)))]
        disc.masks[0].softness = 0.1
        s.screens[0].projection?.surfaces = [left, right, disc]
        try write(render(core, s).bitmap, "mapping-4-box-and-disc", dir)

        // Two projectors: each on its own, then their light added the way a wall does.
        var pa = MappingSurface(name: "A"), pb = MappingSurface(name: "B")
        pa.blend.right = 0.25; pb.blend.left = 0.25
        pa.crop = CropRect(x: 0, y: 0, width: 1 / 1.75, height: 1); pb.crop = CropRect(x: 0.75 / 1.75, y: 0, width: 1 / 1.75, height: 1)
        let source = try picture(core, 1400, 400) { x, y in ((x / 50 + y / 50) % 2 == 0 ? 230 : 120, x * 255 / 1400, y * 255 / 400) }
        let one = try draw(core, screen(800, 400, [pa]), source), two = try draw(core, screen(800, 400, [pb]), source)
        try write(one, "mapping-5-projector-a", dir)
        try write(two, "mapping-5-projector-b", dir)
        try write(onTheWall(core, one, two, overlap: 200), "mapping-5-wall", dir)
        for helper in BlendHelper.allCases where helper != .off {
            let ha = try draw(core, screen(800, 400, [pa]), source) { $0.helper = helper }
            let hb = try draw(core, screen(800, 400, [pb]), source) { $0.helper = helper; $0.magenta = true }
            try write(onTheWall(core, ha, hb, overlap: 200), "mapping-6-wall-\(helper.rawValue)", dir)
        }
    }

    /// Both pictures side by side with `overlap` shared pixels, light added at gamma 2.2.
    private func onTheWall(_ core: EngineCore, _ a: Bitmap, _ b: Bitmap, overlap: Int) throws -> Bitmap {
        let shift = a.width - overlap
        return Bitmap(try picture(core, shift + b.width, a.height) { x, y in
            let p = x < a.width ? a.rgb(x, y) : [0, 0, 0], q = x >= shift ? b.rgb(x - shift, y) : [0, 0, 0]
            func sum(_ i: Int) -> Int { Int((pow(min(1, pow(Double(p[i]) / 255, 2.2) + pow(Double(q[i]) / 255, 2.2)), 1 / 2.2) * 255).rounded()) }
            return (sum(0), sum(1), sum(2))
        })
    }

    private func write(_ b: Bitmap, _ name: String, _ dir: URL) throws {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let image = try XCTUnwrap(CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                                          space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: info,
                                          provider: XCTUnwrap(CGDataProvider(data: Data(b.bytes) as CFData)), decode: nil, shouldInterpolate: false,
                                          intent: .defaultIntent))
        let url = dir.appendingPathComponent("\(name).png")
        let dst = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst), url.path)
    }
}
