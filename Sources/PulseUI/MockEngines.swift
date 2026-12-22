import Foundation
import AppKit
import PulseCore

/// Stand-in audio engine: a fake, steady 126 BPM clock with synthetic band
/// levels and spectrum, so the UI can be exercised without capture.
@MainActor
public final class MockAudioEngine: AudioEngineProtocol {
    public nonisolated let frames = AudioFrameBus()
    public private(set) var status = AudioStatus(state: .stopped, sourceName: "Mock")
    public private(set) var lastSettings = AudioSettings()
    /// Text/permission banner to show while running (for UI testing).
    public var simulatedMessage: String?
    public var simulatedPane: PrivacyPane?
    /// Fake song section / build-up progress / drop time for UI testing.
    public var simulatedSection: SongSection = .normal
    public var simulatedBuildup: Float = 0
    public var simulatedDropTime: Double = 0

    /// Tempo-source state to show (for UI testing).
    public var tempoSourceStatus = TempoSourceStatus()
    public private(set) var sessionTempos: [Double] = []
    public func setSessionTempo(_ bpm: Double) { sessionTempos.append(bpm) }

    private var clock = BeatClock(bpm: 126, t0: HostClock.now())
    private var locked = false
    private var timer: Timer?
    private var taps: [Double] = []
    public private(set) var log: [String] = []

    public init() {
        publish()
    }

    public func start(_ settings: AudioSettings) {
        lastSettings = settings
        log.append("start")
        if settings.source == .testBeat { clock.bpm = settings.testBPM }
        clock.offset = settings.latencyMs / 1000
        status = AudioStatus(state: .running, sourceName: "Mock · \(settings.source.displayName)", sampleRate: 48_000,
                             message: simulatedMessage, permissionPane: simulatedPane)
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publish() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        log.append("stop")
        timer?.invalidate(); timer = nil
        status = AudioStatus(state: .stopped, sourceName: "Mock")
        publish()
    }

    public func updateSettings(_ settings: AudioSettings) {
        log.append("update")
        if settings.source == .testBeat { clock.bpm = settings.testBPM }
        clock.offset = settings.latencyMs / 1000
        lastSettings = settings
    }

    public func availableInputDevices() -> [AudioDeviceInfo] {
        [AudioDeviceInfo(id: "mock-builtin", name: "MacBook Pro Microphone", inputChannels: 1),
         AudioDeviceInfo(id: "mock-usb", name: "DJM-A9 USB Audio", inputChannels: 8)]
    }

    public func tapTempo() {
        log.append("tap")
        let now = HostClock.now()
        taps = taps.filter { now - $0 < 3 } + [now]
        if taps.count >= 2 {
            let iv = zip(taps.dropFirst(), taps).map { $0 - $1 }.sorted()
            clock.bpm = 60 / iv[iv.count / 2]
        }
        clock.t0 = now - clock.offset
        clock.barOffset = 0
        publish()
    }

    public func doubleTempo() { log.append("x2"); rebase(bpm: clock.bpm * 2) }
    public func halveTempo() { log.append("/2"); rebase(bpm: clock.bpm / 2) }

    public func nudge(beats: Double) {
        log.append("nudge \(beats)")
        clock.t0 += beats * clock.period
        publish()
    }

    public func setLocked(_ locked: Bool) { log.append("lock \(locked)"); self.locked = locked; publish() }

    public func resyncDownbeat() {
        log.append("resync")
        let now = HostClock.now()
        clock.barOffset = Int(clock.beat(at: now).rounded())
        publish()
    }

    /// Keeps the beat phase continuous when the tempo changes.
    private func rebase(bpm: Double) {
        let now = HostClock.now()
        let b = clock.beat(at: now)
        clock.bpm = min(max(bpm, 40), 300)
        clock.t0 = now - clock.offset - b * clock.period
        publish()
    }

