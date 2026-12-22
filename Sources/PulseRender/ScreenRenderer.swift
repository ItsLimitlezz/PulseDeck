import Foundation
import Metal
import CoreGraphics
import PulseCore

/// Renders one screen's content (layers → master FX → optional LED look) into
/// textures that output windows, wall tiles, the preview and snapshots sample.
///
/// Synchronization: `lock` serializes encoding and guards every mutable field.
/// It is held only while *encoding* (CPU work, no GPU waits). Textures are
/// written and read through one shared `MTLCommandQueue` with Metal's default
/// hazard tracking, so a reader committed after a writer sees its result.
/// `inFlight` bounds the frames in flight per screen to 3, which also makes the
/// 3-entry spectrum-texture ring safe to rewrite from the CPU.
///
/// Stage renderer (`ringCount == 3`): each frame's output goes to the next slot
/// of a 3-texture ring and the command buffer signals `event` with the frame's
/// sequence number. Mapped screens (possibly on other threads/command buffers)
/// pick the stage frame for their vsync and `encodeWaitForEvent` on it before
/// sampling, so they never read a slot the GPU is still writing and all of them
/// show the same stage frame.
final class ScreenRenderer: @unchecked Sendable {
    /// One encoded stage frame.
    struct StageFrame {
        let texture: MTLTexture
        let seq: UInt64
        let event: MTLEvent?
    }

    /// How a mapped screen samples the stage.
    struct StageMapping {
        let stage: ScreenRenderer
        let stageScreen: ScreenConfig
        /// `StageLayout.uvTransform` (column-major 2×3).
        let transform: [Float]
    }

    let id: UUID
    let ringCount: Int
    /// false for the extra pictures of a projection mapping, which are not outputs with an fps of their own.
    private let counted: Bool
    private let gpu: GPUContext
    private let media: MediaManager
    private let playheads: Playheads
    private let stats: StatsCollector
    private let startTime: Double

    private let lock = UnfairLock()
    private let inFlight = DispatchSemaphore(value: 3)
    /// GPU time of the last snapshot command buffer (render + blit), diagnostics.
    let lastSnapshotGPUms = AtomicDouble(0)

    private var width = 0
    private var height = 0
    private var comp: MTLTexture?
    private var feedback: [MTLTexture] = []
    private var fxOuts: [MTLTexture] = []
    private var ringIndex = 0
    private let event: MTLEvent?
    private var seq: UInt64 = 0
    private var lastSeq: UInt64 = 0
    private var ledOut: MTLTexture?
    /// Quarter-resolution bloom ping-pong (allocated with the other targets).
    private var bloomTex: [MTLTexture] = []
    private var fbIndex = 0
    private var needsClear = false
    private let spectrum: [MTLTexture]
    private var specIndex = 0
    private var lastOutput: MTLTexture?
    private var lastTime: Double = -.infinity
    private var lastWall: Double = -.infinity
    /// The test pattern in `lastOutput` (nil = the show), and its rasterized labels.
    private var lastPattern: TestPatternSpec?
    private var labels: (key: TestPatternSpec.LabelKey, texture: MTLTexture)?

    init(id: UUID, gpu: GPUContext, media: MediaManager, playheads: Playheads, stats: StatsCollector,
         startTime: Double, ringCount: Int = 1, counted: Bool = true) {
        self.id = id
        self.ringCount = max(1, ringCount)
        self.counted = counted
        event = ringCount > 1 ? gpu.device.makeEvent() : nil
        self.gpu = gpu
        self.media = media
        self.playheads = playheads
        self.stats = stats
        self.startTime = startTime
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 64, height: 1, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        spectrum = (0..<3).compactMap { _ in gpu.device.makeTexture(descriptor: desc) }
    }

