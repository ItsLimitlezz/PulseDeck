import Foundation
import PulseCore

/// Tempo + phase tracker driven by an onset-strength signal.
///
/// Pure Swift value type (no platform audio dependencies) so it can be unit
/// tested with synthetic onset envelopes. Owned by the analysis thread.
///
/// Design (non-uniform DFT + PLL):
/// - Keeps `(time, onset)` samples from the last `windowSeconds` (10 s).
/// - Every `updateInterval` (250 ms), once ≥ `minDataSeconds` (3 s) of data
///   exist, it scores candidate tempi with a recency-weighted non-uniform DFT
///   (`|X(f)| + 0.35·|X(2f)|`, times a log-Gaussian prior around 124 BPM),
///   coarse (0.5 BPM) then fine (±0.5 BPM at 0.02).
/// - The DFT angle at the winning frequency gives the beat phase.
/// - A PLL glides tempo/phase toward agreeing estimates; tempo jumps need
///   3 consecutive agreeing estimates (or low confidence).
/// - The room profile (microphone) sets `jumpAgreement`, `lowConfidenceForJump`
///   and `phaseFromKick`; the defaults are the tested line-input behaviour.
///
/// Times are host seconds. Internally, `t0` is the "audio-domain" time of beat
/// index 0 (without the latency offset); the published `clock` adds `offset`.
/// All manual controls take host times in the *heard* domain, i.e. the same
/// domain as `clock.beat(at:)`.
public struct TempoTracker: Sendable {

    /// One tempo/phase estimate from the DFT search.
    public struct Estimate: Sendable, Equatable {
        /// Tempo in BPM (raw, within the search range).
        public var bpm: Double
        /// Host time (audio domain) of a beat.
        public var beatTime: Double
        /// Raw (unsmoothed) confidence 0...1.
        public var confidence: Double
        /// Score of the winning candidate.
        public var score: Double
    }

    // MARK: Configuration

    public private(set) var bpmMin: Double
    public private(set) var bpmMax: Double
    public var windowSeconds: Double = 10
    public var updateInterval: Double = 0.25
    public var minDataSeconds: Double = 3
    /// Agreeing estimates in a row that a tempo jump needs.
    var jumpAgreement = 3
    /// Below this confidence a single estimate may move the tempo.
    var lowConfidenceForJump = TempoTracker.lowConfidenceForJump
    /// Take the beat phase from the kick peak of the folded onsets instead of the
    /// DFT angle (which off-beat bass and reverb pull away from the kick).
    var phaseFromKick = false

    static let priorCenterBPM = 124.0
    static let priorSigmaOctaves = 0.9
    static let harmonicWeight = 0.35
    static let glideTolerance = 0.025
    static let minConfidence = 0.08
    static let lowConfidenceForJump = 0.25
    static let confidenceSmoothing = 0.3

    // MARK: Tempo model

    public private(set) var bpm: Double = 120
    /// Audio-domain host time of beat index 0.
    private var t0: Double = 0
    /// Latency compensation in seconds.
    public private(set) var offset: Double = 0
    public private(set) var barOffset: Int = 0
    /// Smoothed confidence 0...1.
    public private(set) var confidence: Double = 0
    public private(set) var hasTempo = false
    public private(set) var isLocked = false
    /// Automatic hold (breakdowns / build-ups): like `isLocked`, DFT estimates
    /// don't move tempo or phase, but manual controls still work.
    public private(set) var isHeld = false
    /// Most recent raw estimate (diagnostics / tests).
    public private(set) var lastEstimate: Estimate?
    /// Power-of-two factor applied to DFT estimates after ×2 / ÷2 (or a tap
    /// outside the search range), so the tracker keeps following the chosen octave.
    public private(set) var tempoMultiplier: Double = 1

    // MARK: Data

    private var times: [Double] = []
    private var values: [Double] = []
    /// Kick-band onsets, kept only for `phaseFromKick`.
    private var kicks: [Double] = []
    private var lastUpdateTime = -Double.infinity
    private var pendingBPM = 0.0
    private var pendingCount = 0

