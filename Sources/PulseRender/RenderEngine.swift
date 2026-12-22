import Foundation
import AppKit
import Metal
import QuartzCore
import PulseCore

/// The Metal visual engine.
///
/// Control methods run on the main actor. Rendering happens on one thread per
/// output (CAMetalDisplayLink on that thread's run loop) plus one for the
/// preview; they read the latest `Show` (short os_unfair_lock copy) and the
/// latest `AudioFrame` (lock-free) and evaluate the beat clock at their own
/// target presentation time.
@MainActor
public final class RenderEngine: RenderEngineProtocol {
    public var onEvent: (@MainActor (RenderEvent) -> Void)?

    private let core: EngineCore
    private var controllers: [UUID: OutputController] = [:]
    private var show: Show?
    private var closedByUser: Set<UUID> = []
    private var lastFlash: Double = -1e9
    private var screenObserver: NSObjectProtocol?
    /// Display ids + frames; screen-parameter notifications that don't change it
    /// (e.g. hiding the menu bar / Dock) are ignored.
    private var displaySignature: [String] = RenderEngine.currentDisplaySignature()

    /// Creates the engine. Throws `RenderEngineError` if there is no suitable Metal
    /// device or the shaders fail to compile (the error carries the MSL log).
    public convenience init(frames: AudioFrameBus) throws {
        try self.init(core: EngineCore(frames: frames))
    }

