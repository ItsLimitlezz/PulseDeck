import Foundation
import PulseCore

/// Per-hop inputs of the song-section detector (all energies are mean squares).
struct HopFeatures: Sendable {
    /// Audio-domain host time of the hop's first sample.
    var time: Double
    /// Hop duration in seconds.
    var duration: Double
    /// Low band (2× LP 140 Hz) mean square: kick + bass.
    var lowEnergy: Double
    /// Gated low-band flux (kick transients).
    var lowOnset: Double
    /// Full-band mean square.
    var levelEnergy: Double
    /// Gated mid + high onset flux (snares, claps, rolls).
    var midHighOnset: Double
    /// Spectral centroid in Hz.
    var centroidHz: Double
}

/// Breakdown / build-up / drop detector.
///
/// Features are aggregated per beat on the tempo tracker's beat grid and
/// compared with short (≈1 bar) and long (slowly decaying max, half-life
/// 24 bars) references:
/// - **breakdown**: ≥ 5 consecutive non-silent beats whose low-band RMS is
///   < ~38 % of the long-term reference (a 1-bar kick fill does not count).
///   Back to normal if the kick returns for a bar without a drop signature.
/// - **buildup** (only from a breakdown): a "tension" value
///   (onset density + spectral centroid + level) rising ≥ θ above its
///   breakdown minimum with a positive 2-bar trend for a bar. Progress
///   = rise / full-rise, monotonic (running max), rising ≤ 1/8 per beat.
/// - **drop** (from a build-up, or a breakdown ≥ 1 bar old; checked every hop): the low band
///   slams back — 3-hop RMS > ~70 % of the long-term reference and > 3× the
///   previous bar. `lastDropTime` is the onset snapped to the bar line if
///   within ¼ beat, else to the nearest beat. Lasts 4 bars, then normal.
/// - Near-silent beats (< −24 dB vs the reference) never change the state,
///   so the gap before a drop keeps `.buildup`; ≥ 2 bars of silence → normal.
///
/// Synchronization: not thread-safe; owned by `HopAnalyzer` (analysis thread).
/// No allocation per hop (fixed-size history rings).
struct SectionDetector: Sendable {
    /// 0 (only obvious sections) … 1 (twitchy).
    var sensitivity: Double = 0.5

    private(set) var section: SongSection = .normal
    /// Heard-domain host time when the section started.
    private(set) var sectionStart: Double = 0
    private(set) var buildup: Double = 0
    private(set) var lastDropTime: Double = 0
    private(set) var energy: Double = 0
    /// Beat index (of the clock at the time) that a drop made the downbeat; consumed by `HopAnalyzer`.
    var pendingDownbeat: Int?
    /// Set when a drop fires; consumed by `HopAnalyzer` (clears the tracker's onset history).
    var dropFired = false

    // Long-term references (RMS) and slow level.
    private var lowRef = 0.0
    /// Slowly decaying max of the per-beat peak low-band flux (kick transient strength).
    private var lowOnsetRef = 0.0
    private var levelRef = 0.0
    private var levelSlow = 0.0
    /// Slowly decaying max of the slow level (energy normalisation), per hop.
    private var energyRef = 0.0

    // Current beat accumulators.
    private var curBeat: Int?
    private var accLow = 0.0, accLevel = 0.0, accCentroidLog = 0.0, accCentroidN = 0.0
    private var accOnsets = 0, accN = 0
    private var accLowOnsetMax = 0.0
    private var prevMidHigh = 0.0

    // Per-beat history (rings of `historySize`).
    private static let historySize = 64
    private var lowHist = [Double](repeating: 0, count: SectionDetector.historySize)
    private var levelHist = [Double](repeating: 0, count: SectionDetector.historySize)
    private var tensionHist = [Double](repeating: 0, count: SectionDetector.historySize)
    private var histCount = 0
    private var tensionCount = 0

