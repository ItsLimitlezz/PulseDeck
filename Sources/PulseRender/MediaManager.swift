import Foundation
import AVFoundation
import CoreVideo
import Metal
import MetalKit
import PulseCore

/// A texture plus whatever keeps its backing store alive. Render threads retain
/// it from the command buffer's completed handler so a decoder pixel buffer is
/// never recycled while the GPU still samples it.
///
/// Synchronization: immutable.
final class TextureRef: @unchecked Sendable {
    let texture: MTLTexture
    let cvTexture: CVMetalTexture?
    let pixelBuffer: CVPixelBuffer?
    /// Clockwise quarter turns needed to display the frame upright (video track transform).
    let rotation: Int32

    init(texture: MTLTexture, cvTexture: CVMetalTexture? = nil, pixelBuffer: CVPixelBuffer? = nil, rotation: Int32 = 0) {
        self.texture = texture
        self.cvTexture = cvTexture
        self.pixelBuffer = pixelBuffer
        self.rotation = rotation
    }
}

/// Identifies one decoder: one per clip cell (layer + clip id), shared by every screen.
struct VideoKey: Hashable, Sendable {
    var layer: UUID
    var clip: UUID
}

/// Beat-jump request for a video: jump to a seeded cue whenever `index` advances.
struct BeatJump {
    var index: Int
    var seed: Int
}

/// Shared video decoders and image textures.
///
/// Synchronization: `lock` guards `videos` and `images`. Each `VideoSource` has
/// its own lock. The janitor runs on `janitorQueue`.
final class MediaManager: @unchecked Sendable {
    private enum ImageState {
        case loading
        case ready(MTLTexture)
        case failed(Double)
    }

    private final class ImageEntry {
        var state: ImageState = .loading
        var lastUsed: Double
        init(now: Double) { lastUsed = now }
    }

    private let gpu: GPUContext
    private let loader: MTKTextureLoader
    private let lock = UnfairLock()
    private var videos: [VideoKey: VideoSource] = [:]
    private var images: [String: ImageEntry] = [:]
    private let janitorQueue = DispatchQueue(label: "PulseRender.media.janitor", qos: .utility)
    private var janitor: DispatchSourceTimer?

    /// Decoders not used for this long are paused; after `releaseAfter` they are destroyed.
    private let pauseAfter: Double = 0.5
    private let releaseAfter: Double = 20
    private let imageReleaseAfter: Double = 120

    init(gpu: GPUContext) {
        self.gpu = gpu
        loader = MTKTextureLoader(device: gpu.device)
        let timer = DispatchSource.makeTimerSource(queue: janitorQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.sweep() }
        timer.resume()
        janitor = timer
    }

    deinit {
        janitor?.cancel()
        for v in videos.values { v.shutdown() }
    }

    /// Live decoders (tests, diagnostics). Bounded by what played recently, not by what the show stores.
    var decoderCount: Int { lock.withLock { videos.count } }

    // MARK: Video

    private func source(key: VideoKey, ref: MediaRef) -> VideoSource {
        lock.withLock {
            if let s = videos[key], s.path == ref.path, !s.isClosed { return s }
            videos[key]?.shutdown()
            let s = VideoSource(ref: ref, cache: gpu.textureCache)
            videos[key] = s
            return s
        }
    }

    /// Starts loading a decoder ahead of time (main actor, on trigger).
    func prewarm(key: VideoKey, ref: MediaRef) {
        source(key: key, ref: ref).touch()
    }

    /// The decoder's frame for host time `t` (render threads). Never blocks on AVFoundation.
    func videoFrame(key: VideoKey, ref: MediaRef, hostTime t: Double, generation: Int,
                    speed: Double, jump: BeatJump?) -> TextureRef? {
        let s = lock.withLock { () -> VideoSource? in
            if let s = videos[key], s.path == ref.path, !s.isClosed { return s }
            return nil
        } ?? source(key: key, ref: ref)
        return s.frame(at: t, generation: generation, speed: speed, jump: jump)
    }

    // MARK: Images

    /// The cached texture for an image, or nil while it loads (load starts off-thread).
    func image(_ ref: MediaRef) -> MTLTexture? {
        let now = HostClock.now()
        let path = ref.path
        let needsLoad: Bool = lock.withLock {
            if let e = images[path] {
                e.lastUsed = now
                switch e.state {
                case .ready: return false
                case .loading: return false
                case .failed(let when):
                    if now - when > 5 { e.state = .loading; return true }
                    return false
                }
            }
            images[path] = ImageEntry(now: now)
            return true
        }
        if needsLoad { loadImage(ref: ref, key: path) }
        return lock.withLock {
            if case .ready(let t)? = images[path]?.state { return t }
            return nil
        }
    }

