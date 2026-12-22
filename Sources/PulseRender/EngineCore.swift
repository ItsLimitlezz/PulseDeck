import Foundation
import QuartzCore
import PulseCore

/// Everything the render threads share. All members are immutable references to
/// internally synchronized objects, so the bundle itself is freely shareable.
final class EngineCore: @unchecked Sendable {
    let gpu: GPUContext
    let frames: AudioFrameBus
    let state = ShowState()
    let registry = RendererRegistry()
    let compositions = CompositionRegistry()
    let media: MediaManager
    let playheads = Playheads()
    let stats = StatsCollector()
    let startTime = HostClock.now()

    init(frames: AudioFrameBus) throws {
        gpu = try GPUContext()
        self.frames = frames
        media = MediaManager(gpu: gpu)
    }

    /// The zero UUID addresses the whole stage canvas (preview / snapshot / stats).
    static let stageID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    func makeRenderer(id: UUID) -> ScreenRenderer {
        ScreenRenderer(id: id, gpu: gpu, media: media, playheads: playheads, stats: stats, startTime: startTime,
                       ringCount: id == EngineCore.stageID ? 3 : 1)
    }

    /// The stage as a screen config: capped to `StageSettings.maxSide` on the longest side, with the
    /// stage's own fit/pan/zoom/layerMask, no LED/wall/rotation.
    static func stageScreen(_ stage: StageSettings) -> ScreenConfig {
        var w = max(16, stage.width), h = max(16, stage.height)
        let longest = max(w, h)
        if longest > StageSettings.maxSide {
            let k = Double(StageSettings.maxSide) / Double(longest)
            w = max(16, Int((Double(w) * k).rounded()))
            h = max(16, Int((Double(h) * k).rounded()))
        }
        var s = ScreenConfig(name: "Stage", width: w, height: h)
        s.id = stageID
        s.fit = stage.fit
        s.panX = stage.panX
        s.panY = stage.panY
        s.zoom = stage.zoom
        s.layerMask = stage.layerMask
        return s
    }

    /// The test pattern for `screen`, or nil when it shows the show.
    func pattern(for screen: ScreenConfig, in snap: ShowState.Snapshot) -> TestPatternSpec? {
        let aligning = snap.alignment.map { $0.showsPattern && $0.screen == screen.id } ?? false
        guard aligning || snap.testPattern.shows(screen.id), let show = snap.show,
              let i = show.screens.firstIndex(where: { $0.id == screen.id }) else { return nil }
        return TestPatternSpec(number: i + 1, screen: screen, show: show)
    }

    /// Stage mapping for `screen`, or nil when it renders its own composition.
    func mapping(for screen: ScreenConfig, in show: Show) -> ScreenRenderer.StageMapping? {
        guard show.stage.enabled, screen.id != EngineCore.stageID, let region = screen.stageRegion,
              let stage = registry.renderer(EngineCore.stageID) else { return nil }
        return ScreenRenderer.StageMapping(stage: stage, stageScreen: EngineCore.stageScreen(show.stage),
                                           transform: StageLayout.uvTransform(region: region, stage: show.stage))
    }
}

/// Latest `Show` + preview selection + the manual FLASH time.
///
/// Synchronization: `lock` (os_unfair_lock) guards `snapshot`; it is held only
/// for the struct copy, never across GPU work. `flashTime` is atomic.
final class ShowState: @unchecked Sendable {
    struct Snapshot: Sendable {
        var show: Show?
        var previewID: UUID?
        var testPattern = TestPatternState()
        var alignment: MappingAlignment?
    }

    private let lock = UnfairLock()
    private var snapshot = Snapshot()
    /// Host time of the last accepted FLASH press.
    let flashTime = AtomicDouble(-1e9)

