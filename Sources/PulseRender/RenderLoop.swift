import Foundation
import Metal
import QuartzCore
import PulseCore

/// One render thread driven by a `CAMetalDisplayLink` on its own run loop.
///
/// - Output loop: renders a screen's content (primary) and presents it to one
///   layer, or — for a wall — to every tile window's layer in the same command
///   buffer so all tiles flip together and stay frame-locked.
/// - Preview loop: shows the chosen screen letterboxed; it reuses the frame the
///   output just rendered and only renders itself when no output is running.
///
/// Lifecycle: the display link is created, added, invalidated and released on
/// the loop thread only. `stop()` just flags the loop and stops its run loop;
/// the thread then invalidates the link (while this object still strongly holds
/// every `CAMetalLayer`) and signals `exited`. Owners must keep the layers'
/// windows alive until `waitUntilExited` succeeds or `onExit` fires.
///
/// Synchronization: configuration is immutable after init. `lock` guards
/// `runLoop`/`stopped`/`exitedFlag`/`exitHandlers`. Per-frame work only touches
/// internally synchronized objects (`EngineCore`) and the immutable configuration.
final class RenderLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    enum Role: Sendable, Equatable {
        case output(UUID)
        case preview
    }

    private let role: Role
    private let core: EngineCore
    /// `layers[0]` drives the display link. For walls, `tiles[i]` is the tile index of `layers[i]`.
    /// Held strongly until the thread has invalidated its display link.
    private let layers: [CAMetalLayer]
    private let tiles: [Int]

    private let lock = UnfairLock()
    private var runLoop: CFRunLoop?
    private var started = false
    private var stopped = false
    private var exitedFlag = false
    private var exitHandlers: [@Sendable () -> Void] = []
    private let exited = DispatchSemaphore(value: 0)
    private let inFlight = DispatchSemaphore(value: 3)
    /// Loop thread only.
    private let projection: ProjectionRenderer

    init(role: Role, core: EngineCore, layers: [CAMetalLayer], tiles: [Int]) {
        precondition(!layers.isEmpty)
        self.role = role
        self.core = core
        projection = ProjectionRenderer(gpu: core.gpu)
        self.layers = layers
        self.tiles = tiles.count == layers.count ? tiles : Array(0..<layers.count)
        super.init()
    }

    /// Starts the render thread (idempotent).
    func start() {
        let go = lock.withLock { () -> Bool in
            if started || stopped { return false }
            started = true
            return true
        }
        guard go else { return }
        let thread = Thread { [self] in self.threadMain() }
        switch role {
        case .output(let id): thread.name = "PulseRender.output.\(id.uuidString.prefix(8))"
        case .preview: thread.name = "PulseRender.preview"
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Asks the thread to stop (idempotent, non-blocking).
    func stop() {
        let (rl, neverStarted) = lock.withLock { () -> (CFRunLoop?, Bool) in
            if stopped { return (nil, false) }
            stopped = true
            return (runLoop, !started)
        }
        if neverStarted { markExited() }
        guard let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(rl) }
        CFRunLoopWakeUp(rl)
    }

    /// Blocks up to `timeout` seconds for the thread to exit. Never called from the
    /// render thread; the render thread never waits on the main thread, so a
    /// short wait on the main actor cannot deadlock.
    func waitUntilExited(timeout: Double) -> Bool {
        if lock.withLock({ exitedFlag }) { return true }
        guard exited.wait(timeout: .now() + timeout) == .success else { return false }
        exited.signal()   // keep it signalled for any later waiter
        return true
    }

    /// Runs `handler` (on the exiting thread, or immediately) once the thread has exited.
    func onExit(_ handler: @escaping @Sendable () -> Void) {
        let runNow = lock.withLock { () -> Bool in
            if exitedFlag { return true }
            exitHandlers.append(handler)
            return false
        }
        if runNow { handler() }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func markExited() {
        let handlers = lock.withLock { () -> [@Sendable () -> Void] in
            if exitedFlag { return [] }
            exitedFlag = true
            let h = exitHandlers
            exitHandlers = []
            return h
        }
        exited.signal()
        for h in handlers { h() }
    }

    private func threadMain() {
        autoreleasepool {
            let link = CAMetalDisplayLink(metalLayer: layers[0])
            link.delegate = self
            link.preferredFrameLatency = 2
            // Club outputs target 60 fps; on 120/180 Hz panels this keeps GPU headroom
            // for more outputs and gives every screen the same motion cadence.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .current, forMode: .default)
            let proceed = lock.withLock { () -> Bool in
                self.runLoop = CFRunLoopGetCurrent()
                return !stopped
            }
            if proceed {
                while !isStopped {
                    autoreleasepool {
                        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 1))
                    }
                }
            }
            // Invalidate on the thread/run loop the link was added to, while the
            // layers are still strongly held by `self`.
            link.delegate = nil
            link.invalidate()
            lock.withLock { self.runLoop = nil }
        }
        // Let in-flight command buffers (which reference the drawables) finish.
        for _ in 0..<3 { _ = inFlight.wait(timeout: .now() + .milliseconds(200)) }
        for _ in 0..<3 { inFlight.signal() }
        markExited()
    }

    // MARK: CAMetalDisplayLinkDelegate (loop thread)

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        autoreleasepool { renderFrame(update) }
    }

    private func renderFrame(_ update: CAMetalDisplayLink.Update) {
        guard inFlight.wait(timeout: .now() + .milliseconds(50)) == .success else {
            core.stats.frameDropped()
            return
        }
        guard let cb = core.gpu.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        let sema = inFlight
        let stats = core.stats
        cb.addCompletedHandler { cb in
            sema.signal()
            stats.gpuTime(milliseconds: (cb.gpuEndTime - cb.gpuStartTime) * 1000)
        }
        let t = update.targetPresentationTimestamp
        let snap = core.state.read()

        var content: MTLTexture?
        var screen: ScreenConfig?
        var outlines: [RegionInv] = []
        var mapped: ProjectionFrame?
        if let show = snap.show {
            let frame = core.frames.latest()
            let flashTime = core.state.flashTime.load()
            switch role {
            case .output(let id):
                screen = show.screens.first { $0.id == id }
            case .preview:
                if snap.previewID == EngineCore.stageID, show.stage.enabled,
                   let stage = core.registry.renderer(EngineCore.stageID) {
                    // Whole stage canvas + region outlines (preview only).
                    let stageScreen = EngineCore.stageScreen(show.stage)
                    if let sf = stage.stageFrame(show: show, stageScreen: stageScreen, frame: frame,
                                                 flashTime: flashTime, time: t) {
                        if let ev = sf.event { cb.encodeWaitForEvent(ev, value: sf.seq) }
                        content = sf.texture
                        screen = stageScreen
                        outlines = RenderLoop.outlines(show)
                    }
                } else {
                    if let pid = snap.previewID { screen = show.screens.first { $0.id == pid } }
                    if screen == nil { screen = show.screens.first { $0.enabled } ?? show.screens.first }
                }
            }
            // The preview shows the plain picture, except while its mapping is being edited.
            if content == nil, let s = screen, let p = s.activeProjection, role != .preview || snap.alignment?.screen == s.id {
                mapped = core.projectionFrame(p, screen: s, show: show, snap: snap, cb: cb, frame: frame, flashTime: flashTime,
                                              time: t, primary: role != .preview)
            } else if content == nil, let s = screen, let renderer = core.registry.renderer(s.id) {
                content = renderer.encode(into: cb, show: show, screen: s, frame: frame,
                                          flashTime: flashTime, time: t,
                                          primary: role != .preview, mapping: core.mapping(for: s, in: show),
                                          pattern: core.pattern(for: s, in: snap))
            }
        }

        for (i, layer) in layers.enumerated() {
            let drawable: CAMetalDrawable? = i == 0 ? update.drawable : layer.nextDrawable()
            guard let drawable else { continue }
            if let mapped {
                present(mapped: mapped, tile: tiles[i], into: drawable.texture, cb: cb)
            } else {
                present(content: content, screen: screen, tile: tiles[i], outlines: outlines, into: drawable.texture, cb: cb)
            }
            cb.present(drawable)
        }
        cb.commit()
    }

    /// Inverse region transforms + colours for the preview outline overlay (max 16).
    static func outlines(_ show: Show) -> [RegionInv] {
        var out: [RegionInv] = []
        for (i, sc) in show.screens.enumerated() {
            guard let region = sc.stageRegion, out.count < 16 else { continue }
            let m = StageLayout.uvTransform(region: region, stage: show.stage).map(Double.init)
            guard m.count == 6 else { continue }
            let det = m[0] * m[3] - m[2] * m[1]
            guard abs(det) > 1e-12 else { continue }
            // local = A⁻¹ (s − b), A = [[m00, m01], [m10, m11]], b = (m02, m12)
            let i00 = m[3] / det, i01 = -m[2] / det, i10 = -m[1] / det, i11 = m[0] / det
            var r = RegionInv()
            r.a = SIMD4(Float(i00), Float(i01), Float(-(i00 * m[4] + i01 * m[5])), 0)
            r.b = SIMD4(Float(i10), Float(i11), Float(-(i10 * m[4] + i11 * m[5])), 0)
            let hue = Double(i) * 0.17 + 0.08
            let c = NSColorLite.hsv(hue: hue)
            r.color = SIMD4(c.0, c.1, c.2, sc.enabled ? 1 : 0.5)
            out.append(r)
        }
        return out
    }

    /// Draws a projection mapping on one output, or letterboxed in the preview (internal for tests).
    func present(mapped: ProjectionFrame, tile: Int, into target: MTLTexture, cb: MTLCommandBuffer) {
        projection.draw(mapped, tile: role == .preview ? nil : tile, into: target, cb: cb)
    }

    /// Puts composed content on one output (internal for tests).
    func present(content: MTLTexture?, screen: ScreenConfig?, tile: Int, outlines: [RegionInv],
                 into target: MTLTexture, cb: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.label = "present"
        if let content, let screen {
            var u = PresentU()
            switch role {
            case .preview:
                // Pre-rotation content (whole canvas for walls), letterboxed to the view.
                let dw = Double(target.width), dh = Double(target.height)
                let ca = Double(content.width) / Double(max(content.height, 1))
                let da = dw / max(dh, 1)
                if ca > da {
                    let h = da / ca
                    u.dst = SIMD4(0, Float((1 - h) / 2), 1, Float(h))
                } else {
                    let w = ca / da
                    u.dst = SIMD4(Float((1 - w) / 2), 0, Float(w), 1)
                }
            case .output:
                u.rotation = Int32(screen.rotation.rawValue / 90)
                if screen.wall.enabled {
                    let cols = max(1, screen.wall.columns)
                    let r = WallLayout.tileRect(column: tile % cols, row: tile / cols,
                                                tileWidth: max(16, screen.width), tileHeight: max(16, screen.height),
                                                wall: screen.wall)
                    u.src = SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height))
                }
            }
            enc.setRenderPipelineState(core.gpu.presentPipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<PresentU>.stride, index: 0)
            enc.setFragmentTexture(content, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            if !outlines.isEmpty {
                var ou = OutlineU()
                ou.dst = u.dst
                ou.count = Int32(outlines.count)
                var regions = outlines
                enc.setRenderPipelineState(core.gpu.outlinePipeline)
                enc.setFragmentBytes(&ou, length: MemoryLayout<OutlineU>.stride, index: 0)
                regions.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { enc.setFragmentBytes(base, length: raw.count, index: 1) }
                }
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        enc.endEncoding()
    }
}

/// Tiny HSV → RGB helper (no AppKit colour objects on render threads).
enum NSColorLite {
    static func hsv(hue: Double) -> (Float, Float, Float) {
        let h = (hue - hue.rounded(.down)) * 6
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (1, x, 0)
        case 1: (r, g, b) = (x, 1, 0)
        case 2: (r, g, b) = (0, 1, x)
        case 3: (r, g, b) = (0, x, 1)
        case 4: (r, g, b) = (x, 0, 1)
        default: (r, g, b) = (1, 0, x)
        }
        return (Float(r), Float(g), Float(b))
    }
}
