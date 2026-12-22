import Foundation
import Metal
import CoreGraphics
import simd
import PulseCore

// Projection mapping on the GPU. An output with a mapping draws its surfaces straight into the drawable instead of the
// plain present pass. Extra pictures (the stage, a choice of layers) come from renderers that all outputs share.

/// Everything one output (or the preview) draws this frame.
struct ProjectionFrame {
    struct Item {
        var surface: MappingSurface
        var texture: MTLTexture
        var crop: CropRect
    }

    var items: [Item]
    var screen: ScreenConfig
    /// Outline and handles of the surface being edited.
    var aids: MappingAlignment?
    var helper = BlendHelper.off
    /// Colour of the helper lines, by output number like the test pattern.
    var magenta = false
}

/// A picture with its own choice of layers. Outputs with the same size and framing use the same one.
struct CompositionKey: Hashable {
    /// The first mapped output with this framing. Its id rather than the framing itself, so that dragging a zoom
    /// slider doesn't build a new renderer every step.
    var owner: UUID
    var mask: [Bool]
}

/// Synchronization: `lock` guards `map`.
final class CompositionRegistry: @unchecked Sendable {
    private let lock = UnfairLock()
    private var map: [CompositionKey: ScreenRenderer] = [:]

    var count: Int { lock.withLock { map.count } }

    func renderer(_ key: CompositionKey, make: () -> ScreenRenderer) -> ScreenRenderer {
        lock.withLock {
            if let r = map[key] { return r }
            let r = make()
            map[key] = r
            return r
        }
    }

    func keep(_ keys: Set<CompositionKey>) {
        lock.withLock { for k in map.keys where !keys.contains(k) { map[k] = nil } }
    }
}

extension EngineCore {
    /// Which picture a surface needs.
    enum PictureSource: Equatable {
        case own
        case stage
        case layers(CompositionKey)
    }

    /// `screen` as a plain picture of its whole content, with another choice of layers.
    private func compositionScreen(_ screen: ScreenConfig, mask: [Bool]) -> ScreenConfig {
        let size = ScreenRenderer.contentSize(screen)
        var s = ScreenConfig(name: "Layers", width: size.width, height: size.height)
        s.id = screen.id
        s.fit = screen.fit
        s.panX = screen.panX
        s.panY = screen.panY
        s.zoom = screen.zoom
        s.layerMask = mask
        return s
    }

    func pictureSource(_ surface: MappingSurface, screen: ScreenConfig, show: Show) -> PictureSource {
        switch surface.source {
        case .output: return .own
        case .stage: return show.stage.enabled ? .stage : .own
        case .layers:
            let mask = surface.layerMask(in: show)
            let own = show.layers.indices.map { $0 < screen.layerMask.count ? screen.layerMask[$0] : true }
            let onStage = show.stage.enabled && screen.stageRegion != nil
            if mask == own, !onStage, !screen.led.enabled { return .own }
            func same(_ o: ScreenConfig) -> Bool {
                ScreenRenderer.contentSize(o) == ScreenRenderer.contentSize(screen) && o.fit == screen.fit
                    && o.panX == screen.panX && o.panY == screen.panY && o.zoom == screen.zoom
            }
            let owner = show.screens.first { $0.enabled && $0.activeProjection != nil && same($0) }?.id ?? screen.id
            return .layers(CompositionKey(owner: owner, mask: mask))
        }
    }

    /// The extra pictures `show` needs.
    func compositionKeys(in show: Show) -> Set<CompositionKey> {
        var keys = Set<CompositionKey>()
        for s in show.screens where s.enabled {
            for surface in s.activeProjection?.surfaces ?? [] where surface.enabled {
                if case .layers(let k) = pictureSource(surface, screen: s, show: show) { keys.insert(k) }
            }
        }
        return keys
    }

