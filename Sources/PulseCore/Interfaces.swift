import Foundation
import AppKit
import CoreGraphics

// MARK: - Audio engine contract (implemented by PulseAudio.AudioEngine)

/// Control surface of the audio engine. All control methods are called on the
/// main actor; the engine does capture + analysis on its own threads and
/// publishes `AudioFrame`s to `frames` lock-free.
@MainActor
public protocol AudioEngineProtocol: AnyObject {
    /// Lock-free mailbox of the latest analysed frame. Safe from any thread.
    nonisolated var frames: AudioFrameBus { get }

    /// Current state (poll it; the UI refreshes ~30×/s).
    var status: AudioStatus { get }

    /// Starts (or restarts) capture with the given settings.
    func start(_ settings: AudioSettings)
    func stop()
    /// Applies live-changeable settings (BPM range, latency, test BPM) without
    /// restarting capture. If `source`/`tapTarget`/device/file changed while
    /// running, the engine restarts the capture.
    func updateSettings(_ settings: AudioSettings)

    /// CoreAudio input devices (for the "Input device" source).
    func availableInputDevices() -> [AudioDeviceInfo]

    /// State of the tempo source chosen in `AudioSettings.tempoSource` (poll it).
    var tempoSourceStatus: TempoSourceStatus { get }
    /// Changes the tempo of the Ableton Link session, for every app in it. Only on the user's request.
    func setSessionTempo(_ bpm: Double)
    /// The app is about to quit: leave the network properly.
    func shutdown()

    // Manual tempo controls
    /// Tap tempo: median of recent taps (within 3 s); each tap also sets the downbeat.
    func tapTempo()
    func doubleTempo()
    func halveTempo()
    /// Shifts the beat phase by `beats` (e.g. ±0.02 per nudge click).
    func nudge(beats: Double)
    func setLocked(_ locked: Bool)
    /// Makes the beat nearest to "now" the downbeat ("1").
    func resyncDownbeat()
}

extension AudioEngineProtocol {
    public var tempoSourceStatus: TempoSourceStatus { TempoSourceStatus() }
    public func setSessionTempo(_ bpm: Double) {}
    public func shutdown() {}
}

// MARK: - Render engine contract (implemented by PulseRender.RenderEngine)

public enum RenderEvent: Sendable, Equatable {
    /// User pressed Esc on a fullscreen output; the UI should set `fullscreen = false`.
    case fullscreenExited(screenID: UUID)
    /// User closed an output window; the UI should set `enabled = false`.
    case outputWindowClosed(screenID: UUID)
    /// Displays were plugged / unplugged (UI should refresh `DisplayInfo.current()`).
    case displaysChanged
    /// User asked an output window to toggle fullscreen (green window button,
    /// ⌃⌘F, or double-click on the output). The UI should flip `fullscreen`.
    case fullscreenToggleRequested(screenID: UUID)
}

public struct RenderStats: Sendable, Equatable {
    /// Frames per second measured per screen id.
    public var fps: [UUID: Double]
    /// Average GPU time per frame in ms (all screens).
    public var gpuMilliseconds: Double
    public var droppedFrames: Int

    public init(fps: [UUID: Double] = [:], gpuMilliseconds: Double = 0, droppedFrames: Int = 0) {
        self.fps = fps
        self.gpuMilliseconds = gpuMilliseconds
        self.droppedFrames = droppedFrames
    }
}

/// Control surface of the Metal visual engine. Called on the main actor.
/// The engine renders on its own threads, reading the latest `Show` snapshot
/// (pushed via `apply(show:)`) and the latest `AudioFrame` (from the bus it
/// was created with).
@MainActor
public protocol RenderEngineProtocol: AnyObject {
    /// Pushes the full show state. Called whenever anything changes (cheap).
    /// The engine diffs it: opens/closes/moves output windows, (re)creates
    /// decoders for triggered clips, restarts clips whose `triggerSerial` changed.
    func apply(show: Show)

    /// Momentary full-white flash (still subject to the strobe limiter).
    func flash()

    /// A live Metal view that shows the content of the screen chosen with
    /// `setPreviewScreen` (wall screens show the full canvas). Create once.
    func makePreviewView() -> NSView
    func setPreviewScreen(_ id: UUID?)