    // State machine counters (beats).
    private var sectionBeats = 0
    private var kicklessBeats = 0
    private var kickBeats = 0
    private var silentBeats = 0
    private var risingBeats = 0
    private var fallingBeats = 0
    private var tensionMin = 0.0
    /// Finalized beats to ignore for kick counting (the beat a drop landed in).
    private var skipKickBeats = 0
    /// RMS of the low band over the last 4 completed beats.
    private var prevBarLow = 0.0

    // Hop-level drop detection.
    private var hopLows = SIMD4<Double>(repeating: 0)
    private var hopLowIndex = 0
    private var lowQuiet = true
    private var riseStart = -Double.infinity
    private var kickHitTime = -Double.infinity

    init() {}

    // MARK: Thresholds (scaled by sensitivity)

    private var s: Double { min(1, max(0, sensitivity)) }
    private var kicklessThreshold: Double { 0.30 + 0.16 * s }        // 0.38 at 0.5
    private var kicklessBeatsNeeded: Int { Int((6 - 2 * s).rounded()) } // 5 at 0.5
    private var dropThreshold: Double { 0.80 - 0.2 * s }              // 0.70 at 0.5
    private var dropJump: Double { 3.5 - 1.0 * s }                    // 3× at 0.5
    private var riseThreshold: Double { 0.65 - 0.3 * s }              // 0.5 at 0.5
    private var fullRise: Double { 1.8 - 0.4 * s }                    // 1.6 at 0.5
    private static let maxProgressStep = 0.125
    private static let silentRatio = 0.06                             // −24 dB
    private static let refDecayPerBeat = pow(0.5, 1.0 / 96.0)         // half-life 24 bars

    var isQuietSection: Bool { section == .breakdown || section == .buildup }

    mutating func reset() {
        let sens = sensitivity
        self = SectionDetector()
        sensitivity = sens
    }

    // MARK: Per hop

    /// Feeds one hop. `clock` is the current tempo model; `hasTempo` gates the detection.
    mutating func process(_ f: HopFeatures, clock: BeatClock, hasTempo: Bool) {
        // Energy (long-term normalised loudness) — always.
        let a = 1 - exp(-f.duration / 1.5)
        levelSlow += a * (f.levelEnergy - levelSlow)
        let slow = levelSlow.squareRoot()
        energyRef = max(slow, energyRef * pow(0.5, f.duration / 45), 1e-4)
        energy = min(1, slow / energyRef)

        // Mid/high onset counting (threshold crossings).
        let onsetThreshold = 0.3
        if f.midHighOnset > onsetThreshold && prevMidHigh <= onsetThreshold { accOnsets += 1 }
        prevMidHigh = f.midHighOnset

        guard hasTempo else {
            if section != .normal || curBeat != nil {
                let (ls, er, e) = (levelSlow, energyRef, energy)
                reset()
                (levelSlow, energyRef, energy) = (ls, er, e)
            }
            return
        }

        // Beat bookkeeping on the audio-domain beat grid.
        let beatIndex = Int(clock.beat(at: f.time + clock.offset).rounded(.down))
        if curBeat != nil, curBeat != beatIndex {
            finalizeBeat(clock: clock, atAudioTime: f.time)
        }
        curBeat = beatIndex
        accLow += f.lowEnergy
        accLevel += f.levelEnergy
        if f.levelEnergy > 1e-10 {
            accCentroidLog += log2(max(50, f.centroidHz))
            accCentroidN += 1
        }
        accN += 1
        accLowOnsetMax = max(accLowOnsetMax, f.lowOnset)

        // Hop-level drop detection.
        let hopLow = max(0, f.lowEnergy).squareRoot()
        hopLows[hopLowIndex & 3] = hopLow
        hopLowIndex &+= 1
        if hopLow < 0.3 * lowRef {
            lowQuiet = true
        } else if lowQuiet {
            lowQuiet = false
            riseStart = f.time
        }
        if lowOnsetRef > 0, f.lowOnset >= 0.5 * lowOnsetRef { kickHitTime = f.time }
        let recentRise = f.time - riseStart < 0.15
        let recentKick = f.time - kickHitTime < 0.15
        if isQuietSection, lowRef > 1e-5, recentRise || recentKick {
            let h = hopLows
            let last3 = ((h[(hopLowIndex - 1) & 3] * h[(hopLowIndex - 1) & 3]
                        + h[(hopLowIndex - 2) & 3] * h[(hopLowIndex - 2) & 3]
                        + h[(hopLowIndex - 3) & 3] * h[(hopLowIndex - 3) & 3]) / 3).squareRoot()
            // The low band slams back: full level, and either a big jump vs the previous
            // bar or a full-strength kick transient (when bass/pads kept the low band busy).
            let jumped = recentRise && last3 > dropJump * max(prevBarLow, 1e-6)
            if last3 > dropThreshold * lowRef, jumped || recentKick {
                // A kick-out shorter than ~2 bars (detected breakdown < 1 bar old) is a fill, not a drop.
                if section == .breakdown, sectionBeats < 4 {
                    enter(.normal, at: f.time + clock.offset)
                    kicklessBeats = 0
                    skipKickBeats = 1
                    riseStart = -.infinity
                    kickHitTime = -.infinity
                    return
                }
                triggerDrop(onsetAudioTime: recentKick ? max(kickHitTime, recentRise ? riseStart : -.infinity) : riseStart,
                            clock: clock)
            }
        }
    }