    /// Renders (or reuses) every picture `mapping` needs, once each. Call it before opening an encoder on `cb`.
    func projectionFrame(_ mapping: ProjectionMapping, screen: ScreenConfig, show: Show, snap: ShowState.Snapshot, cb: MTLCommandBuffer,
                         frame: AudioFrame, flashTime: Double, time t: Double, primary: Bool) -> ProjectionFrame {
        let pattern = self.pattern(for: screen, in: snap)
        // The preview takes what the output just made, like `ScreenRenderer.encode`.
        let tolerance = primary ? 0.012 : 0.034
        var pictures: [(source: PictureSource, texture: MTLTexture?)] = []
        var usedOwn = false

        func own() -> MTLTexture? {
            usedOwn = true
            return registry.renderer(screen.id)?.encode(into: cb, show: show, screen: screen, frame: frame, flashTime: flashTime, time: t,
                                                        primary: primary, mapping: self.mapping(for: screen, in: show), pattern: pattern)
        }
        func shared(_ r: ScreenRenderer?, _ config: ScreenConfig) -> MTLTexture? {
            guard let f = r?.stageFrame(show: show, stageScreen: config, frame: frame, flashTime: flashTime, time: t, tolerance: tolerance) else { return nil }
            if let e = f.event { cb.encodeWaitForEvent(e, value: f.seq) }
            return f.texture
        }
        func picture(_ source: PictureSource) -> MTLTexture? {
            if let p = pictures.first(where: { $0.source == source }) { return p.texture }
            let tex: MTLTexture?
            switch source {
            case .own: tex = own()
            case .stage: tex = shared(registry.renderer(EngineCore.stageID), EngineCore.stageScreen(show.stage))
            case .layers(let key):
                let r = compositions.renderer(key) {
                    ScreenRenderer(id: UUID(), gpu: gpu, media: media, playheads: playheads, stats: stats, startTime: startTime,
                                   ringCount: 3, counted: false)
                }
                tex = shared(r, compositionScreen(screen, mask: key.mask))
            }
            pictures.append((source, tex))
            return tex
        }

        var items: [ProjectionFrame.Item] = []
        for s in mapping.surfaces where s.enabled {
            // The test pattern runs through every surface of the output, whatever it normally shows.
            let source = pattern == nil ? pictureSource(s, screen: screen, show: show) : .own
            guard let tex = picture(source) else { continue }
            // A crop of the stage means nothing on the output's own picture.
            let crop = s.source == .stage && source == .own ? CropRect() : s.crop
            items.append(.init(surface: s, texture: tex, crop: crop))
        }
        if primary, !usedOwn { stats.frameRendered(screen: screen.id) }

        var out = ProjectionFrame(items: items, screen: screen)
        // Blackout wins over everything drawn here, black level and alignment aids included.
        if show.fx.blackout {
            out.items = []
            return out
        }
        if let a = snap.alignment {
            out.helper = a.helper
            if primary, a.showsOutline, a.screen == screen.id { out.aids = a }
        }
        out.magenta = (show.screens.firstIndex { $0.id == screen.id } ?? 0) % 2 == 1
        return out
    }
}

/// Draws `ProjectionFrame`s. Belongs to one `RenderLoop` and is only used on its thread.
final class ProjectionRenderer {
    private struct Grid {
        var mesh: WarpMesh
        var buffer: MTLBuffer
        var columns: Int
        var rows: Int
    }

    private let gpu: GPUContext
    /// Bent surfaces, rebuilt when their mesh changes. A frame in flight keeps the buffer it uses.
    private var grids: [UUID: Grid] = [:]

    init(gpu: GPUContext) { self.gpu = gpu }

