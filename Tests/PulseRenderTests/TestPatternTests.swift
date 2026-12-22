import XCTest
import Metal
import QuartzCore
import ImageIO
import UniformTypeIdentifiers
@testable import PulseRender
@testable import PulseCore

/// Offscreen only: these never open an output window. To also write PNGs, run with an existing folder in
/// `PULSE_RENDER_OUT` (see `testWritePNGs`).
final class TestPatternTests: XCTestCase {
    // MARK: Helpers

    /// BGRA pixels, top-left origin.
    private struct Bitmap: Equatable {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            bytes = [UInt8](try XCTUnwrap(image.dataProvider?.data) as Data)
        }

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
    }

    private static let cyan = [57, 231, 255], magenta = [255, 0, 184], ground = [11, 12, 14]

    private func makeCore() throws -> EngineCore {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        return try EngineCore(frames: AudioFrameBus())
    }

    private func show(_ screens: [ScreenConfig]) -> Show {
        var s = Show.makeDefault()
        s.screens = screens
        return s
    }

    /// Renders output `index` with its pattern in a fresh renderer, so nothing can be reused.
    private func pattern(_ core: EngineCore, _ show: Show, _ index: Int = 0, frame: AudioFrame = AudioFrame(), flash: Double = -1e9) throws -> CGImage {
        let screen = show.screens[index], renderer = core.makeRenderer(id: screen.id)
        return try XCTUnwrap(renderer.snapshot(show: show, screen: screen, frame: frame, flashTime: flash,
                                               pattern: TestPatternSpec(number: index + 1, screen: screen, show: show)))
    }

    /// What the display behind `tile` of output `index` gets, after wall cropping and output rotation.
    private func output(_ core: EngineCore, _ show: Show, _ index: Int = 0, tile: Int = 0) throws -> Bitmap {
        let screen = show.screens[index], renderer = core.makeRenderer(id: screen.id), size = screen.outputPixelSize
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPUContext.pixelFormat, width: size.width, height: size.height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let target = try XCTUnwrap(core.gpu.device.makeTexture(descriptor: desc)), cb = try XCTUnwrap(core.gpu.queue.makeCommandBuffer())
        let content = renderer.encode(into: cb, show: show, screen: screen, frame: AudioFrame(), flashTime: -1e9, time: 0, primary: true,
                                      pattern: TestPatternSpec(number: index + 1, screen: screen, show: show))
        let loop = RenderLoop(role: .output(screen.id), core: core, layers: [CAMetalLayer()], tiles: [tile])   // never started
        loop.present(content: try XCTUnwrap(content), screen: screen, tile: tile, outlines: [], into: target, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        return Bitmap(target)
    }

    private func assertColor(_ got: [Int], _ want: [Int], _ message: String = "", line: UInt = #line) {
        XCTAssertTrue(zip(got, want).allSatisfy { abs($0 - $1) <= 3 }, "\(got) is not \(want) \(message)", line: line)
    }

    // MARK: Tests

    func testUniformLayoutMatchesTheShader() {
        XCTAssertEqual(MemoryLayout<PatternU>.stride, 112)
        XCTAssertEqual(MemoryLayout<PatternU>.offset(of: \.t), 48)
        XCTAssertEqual(MemoryLayout<PatternU>.offset(of: \.half), 64)
        XCTAssertEqual(MemoryLayout<PatternU>.offset(of: \.cell), 72)
        XCTAssertEqual(MemoryLayout<PatternU>.offset(of: \.columns), 80)
        XCTAssertEqual(MemoryLayout<PatternU>.offset(of: \.magenta), 96)
    }

    func testColoursAlternateAndEveryPixelIsOpaquePattern() throws {
        let core = try makeCore()
        let s = show([ScreenConfig(name: "One", width: 1280, height: 720), ScreenConfig(name: "Two", width: 1280, height: 720)])
        let one = try Bitmap(pattern(core, s, 0)), two = try Bitmap(pattern(core, s, 1))
        XCTAssertEqual(one.width, 1280); XCTAssertEqual(one.height, 720)
        for (x, y) in [(1, 300), (1278, 300), (300, 1), (300, 718), (20, 20)] {     // border and top-left marker
            assertColor(one.rgb(x, y), Self.cyan, "at \(x),\(y)")
            assertColor(two.rgb(x, y), Self.magenta, "at \(x),\(y)")
        }
        assertColor(one.rgb(640, 200), Self.magenta, "centre cross")
        assertColor(one.rgb(1240, 40), Self.ground, "only one corner is marked")
    }

    func testPatternIgnoresTimeAndSound() throws {
        let core = try makeCore()
        var s = show([ScreenConfig(name: "Main", width: 640, height: 360)])
        s.fx.strobe = .two
        let quiet = try Bitmap(pattern(core, s))
        var loud = AudioFrame()
        loud.kick = 1; loud.bass = 1; loud.level = 1; loud.time = HostClock.now(); loud.hasSignal = true
        XCTAssertEqual(try Bitmap(pattern(core, s, frame: loud, flash: HostClock.now())), quiet)
        s.fx.brightness = 0.1                       // identification must stay readable
        XCTAssertEqual(try Bitmap(pattern(core, s)), quiet)
    }

    func testBlackoutWinsAndTheShowComesBack() throws {
        let core = try makeCore()
        var s = show([ScreenConfig(name: "Main", width: 640, height: 360)])
        let screen = s.screens[0], renderer = core.makeRenderer(id: screen.id)
        func shot(_ on: Bool) throws -> Bitmap {
            try Bitmap(XCTUnwrap(renderer.snapshot(show: s, screen: screen, frame: AudioFrame(), flashTime: -1e9,
                                                   pattern: on ? TestPatternSpec(number: 1, screen: screen, show: s) : nil)))
        }
        // Back to back on one renderer: a cached frame must not survive the change.
        let lit = try shot(true)
        XCTAssertFalse(lit.isBlack)
        s.fx.blackout = true
        XCTAssertTrue(try shot(true).isBlack)
        s.fx.blackout = false
        XCTAssertEqual(try shot(true), lit)
        XCTAssertNotEqual(try shot(false), lit)
    }

    func testOutputRotationTurnsThePattern() throws {
        let core = try makeCore()
        var s = show([ScreenConfig(name: "Side", width: 360, height: 640)])
        // The marked content corner (top left) lands where the panel's mounting puts it.
        let expected: [(OutputRotation, Int, Int)] = [(.r0, 0, 0), (.r90, 1, 0), (.r180, 1, 1), (.r270, 0, 1)]
        for (rotation, right, bottom) in expected {
            s.screens[0].rotation = rotation
            let b = try output(core, s)
            for (r, d) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
                let c = b.rgb(r == 1 ? b.width - 15 : 14, d == 1 ? b.height - 15 : 14)
                assertColor(c, r == right && d == bottom ? Self.cyan : Self.ground, "\(rotation) corner \(r),\(d)")
            }
        }
    }

    func testWallTilesEachGetTheirOwnPatternAndBezelsStayBlack() throws {
        let core = try makeCore()
        var wall = ScreenConfig(name: "Wall", width: 640, height: 360)
        wall.wall.enabled = true; wall.wall.columns = 2; wall.wall.rows = 1
        let s = show([wall])
        let canvas = try Bitmap(pattern(core, s))
        let bezel = WallLayout.bezelPixelsX(tileWidth: 640, wall: wall.wall)
        XCTAssertGreaterThan(bezel, 4)
        for y in [10, 180, 350] { XCTAssertEqual(canvas.rgb(640 + Int(bezel / 2), y), [0, 0, 0]) }
        let left = try output(core, s, tile: 0), right = try output(core, s, tile: 1)
        for b in [left, right] {
            assertColor(b.rgb(14, 14), Self.cyan)
            assertColor(b.rgb(1, 180), Self.cyan)
            assertColor(b.rgb(638, 180), Self.cyan)
        }
        XCTAssertNotEqual(left, right)              // tile labels and grid phase differ
    }

    func testStageGridRunsOnAcrossScreens() throws {
        let core = try makeCore()
        var a = ScreenConfig(name: "A", width: 800, height: 600), b = ScreenConfig(name: "B", width: 400, height: 800)
        a.stageRegion = StageRegion(x: 0, y: 0, width: 800, height: 600)
        b.stageRegion = StageRegion(x: 800, y: 100, width: 400, height: 800)
        var s = show([a, b])
        s.stage.enabled = true; s.stage.width = 1200; s.stage.height = 900
        XCTAssertEqual(TestPatternLayout.stageCell(s), 50)
        let left = try Bitmap(pattern(core, s, 0)), right = try Bitmap(pattern(core, s, 1))
        // Just inside the shared edge (x = 800), every 50 stage pixels from the stage's middle (y = 450).
        for y in stride(from: 150, to: 600, by: 50) {
            XCTAssertGreaterThan(left.rgb(791, y)[2], 35, "line at \(y)")
            XCTAssertGreaterThan(right.rgb(8, y - 100)[2], 35, "line at \(y)")
        }
        for y in stride(from: 175, to: 600, by: 50) {
            assertColor(left.rgb(791, y), Self.ground, "between lines at \(y)")
            assertColor(right.rgb(8, y - 100), Self.ground, "between lines at \(y)")
        }
    }

    func testStagePositionsAgreeWhateverTheDensityOrAngle() {
        var a = ScreenConfig(name: "A", width: 3840, height: 2160), b = ScreenConfig(name: "B", width: 1920, height: 1080)
        a.stageRegion = StageRegion(x: 0, y: 0, width: 1920, height: 1080)
        b.stageRegion = StageRegion(x: 1500, y: 420, width: 1920, height: 1080, angle: 90)      // its left edge is at x = 1920
        var s = show([a, b])
        s.stage.enabled = true; s.stage.width = 3000; s.stage.height = 1920
        func grid(_ i: Int, _ u: Float, _ v: Float) -> SIMD2<Float> {
            let p = TestPatternSpec(number: i + 1, screen: s.screens[i], show: s).uniforms(size: (s.screens[i].width, s.screens[i].height))
            return SIMD2(p.m.x * u + p.m.z * v, p.m.y * u + p.m.w * v) + p.t
        }
        let ga = grid(0, 1, 0.5)                     // stage point (1920, 540)
        let gb = grid(1, (540 - 0) / 1920, 1)        // the same point: B's bottom edge faces left
        XCTAssertEqual(ga.x, 1920 - 1500, accuracy: 0.01); XCTAssertEqual(ga.y, 540 - 960, accuracy: 0.01)
        XCTAssertEqual(gb.x, ga.x, accuracy: 0.01); XCTAssertEqual(gb.y, ga.y, accuracy: 0.01)
        let pa = TestPatternSpec(number: 1, screen: s.screens[0], show: s), pb = TestPatternSpec(number: 2, screen: s.screens[1], show: s)
        XCTAssertEqual(pa.cell, pb.cell)
        XCTAssertEqual(pa.uniforms(size: (3840, 2160)).quarter, 0)
        XCTAssertEqual(pb.uniforms(size: (1920, 1080)).quarter, 1)
    }

    func testOnlyRequestedOutputsShowIt() throws {
        let core = try makeCore()
        let s = show([ScreenConfig(name: "A", width: 320, height: 180), ScreenConfig(name: "B", width: 320, height: 180)])
        core.state.setShow(s)
        XCTAssertNil(core.pattern(for: s.screens[0], in: core.state.read()))
        var p = TestPatternState()
        p.toggle(s.screens[1].id, of: s.screens.map(\.id))
        core.state.setTestPattern(p)
        XCTAssertNil(core.pattern(for: s.screens[0], in: core.state.read()))
        XCTAssertEqual(core.pattern(for: s.screens[1], in: core.state.read())?.number, 2)
        // The stage canvas itself is not an output.
        p.setAll(true); core.state.setTestPattern(p)
        XCTAssertNil(core.pattern(for: EngineCore.stageScreen(s.stage), in: core.state.read()))
    }

    // MARK: PNGs to look at

    func testWritePNGs() throws {
        guard let path = ProcessInfo.processInfo.environment["PULSE_RENDER_OUT"], !path.isEmpty else {
            throw XCTSkip("Set PULSE_RENDER_OUT to a folder to write PNGs")
        }
        let core = try makeCore(), dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        try write(pattern(core, show([ScreenConfig(name: "Main", width: 1920, height: 1080)])), "1-normal", dir)
        try write(pattern(core, show([ScreenConfig(name: "Main", width: 3840, height: 2160)])), "2-4k", dir)

        var side = ScreenConfig(name: "Totem left", width: 1080, height: 1920)
        side.rotation = .r90; side.physicalSize = PhysicalSize(widthMM: 530, heightMM: 942)
        try write(pattern(core, show([side])), "3-rotated-content", dir)
        try write(image(output(core, show([side]))), "3-rotated-output", dir)

        var wall = ScreenConfig(name: "Wall", width: 1920, height: 1080)
        wall.wall.enabled = true; wall.wall.columns = 2; wall.wall.rows = 1
        try write(pattern(core, show([wall])), "4-wall-content", dir)
        try write(image(output(core, show([wall]), tile: 1)), "4-wall-tile-2", dir)

        try write(pattern(core, show([ScreenConfig(name: "LED banner with a rather long name", width: 1920, height: 320)])), "5-banner", dir)

        // The stage as the audience sees it: mixed densities, a sideways region, an angled one, and gaps.
        var s = show([ScreenConfig(name: "Left", width: 2560, height: 1440), ScreenConfig(name: "Centre", width: 1920, height: 1080),
                      ScreenConfig(name: "Side", width: 1920, height: 1080), ScreenConfig(name: "Tilted", width: 1280, height: 720)])
        let sizes = [(597.0, 336.0), (1210.0, 681.0), (597.0, 336.0), (640.0, 360.0)]
        let now = [StageRegion(x: 0, y: 0, width: 2560, height: 1440), StageRegion(x: 2560, y: 0, width: 1920, height: 1440),
                   StageRegion(x: 4060, y: 180, width: 1920, height: 1080, angle: 90), StageRegion(x: 5700, y: 360, width: 1280, height: 720, angle: 20)]
        s.stage.gapMM = 40
        let r = try XCTUnwrap(RealWorldLayout.arrange(s.screens.indices.map { i in
            RealWorldLayout.Item(id: s.screens[i].id, pixelWidth: s.screens[i].width, pixelHeight: s.screens[i].height, region: now[i],
                                 size: PhysicalSize(widthMM: sizes[i].0, heightMM: sizes[i].1))
        }, stage: s.stage))
        for i in s.screens.indices { s.screens[i].stageRegion = r.regions[s.screens[i].id] }
        s.stage.enabled = true; s.stage.width = r.width; s.stage.height = r.height
        for i in s.screens.indices { try write(pattern(core, s, i), "6-stage-screen-\(i + 1)", dir) }
        try write(room(core, s), "6-stage-room", dir)
        s.fx.blackout = true
        try write(pattern(core, s), "7-blackout", dir)
    }

    /// All mapped screens drawn where they hang, on grey.
    private func room(_ core: EngineCore, _ s: Show) throws -> CGImage {
        let k = min(1, 2400 / Double(s.stage.width)), w = Int(Double(s.stage.width) * k), h = Int(Double(s.stage.height) * k)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
        ctx.setFillColor(CGColor(gray: 0.25, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: k, y: -k)      // stage pixels, y down
        for (i, sc) in s.screens.enumerated() {
            guard let r = sc.stageRegion else { continue }
            let img = try pattern(core, s, i)
            ctx.saveGState()
            ctx.translateBy(x: r.center.x, y: r.center.y); ctx.rotate(by: r.angle * .pi / 180); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(x: -r.width / 2, y: -r.height / 2, width: r.width, height: r.height))
            ctx.restoreGState()
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func image(_ b: Bitmap) throws -> CGImage {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return try XCTUnwrap(CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                                     space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: info,
                                     provider: XCTUnwrap(CGDataProvider(data: Data(b.bytes) as CFData)), decode: nil, shouldInterpolate: false,
                                     intent: .defaultIntent))
    }

    private func write(_ image: CGImage, _ name: String, _ dir: URL) throws {
        let url = dir.appendingPathComponent("\(name).png")
        let dst = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst), url.path)
    }
}