    /// Content resolution: the screen's width×height, or the whole canvas for a wall.
    static func contentSize(_ screen: ScreenConfig) -> (width: Int, height: Int) {
        let w = max(16, screen.width), h = max(16, screen.height)
        if screen.wall.enabled {
            let c = WallLayout.canvasSize(tileWidth: w, tileHeight: h, wall: screen.wall)
            return (min(16384, max(16, c.width)), min(16384, max(16, c.height)))
        }
        return (min(16384, w), min(16384, h))
    }

    /// Encodes this screen's frame for presentation time `t` into `cb` and returns
    /// the final content texture. A non-primary caller (the preview) reuses the
    /// frame the output just rendered instead of rendering it twice.
    func encode(into cb: MTLCommandBuffer, show: Show, screen: ScreenConfig, frame: AudioFrame,
                flashTime: Double, time t: Double, primary: Bool, mapping: StageMapping? = nil,
                pattern: TestPatternSpec? = nil) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        let size = ScreenRenderer.contentSize(screen)
        if !primary, let last = lastOutput, size.width == width, size.height == height,
           abs(t - lastTime) < 0.034, lastPattern == pattern {
            return last
        }
        return renderLocked(cb, show: show, screen: screen, frame: frame, flashTime: flashTime, t: t, mapping: mapping,
                            pattern: pattern)
    }

    /// Stage renderer: the stage frame for presentation time `t`. Renders a new
    /// frame only if none was rendered within ~¾ of a 60 Hz frame, so every mapped
    /// output (and the preview) at this vsync shares one frame.
    ///
    /// The stage frame is encoded into its OWN command buffer and committed while
    /// the lock is held, i.e. before any caller can learn its sequence number. So a
    /// waiter's `encodeWaitForEvent` always comes after the signaller in queue
    /// order (waiting on a later command buffer in the same queue would deadlock).
    ///
    /// Also used for the extra pictures of a projection mapping, which several outputs can share the same way.
    func stageFrame(show: Show, stageScreen: ScreenConfig, frame: AudioFrame,
                    flashTime: Double, time t: Double, tolerance: Double = 0.012) -> StageFrame? {
        lock.lock()
        defer { lock.unlock() }
        let size = ScreenRenderer.contentSize(stageScreen)
        if let last = lastOutput, lastSeq > 0, size.width == width, size.height == height,
           abs(t - lastTime) < tolerance {
            return StageFrame(texture: last, seq: lastSeq, event: event)
        }
        guard let scb = gpu.queue.makeCommandBuffer() else { return nil }
        scb.label = "stage"
        let stats = self.stats
        scb.addCompletedHandler { cb in stats.gpuTime(milliseconds: (cb.gpuEndTime - cb.gpuStartTime) * 1000) }
        let out = renderLocked(scb, show: show, screen: stageScreen, frame: frame,
                               flashTime: flashTime, t: t, mapping: nil)
        scb.commit()
        guard let out else { return nil }
        return StageFrame(texture: out, seq: lastSeq, event: event)
    }

    /// Last content frame as a CGImage (renders one now if nothing recent). Slow; diagnostics only.
    func snapshot(show: Show, screen: ScreenConfig, frame: AudioFrame, flashTime: Double,
                  mapping: StageMapping? = nil, pattern: TestPatternSpec? = nil) -> CGImage? {
        guard let cb = gpu.queue.makeCommandBuffer() else { return nil }
        cb.label = "snapshot"
        lock.lock()
        let now = HostClock.now()
        let size = ScreenRenderer.contentSize(screen)
        var tex = lastOutput
        if tex == nil || now - lastWall > 0.04 || size.width != width || size.height != height
            || lastPattern != pattern {
            tex = renderLocked(cb, show: show, screen: screen, frame: frame, flashTime: flashTime, t: now,
                               mapping: mapping, pattern: pattern)
        }
        var staging: MTLTexture?
        if let tex {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPUContext.pixelFormat,
                                                                width: tex.width, height: tex.height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = []
            staging = gpu.device.makeTexture(descriptor: desc)
            if let staging, let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: tex, to: staging)
                blit.endEncoding()
            }
        }
        // Commit before unlocking: a stage frame's event signal must be committed
        // before any other thread can wait on its sequence number.
        cb.commit()
        lock.unlock()
        cb.waitUntilCompleted()
        lastSnapshotGPUms.store((cb.gpuEndTime - cb.gpuStartTime) * 1000)
        guard let staging else { return nil }
        let w = staging.width, h = staging.height, bpr = w * 4
        var data = Data(count: bpr * h)
        data.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                staging.getBytes(base, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                       space: space, bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - Rendering (lock held)

    private func allocate(width w: Int, height h: Int) {
        width = w
        height = h
        comp = gpu.makeTarget(width: w, height: h, label: "composite")
        feedback = [0, 1].compactMap { gpu.makeTarget(width: w, height: h, label: "feedback\($0)") }
        fxOuts = (0..<ringCount).compactMap { gpu.makeTarget(width: w, height: h, label: "fx\($0)") }
        ringIndex = 0
        ledOut = nil
        bloomTex = [0, 1].compactMap { gpu.makeTarget(width: max(1, w / 4), height: max(1, h / 4), label: "bloom\($0)") }
        lastOutput = nil
        needsClear = true
    }

    private func renderLocked(_ cb: MTLCommandBuffer, show: Show, screen: ScreenConfig, frame: AudioFrame,
                              flashTime: Double, t: Double, mapping: StageMapping?, pattern: TestPatternSpec? = nil) -> MTLTexture? {
        let size = ScreenRenderer.contentSize(screen)
        if size.width != width || size.height != height || comp == nil {
            allocate(width: size.width, height: size.height)
        }
        guard let comp, fxOuts.count == ringCount, feedback.count == 2, !spectrum.isEmpty else { return nil }
        let fxOut = fxOuts[ringIndex]
        guard inFlight.wait(timeout: .now() + .milliseconds(100)) == .success else {
            stats.frameDropped()
            return lastOutput
        }
        let sema = inFlight
        cb.addCompletedHandler { _ in sema.signal() }
        let res = SIMD2<Float>(Float(width), Float(height))

        lastPattern = pattern
        if let pattern {
            // Identification pattern instead of the show; no LED look, which would make it unreadable.
            guard drawPattern(pattern, into: fxOut, cb: cb) else { return lastOutput }
            return finish(cb, screen: screen, fxOut: fxOut, res: res, t: t, led: false)
        }

        if let mapping {
            // Mapped screen: show this screen's patch of the shared stage frame.
            guard let sf = mapping.stage.stageFrame(show: show, stageScreen: mapping.stageScreen,
                                                    frame: frame, flashTime: flashTime, time: t) else { return lastOutput }
            if let ev = sf.event { cb.encodeWaitForEvent(ev, value: sf.seq) }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = fxOut
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return lastOutput }
            enc.label = "stage patch"
            let m = mapping.transform
            var su = StageU()
            if m.count == 6 {
                su.m = SIMD4(m[0], m[1], m[2], m[3])
                su.t = SIMD2(m[4], m[5])
            }
            enc.setRenderPipelineState(gpu.stageSamplePipeline)
            enc.setFragmentBytes(&su, length: MemoryLayout<StageU>.stride, index: 0)
            enc.setFragmentTexture(sf.texture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            return finish(cb, screen: screen, fxOut: fxOut, res: res, t: t)
        }

        let beat = BeatInfo(clock: frame.clock, at: t)
        // Song dynamics: deterministic for (frame, t), so every screen agrees.
        let dyn = Dynamics.evaluate(frame: frame, settings: show.dynamics, at: t)
        let gain = max(0, min(1.6, dyn.effectGain))

        // Spectrum texture (rotating ring, no per-frame allocation).
        specIndex = (specIndex + 1) % spectrum.count
        let specTex = spectrum[specIndex]
        var specValues = frame.spectrum
        withUnsafeBytes(of: &specValues) { raw in
            if let base = raw.baseAddress {
                specTex.replace(region: MTLRegionMake2D(0, 0, 64, 1), mipmapLevel: 0, withBytes: base, bytesPerRow: 64 * 4)
            }
        }

        if needsClear {
            for tex in feedback {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = tex
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                pass.colorAttachments[0].storeAction = .store
                cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            }
            needsClear = false
        }

        // 1. Layers, bottom to top, blended in-shader onto the composite.
        let layerPass = MTLRenderPassDescriptor()
        layerPass.colorAttachments[0].texture = comp
        layerPass.colorAttachments[0].loadAction = .clear
        layerPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        layerPass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: layerPass) else { return lastOutput }
        enc.label = "layers"
        let anySolo = show.layers.contains { $0.solo }
        for (i, layer) in show.layers.enumerated() {
            if layer.bypass || (anySolo && !layer.solo) { continue }
            if i < screen.layerMask.count, !screen.layerMask[i] { continue }
            guard let column = Playback.effectiveColumn(layer: layer, layerIndex: i, bar: beat.barRel),
                  column < layer.cells.count, let clip = layer.cells[column] else { continue }
            let modAmount: Float
            switch layer.modSource {
            case .bass, .kick, .beatPulse, .altBeatGate, .altBarGate: modAmount = min(1, layer.modAmount * gain)
            default: modAmount = layer.modAmount
            }
            let mod = Playback.modulation(layer.modSource, amount: modAmount, frame: frame, at: t)
            let opacity = max(0, min(1, layer.opacity)) * mod
            if opacity <= 0.001 { continue }
            let play = playheads.resolve(layer: layer.id, key: .init(serial: layer.triggerSerial, clip: clip.id), t: t)
            let blend = layer.blend.shaderIndex
            switch clip.content {
            case .generator(let kind):
                var u = generatorUniforms(kind: kind, clip: clip, beat: beat, frame: frame, safety: show.safety,
                                          start: play.start, t: t, res: res, opacity: opacity, blend: blend)
                u.buildup = max(0, min(1, dyn.buildup))
                u.flashGain = dyn.flashesAllowed ? 1 : 0
                enc.setRenderPipelineState(gpu.generatorPipelines[Int(kind.shaderIndex)])
                enc.setFragmentBytes(&u, length: MemoryLayout<GenU>.stride, index: 0)
                enc.setFragmentTexture(specTex, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            case .video(let ref):
                let seed = clipSeed(clip.id)
                let jump = clip.beatJumpBeats > 0
                    ? BeatJump(index: safeFloorInt(beat.beatRel / Double(clip.beatJumpBeats)), seed: seed) : nil
                guard let tr = media.videoFrame(key: VideoKey(layer: layer.id, clip: clip.id), ref: ref, hostTime: t,
                                                generation: play.generation, speed: clip.speed, jump: jump) else { continue }
                cb.addCompletedHandler { _ in withExtendedLifetime(tr) {} }
                drawMedia(enc, texture: tr.texture, rotation: tr.rotation, clip: clip, screen: screen,
                          res: res, opacity: opacity, blend: blend)
            case .image(let ref):
                guard let tex = media.image(ref) else { continue }
                drawMedia(enc, texture: tex, rotation: 0, clip: clip, screen: screen, res: res, opacity: opacity, blend: blend)
            }
        }
        enc.endEncoding()

        var fu = fxUniforms(show.fx, beat: beat, frame: frame, safety: show.safety, flashTime: flashTime, t: t,
                            res: res, dynamics: dyn)

        // 2a. Bloom (only when enabled): bright-pass downsample + separable blur at 1/4 res.
        if fu.bloom > 0, bloomTex.count == 2 {
            func pass(_ target: MTLTexture, _ pipeline: MTLRenderPipelineState, _ src: MTLTexture, _ dir: SIMD2<Float>) {
                let d = MTLRenderPassDescriptor()
                d.colorAttachments[0].texture = target
                d.colorAttachments[0].loadAction = .dontCare
                d.colorAttachments[0].storeAction = .store
                guard let e = cb.makeRenderCommandEncoder(descriptor: d) else { return }
                e.label = "bloom"
                var bu = fu
                bu.bloomDir = dir
                e.setRenderPipelineState(pipeline)
                e.setFragmentBytes(&bu, length: MemoryLayout<FXU>.stride, index: 0)
                e.setFragmentTexture(src, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.endEncoding()
            }
            pass(bloomTex[0], gpu.bloomDownPipeline, comp, .zero)
            pass(bloomTex[1], gpu.bloomBlurPipeline, bloomTex[0], SIMD2(1, 0))
            pass(bloomTex[0], gpu.bloomBlurPipeline, bloomTex[1], SIMD2(0, 1))
        }

        // 2b. Master FX (one pass, MRT: output + feedback for trails).
        let cur = fbIndex
        let fxPass = MTLRenderPassDescriptor()
        fxPass.colorAttachments[0].texture = fxOut
        fxPass.colorAttachments[0].loadAction = .dontCare
        fxPass.colorAttachments[0].storeAction = .store
        fxPass.colorAttachments[1].texture = feedback[cur]
        fxPass.colorAttachments[1].loadAction = .dontCare
        fxPass.colorAttachments[1].storeAction = .store
        guard let fxEnc = cb.makeRenderCommandEncoder(descriptor: fxPass) else { return lastOutput }
        fxEnc.label = "fx"
        fxEnc.setRenderPipelineState(gpu.fxPipeline)
        fxEnc.setFragmentBytes(&fu, length: MemoryLayout<FXU>.stride, index: 0)
        fxEnc.setFragmentTexture(comp, index: 0)
        fxEnc.setFragmentTexture(feedback[1 - cur], index: 1)
        fxEnc.setFragmentTexture(bloomTex.first ?? comp, index: 2)
        fxEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        fxEnc.endEncoding()
        fbIndex = 1 - cur
        return finish(cb, screen: screen, fxOut: fxOut, res: res, t: t)
    }

    private func drawPattern(_ pattern: TestPatternSpec, into target: MTLTexture, cb: MTLCommandBuffer) -> Bool {
        var u = pattern.uniforms(size: (width, height))
        let key = pattern.labelKey(plate: u.plate)
        if labels?.key != key { labels = TestPatternSpec.makeLabels(key, device: gpu.device).map { (key: key, texture: $0) } }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let labels, let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.label = "test pattern"
        enc.setRenderPipelineState(gpu.testPatternPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<PatternU>.stride, index: 0)
        enc.setFragmentTexture(labels.texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    }

    /// LED look (optional), stage ring/event bookkeeping and stats. Lock held.
    private func finish(_ cb: MTLCommandBuffer, screen: ScreenConfig, fxOut: MTLTexture,
                        res: SIMD2<Float>, t: Double, led: Bool = true) -> MTLTexture {
        var output: MTLTexture = fxOut

        // 3. LED wall look.
        if led, screen.led.enabled {
            if ledOut == nil { ledOut = gpu.makeTarget(width: width, height: height, label: "led") }
            if let ledOut {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = ledOut
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                if let le = cb.makeRenderCommandEncoder(descriptor: pass) {
                    le.label = "led"
                    var lu = ledUniforms(screen, res: res)
                    le.setRenderPipelineState(gpu.ledPipeline)
                    le.setFragmentBytes(&lu, length: MemoryLayout<LEDU>.stride, index: 0)
                    le.setFragmentTexture(fxOut, index: 0)
                    le.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    le.endEncoding()
                    output = ledOut
                }
            }
        }

        if let event {
            seq &+= 1
            cb.encodeSignalEvent(event, value: seq)
            lastSeq = seq
            ringIndex = (ringIndex + 1) % ringCount
        }
        lastOutput = output
        lastTime = t
        lastWall = HostClock.now()
        if counted { stats.frameRendered(screen: id) }
        return output
    }

    private func drawMedia(_ enc: MTLRenderCommandEncoder, texture: MTLTexture, rotation: Int32, clip: Clip,
                           screen: ScreenConfig, res: SIMD2<Float>, opacity: Float, blend: Int32) {
        var sw = Double(texture.width), sh = Double(texture.height)
        if rotation % 2 != 0 { swap(&sw, &sh) }
        let srcAspect = sw / max(sh, 1)
        let dstAspect = Double(res.x) / Double(max(res.y, 1))
        var k = SIMD2<Double>(1, 1)
        switch clip.fitOverride ?? screen.fit {
        case .cover:
            k = srcAspect > dstAspect ? SIMD2(dstAspect / srcAspect, 1) : SIMD2(1, srcAspect / dstAspect)
        case .contain:
            k = srcAspect > dstAspect ? SIMD2(1, srcAspect / dstAspect) : SIMD2(dstAspect / srcAspect, 1)
        case .stretch:
            break
        }
        k /= max(0.25, Double(screen.zoom))
        // Pan moves the crop window inside the available range (+Y shows the upper part).
        let center = SIMD2<Double>(0.5 + Double(screen.panX) * 0.5 * max(0, 1 - k.x),
                                   0.5 - Double(screen.panY) * 0.5 * max(0, 1 - k.y))
        var u = MediaU()
        u.res = res
        u.uvScale = SIMD2<Float>(Float(k.x), Float(k.y))
        u.uvCenter = SIMD2<Float>(Float(center.x), Float(center.y))
        u.opacity = opacity
        u.blend = blend
        u.srcRot = rotation
        enc.setRenderPipelineState(gpu.mediaPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<MediaU>.stride, index: 0)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    // MARK: - Uniforms

    /// Rounds a speed multiplier to a power of two in 1/4...4 (beat-locked rates).
    private static func pow2(_ speed: Float) -> Double {
        guard speed > 0 else { return 0.25 }
        return pow(2, max(-2, min(2, Double(log2(speed)).rounded())))
    }

    /// Requested flashes per beat for flashing generators (before the limiter).
    private static func requestedFlashes(_ kind: GeneratorKind, _ p: GeneratorParams) -> Double {
        switch kind {
        case .strobeGrid: 2 * pow2(p.speed)
        case .colorFlash: pow2(p.speed)
        case .lightStrobe: p.strobeRate.flashesPerBeat
        case .lightChase: pow2(p.speed)
        case .lightBlinder: 0.25
        default: 0
        }
    }

    private func generatorUniforms(kind: GeneratorKind, clip: Clip, beat: BeatInfo, frame: AudioFrame,
                                   safety: SafetySettings, start: Double, t: Double, res: SIMD2<Float>,
                                   opacity: Float, blend: Int32) -> GenU {
        let p = clip.params
        var u = GenU()
        u.res = res
        u.time = Float(fmod(max(0, t - start) * Double(max(0, p.speed)), 7200))
        u.gtime = Float(fmod(max(0, t - startTime), 7200))
        u.beat = beat.shaderBeat
        u.phase = Float(beat.phase)
        u.bar = beat.shaderBar
        u.barPhase = Float(beat.barPhase)
        u.beatCount = beat.wrappedBeatCount
        u.barCount = beat.wrappedBarCount
        u.bass = frame.bass
        u.mid = frame.mid
        u.high = frame.high
        u.level = frame.level
        u.kick = frame.kick
        u.bpm = Float(beat.bpm)
        u.hue1 = p.hue1
        u.hue2 = p.hue2
        u.speed = p.speed
        u.intensity = max(0, min(1.5, p.intensity))
        u.fixtures = Int32(max(1, min(32, p.fixtures)))
        u.vertical = p.verticalFixtures ? 1 : 0
        u.pattern = p.chasePattern.shaderIndex
        u.white = p.white ? 1 : 0
        u.paletteBars = Int32(max(0, min(64, p.paletteBars)))
        let requested = ScreenRenderer.requestedFlashes(kind, p)
        if requested > 0 {
            let f = beat.flash(requested: requested, safety: safety)
            u.flashRate = Float(f.rate)
            u.flashSec = Float(f.seconds)
            u.flashPeriod = Float(f.period)
            u.flashIndex = Int32(f.index)
        }
        u.seed = Float(Playback.random01(clipSeed(clip.id)))
        u.clipBeat = Float(max(0, t - start) / beat.period)
        u.opacity = opacity
        u.blend = blend
        u.saturation = max(0, min(1, p.saturation))
        return u
    }

    private func fxUniforms(_ fx: FXSettings, beat: BeatInfo, frame: AudioFrame, safety: SafetySettings,
                            flashTime: Double, t: Double, res: SIMD2<Float>, dynamics dyn: DynamicsState) -> FXU {
        var u = FXU()
        u.res = res
        let phase = beat.phase
        // Beat-driven FX scale with the song-dynamics gain (0 in breakdowns, >1 in the drop burst).
        let gain = max(0, min(1.6, dyn.effectGain))
        let burst = max(0, min(1, dyn.dropBurst))
        let beatEnv = Float(exp(-phase * 5))
        u.zoom = 1 + max(0, fx.zoomPulse) * 0.2 * beatEnv * gain + 0.12 * burst * beatEnv
        u.rgbSplit = max(0, fx.rgbSplit) * (0.004 + 0.018 * frame.kick) * gain + 0.012 * burst * (0.4 + frame.kick)
        u.kaleido = fx.kaleidoSegments >= 2 ? Int32(min(16, fx.kaleidoSegments)) : 0
        u.mirror = fx.mirror.shaderIndex
        u.kaleidoRot = Float(fmod(beat.barRel * 0.05, 1) * 2 * .pi)
        let hueTurns = fmod(Double(fx.hueShift) + Double(fx.hueSpinPerBar) * beat.barRel, 1)
        u.hueAngle = Float(hueTurns * 2 * .pi)
        if fx.strobe != .off {
            let f = beat.flash(requested: fx.strobe.flashesPerBeat, safety: safety)
            if f.rate > 0, dyn.flashesAllowed {
                u.strobe = (f.seconds < 0.03 ? 1 : Float(exp(-(f.seconds - 0.03) * 80))) * min(1, gain)
            }
        }
        if fx.invertEveryBeats > 0, dyn.flashesAllowed, gain >= 0.5 {
            let f = beat.flash(requested: 1.0 / Double(fx.invertEveryBeats), safety: safety)
            if f.rate > 0 { u.invert = f.index % 2 == 1 ? 1 : 0 }
        }
        u.trails = max(0, min(0.97, fx.trails))
        u.glitch = min(1, max(0, min(1, fx.glitch)) * gain) * Float(exp(-phase * 3.5))
        u.glitchSeed = Float(posMod(beat.beatCount, 1024))
        u.pump = 1 - min(1, max(0, min(1, fx.pump)) * gain) * 0.85 * beatEnv
        u.vignette = max(0, min(1, fx.vignette))
        u.brightness = max(0, min(2, fx.brightness)) * max(0, min(1.5, dyn.brightness))
        if dyn.flashesAllowed {
            let dt = t - flashTime
            let manual: Float = dt >= 0 && dt < 1 ? Float(exp(-dt * 9)) : 0
            // Drop hit: one white flash per drop, still subject to the strobe limiter.
            let dropOK = Playback.limitedFlashesPerBeat(requested: 0.25, bpm: beat.bpm, safety: safety) > 0
            u.flash = max(manual, dropOK ? max(0, min(1, dyn.dropFlash)) : 0)
            // Drop strobe: full-white hits on the beat grid, short hold then a very fast decay.
            if dyn.dropStrobeRate > 0 {
                let f = beat.flash(requested: dyn.dropStrobeRate, safety: safety)
                if f.rate > 0 {
                    let hold = min(0.05, f.period * 0.25)
                    let hit: Float = f.seconds < hold ? 1 : Float(exp(-(f.seconds - hold) * 60))
                    u.flash = max(u.flash, hit)
                }
            }
        }
        u.blackout = fx.blackout ? 1 : 0
        u.time = Float(fmod(max(0, t - startTime), 7200))
        u.kick = frame.kick

        // Extended FX. Beat/kick-driven parts scale with the dynamics gain.
        func c01(_ x: Float) -> Float { max(0, min(1, x)) }
        let m = Float(min(res.x, res.y))
        let kickG = frame.kick * gain
        let beatG = beatEnv * gain
        u.edgeGlow = c01(fx.edgeGlow)
        if fx.pixelate > 0 { u.pixelSize = (2 + 36 * c01(fx.pixelate)) * (m / 1080) * (1 + 0.6 * beatG) }
        if fx.posterize > 0 { u.posterLevels = 2 + (1 - c01(fx.posterize)) * 14 }
        if fx.radialBlur > 0 { u.radialBlur = c01(fx.radialBlur) * (0.03 + 0.22 * kickG + 0.08 * burst) }
        u.ripple = c01(fx.ripple) * min(1.3, gain)
        u.rippleAge = Float(phase)
        if fx.swirl > 0 {
            // Direction flips every bar (eased over the first beat of the bar).
            let flip = Double(beat.barCount) + Double(min(1, beat.barPhase * 4))
            u.swirl = c01(fx.swirl) * 2.4 * Float(cos(Double.pi * flip))
        }
        if fx.shake > 0 {
            let env = Float(exp(-phase * 8)) * c01(fx.shake) * gain * (0.5 + frame.kick)
            let b = beat.beatCount
            u.shakeOff = SIMD2(Float(Playback.random01(b, 1) - 0.5), Float(Playback.random01(b, 2) - 0.5)) * 0.05 * env
            u.shakeRot = Float(Playback.random01(b, 3) - 0.5) * 0.1 * env
        }
        u.vhs = c01(fx.vhs)
        u.grain = c01(fx.filmGrain)
        u.bloom = c01(fx.bloom)
        u.duotone = c01(fx.duotone)
        u.duoHue1 = fx.duotoneHue1
        u.duoHue2 = fx.duotoneHue2
        u.halftone = c01(fx.halftone)
        u.halftoneCell = max(4, m / 110)
        u.halftoneScale = 1 + 0.35 * kickG
        u.tile = fx.tile >= 2 ? Int32(min(4, fx.tile)) : 0
        if fx.fisheye != 0 { u.fisheye = max(-1, min(1, fx.fisheye)) * (1 + 0.5 * beatG) }
        u.pixelSort = c01(fx.pixelSort)
        u.sortStep = 0.007 * (0.5 + u.pixelSort) * (1 + 2.0 * kickG)
        u.desaturate = c01(fx.desaturate)
        u.contrast = c01(fx.contrast)
        return u
    }

    private func ledUniforms(_ screen: ScreenConfig, res: SIMD2<Float>) -> LEDU {
        let led = screen.led
        let tilesAcross = screen.wall.enabled ? max(1, screen.wall.columns) : 1
        let across = Double(max(32, min(128, led.ledsAcross)) * tilesAcross)
        let pitch = Double(res.x) / across
        var u = LEDU()
        u.res = res
        u.ledsAcross = Float(across)
        u.rows = Float(max(1, (Double(res.y) / pitch).rounded()))
        u.round = led.round ? 1 : 0
        u.gap = max(0, min(0.8, led.gap))
        u.bloom = max(0, min(1, led.bloom))
        u.boost = max(1, min(3, led.boost))
        return u
    }
}
