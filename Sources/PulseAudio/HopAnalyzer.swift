import Foundation
import PulseCore

/// Manual tempo / settings commands, sent from the main actor to the analysis thread.
enum AnalysisCommand: Sendable {
    case tap(Double)
    case double(Double)
    case halve(Double)
    case nudge(Double)
    case lock(Bool)
    case resync(Double)
    case bpmRange(Double, Double)
    case latencyMs(Double)
    case resetTempo
    case sections(holdTempo: Bool, sensitivity: Double)
    /// Selects / deselects an external tempo source.
    case externalEnabled(Bool)
    case external(TimingObservation)
}

/// The per-hop analysis pipeline: onset detection, FFT bands/spectrum, kick
/// envelope and the tempo tracker. Produces one `AudioFrame` per 512-sample hop.
///
/// Synchronization: not thread-safe. Owned by exactly one thread (the analysis
/// thread, or a test driving it offline).
public final class HopAnalyzer: @unchecked Sendable {
    public static let hopSize = 512

    public private(set) var sampleRate: Double
    public private(set) var tracker: TempoTracker
    /// External tempo source; while it drives, its clock is published instead of the tracker's.
    public private(set) var external = ExternalClock()
    private var onset: OnsetDetector
    private let spectral: SpectralAnalyzer
    private var sections = SectionDetector()
    /// Freeze DFT tempo/phase updates during breakdowns / build-ups.
    public private(set) var holdTempoInBreakdowns = true
    /// Tracker confidence during the most recent groove (non-quiet) section.
    private var grooveConfidence: Double = 0
    /// Minimum groove confidence for the breakdown tempo hold to engage.
    static let minHoldConfidence = 0.5

    private var kick: Float = 0
    private var kickPeak = 0.0
    private var lastLoudTime = -Double.infinity
    /// Last hop whose auto-gained level reached `Dynamics.loudLevel` (quiet-gap / silence detection).
    private var loudLevelTime = 0.0
    private var lastOnset: Float = 0
    public private(set) var lastFrame = AudioFrame()

    public init(sampleRate: Double = 48000, bpmRange: ClosedRange<Double> = 80...160) {
        self.sampleRate = sampleRate
        tracker = TempoTracker(bpmRange: bpmRange)
        onset = OnsetDetector(sampleRate: sampleRate)
        spectral = SpectralAnalyzer(sampleRate: sampleRate)
    }

    /// Changes the sample rate (redesigns filters, keeps tempo state).
    public func setSampleRate(_ sr: Double) {
        guard sr > 0, sr != sampleRate else { return }
        sampleRate = sr
        onset = OnsetDetector(sampleRate: sr)
        spectral.configure(sampleRate: sr)
    }

    /// Clears DSP state and the tempo model (new input source).
    public func resetSignalState() {
        onset.reset()
        spectral.reset()
        kick = 0
        kickPeak = 0
        lastOnset = 0
        tracker.reset()
        if external.state == .locked { tracker.setLocked(true) }
        sections.reset()
        loudLevelTime = 0
        lastFrame = AudioFrame()
    }

    func apply(_ command: AnalysisCommand) {
        switch command {
        case .tap(let t) where external.isDriving: external.tap(at: t - tracker.offset)
        case .tap(let t): tracker.tap(at: t)
        case .double(let t) where external.isDriving: external.scaleTempo(2, at: t - tracker.offset)
        case .double(let t): tracker.doubleTempo(at: t)
        case .halve(let t) where external.isDriving: external.scaleTempo(0.5, at: t - tracker.offset)
        case .halve(let t): tracker.halveTempo(at: t)
        case .nudge(let b) where external.isDriving: external.nudge(beats: b)
        case .nudge(let b): tracker.nudge(beats: b)
        case .lock(let l):
            tracker.setLocked(l)
            external.setLocked(l)
            external.resume(at: HostClock.now())
        case .resync(let t) where external.isDriving: external.resyncDownbeat(at: t - tracker.offset)
        case .resync(let t): tracker.resyncDownbeat(at: t)
        case .externalEnabled(let on):
            let was = external
            external.setEnabled(on)
            if was.isDriving, !external.isDriving { tracker.adopt(was.clock(), at: HostClock.now()) }
        case .external(let o):
            let current = activeClock(offset: 0)
            external.observe(o, current: current, frozen: tracker.isLocked)
        case .bpmRange(let lo, let hi): tracker.setBPMRange(min(lo, hi)...max(lo, hi))
        case .latencyMs(let ms): tracker.setLatency(ms: ms)
        case .resetTempo: tracker.reset(); sections.reset(); grooveConfidence = 0
        case .sections(let hold, let sens):
            holdTempoInBreakdowns = hold
            sections.sensitivity = sens
            if !hold { tracker.setHold(false) }
        }
    }

    // MARK: Active clock (external source or audio tracker)

    private func activeClock(offset: Double) -> BeatClock {
        var c = external.isDriving ? external.clock() : tracker.clock
        c.offset = offset
        return c
    }

    private var hasActiveTempo: Bool { external.isDriving || tracker.hasTempo }

    /// Runs the external clock's timers; hands over to audio analysis when its beats have stopped.
    private func updateExternal(now: Double) {
        guard external.state != .off else { return }
        let was = external
        external.update(now: now)
        if was.isDriving, !external.isDriving { tracker.adopt(was.clock(), at: now) }
    }

    private func fillTempo(_ f: inout AudioFrame) {
        f.clock = activeClock(offset: tracker.offset)
        f.locked = tracker.isLocked
        f.hasTempo = hasActiveTempo
        f.externalPlaying = external.state == .following
        switch external.state {
        case .following, .locked: f.confidence = 1
        case .holding: f.confidence = 0.5
        case .off, .searching: f.confidence = Float(tracker.confidence)
        }
    }