    private func loadImage(ref: MediaRef, key: String) {
        janitorQueue.async { [weak self] in
            guard let self else { return }
            let url = ref.resolveURL()
            let options: [MTKTextureLoader.Option: Any] = [
                .SRGB: false,
                .origin: MTKTextureLoader.Origin.topLeft,
                .generateMipmaps: true,
                .allocateMipmaps: true,
                .textureStorageMode: MTLStorageMode.private.rawValue,
                .textureUsage: MTLTextureUsage.shaderRead.rawValue,
            ]
            let result: MTLTexture?
            do {
                result = try self.loader.newTexture(URL: url, options: options)
            } catch {
                result = nil
            }
            self.lock.withLock {
                guard let e = self.images[key] else { return }
                if let result { e.state = .ready(result) } else { e.state = .failed(HostClock.now()) }
            }
        }
    }

    // MARK: Janitor

    private func sweep() {
        let now = HostClock.now()
        var toShutdown: [VideoSource] = []
        var toPause: [VideoSource] = []
        lock.withLock {
            for (key, s) in videos {
                let idle = now - s.lastUsed.load()
                if s.isClosed || idle > releaseAfter || s.failedFor(now: now) > 5 {
                    videos[key] = nil
                    toShutdown.append(s)
                } else if idle > pauseAfter {
                    toPause.append(s)
                }
            }
            for (key, e) in images where now - e.lastUsed > imageReleaseAfter {
                images[key] = nil
            }
        }
        for s in toShutdown { s.shutdown() }
        for s in toPause { s.pauseIfPlaying() }
        CVMetalTextureCacheFlush(gpu.textureCache, 0)
    }
}

/// One AVPlayer + AVPlayerItemVideoOutput, shared by every screen showing the clip.
///
/// Synchronization: `lock` guards all mutable fields. AVPlayer control calls
/// (seek / rate / pause / teardown) are issued only on `control`, a private
/// serial queue, so render threads never block on AVFoundation. Frame pulls
/// (`AVPlayerItemVideoOutput.copyPixelBuffer`) are thread-safe and happen at
/// most once per presentation time; the resulting texture is cached so all
/// screens show the same frame.
final class VideoSource: @unchecked Sendable {
    let path: String
    private let ref: MediaRef
    let lastUsed = AtomicDouble(HostClock.now())

    private let cache: CVMetalTextureCache
    private let control = DispatchQueue(label: "PulseRender.video", qos: .userInitiated)
    private let lock = UnfairLock()

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var endObserver: NSObjectProtocol?
    private var duration: Double = 0
    private var rotation: Int32 = 0
    private var ready = false
    private var closed = false
    private var failedAt: Double?

    private var current: TextureRef?
    private var lastPull: Double = -1
    private var generation = Int.min
    private var jumpIndex = Int.min
    private var rate: Float = 1
    private var playing = false

    init(ref: MediaRef, cache: CVMetalTextureCache) {
        self.ref = ref
        self.path = ref.path
        self.cache = cache
        startLoading()
    }

    var isClosed: Bool { lock.withLock { closed } }

    /// Seconds since loading failed (0 if it did not fail).
    func failedFor(now: Double) -> Double { lock.withLock { failedAt.map { now - $0 } ?? 0 } }

    func touch() { lastUsed.store(HostClock.now()) }

    private func startLoading() {
        let ref = self.ref
        Task.detached(priority: .userInitiated) { [weak self] in
            let url = ref.resolveURL()
            let asset = AVURLAsset(url: url)
            var duration = 0.0
            var rotation: Int32 = 0
            var ok = false
            do {
                let d = try await asset.load(.duration)
                duration = d.seconds.isFinite ? d.seconds : 0
                if let track = try await asset.loadTracks(withMediaType: .video).first {
                    let t = try await track.load(.preferredTransform)
                    let deg = atan2(Double(t.b), Double(t.a)) * 180 / .pi
                    let q = posMod(Int((deg / 90).rounded()), 4)
                    rotation = Int32(q)
                    ok = true
                }
            } catch {
                ok = false
            }
            guard let self else { return }
            if ok {
                self.finishSetup(asset: asset, duration: duration, rotation: rotation)
            } else {
                self.lock.withLock { self.failedAt = HostClock.now() }
            }
        }
    }