    private mutating func triggerDrop(onsetAudioTime ta: Double, clock: BeatClock) {
        let b = clock.beat(at: ta + clock.offset)
        let barBeat = Double(clock.barOffset) + 4 * ((b - Double(clock.barOffset)) / 4).rounded()
        let n = abs(b - barBeat) <= 0.25 ? barBeat : b.rounded()
        lastDropTime = clock.time(ofBeat: n)
        if Int(n) != Int(barBeat) { pendingDownbeat = Int(n) }
        enter(.drop, at: lastDropTime)
        buildup = 0
        kicklessBeats = 0
        kickBeats = 0
        skipKickBeats = 1
        dropFired = true
        riseStart = -Double.infinity
        kickHitTime = -Double.infinity
    }

    private mutating func enter(_ s: SongSection, at heardTime: Double) {
        section = s
        sectionStart = heardTime
        sectionBeats = 0
        risingBeats = 0
        fallingBeats = 0
        if s != .buildup { buildup = 0 }
    }

    // MARK: Per beat

    private static func push(_ value: Double, into hist: inout [Double], count: Int) {
        hist[count % Self.historySize] = value
    }

    private func hist(_ h: [Double], _ count: Int, back k: Int) -> Double {
        h[(count - 1 - k + Self.historySize * 4) % Self.historySize]
    }