    init(core: EngineCore) {
        self.core = core
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Deferred: the notification can arrive synchronously from inside a
            // window rebuild (presentation-option changes post it).
            Task { @MainActor [weak self] in self?.displaysChanged() }
        }
    }

    /// Name of the Metal device in use (diagnostics).
    public var deviceName: String { core.gpu.device.name }

    // MARK: RenderEngineProtocol

    public func apply(show newShow: Show) {
        let s = newShow.normalized()
        let previous = show
        show = s
        core.state.setShow(s)
        let core = self.core
        var ids = Set(s.screens.map(\.id))
        if s.stage.enabled { ids.insert(EngineCore.stageID) }
        core.registry.sync(ids: ids) { core.makeRenderer(id: $0) }
        core.compositions.keep(core.compositionKeys(in: s))

        // Start decoders for triggered videos right away (loading happens off-thread).
        // Only on a new trigger: other edits must not keep decoders alive that nothing plays.
        core.playheads.keep(Set(s.layers.map(\.id)))
        for layer in s.layers {
            guard let clip = layer.activeColumn.flatMap(layer.clip(at:)), case .video(let ref) = clip.content else { continue }
            if let old = previous?.layers.first(where: { $0.id == layer.id }), old.triggerSerial == layer.triggerSerial,
               old.activeColumn.flatMap(old.clip(at:))?.content == clip.content { continue }
            core.media.prewarm(key: VideoKey(layer: layer.id, clip: clip.id), ref: ref)
        }

        // Outputs
        closedByUser = closedByUser.filter { id in s.screens.contains { $0.id == id && $0.enabled } }
        let wanted = s.screens.filter { $0.enabled && !closedByUser.contains($0.id) }
        let wantedIDs = Set(wanted.map(\.id))
        for (id, c) in controllers where !wantedIDs.contains(id) {
            c.teardown()
            controllers[id] = nil
        }
        for (index, sc) in wanted.enumerated() {
            if let c = controllers[sc.id] {
                c.update(sc, index: index)
            } else {
                let id = sc.id
                let c = OutputController(
                    config: sc, index: index, core: core,
                    emit: { [weak self] event in self?.onEvent?(event) },
                    userClosed: { [weak self] in self?.outputClosedByUser(id) })
                controllers[sc.id] = c
                c.update(sc, index: index)
            }
        }
    }

    public func flash() {
        let now = HostClock.now()
        let safety = show?.safety ?? SafetySettings()
        if safety.strobeLimiterEnabled {
            let minInterval = 1.0 / Double(max(safety.maxFlashesPerSecond, 0.05))
            guard now - lastFlash >= minInterval else { return }
        }
        lastFlash = now
        core.state.flashTime.store(now)
    }

    public func makePreviewView() -> NSView {
        PreviewView(core: core)
    }

    public func setPreviewScreen(_ id: UUID?) {
        core.state.setPreview(id)
    }

    public func setTestPattern(_ state: TestPatternState) { core.state.setTestPattern(state) }

    public func setMappingAlignment(_ state: MappingAlignment?) { core.state.setAlignment(state) }

    public var stats: RenderStats { core.stats.snapshot() }

    /// The zero UUID (`RenderEngine.stagePreviewID`) returns the whole stage canvas (no outlines).
    public func snapshot(screenID: UUID) -> CGImage? {
        let snap = core.state.read()
        guard let show = snap.show else { return nil }
        let screen: ScreenConfig
        if screenID == EngineCore.stageID {
            guard show.stage.enabled else { return nil }
            screen = EngineCore.stageScreen(show.stage)
        } else {
            guard let s = show.screens.first(where: { $0.id == screenID }) else { return nil }
            screen = s
        }
        guard let renderer = core.registry.renderer(screenID) else { return nil }
        return renderer.snapshot(show: show, screen: screen, frame: core.frames.latest(),
                                 flashTime: core.state.flashTime.load(),
                                 mapping: core.mapping(for: screen, in: show),
                                 pattern: core.pattern(for: screen, in: snap))
    }

    /// GPU milliseconds of the last `snapshot(screenID:)` command buffer (render + blit). Diagnostics / benchmarks.
    public func lastSnapshotGPUMilliseconds(screenID: UUID) -> Double {
        core.registry.renderer(screenID)?.lastSnapshotGPUms.load() ?? 0
    }

    /// Pass to `setPreviewScreen` / `snapshot(screenID:)` for the whole stage canvas.
    public nonisolated static let stagePreviewID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    // MARK: Internals

    private func outputClosedByUser(_ id: UUID) {
        closedByUser.insert(id)
        // Tear down after the close notification finishes.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.controllers[id]?.teardown()
            self.controllers[id] = nil
        }
        onEvent?(.outputWindowClosed(screenID: id))
    }

    private static func currentDisplaySignature() -> [String] {
        NSScreen.screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return "\(id):\(s.localizedName):\(NSStringFromRect(s.frame)):\(s.backingScaleFactor)"
        }
    }

    private func displaysChanged() {
        let sig = RenderEngine.currentDisplaySignature()
        guard sig != displaySignature else { return }
        displaySignature = sig
        if let s = show {
            let wanted = s.screens.filter { $0.enabled && !closedByUser.contains($0.id) }
            for (index, sc) in wanted.enumerated() {
                controllers[sc.id]?.update(sc, index: index, force: true)
            }
        }
        onEvent?(.displaysChanged)
    }

    /// The NSScreen an output (or one tile of its wall) belongs to, nil when not connected / not assigned.
    static func resolveScreen(_ config: ScreenConfig, tile: Int) -> NSScreen? {
        let displays = DisplayInfo.current()
        let d = config.wall.enabled ? config.wall.tileDisplay(tile, in: displays) : config.assignedDisplay(in: displays)
        return d.flatMap { DisplayInfo.screen(for: $0.id) }
    }
}

/// Live preview of the selected screen (letterboxed, pre-rotation).
@MainActor
final class PreviewView: NSView {
    private let host: MetalHostView
    private let loop: RenderLoop

    init(core: EngineCore) {
        host = MetalHostView(device: core.gpu.device, frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        host.metalLayer.contentsGravity = .resize
        host.autoresizingMask = [.width, .height]
        loop = RenderLoop(role: .preview, core: core, layers: [host.metalLayer], tiles: [0])
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        addSubview(host)
        host.frame = bounds
        loop.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        loop.stop()
    }

    override func layout() {
        super.layout()
        host.frame = bounds
        host.updateDrawableSize()
    }
}