    /// Outputs that show the identification test pattern instead of the show (blackout still wins).
    func setTestPattern(_ state: TestPatternState)

    /// Alignment aids for projection mapping, nil = none (blackout still wins).
    func setMappingAlignment(_ state: MappingAlignment?)

    var stats: RenderStats { get }

    /// Events from output windows (Esc, close, display changes). Delivered on the main actor.
    var onEvent: (@MainActor (RenderEvent) -> Void)? { get set }

    /// Last rendered content frame of a screen (pre-rotation; whole canvas for
    /// walls), for diagnostics/tests. nil if not rendered yet.
    func snapshot(screenID: UUID) -> CGImage?
}

extension RenderEngineProtocol {
    public func setMappingAlignment(_ state: MappingAlignment?) {}
}

// MARK: - Displays

public struct DisplayInfo: Sendable, Identifiable, Hashable {
    /// CGDirectDisplayID.
    public var id: UInt32
    public var name: String
    /// Frame in global screen coordinates (points).
    public var frame: CGRect
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var isMain: Bool
    /// Stays with the physical monitor across reboots and re-plugging (unlike `id`).
    public var uuid: String?
    /// Picture area in mm as the display reports it, in its current orientation. nil = not reported or not credible.
    public var panelSize: PhysicalSize?

    public init(id: UInt32, name: String, frame: CGRect, pixelWidth: Int, pixelHeight: Int, isMain: Bool, uuid: String? = nil,
                panelSize: PhysicalSize? = nil) {
        self.id = id
        self.name = name
        self.frame = frame
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isMain = isMain
        self.uuid = uuid
        self.panelSize = panelSize
    }

    @MainActor
    public static func current() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = num.uint32Value
            let scale = screen.backingScaleFactor
            let mm = CGDisplayScreenSize(id)
            return DisplayInfo(
                id: id,
                name: screen.localizedName,
                frame: screen.frame,
                pixelWidth: Int(screen.frame.width * scale),
                pixelHeight: Int(screen.frame.height * scale),
                isMain: CGMainDisplayID() == id,
                uuid: CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String },
                panelSize: PhysicalSize.plausible(widthMM: mm.width, heightMM: mm.height, pixelWidth: Int(screen.frame.width * scale),
                                                  pixelHeight: Int(screen.frame.height * scale))
            )
        }
    }

    /// The NSScreen for a display id (main actor).
    @MainActor
    public static func screen(for id: UInt32) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}

// MARK: - Privacy panes

public enum PrivacyPane: String, Sendable, Equatable {
    case microphone
    case screenCapture
    /// "System Audio Recording Only" lives inside the Screen & System Audio Recording pane.
    case audioCapture
    /// macOS 15 and later.
    case localNetwork

    public var url: URL {
        switch self {
        case .microphone:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        case .screenCapture, .audioCapture:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .localNetwork:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
        }
    }

    public var title: String {
        switch self {
        case .microphone: "Microphone"
        case .screenCapture: "Screen & System Audio Recording"
        case .audioCapture: "Screen & System Audio Recording → System Audio Recording Only"
        case .localNetwork: "Local Network"
        }
    }

    @MainActor public func open() { NSWorkspace.shared.open(url) }
}

// MARK: - Deterministic playback helpers (shared by renderer and UI)

public enum Playback {
    /// Stable 64-bit hash for seeded randomness (SplitMix64).
    @inline(__always)
    public static func hash(_ values: Int...) -> UInt64 {
        var x: UInt64 = 0x9E37_79B9_7F4A_7C15
        for v in values {
            x ^= UInt64(bitPattern: Int64(v)) &+ 0x9E37_79B9_7F4A_7C15 &+ (x << 6) &+ (x >> 2)
            var z = x &+ 0x9E37_79B9_7F4A_7C15
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            x = z ^ (z >> 31)
        }
        return x
    }

    /// Uniform double in [0, 1) from a seeded hash.
    @inline(__always)
    public static func random01(_ values: Int...) -> Double {
        var x: UInt64 = 0x9E37_79B9_7F4A_7C15
        for v in values { x = hash(Int(truncatingIfNeeded: x), v) }
        return Double(x >> 11) / Double(1 << 53)
    }