    private mutating func finalizeBeat(clock: BeatClock, atAudioTime ta: Double) {
        defer {
            accLow = 0; accLevel = 0; accCentroidLog = 0; accCentroidN = 0; accOnsets = 0; accN = 0
            accLowOnsetMax = 0
        }
        guard accN > 0 else { return }
        let n = Double(accN)
        let lowR = (accLow / n).squareRoot()
        let levR = (accLevel / n).squareRoot()
        let centroid = accCentroidN > 0 ? exp2(accCentroidLog / accCentroidN) : 1000
        let density = Double(accOnsets)

        Self.push(lowR, into: &lowHist, count: histCount)
        Self.push(levR, into: &levelHist, count: histCount)
        histCount += 1
        let m = min(4, histCount)
        var lowE = 0.0, levE = 0.0
        for k in 0..<m {
            let l = hist(lowHist, histCount, back: k), v = hist(levelHist, histCount, back: k)
            lowE += l * l; levE += v * v
        }
        let barLow = (lowE / Double(m)).squareRoot()
        let barLevel = (levE / Double(m)).squareRoot()
        prevBarLow = barLow
        lowRef = max(barLow, lowRef * Self.refDecayPerBeat, 1e-5)
        levelRef = max(barLevel, levelRef * Self.refDecayPerBeat, 1e-5)
        let beatKickFlux = accLowOnsetMax
        // Growth capped at 1.5×/beat: the flux after a silent gap is inflated and
        // must not make ordinary kicks look weak afterwards.
        let fluxSample = lowOnsetRef > 0 ? min(beatKickFlux, 1.5 * lowOnsetRef) : beatKickFlux
        lowOnsetRef = max(fluxSample, lowOnsetRef * Self.refDecayPerBeat)
        sectionBeats += 1
        let heardNow = ta + clock.offset

        if section == .drop, clock.beat(at: heardNow) - clock.beat(at: lastDropTime) >= 15.5 {
            enter(.normal, at: clock.time(ofBeat: clock.beat(at: lastDropTime) + 16))
        }

        // Near-silence never changes the state (gap before a drop); long silence → normal.
        if levR < Self.silentRatio * levelRef {
            silentBeats += 1
            if silentBeats >= 8, section != .normal { enter(.normal, at: heardNow) }
            return
        }
        silentBeats = 0

        // A beat has a kick when the low band is loud AND has a kick-like transient
        // (sustained bass / pads in a breakdown don't count as a kick).
        let kickless = lowR < kicklessThreshold * lowRef || beatKickFlux < 0.3 * lowOnsetRef
        if skipKickBeats > 0 {
            skipKickBeats -= 1
        } else if kickless {
            kicklessBeats += 1; kickBeats = 0
        } else {
            kickBeats += 1; kicklessBeats = 0
        }

        // Tension: onset density + brightness + loudness (all in "octaves").
        let tension = 0.5 * log2(1 + density)
                    + 0.5 * log2(max(50, centroid) / 1000)
                    + 0.5 * log2(max(levR / levelRef, 1e-3))
        Self.push(tension, into: &tensionHist, count: tensionCount)
        tensionCount += 1
        let smoothed = tensionCount >= 2
            ? 0.5 * (hist(tensionHist, tensionCount, back: 0) + hist(tensionHist, tensionCount, back: 1))
            : tension

        switch section {
        case .normal, .drop:
            if kicklessBeats >= kicklessBeatsNeeded, section == .normal || sectionBeats >= 4 {
                // The breakdown started `kicklessBeats` ago; its tension baseline starts now
                // (earlier beats may still contain groove elements).
                enter(.breakdown, at: heardNow - Double(kicklessBeats) * clock.period)
                tensionMin = smoothed
            }

        case .breakdown:
            tensionMin = min(tensionMin, smoothed)
            if kickBeats >= 4 {
                enter(.normal, at: heardNow)   // kick came back without a drop signature
                break
            }
            let rise = smoothed - tensionMin
            if rise >= riseThreshold, tensionSlope(beats: min(8, sectionBeats)) > 0 { risingBeats += 1 } else { risingBeats = 0 }
            if risingBeats >= 4, sectionBeats >= 4 {
                let started = heardNow - Double(risingBeats) * clock.period
                enter(.buildup, at: started)
                buildup = min(Self.maxProgressStep, max(0, rise / fullRise))
            }

        case .buildup:
            let rise = smoothed - tensionMin
            // Monotonic, at most 1/8 per beat (no jump to 1.0 on detection).
            buildup = max(buildup, min(1, rise / fullRise, buildup + Self.maxProgressStep))
            if rise < 0.4 * riseThreshold { fallingBeats += 1 } else { fallingBeats = 0 }
            if kickBeats >= 8 {
                enter(.normal, at: heardNow)   // groove returned without a slam
            } else if fallingBeats >= 8 {
                enter(.breakdown, at: heardNow)
                tensionMin = smoothed
                kicklessBeats = 0
            }
        }
    }

    /// Least-squares slope of the last `beats` tension values (per beat).
    private func tensionSlope(beats: Int) -> Double {
        let n = min(beats, tensionCount, Self.historySize)
        guard n >= 3 else { return 0 }
        var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
        for k in 0..<n {
            let x = Double(n - 1 - k)
            let y = hist(tensionHist, tensionCount, back: k)
            sx += x; sy += y; sxx += x * x; sxy += x * y
        }
        let d = Double(n) * sxx - sx * sx
        return d > 0 ? (Double(n) * sxy - sx * sy) / d : 0
    }
}