    private func publish() {
        let now = HostClock.now()
        var f = AudioFrame()
        f.time = now
        f.clock = clock
        f.locked = locked
        let running = timer != nil
        f.hasSignal = running
        f.hasTempo = true
        f.confidence = running ? 0.86 : 0
        f.beat = clock.beat(at: now)
        f.bar = clock.bar(at: now)
        let ph = Float(clock.beatPhase(at: now))
        let kick = running ? Float(exp(-Double(ph) * 7)) : 0
        f.kick = kick
        f.bass = running ? 0.35 + 0.6 * kick : 0
        f.mid = running ? 0.45 + 0.15 * Float(sin(now * 3.1)) : 0
        f.high = running ? 0.3 + 0.2 * Float(sin(now * 7.3 + 1)) : 0
        f.level = running ? 0.6 + 0.3 * kick : 0
        f.loudTime = running ? now : 0
        f.onset = kick * 2
        var spec = SIMD64<Float>.zero
        if running {
            for i in 0..<64 {
                let x = Float(i) / 63
                let base = 0.75 * exp(-x * 2.2) + 0.12
                let wobble = 0.12 * Float(sin(now * (2 + Double(i) * 0.37) + Double(i)))
                let punch = i < 10 ? kick * 0.35 * (1 - x * 5) : 0
                spec[i] = min(1, max(0, base + wobble + punch))
            }
        }
        f.spectrum = spec
        f.section = simulatedSection
        f.buildup = simulatedBuildup
        f.lastDropTime = simulatedDropTime
        f.energy = f.level
        if running, lastSettings.source == .microphone {
            f.inputPeakDb = -24 + 14 * kick
            f.inputGainDb = lastSettings.micAutoGain ? 12 : Float(lastSettings.micGainDb)
        }
        frames.publish(f)
    }
}

/// Stand-in render engine: records applied shows, preview is a plain coloured view.
@MainActor
public final class MockRenderEngine: RenderEngineProtocol {
    public private(set) var lastShow: Show?
    public private(set) var applyCount = 0
    public private(set) var flashCount = 0
    public private(set) var previewScreenID: UUID?
    public private(set) var makePreviewViewCount = 0
    public var stats = RenderStats(fps: [:], gpuMilliseconds: 2.1, droppedFrames: 0)
    public var onEvent: (@MainActor (RenderEvent) -> Void)?

    public init() {}

    public func apply(show: Show) {
        lastShow = show
        applyCount += 1
        var fps: [UUID: Double] = [:]
        for s in show.screens where s.enabled { fps[s.id] = 60 }
        stats.fps = fps
    }

    public func flash() { flashCount += 1 }

    public func makePreviewView() -> NSView {
        makePreviewViewCount += 1
        let v = MockPreviewView()
        return v
    }

    public func setPreviewScreen(_ id: UUID?) { previewScreenID = id }

    public private(set) var testPattern = TestPatternState()
    public func setTestPattern(_ state: TestPatternState) { testPattern = state }

    public private(set) var alignment: MappingAlignment?
    public func setMappingAlignment(_ state: MappingAlignment?) { alignment = state }

    public func snapshot(screenID: UUID) -> CGImage? { nil }

    /// Simulates an event coming from an output window.
    public func simulate(_ event: RenderEvent) { onEvent?(event) }
}

/// A gradient placeholder that looks like "content" in screenshots.
final class MockPreviewView: NSView {
    /// A picture to show in place of the gradient.
    static var picture: CGImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let g = CAGradientLayer()
        g.colors = [NSColor(calibratedRed: 0.55, green: 0.05, blue: 0.75, alpha: 1).cgColor,
                    NSColor(calibratedRed: 0.05, green: 0.55, blue: 0.85, alpha: 1).cgColor,
                    NSColor(calibratedRed: 0.02, green: 0.02, blue: 0.08, alpha: 1).cgColor]
        g.startPoint = CGPoint(x: 0, y: 1)
        g.endPoint = CGPoint(x: 1, y: 0)
        layer = g
        if let picture = Self.picture {
            g.colors = nil
            g.contents = picture
            g.contentsGravity = .resizeAspectFill
            g.masksToBounds = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
