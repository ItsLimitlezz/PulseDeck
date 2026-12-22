import Foundation
import PulseCore

/// Turns timing reports from an external source (`TimingObservation`) into a smooth `BeatClock`.
///
/// Protocol-neutral and pure: it never reads the wall clock, so tests can drive it with synthetic time. Owned by the
/// analysis thread, next to `TempoTracker`, which keeps analysing the audio in the background and takes over again
/// when the reports stop.
///
/// - **Tempo** is taken as reported: sources know their exact BPM, so smoothing it would only add lag.
/// - **Phase** goes through a small PLL. A network can only delay a packet, never deliver it early, so early reports
///   are trusted more than late ones; a lasting late trend (the DJ nudged the track back) is followed quickly.
/// - **Jumps** (hot cue, seek, new track) must be confirmed by a second report that agrees; until then the clock
///   runs on. Loops shorter than a bar therefore don't scramble the bar count.
/// - Beat and bar counts stay continuous over every hand-over, so nothing triggered on a bar line fires twice.
///
/// Operator controls while it drives: **nudge** adds a phase offset that stays on top of the source; **"1"** and the
/// first **tap** of a series move the downbeat, and stay in force until the source changes to another player (taps
/// don't change the tempo, the next report would overwrite it); **×2 / ÷2** scale the published tempo; **LOCK** freezes
/// tempo and phase and ignores reports until released. Latency is added by the owner, exactly as for audio.
public struct ExternalClock: Sendable {
    /// Without a report for this many beats the state shows `.holding`.
    static let holdBeats = 2.5
    /// Without a report for this long, audio analysis takes over.
    static let fallbackSeconds = 5.0
    /// Phase errors beyond this (beats) are jumps, not jitter.
    static let jumpBeats = 0.2
    /// Largest correction for an isolated late report.
    static let maxLateStep = 0.005
    static let validBPM = 20.0...400.0

    public private(set) var state = ExternalClockState.off
    /// True while the published clock should come from here rather than from audio analysis.
    public var isDriving: Bool { state == .following || state == .holding || state == .locked }

    /// The source's reports mean that music is playing (see `TimingObservation.playing`).
    public private(set) var sourcePlaying = false

    // Model in the source's own beats: beat(t) = (t − t0) / period.
    private var bpm = 120.0
    private var t0 = 0.0
    private var barOffset = 0
    private var lastTime = 0.0
    private var sourceID: Int?
    private var needsAnchor = false

    private var lateRun = 0
    private var jump: (last: TimingObservation, count: Int)?
    private var barCandidate: (offset: Int, count: Int)?

    // Operator adjustments. Published beat = mapOffset + multiplier · (source beat + nudge).
    private var nudgeBeats = 0.0
    private var barShift = 0
    private var multiplier = 1.0
    private var mapOffset = 0.0
    private var lastTap = -Double.infinity

    public init() {}

    private var period: Double { 60 / bpm }
    private func sourceBeat(at t: Double) -> Double { (t - t0) / period }

    /// The published model. `offset` is the latency compensation in seconds.
    public func clock(offset: Double = 0) -> BeatClock {
        BeatClock(bpm: bpm * multiplier,
                  t0: t0 - period * (mapOffset / multiplier + nudgeBeats),
                  offset: offset,
                  barOffset: Int((mapOffset + multiplier * Double(barOffset + barShift)).rounded()))
    }

    // MARK: Source

    /// Selects or deselects the external source. Deselecting forgets everything, adjustments included.
    public mutating func setEnabled(_ on: Bool) {
        guard on != (state != .off) else { return }
        self = ExternalClock()
        if on { state = .searching }
    }

    /// Feeds one report. `current` is the clock in use now (without latency), so a take-over keeps its counts.
    /// `frozen`: LOCK is on, so nothing may take over or move the clock.
    public mutating func observe(_ o: TimingObservation, current: BeatClock, frozen: Bool = false) {
        guard state != .off, o.time.isFinite, o.bpm.isFinite, Self.validBPM.contains(o.bpm),
              o.position.isFinite, (0..<4).contains(o.position) else { return }
        if frozen || state == .locked { return }
        sourcePlaying = o.playing

        guard isDriving else {
            bpm = current.bpm
            t0 = current.t0
            barOffset = current.barOffset
            nudgeBeats = 0
            barShift = 0
            multiplier = 1
            mapOffset = 0
            anchor(o)
            return
        }
        if o.sourceID != sourceID {
            // Keep the downbeat the audience sees as the reference, then trust the new player's own grid.
            barOffset += barShift
            barShift = 0
            anchor(o)
            return
        }
        if needsAnchor { anchor(o); return }
        guard o.time > lastTime else { return }
        lastTime = o.time
        state = .following

        let phase = o.position - o.position.rounded(.down)
        let predicted = sourceBeat(at: o.time)
        let index = (predicted - phase).rounded()
        let error = index + phase - predicted     // beats; negative = the report came late
        if abs(error) > Self.jumpBeats {
            considerJump(o)
            return
        }
        jump = nil
        setTempo(o.bpm, at: o.time)

        lateRun = error * period < -0.006 ? lateRun + 1 : 0
        var step = error * (error >= 0 ? 0.35 : (lateRun >= 3 ? 0.4 : 0.12))
        if lateRun < 3 { step = max(step, -Self.maxLateStep / period) }
        t0 -= step * period

        if o.knowsBar { considerBar(Int(index) - Int(o.position)) }
    }