    func read() -> Snapshot { lock.withLock { snapshot } }
    func setShow(_ show: Show) { lock.withLock { snapshot.show = show } }
    func setTestPattern(_ p: TestPatternState) { lock.withLock { snapshot.testPattern = p } }
    func setAlignment(_ a: MappingAlignment?) { lock.withLock { snapshot.alignment = a } }
    func setPreview(_ id: UUID?) { lock.withLock { snapshot.previewID = id } }
}

/// Screen id → content renderer.
///
/// Synchronization: `lock` guards `map`.
final class RendererRegistry: @unchecked Sendable {
    private let lock = UnfairLock()
    private var map: [UUID: ScreenRenderer] = [:]

    func renderer(_ id: UUID) -> ScreenRenderer? { lock.withLock { map[id] } }

    /// Keeps exactly the renderers for `ids`, creating missing ones with `make`.
    func sync(ids: Set<UUID>, make: (UUID) -> ScreenRenderer) {
        lock.withLock {
            for key in map.keys where !ids.contains(key) { map[key] = nil }
            for id in ids where map[id] == nil { map[id] = make(id) }
        }
    }
}

/// Clip playheads by layer id, shared by every screen so that a restart (new
/// trigger serial or auto-advance step) happens once, at the same host time,
/// for all outputs.
///
/// Synchronization: `lock` guards `entries`.
final class Playheads: @unchecked Sendable {
    /// No column here: a clip that is moved, or whose bank shifts, plays on.
    struct Key: Equatable {
        var serial: Int
        var clip: UUID
    }

    private struct Entry {
        var key: Key?
        var setTime: Double = -Double.infinity
        var start: Double = 0
        var generation: Int = 0
    }

    private let lock = UnfairLock()
    private var entries: [UUID: Entry] = [:]

    /// Returns the clip start time and restart generation for `layer` at time `t`.
    func resolve(layer: UUID, key: Key, t: Double) -> (start: Double, generation: Int) {
        lock.withLock {
            var e = entries[layer] ?? Entry()
            // Accept a new key only moving forward in time, so screens with
            // slightly different presentation times cannot ping-pong it.
            if e.key != key && (e.key == nil || t >= e.setTime) {
                e.key = key
                e.setTime = t
                e.start = t
                e.generation &+= 1
                entries[layer] = e
            }
            return (e.start, e.generation)
        }
    }

    /// Forgets layers that no longer exist.
    func keep(_ layers: Set<UUID>) {
        lock.withLock {
            for id in entries.keys where !layers.contains(id) { entries[id] = nil }
        }
    }
}

/// fps per screen, GPU time and dropped frames.
///
/// Synchronization: `lock` guards all fields.
final class StatsCollector: @unchecked Sendable {
    private struct Counter {
        var windowStart: Double
        var count: Int
        var fps: Double
        var last: Double
    }

    private let lock = UnfairLock()
    private var counters: [UUID: Counter] = [:]
    private var gpuMs: Double = 0
    private var dropped: Int = 0

    func frameRendered(screen: UUID) {
        let now = HostClock.now()
        lock.withLock {
            var c = counters[screen] ?? Counter(windowStart: now, count: 0, fps: 0, last: now)
            c.count += 1
            c.last = now
            let dt = now - c.windowStart
            if dt >= 0.5 {
                c.fps = Double(c.count) / dt
                c.count = 0
                c.windowStart = now
            }
            counters[screen] = c
        }
    }

    func gpuTime(milliseconds ms: Double) {
        guard ms.isFinite, ms >= 0, ms < 1000 else { return }
        lock.withLock { gpuMs = gpuMs == 0 ? ms : gpuMs * 0.95 + ms * 0.05 }
    }

    func frameDropped() { lock.withLock { dropped += 1 } }

    func snapshot() -> RenderStats {
        let now = HostClock.now()
        return lock.withLock {
            var fps: [UUID: Double] = [:]
            for (id, c) in counters { fps[id] = now - c.last > 1.0 ? 0 : c.fps }
            return RenderStats(fps: fps, gpuMilliseconds: gpuMs, droppedFrames: dropped)
        }
    }
}