    /// `tile`: which display of a wall (0 without one); nil = the whole picture, letterboxed (preview).
    func draw(_ frame: ProjectionFrame, tile: Int?, into target: MTLTexture, cb: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { enc.endEncoding() }
        enc.label = "projection"

        let content = ScreenRenderer.contentSize(frame.screen)
        let view: Homography
        if let tile {
            view = Self.outputView(frame.screen, tile: tile)
        } else {
            let r = Self.letterbox(content: content, target: (target.width, target.height))
            view = .scale(r.width / Double(target.width), r.height / Double(target.height),
                          move: r.minX / Double(target.width), r.minY / Double(target.height))
            // Surfaces reaching over the edge of the output must not show in the bars.
            let x0 = min(max(Int(r.minX.rounded()), 0), target.width - 1), y0 = min(max(Int(r.minY.rounded()), 0), target.height - 1)
            let x1 = min(max(Int(r.maxX.rounded()), x0 + 1), target.width), y1 = min(max(Int(r.maxY.rounded()), y0 + 1), target.height)
            enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        }

        let ids = Set(frame.screen.projection?.surfaces.map(\.id) ?? [])
        for id in grids.keys where !ids.contains(id) { grids[id] = nil }

        for item in frame.items { draw(item, frame: frame, view: view, content: content, enc: enc) }
        if let aids = frame.aids { draw(aids, screen: frame.screen, view: view, target: target, enc: enc) }
    }

    /// Picture position (0...1, whole canvas for a wall) → position on one display (0...1), after output rotation.
    static func outputView(_ screen: ScreenConfig, tile: Int) -> Homography {
        var crop = Homography.identity
        if screen.wall.enabled {
            let cols = max(1, screen.wall.columns)
            let r = WallLayout.tileRect(column: tile % cols, row: tile / cols, tileWidth: max(16, screen.width),
                                        tileHeight: max(16, screen.height), wall: screen.wall)
            let w = max(Double(r.width), 1e-6), h = max(Double(r.height), 1e-6)
            crop = .scale(1 / w, 1 / h, move: -Double(r.minX) / w, -Double(r.minY) / h)
        }
        let turn: Homography
        switch screen.rotation {
        case .r0: turn = .identity
        case .r90: turn = Homography(SIMD3(0, -1, 1), SIMD3(1, 0, 0), SIMD3(0, 0, 1))
        case .r180: turn = Homography(SIMD3(-1, 0, 1), SIMD3(0, -1, 1), SIMD3(0, 0, 1))
        case .r270: turn = Homography(SIMD3(0, 1, 0), SIMD3(-1, 0, 1), SIMD3(0, 0, 1))
        }
        return turn * crop
    }

    static func letterbox(content: (width: Int, height: Int), target: (width: Int, height: Int)) -> CGRect {
        let cw = Double(max(content.width, 1)), ch = Double(max(content.height, 1)), tw = Double(target.width), th = Double(target.height)
        let k = min(tw / cw, th / ch)
        return CGRect(x: (tw - cw * k) / 2, y: (th - ch * k) / 2, width: cw * k, height: ch * k)
    }

    // MARK: Surfaces