    // Tap tempo (audio-domain times + beat indices)
    private var taps: [Double] = []
    private var tapIndices: [Int] = []
    private var tapSequenceCount = 0
    private var tapBaseIndex = 0

    // Scratch buffers for the DFT scans (reused, no per-estimate allocation once warm).
    private var tRel: [Double] = []
    private var xw: [Double] = []
    private var z1r: [Double] = [], z1i: [Double] = [], z2r: [Double] = [], z2i: [Double] = []
    private var r1r: [Double] = [], r1i: [Double] = [], r2r: [Double] = [], r2i: [Double] = []
    private var scores: [Double] = []

    public init(bpmRange: ClosedRange<Double> = 80...160) {
        bpmMin = max(20, bpmRange.lowerBound)
        bpmMax = max(bpmMin + 1, bpmRange.upperBound)
        times.reserveCapacity(2048)
        values.reserveCapacity(2048)
    }

    // MARK: Output

    @inline(__always) public var period: Double { 60.0 / bpm }

    /// The published tempo/phase model (includes the latency offset).
    public var clock: BeatClock { BeatClock(bpm: bpm, t0: t0, offset: offset, barOffset: barOffset) }

    /// `(t − t0 − offset) / period`.
    @inline(__always) public func beat(at t: Double) -> Double { clock.beat(at: t) }

    /// Seconds of onset data currently held.
    public var dataSpan: Double {
        guard let first = times.first, let last = times.last else { return 0 }
        return last - first
    }

    // MARK: Input

    /// Adds one onset-function sample (one analysis hop). May trigger a re-estimate.
    public mutating func addOnset(_ onset: Double, at time: Double) { addOnset(onset, kick: 0, at: time) }

    /// `kick` is the kick-band part of the onset (used with `phaseFromKick`).
    mutating func addOnset(_ onset: Double, kick: Double, at time: Double) {
        if let last = times.last, time < last - 1e-6 || time - last > 2 {
            // Time went backwards or a long gap: the old data no longer describes the input.
            clearData()
        }
        times.append(time)
        values.append(onset.isFinite ? max(0, onset) : 0)
        if phaseFromKick { kicks.append(kick.isFinite ? max(0, kick) : 0) }
        let cutoff = time - windowSeconds
        var drop = 0
        while drop < times.count - 1 && times[drop] < cutoff { drop += 1 }
        if drop > 0 {
            times.removeFirst(drop)
            values.removeFirst(drop)
            if phaseFromKick { kicks.removeFirst(min(drop, kicks.count)) }
        }
        guard time - lastUpdateTime >= updateInterval - 1e-9,
              time - times[0] >= minDataSeconds - 1e-9 else { return }
        lastUpdateTime = time
        guard !isLocked, !isHeld else { return }
        if let e = estimate() {
            lastEstimate = e
            integrate(e, now: time)
        }
    }

    // MARK: Estimation