    /// Advances the hold / fallback timers.
    public mutating func update(now: Double) {
        guard state == .following || state == .holding else { return }
        let silence = now - lastTime
        if silence > Self.fallbackSeconds {
            state = .searching
        } else {
            state = silence > Self.holdBeats * period ? .holding : .following
        }
    }

    /// Changes the tempo without moving the beat position at `t`.
    private mutating func setTempo(_ new: Double, at t: Double) {
        let beat = sourceBeat(at: t)
        bpm = new
        t0 = t - beat * period
    }

    /// Takes tempo, phase and (if known) bar from the report at once, on the nearest beat count.
    private mutating func anchor(_ o: TimingObservation, useBar: Bool = true) {
        let phase = o.position - o.position.rounded(.down)
        let index = (sourceBeat(at: o.time) - phase).rounded()
        bpm = o.bpm
        t0 = o.time - (index + phase) * period
        if o.knowsBar && useBar { setBarOffset(congruentTo: Int(index) - Int(o.position)) }
        lastTime = o.time
        sourceID = o.sourceID
        state = .following
        needsAnchor = false
        lateRun = 0
        jump = nil
        barCandidate = nil
    }

    private mutating func considerJump(_ o: TimingObservation) {
        guard let j = jump else { jump = (o, 1); return }
        let moved = o.position - j.last.position - (o.time - j.last.time) * o.bpm / 60
        let phaseError = moved - moved.rounded()
        let barError = moved - 4 * (moved / 4).rounded()
        guard abs(phaseError) < 0.12 else { jump = (o, 1); return }
        if !o.knowsBar || abs(barError) < 0.12 {
            anchor(o)
        } else if j.count >= 3 {
            anchor(o, useBar: false)       // a one-beat loop: the phase is real, the bar position isn't
        } else {
            jump = (o, j.count + 1)
        }
    }

    /// Moves the downbeat only when a whole bar of reports agrees on the new place.
    private mutating func considerBar(_ implied: Int) {
        guard (implied - barOffset) % 4 != 0 else { barCandidate = nil; return }
        if let c = barCandidate, (implied - c.offset) % 4 == 0 {
            barCandidate = (c.offset, c.count + 1)
            if c.count + 1 >= 4 {
                setBarOffset(congruentTo: implied)
                barCandidate = nil
            }
        } else {
            barCandidate = (implied, 1)
        }
    }

    /// The offset congruent to `target` (mod 4) nearest the current one, so the bar count barely moves.
    private mutating func setBarOffset(congruentTo target: Int) {
        let d = (((target - barOffset) % 4) + 4) % 4
        barOffset += d > 2 ? d - 4 : d
        alignMap()
    }

    /// Keeps the published downbeat on a whole beat (matters only after ÷2).
    private mutating func alignMap() {
        let down = mapOffset + multiplier * Double(barOffset + barShift)
        mapOffset += down.rounded() - down
    }

    // MARK: Operator controls (`time` without latency)

    public mutating func setLocked(_ locked: Bool) {
        if locked, isDriving {
            state = .locked
        } else if !locked, state == .locked {
            // Pick up the source again on its next report; fall back if none comes.
            state = .holding
            needsAnchor = true
            lastTime = -Double.infinity
        }
    }

    /// Restarts the fallback timer after an unlock.
    mutating func resume(at now: Double) { if needsAnchor { lastTime = max(lastTime, now) } }

    public mutating func nudge(beats: Double) { nudgeBeats += beats / multiplier }

    /// Makes the published beat nearest `time` the "1".
    public mutating func resyncDownbeat(at time: Double) {
        let c = clock()
        let target = (Double(Int(c.beat(at: time).rounded())) - mapOffset) / multiplier
        barShift = Int(target.rounded()) - barOffset
        alignMap()
    }

    /// The first tap of a series sets the downbeat; the tempo stays the source's.
    public mutating func tap(at time: Double) {
        if time - lastTap > 3 { resyncDownbeat(at: time) }
        lastTap = time
    }

    /// ×2 / ÷2, keeping the current bar's downbeat in place.
    public mutating func scaleTempo(_ factor: Double, at time: Double) {
        guard (0.25...4).contains(multiplier * factor), Self.validBPM.contains(bpm * multiplier * factor) else { return }
        let down = Double(barOffset + barShift)
        let bar = down + 4 * ((sourceBeat(at: time) + nudgeBeats - down) / 4).rounded(.down)
        let published = mapOffset + multiplier * bar
        multiplier *= factor
        mapOffset = published - multiplier * bar
        alignMap()
    }
}