    // Public wrappers for tests / tools.
    public func tapTempo(at t: Double) { apply(.tap(t)) }
    public func setLatency(ms: Double) { apply(.latencyMs(ms)) }
    public func setSectionOptions(holdTempo: Bool, sensitivity: Double) {
        apply(.sections(holdTempo: holdTempo, sensitivity: sensitivity))
    }

    /// Processes one hop. `startTime` is the host time of the first sample.
    @discardableResult
    public func process(hop: UnsafeBufferPointer<Float>, startTime: Double) -> AudioFrame {
        let count = hop.count
        let dt = Double(count) / sampleRate
        let hopSeconds = dt

        let o = onset.process(hop)
        // Onset is timestamped with the host time of the hop's first sample.
        // (The low band's energy rise lags the kick attack by roughly half a hop
        // because of the 140 Hz low-pass and the hop integration, so the hop
        // start lands closest to the attack: measured bias ≈ +3…6 ms.)
        let onsetTime = startTime
        tracker.addOnset(o.onset, at: onsetTime)

        spectral.process(hop)
        updateExternal(now: startTime + dt)

        // Song sections (breakdown / build-up / drop) on the beat grid.
        var ms: Float = 0
        for v in hop { ms += v * v }
        let features = HopFeatures(time: startTime, duration: dt,
                                   lowEnergy: max(0, exp(o.logLow) - 1e-9),
                                   lowOnset: o.lowOnset,
                                   levelEnergy: Double(ms) / Double(max(count, 1)),
                                   midHighOnset: o.midHighOnset,
                                   centroidHz: spectral.centroidHz)
        sections.process(features, clock: activeClock(offset: tracker.offset), hasTempo: hasActiveTempo)
        if let n = sections.pendingDownbeat {
            sections.pendingDownbeat = nil
            // An external source knows the real downbeat; the detector only guesses it.
            if !external.isDriving { tracker.setDownbeat(beatIndex: n) }
        }
        if sections.dropFired {
            sections.dropFired = false
            if holdTempoInBreakdowns { tracker.forgetOnsets() }
        }
        // Only freeze a tempo we trust: the hold engages if the tracker was confident
        // during the groove before the breakdown (avoids freezing a 5:4 / octave flip).
        let wantHold = holdTempoInBreakdowns && sections.isQuietSection
        if !sections.isQuietSection { grooveConfidence = tracker.confidence }
        if wantHold {
            if !tracker.isHeld && grooveConfidence >= Self.minHoldConfidence { tracker.setHold(true) }
        } else {
            tracker.setHold(false)
        }

        // Kick envelope: gated low-band flux against a slowly decaying max.
        kickPeak = max(o.lowOnset, kickPeak * exp(-hopSeconds / 4.0), 0.3)
        if o.lowOnset > 0.15 * kickPeak {
            kick = max(kick, Float(min(1, o.lowOnset / (0.6 * kickPeak))))
        }
        let out = frame(endTime: startTime + dt, onset: Float(o.onset), hop: hop)
        kick *= Float(exp(-hopSeconds / 0.09))
        return out
    }

    private func frame(endTime: Double, onset o: Float, hop: UnsafeBufferPointer<Float>) -> AudioFrame {
        var peak: Float = 0
        var ms: Float = 0
        for v in hop { peak = max(peak, abs(v)); ms += v * v }
        let rms = (ms / Float(max(hop.count, 1))).squareRoot()
        if rms > 3e-4 { lastLoudTime = endTime }
        lastOnset = o

        var f = AudioFrame()
        f.time = endTime
        fillTempo(&f)
        f.hasSignal = endTime - lastLoudTime < 0.5
        f.beat = f.clock.beat(at: endTime)
        f.bar = f.clock.bar(at: endTime)
        f.bass = spectral.bass
        f.mid = spectral.mid
        f.high = spectral.high
        f.level = spectral.level
        if spectral.level >= Dynamics.loudLevel { loudLevelTime = endTime }
        f.loudTime = loudLevelTime
        f.kick = kick
        f.onset = o
        f.spectrum = spectral.spectrum
        fillSections(&f)
        lastFrame = f
        return f
    }

    private func fillSections(_ f: inout AudioFrame) {
        let has = hasActiveTempo
        f.section = has ? sections.section : .normal
        f.sectionStart = sections.sectionStart
        f.buildup = has && sections.section == .buildup ? Float(sections.buildup) : 0
        f.lastDropTime = sections.lastDropTime
        f.energy = Float(sections.energy)
    }

    /// Frame to publish while no audio arrives: envelopes decay, tempo model kept.
    func idleFrame(decay factor: Float, now: Double = HostClock.now()) -> AudioFrame {
        updateExternal(now: now)
        spectral.decay(factor)
        kick *= factor
        var f = lastFrame
        fillTempo(&f)
        f.hasSignal = false
        f.bass = spectral.bass
        f.mid = spectral.mid
        f.high = spectral.high
        f.level = spectral.level
        f.kick = kick
        f.onset = 0
        f.spectrum = spectral.spectrum
        lastFrame = f
        return f
    }

    /// Re-publishes the latest frame with the current tempo model (after a command).
    func refreshedFrame() -> AudioFrame {
        var f = lastFrame
        fillTempo(&f)
        f.beat = f.clock.beat(at: f.time)
        f.bar = f.clock.bar(at: f.time)
        lastFrame = f
        return f
    }
}