    /// Runs the coarse + fine DFT search over the held data. Nil without enough data or signal.
    public mutating func estimate() -> Estimate? {
        let n = times.count
        guard n >= 16 else { return nil }
        let tRef = times[n - 1]
        var mean = 0.0
        for v in values { mean += v }
        mean /= Double(n)
        ensureScratch(n)
        var energy = 0.0
        for i in 0..<n {
            let age = tRef - times[i]
            let w = 0.5 + 0.5 * cos(Double.pi * min(1, age / windowSeconds))
            let x = w * (values[i] - mean)
            xw[i] = x
            tRel[i] = times[i] - tRef
            energy += x * x
        }
        guard energy > 1e-18 else { return nil }

        // Coarse search.
        let coarseStep = 0.5
        let coarseCount = Int(((bpmMax - bpmMin) / coarseStep).rounded(.down)) + 1
        scan(startBPM: bpmMin, stepBPM: coarseStep, count: coarseCount, n: n)
        var bestIdx = 0
        var sum = 0.0
        for k in 0..<coarseCount {
            sum += scores[k]
            if scores[k] > scores[bestIdx] { bestIdx = k }
        }
        let meanScore = sum / Double(coarseCount)
        let coarseBest = scores[bestIdx]
        guard meanScore > 0, coarseBest > 0 else { return nil }
        let coarseBPM = bpmMin + Double(bestIdx) * coarseStep

        // Fine search (±0.5 BPM at 0.02), clamped to the range.
        let fineStep = 0.02
        let fineLo = max(bpmMin, coarseBPM - 0.5)
        let fineHi = min(bpmMax, coarseBPM + 0.5)
        let fineCount = Int(((fineHi - fineLo) / fineStep).rounded()) + 1
        scan(startBPM: fineLo, stepBPM: fineStep, count: fineCount, n: n)
        var fineIdx = 0
        for k in 0..<fineCount where scores[k] > scores[fineIdx] { fineIdx = k }
        let bestBPM = fineLo + Double(fineIdx) * fineStep
        let bestScore = max(scores[fineIdx], coarseBest)

        // Phase from the DFT angle at the fundamental (relative to tRef).
        let f = bestBPM / 60
        var re = 0.0, im = 0.0
        for i in 0..<n {
            let a = -2 * Double.pi * f * tRel[i]
            re += xw[i] * cos(a)
            im += xw[i] * sin(a)
        }
        let p = 60 / bestBPM
        var beatTime = tRef + (-atan2(im, re) / (2 * Double.pi)) * p
        if phaseFromKick, let t = kickPhase(period: p, now: tRef) { beatTime = t }
        let conf = min(1, max(0, (coarseBest / meanScore - 1) / 2.5))
        return Estimate(bpm: bestBPM, beatTime: beatTime, confidence: conf, score: bestScore)
    }

    private static let phaseBins = 48