    static func rows(_ h: Homography) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        func row(_ r: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(r.x), Float(r.y), Float(r.z), 0) }
        return (row(h.r0), row(h.r1), row(h.r2))
    }

    private func draw(_ item: ProjectionFrame.Item, frame: ProjectionFrame, view: Homography, content: (width: Int, height: Int),
                      enc: MTLRenderCommandEncoder) {
        let s = item.surface
        guard let warp = SurfaceWarp(s) else { return }
        var u = SurfaceU()
        (u.r0, u.r1, u.r2) = Self.rows(view * warp.pin)
        u.crop = SIMD4(Float(item.crop.x), Float(item.crop.y), Float(item.crop.width), Float(item.crop.height))
        u.proportions = SIMD2<Float>(s.proportions(width: Double(content.width), height: Double(content.height)))
        u.size = SIMD2(Float(item.texture.width), Float(item.texture.height))
        if s.blend.isActive, frame.screen.supportsEdgeBlend {
            let b = s.blend
            u.blend = SIMD4(Float(b.left), Float(b.right), Float(b.top), Float(b.bottom))
            u.curve = Float(b.curve)
            u.gamma = Float(b.gamma)
            u.black = Float(b.blackLevel)
            u.magenta = frame.magenta ? 1 : 0
            switch frame.helper {
            case .off: u.helper = 0
            case .lines: u.helper = 1
            case .gray: u.helper = 2
            case .black: u.helper = 3
            }
        }

        // Never empty: the shader's buffers must be bound even without masks.
        var masks: [MaskU] = [], points: [SIMD2<Float>] = []
        for m in s.masks.prefix(MappingSurface.maxMasks) where m.isActive {
            let p = m.points.prefix(MappingMask.maxPoints)
            masks.append(MaskU(start: Int32(points.count), count: Int32(p.count), mode: m.mode == .add ? 0 : 1, softness: Float(m.softness)))
            points += p.map { SIMD2(Float($0.x), Float($0.y)) }
        }
        u.maskCount = Int32(masks.count)
        if masks.isEmpty {
            masks = [MaskU()]
            points = [.zero]
        }

        enc.setRenderPipelineState(gpu.surfacePipeline)
        if s.mesh.isFlat {
            grids[s.id] = nil
            let corners: [SIMD4<Float>] = [SIMD4(0, 0, 0, 0), SIMD4(1, 0, 1, 0), SIMD4(0, 1, 0, 1), SIMD4(1, 1, 1, 1)]
            enc.setVertexBytes(corners, length: corners.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
        } else {
            guard let g = grid(s) else { return }
            u.columns = Int32(g.columns)
            u.rows = Int32(g.rows)
            enc.setVertexBuffer(g.buffer, offset: 0, index: 1)
        }
        enc.setVertexBytes(&u, length: MemoryLayout<SurfaceU>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<SurfaceU>.stride, index: 0)
        enc.setFragmentBytes(masks, length: masks.count * MemoryLayout<MaskU>.stride, index: 1)
        enc.setFragmentBytes(points, length: points.count * MemoryLayout<SIMD2<Float>>.stride, index: 2)
        enc.setFragmentTexture(item.texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Int(u.columns) * Int(u.rows) * 6)
    }

    private func grid(_ s: MappingSurface) -> Grid? {
        if let g = grids[s.id], g.mesh == s.mesh { return g }
        let (columns, rows) = s.mesh.segments
        let samples = s.mesh.sampled(columns + 1, rows + 1)
        let vertices = samples.enumerated().map { i, p in
            SIMD4(Float(p.x), Float(p.y), Float(i % (columns + 1)) / Float(columns), Float(i / (columns + 1)) / Float(rows))
        }
        guard let buffer = gpu.device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD4<Float>>.stride,
                                                 options: .storageModeShared) else { return nil }
        let g = Grid(mesh: s.mesh, buffer: buffer, columns: columns, rows: rows)
        grids[s.id] = g
        return g
    }

    // MARK: Alignment aids

    private static let cyan = SIMD4<Float>(57 / 255, 231 / 255, 1, 1), magenta = SIMD4<Float>(1, 0, 184 / 255, 1)

    /// The outline of the surface (or mask) being edited, its grid, and its points with the active one in magenta.
    private func draw(_ a: MappingAlignment, screen: ScreenConfig, view: Homography, target: MTLTexture, enc: MTLRenderCommandEncoder) {
        guard let s = screen.projection?.surfaces.first(where: { $0.id == a.surface }), let warp = SurfaceWarp(s) else { return }
        let size = SIMD2(Double(target.width), Double(target.height))
        let unit = max(1, min(size.x, size.y) / 540)
        var out: [AidV] = []

        /// Picture position → pixels on this display.
        func place(_ u: Double, _ v: Double) -> SIMD2<Double>? {
            guard let p = warp.output(CGPoint(x: u, y: v)).flatMap(view.apply) else { return nil }
            let q = SIMD2(Double(p.x), Double(p.y)) * size
            return abs(q.x) < 1e6 && abs(q.y) < 1e6 ? q : nil
        }
        func triangle(_ p: SIMD2<Double>, _ q: SIMD2<Double>, _ r: SIMD2<Double>, _ color: SIMD4<Float>) {
            for x in [p, q, r] { out.append(AidV(position: SIMD4(Float(x.x / size.x), Float(x.y / size.y), 0, 0), color: color)) }
        }
        func line(_ p: SIMD2<Double>?, _ q: SIMD2<Double>?, _ width: Double, _ color: SIMD4<Float>) {
            guard let p, let q else { return }
            let d = q - p, l = simd_length(d)
            guard l > 1e-6 else { return }
            let n = SIMD2(-d.y, d.x) / l * width / 2
            triangle(p + n, p - n, q + n, color)
            triangle(q + n, p - n, q - n, color)
        }
        func curve(_ n: Int, _ width: Double, _ color: SIMD4<Float>, _ at: (Double) -> (Double, Double)) {
            var last: SIMD2<Double>?
            for i in 0...n {
                let (u, v) = at(Double(i) / Double(n)), p = place(u, v)
                if i > 0 { line(last, p, width, color) }
                last = p
            }
        }

        let steps = s.mesh.isFlat ? 1 : 48
        // Thin grid of the curve.
        if !s.mesh.isFlat || s.mesh.columns > 2 || s.mesh.rows > 2 {
            var faint = Self.cyan
            faint.w = 0.45
            for i in 1..<max(2, s.mesh.columns - 1) where s.mesh.columns > 2 {
                let x = Double(i) / Double(s.mesh.columns - 1)
                curve(steps, unit, faint) { (x, $0) }
            }
            for j in 1..<max(2, s.mesh.rows - 1) where s.mesh.rows > 2 {
                let y = Double(j) / Double(s.mesh.rows - 1)
                curve(steps, unit, faint) { ($0, y) }
            }
        }
        curve(steps, 2 * unit, Self.cyan) { ($0, 0) }
        curve(steps, 2 * unit, Self.cyan) { ($0, 1) }
        curve(steps, 2 * unit, Self.cyan) { (0, $0) }
        curve(steps, 2 * unit, Self.cyan) { (1, $0) }

        var handles: [(MappingHandle, SIMD2<Double>?)] = []
        if let mask = s.masks.first(where: { $0.id == a.mask }) {
            for i in mask.points.indices where mask.points.count > 1 {
                let p = mask.points[i], q = mask.points[(i + 1) % mask.points.count]
                curve(steps == 1 ? 1 : 12, 2 * unit, Self.cyan) { t in
                    (Double(p.x) + (Double(q.x) - Double(p.x)) * t, Double(p.y) + (Double(q.y) - Double(p.y)) * t)
                }
            }
            for (i, p) in mask.points.enumerated() { handles.append((.mask(mask.id, i), place(Double(p.x), Double(p.y)))) }
        } else {
            for (i, c) in PinQuad.full.enumerated() { handles.append((.corner(i), place(Double(c.x), Double(c.y)))) }
            for r in 0..<s.mesh.rows {
                for c in 0..<s.mesh.columns where !s.mesh.isCorner(column: c, row: r) {
                    handles.append((.mesh(column: c, row: r), place(Double(c) / Double(s.mesh.columns - 1), Double(r) / Double(s.mesh.rows - 1))))
                }
            }
        }
        for (h, at) in handles where h != a.handle {
            guard let at else { continue }
            line(at - SIMD2(3.5 * unit, 0), at + SIMD2(3.5 * unit, 0), 7 * unit, Self.cyan)
        }
        if let active = handles.first(where: { $0.0 == a.handle })?.1 {
            // Long arms with a gap in the middle, so the exact spot stays visible.
            for d in [SIMD2(1.0, 0), SIMD2(-1.0, 0), SIMD2(0, 1.0), SIMD2(0, -1.0)] {
                line(active + d * 5 * unit, active + d * 32 * unit, 3 * unit, Self.magenta)
            }
            line(active - SIMD2(1.5 * unit, 0), active + SIMD2(1.5 * unit, 0), 3 * unit, Self.magenta)
        }

        guard !out.isEmpty, let buffer = gpu.device.makeBuffer(bytes: out, length: out.count * MemoryLayout<AidV>.stride,
                                                               options: .storageModeShared) else { return }
        enc.setRenderPipelineState(gpu.aidPipeline)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: out.count)
    }
}