    private func finishSetup(asset: AVURLAsset, duration: Double, rotation: Int32) {
        control.async { [self] in
            if lock.withLock({ closed }) { return }
            let attrs: [String: any Sendable] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            let item = AVPlayerItem(asset: asset)
            let out = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
            out.suppressesPlayerRendering = true
            item.add(out)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .none
            player.preventsDisplaySleepDuringVideoPlayback = false
            let observer = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil
            ) { [weak self] _ in
                self?.loopToStart()
            }
            let (startRate, shouldPlay) = lock.withLock { () -> (Float, Bool) in
                self.player = player
                self.output = out
                self.endObserver = observer
                self.duration = duration
                self.rotation = rotation
                self.ready = true
                self.lastPull = -1
                return (self.rate, self.playing)
            }
            if shouldPlay { player.rate = startRate }
        }
    }

    private func loopToStart() {
        control.async { [self] in
            guard let player = lock.withLock({ self.player }) else { return }
            let (r, play) = lock.withLock { (rate, playing) }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            if play { player.rate = r }
        }
    }

    /// Render threads: the frame to show at host time `t`.
    func frame(at t: Double, generation g: Int, speed: Double, jump: BeatJump?) -> TextureRef? {
        lastUsed.store(HostClock.now())
        lock.lock()
        defer { lock.unlock() }
        if closed { return current }
        let wantRate = Float(max(0.05, min(8, speed)))

        // Restart (trigger / auto-advance) — the same generation for every screen.
        if g != generation {
            generation = g
            jumpIndex = jump?.index ?? Int.min
            rate = wantRate
            playing = true
            if ready, let player {
                control.async { [player, wantRate] in
                    player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    player.rate = wantRate
                }
            }
        } else if !playing || wantRate != rate {
            rate = wantRate
            playing = true
            if ready, let player {
                control.async { [player, wantRate] in player.rate = wantRate }
            }
        }

        guard ready, let output, let player else { return current }

        // Beat-jump: seeded cue, identical on every screen because the decoder is shared.
        if let jump {
            if jumpIndex == Int.min || jump.index < jumpIndex - 2 {
                jumpIndex = jump.index
            } else if jump.index > jumpIndex {
                jumpIndex = jump.index
                if duration > 0.5 {
                    let cue = Playback.random01(jump.seed, jump.index) * max(0, duration - 0.25)
                    let target = CMTime(seconds: cue, preferredTimescale: 600)
                    let tol = CMTime(seconds: 0.08, preferredTimescale: 600)
                    control.async { [player] in
                        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol)
                    }
                }
            }
        }

        // Pull at most once per presentation tick.
        if abs(t - lastPull) < 0.002 { return current }
        lastPull = t
        let itemTime = output.itemTime(forHostTime: t)
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            return current
        }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil,
                                                               GPUContext.pixelFormat, w, h, 0, &cvTex)
        if status == kCVReturnSuccess, let cvTex, let tex = CVMetalTextureGetTexture(cvTex) {
            current = TextureRef(texture: tex, cvTexture: cvTex, pixelBuffer: pb, rotation: rotation)
        }
        return current
    }

    func pauseIfPlaying() {
        lock.withLock {
            guard playing, ready, let player else { return }
            playing = false
            control.async { [player] in player.pause() }
        }
    }

    func shutdown() {
        let (player, observer) = lock.withLock { () -> (AVPlayer?, NSObjectProtocol?) in
            closed = true
            let p = self.player, o = self.endObserver
            self.player = nil
            self.output = nil
            self.endObserver = nil
            self.current = nil
            return (p, o)
        }
        let token = ObserverToken(observer)
        control.async { [player, token] in
            if let observer = token.observer { NotificationCenter.default.removeObserver(observer) }
            player?.pause()
            player?.replaceCurrentItem(with: nil)
        }
    }
}

/// Carries a NotificationCenter observer token to the control queue.
/// Synchronization: immutable; the token is only passed to `removeObserver`, which is thread-safe.
private final class ObserverToken: @unchecked Sendable {
    let observer: NSObjectProtocol?
    init(_ observer: NSObjectProtocol?) { self.observer = observer }
}