    /// The column a layer is effectively playing at bar position `bar`, taking
    /// auto-advance into account. Deterministic, so every screen and the UI agree.
    ///
    /// - Only the eight columns of the bank the clip was triggered from take part.
    /// - Advances happen on bar lines: step = floor((floor(bar) − floor(triggerBar)) / N).
    /// - `.next` walks forward through non-empty cells; `.random` picks a seeded
    ///   random non-empty cell per step (avoiding an immediate repeat).
    public static func effectiveColumn(layer: Layer, layerIndex: Int, bar: Double) -> Int? {
        guard let start = layer.activeColumn, layer.cells.indices.contains(start), layer.cells[start] != nil else {
            return nil
        }
        let n = layer.autoAdvanceBars
        guard n > 0 else { return start }
        let filled = Bank.columns(Bank.index(ofColumn: start)).clamped(to: layer.cells.indices).filter { layer.cells[$0] != nil }
        guard filled.count > 1 else { return start }
        let elapsedBars = Int(bar.rounded(.down)) - Int(layer.triggerBar.rounded(.down))
        let step = max(0, elapsedBars / n)
        if step == 0 { return start }
        switch layer.advanceMode {
        case .next:
            let startIdx = filled.firstIndex(of: start) ?? 0
            return filled[(startIdx + step) % filled.count]
        case .random:
            func pick(_ s: Int) -> Int {
                Int(hash(layerIndex, layer.triggerSerial, s) % UInt64(filled.count))
            }
            var idx = pick(step)
            let prev = step == 1 ? (filled.firstIndex(of: start) ?? 0) : pick(step - 1)
            if idx == prev { idx = (idx + 1) % filled.count }
            return filled[idx]
        }
    }

    /// The same layer re-anchored at the clip it is on now, so it plays on seamlessly (same clip,
    /// same advance bar lines) after its index, which seeds random advance, changes.
    public static func rebased(layer: Layer, layerIndex: Int, bar: Double) -> Layer {
        guard layer.autoAdvanceBars > 0, let now = effectiveColumn(layer: layer, layerIndex: layerIndex, bar: bar) else { return layer }
        var l = layer
        let n = l.autoAdvanceBars
        let steps = max(0, (Int(bar.rounded(.down)) - Int(l.triggerBar.rounded(.down))) / n)
        l.activeColumn = now
        l.triggerBar += Double(steps * n)
        return l
    }

    /// Opacity multiplier (0...1) from a layer's audio modulation at host time `t`.
    /// `amount` blends between 1 (no modulation) and the modulator.
    public static func modulation(_ source: ModSource, amount: Float, frame: AudioFrame, at t: Double) -> Float {
        let m: Float
        switch source {
        case .none: return 1
        case .bass: m = frame.bass
        case .mid: m = frame.mid
        case .high: m = frame.high
        case .kick: m = frame.kick
        case .beatPulse:
            let ph = frame.clock.beatPhase(at: t)
            m = Float(exp(-ph * 5.0))
        case .altBeatGate:
            m = frame.clock.beatCount(at: t) % 2 == 0 ? 1 : 0
        case .altBarGate:
            m = Int(frame.clock.bar(at: t).rounded(.down)) % 2 == 0 ? 1 : 0
        }
        let a = max(0, min(1, amount))
        return (1 - a) + a * max(0, min(1, m))
    }

    /// The strobe limiter: largest power-of-two-reduced flash rate (flashes per
    /// beat) that stays ≤ `maxPerSecond` at `bpm`. Returns `requested` when the
    /// limiter is disabled. Returns 0 if even 1 flash per 16 beats is too much.
    public static func limitedFlashesPerBeat(requested: Double, bpm: Double, safety: SafetySettings) -> Double {
        guard requested > 0 else { return 0 }
        guard safety.strobeLimiterEnabled else { return requested }
        let beatsPerSecond = max(bpm, 1) / 60
        var rate = requested
        while rate * beatsPerSecond > Double(safety.maxFlashesPerSecond) + 1e-6 {
            rate /= 2
            if rate < 1.0 / 16.0 { return 0 }
        }
        return rate
    }
}