    /// Folds the kick-band onsets at `period` and returns a beat time at the strongest
    /// position. Mildly prefers the current phase, so two similar peaks don't alternate.
    private func kickPhase(period p: Double, now: Double) -> Double? {
        guard kicks.count == times.count else { return nil }
        let bins = Self.phaseBins
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: bins) { h -> Double? in
            for b in 0..<bins { h[b] = 0 }
            for i in 0..<times.count where kicks[i] > 0 {
                let w = 0.5 + 0.5 * cos(Double.pi * min(1, (now - times[i]) / windowSeconds))
                let x = (times[i] - now) / p
                let pos = (x - x.rounded(.down)) * Double(bins)
                let b = Int(pos), fr = pos - Double(b)
                h[b % bins] += w * kicks[i] * (1 - fr)
                h[(b + 1) % bins] += w * kicks[i] * fr
            }
            let current = hasTempo ? (t0 - now) / period : 0
            func score(_ b: Int) -> Double {
                var s = 0.0
                for k in -3...3 { s += h[(b + k + bins) % bins] * (1 - abs(Double(k)) / 4) }
                guard hasTempo else { return s }
                let distance = Double(b) / Double(bins) - current
                return s * (1 + RoomTuning.phaseStickiness * cos(2 * Double.pi * distance))
            }
            var best = 0, bestScore = 0.0
            for b in 0..<bins {
                let s = score(b)
                if s > bestScore { best = b; bestScore = s }
            }
            guard bestScore > 0 else { return nil }
            // Centroid around the peak.
            var m = 0.0, sum = 0.0
            for k in -3...3 {
                let v = h[(best + k + bins) % bins]
                m += v * Double(k); sum += v
            }
            return now + (Double(best) + (sum > 0 ? m / sum : 0)) / Double(bins) * p
        }
    }

    private mutating func ensureScratch(_ n: Int) {
        if tRel.count < n {
            let c = max(n, 2048)
            tRel = .init(repeating: 0, count: c); xw = .init(repeating: 0, count: c)
            z1r = .init(repeating: 0, count: c); z1i = .init(repeating: 0, count: c)
            z2r = .init(repeating: 0, count: c); z2i = .init(repeating: 0, count: c)
            r1r = .init(repeating: 0, count: c); r1i = .init(repeating: 0, count: c)
            r2r = .init(repeating: 0, count: c); r2i = .init(repeating: 0, count: c)
        }
        if scores.count < 1024 { scores = .init(repeating: 0, count: 1024) }
    }

    /// Scores `count` candidates starting at `startBPM` with step `stepBPM` into `scores`.
    /// Uses per-sample phasor recurrences (one complex multiply per sample per
    /// candidate), exact for non-uniform sample times.
    private mutating func scan(startBPM: Double, stepBPM: Double, count: Int, n: Int) {
        if scores.count < count { scores = .init(repeating: 0, count: count) }
        let f0 = startBPM / 60, df = stepBPM / 60
        for i in 0..<n {
            let a = -2 * Double.pi * f0 * tRel[i]
            let d = -2 * Double.pi * df * tRel[i]
            let c = cos(a), s = sin(a)
            let dc = cos(d), ds = sin(d)
            z1r[i] = c; z1i[i] = s
            z2r[i] = c * c - s * s; z2i[i] = 2 * c * s
            r1r[i] = dc; r1i[i] = ds
            r2r[i] = dc * dc - ds * ds; r2i[i] = 2 * dc * ds
        }
        let hw = Self.harmonicWeight
        xw.withUnsafeBufferPointer { x in
            z1r.withUnsafeMutableBufferPointer { z1r in
            z1i.withUnsafeMutableBufferPointer { z1i in
            z2r.withUnsafeMutableBufferPointer { z2r in
            z2i.withUnsafeMutableBufferPointer { z2i in
            r1r.withUnsafeBufferPointer { r1r in
            r1i.withUnsafeBufferPointer { r1i in
            r2r.withUnsafeBufferPointer { r2r in
            r2i.withUnsafeBufferPointer { r2i in
            scores.withUnsafeMutableBufferPointer { out in
                for k in 0..<count {
                    var s1r = 0.0, s1i = 0.0, s2r = 0.0, s2i = 0.0
                    for i in 0..<n {
                        let xv = x[i]
                        let ar = z1r[i], ai = z1i[i]
                        let br = z2r[i], bi = z2i[i]
                        s1r += xv * ar; s1i += xv * ai
                        s2r += xv * br; s2i += xv * bi
                        // advance phasors by one frequency step
                        z1r[i] = ar * r1r[i] - ai * r1i[i]
                        z1i[i] = ar * r1i[i] + ai * r1r[i]
                        z2r[i] = br * r2r[i] - bi * r2i[i]
                        z2i[i] = br * r2i[i] + bi * r2r[i]
                    }
                    let b = startBPM + Double(k) * stepBPM
                    let raw = (s1r * s1r + s1i * s1i).squareRoot() + hw * (s2r * s2r + s2i * s2i).squareRoot()
                    out[k] = raw * (0.7 + 0.3 * Self.prior(b))
                }
            }}}}}}}}}
        }
    }

    /// Log-Gaussian tempo prior centred at 124 BPM, σ = 0.9 octaves.
    @inline(__always) public static func prior(_ bpm: Double) -> Double {
        let o = log2(bpm / priorCenterBPM) / priorSigmaOctaves
        return exp(-0.5 * o * o)
    }

    // MARK: PLL

    private mutating func integrate(_ raw: Estimate, now: Double) {
        let previousConfidence = confidence
        confidence += Self.confidenceSmoothing * (raw.confidence - confidence)
        guard raw.confidence >= Self.minConfidence else { return }
        var e = raw
        e.bpm *= tempoMultiplier

        guard hasTempo else {
            bpm = e.bpm
            t0 = e.beatTime
            barOffset = 0
            hasTempo = true
            pendingCount = 0
            return
        }

        if abs(e.bpm - bpm) / bpm <= Self.glideTolerance {
            pendingCount = 0
            glide(toward: e, rawPeriod: 60 / raw.bpm, now: now)
            return
        }
        // Disagreeing estimate: count consecutive agreeing ones before jumping.
        if pendingCount > 0, abs(e.bpm - pendingBPM) / pendingBPM <= Self.glideTolerance {
            pendingCount += 1
            pendingBPM += (e.bpm - pendingBPM) / Double(pendingCount)
        } else {
            pendingBPM = e.bpm
            pendingCount = 1
        }
        if pendingCount >= jumpAgreement || previousConfidence < lowConfidenceForJump {
            jump(to: e, now: now)
            pendingCount = 0
        }
    }

    /// Re-anchors `t0` so the beat nearest `now` keeps its index and time while the period changes.
    private mutating func rebase(bpm newBPM: Double, at now: Double) {
        let oldP = period
        let n = ((now - t0) / oldP).rounded()
        let tn = t0 + n * oldP
        bpm = newBPM
        t0 = tn - n * period
    }

    private mutating func glide(toward e: Estimate, rawPeriod: Double, now: Double) {
        rebase(bpm: 0.75 * bpm + 0.25 * e.bpm, at: now)
        // Phase error measured on the finer of our grid and the raw estimate's
        // grid (they differ after ×2 / ÷2), wrapped to ±0.5 of that grid.
        // From our beat nearest `now`, not from beat 0: over thousands of beats the
        // smallest difference between the two periods adds up to a random phase.
        let pf = min(period, rawPeriod)
        let anchor = t0 + ((now - t0) / period).rounded() * period
        var err = (e.beatTime - anchor) / pf
        err -= err.rounded()
        t0 += 0.35 * err * pf
    }

    private mutating func jump(to e: Estimate, now: Double) {
        let oldBeat = (now - t0) / period
        let p = 60 / e.bpm
        let estBeat = (now - e.beatTime) / p
        let m = (estBeat - oldBeat).rounded()
        bpm = e.bpm
        t0 = e.beatTime + m * p   // keeps the beat count continuous around `now`
    }

    // MARK: Manual controls (times are host seconds in the heard domain)

    /// Tap tempo: median interval of taps within the last 3 s. The first tap of
    /// a sequence becomes the downbeat; later taps refine tempo and phase.
    public mutating func tap(at time: Double) {
        let ta = time - offset
        if let last = taps.last, ta - last > 3 || ta < last {
            taps.removeAll(keepingCapacity: true)
            tapIndices.removeAll(keepingCapacity: true)
        }
        if taps.isEmpty {
            tapSequenceCount = 0
            let n = hasTempo ? Int(((ta - t0) / period).rounded()) : 0
            tapBaseIndex = n
            barOffset = n
            t0 = ta - Double(n) * period
        } else {
            tapSequenceCount += 1
        }
        taps.append(ta)
        tapIndices.append(tapBaseIndex + tapSequenceCount)
        var drop = 0
        while drop < taps.count - 1 && taps[drop] < ta - 3 { drop += 1 }
        if drop > 0 { taps.removeFirst(drop); tapIndices.removeFirst(drop) }
        guard taps.count >= 2 else { return }

        var intervals: [Double] = []
        intervals.reserveCapacity(taps.count)
        for i in 1..<taps.count { intervals.append(taps[i] - taps[i - 1]) }
        intervals.sort()
        let mid = intervals.count / 2
        let median = intervals.count % 2 == 1 ? intervals[mid] : 0.5 * (intervals[mid - 1] + intervals[mid])
        guard median > 0 else { return }
        bpm = min(400, max(30, 60 / median))
        let p = period
        var acc = 0.0
        for i in 0..<taps.count { acc += taps[i] - Double(tapIndices[i]) * p }
        t0 = acc / Double(taps.count)
        barOffset = tapBaseIndex
        hasTempo = true
        pendingCount = 0
        // Make the DFT estimates map onto the tapped octave.
        var m = 1.0
        while bpm / m > bpmMax * 1.05 { m *= 2 }
        while bpm / m < bpmMin * 0.95 { m /= 2 }
        tempoMultiplier = m
    }

    /// Doubles the tempo, keeping the current bar's downbeat in place.
    public mutating func doubleTempo(at time: Double) { scaleTempo(2, at: time) }

    /// Halves the tempo, keeping the current bar's downbeat in place.
    public mutating func halveTempo(at time: Double) { scaleTempo(0.5, at: time) }

    private mutating func scaleTempo(_ factor: Double, at time: Double) {
        let newBPM = bpm * factor
        guard newBPM >= 20, newBPM <= 480 else { return }
        let ta = time - offset
        let b = (ta - t0) / period
        let k = ((b - Double(barOffset)) / 4).rounded(.down)
        let nBar = Double(barOffset) + 4 * k
        let tBar = t0 + nBar * period
        bpm = newBPM
        t0 = tBar - nBar * period
        tempoMultiplier *= factor
        pendingCount = 0
    }

    /// Shifts the beat phase by `beats` (positive = beats arrive earlier in the visuals).
    public mutating func nudge(beats: Double) { t0 -= beats * period }

    public mutating func setLocked(_ locked: Bool) { isLocked = locked; pendingCount = 0 }

    /// Freezes / resumes automatic tempo + phase updates (song-section hold).
    public mutating func setHold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        pendingCount = 0
    }

    /// Switches between the line-input settings and the ones for a microphone in a room.
    mutating func setRoomProfile(_ on: Bool) {
        clearData()
        phaseFromKick = on
        jumpAgreement = on ? RoomTuning.jumpAgreement : 3
        lowConfidenceForJump = on ? RoomTuning.lowConfidenceForJump : Self.lowConfidenceForJump
    }

    /// Drops the onset history but keeps the tempo model (e.g. after a drop, so the
    /// resumed PLL isn't fed breakdown / build-up material). Estimates restart
    /// once `minDataSeconds` of new data exist.
    public mutating func forgetOnsets() { clearData() }

    /// Continues with the onsets another tracker collected, so the next estimate doesn't have to wait for new ones.
    mutating func takeOnsets(from other: TempoTracker) {
        clearData()
        times = other.times
        values = other.values
        kicks = other.kicks
    }

    /// Makes beat index `index` (of the current clock) the downbeat.
    public mutating func setDownbeat(beatIndex index: Int) { barOffset = index }

    /// Makes the beat nearest to `time` the downbeat ("1").
    public mutating func resyncDownbeat(at time: Double) {
        barOffset = Int(((time - offset - t0) / period).rounded())
    }

    public mutating func setLatency(ms: Double) { offset = ms / 1000 }

    public mutating func setBPMRange(_ range: ClosedRange<Double>) {
        let lo = max(20, range.lowerBound), hi = max(lo + 1, range.upperBound)
        guard lo != bpmMin || hi != bpmMax else { return }
        bpmMin = lo
        bpmMax = hi
        tempoMultiplier = 1
        pendingCount = 0
    }

    /// Takes over from an external clock (`external` without latency offset). A tempo we are confident about is kept
    /// and only renumbered, so beat and bar counts continue; otherwise the external tempo and phase carry on until
    /// the audio gives an estimate.
    mutating func adopt(_ external: BeatClock, at now: Double) {
        let target = external.beat(at: now)
        if hasTempo, confidence >= Self.lowConfidenceForJump, !isLocked {
            let k = (target - (now - t0) / period).rounded()
            t0 -= k * period
            let bars = ((target - Double(external.barOffset)) / 4).rounded()
            let downbeat = external.t0 + (Double(external.barOffset) + 4 * bars) * external.period
            barOffset = Int(((downbeat - t0) / period).rounded() - 4 * bars)
        } else {
            bpm = external.bpm
            t0 = external.t0
            barOffset = external.barOffset
            hasTempo = true
            var m = 1.0
            while bpm / m > bpmMax * 1.05 { m *= 2 }
            while bpm / m < bpmMin * 0.95 { m /= 2 }
            tempoMultiplier = m
        }
        pendingCount = 0
    }

    /// Forgets all onset data and the tempo model and unlocks (keeps range and latency).
    public mutating func reset() {
        clearData()
        isLocked = false
        isHeld = false
        bpm = 120
        t0 = 0
        barOffset = 0
        confidence = 0
        hasTempo = false
        lastEstimate = nil
        tempoMultiplier = 1
        taps.removeAll(keepingCapacity: true)
        tapIndices.removeAll(keepingCapacity: true)
    }

    private mutating func clearData() {
        times.removeAll(keepingCapacity: true)
        values.removeAll(keepingCapacity: true)
        kicks.removeAll(keepingCapacity: true)
        lastUpdateTime = -Double.infinity
        pendingCount = 0
    }
}
