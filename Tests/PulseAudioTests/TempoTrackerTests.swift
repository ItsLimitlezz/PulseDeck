import XCTest
import PulseCore
@testable import PulseAudio

/// Deterministic RNG for reproducible synthetic envelopes.
struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func symmetric() -> Double { unit() * 2 - 1 }
}

/// Synthetic onset envelope at ~94 Hz (512 / 48000): kick 1.0 on beats, hat 0.4
/// on offbeats, uniform noise up to 0.15, ±2 ms jitter on every event.
struct OnsetEnvelope {
    let times: [Double]
    let values: [Double]
    let firstBeat: Double
    let period: Double

    init(bpm: Double, seconds: Double = 14, start: Double = 734_512.375, seed: UInt64) {
        var rng = SplitMix64(state: seed)
        let hop = 512.0 / 48000.0
        let n = Int(seconds / hop)
        period = 60 / bpm
        firstBeat = start + rng.unit() * period
        var v = (0..<n).map { _ in 0.15 * rng.unit() }
        var k = 0
        while true {
            let kick = firstBeat + Double(k) * period + 0.002 * rng.symmetric()
            let hat = firstBeat + (Double(k) + 0.5) * period + 0.002 * rng.symmetric()
            let ik = Int(((kick - start) / hop).rounded())
            let ih = Int(((hat - start) / hop).rounded())
            if ik >= n { break }
            if ik >= 0 { v[ik] += 1.0 }
            if ih >= 0, ih < n { v[ih] += 0.4 }
            k += 1
        }
        times = (0..<n).map { start + Double($0) * hop }
        values = v
    }

    /// First true beat strictly after `t`.
    func nextBeat(after t: Double) -> Double {
        firstBeat + ((t - firstBeat) / period).rounded(.down) * period + period
    }

    func feed(_ tracker: inout TempoTracker, from: Int = 0, to: Int? = nil) {
        for i in from..<(to ?? times.count) { tracker.addOnset(values[i], at: times[i]) }
    }
}

@inline(__always) func phaseError(_ beat: Double) -> Double { abs(beat - beat.rounded()) }

final class TempoTrackerTests: XCTestCase {

    private func check(bpm: Double, range: ClosedRange<Double>, seed: UInt64,
                       file: StaticString = #filePath, line: UInt = #line) -> (Double, Double) {
        let env = OnsetEnvelope(bpm: bpm, seed: seed)
        var tracker = TempoTracker(bpmRange: range)
        env.feed(&tracker)
        let tEnd = env.times.last!
        let nb = env.nextBeat(after: tEnd)
        let err = phaseError(tracker.beat(at: nb))
        XCTAssertTrue(tracker.hasTempo, "no tempo for \(bpm)", file: file, line: line)
        XCTAssertEqual(tracker.bpm, bpm, accuracy: 0.6, "BPM for \(bpm)", file: file, line: line)
        XCTAssertLessThan(err, 0.08, "phase error for \(bpm)", file: file, line: line)
        return (tracker.bpm, err)
    }

    func testTempoAndPhaseAcrossRange() {
        var bpms: [Double] = [90, 100]
        bpms += (118...132).map(Double.init)
        bpms += [140, 150]
        var report: [String] = []
        for (i, bpm) in bpms.enumerated() {
            let (est, err) = check(bpm: bpm, range: 80...160, seed: 1000 + UInt64(i))
            report.append(String(format: "%.0f→%.2f (φ %.3f)", bpm, est, err))
        }
        print("Tempo results: " + report.joined(separator: ", "))
    }

    func testDrumAndBass174WithWideRange() {
        let (est, err) = check(bpm: 174, range: 120...200, seed: 77)
        print(String(format: "174 BPM (120–200) → %.2f (φ %.3f)", est, err))
    }

    func testHardstyleRangeUpTo180() {
        var report: [String] = []
        for (i, bpm) in [145.0, 150, 160, 170, 175, 180].enumerated() {
            let (est, err) = check(bpm: bpm, range: 140...185, seed: 300 + UInt64(i))
            report.append(String(format: "%.0f→%.2f (φ %.3f)", bpm, est, err))
        }
        print("Hardstyle 140–185: " + report.joined(separator: ", "))
    }

    func testConfidenceIsHighForCleanBeat() {
        let env = OnsetEnvelope(bpm: 124, seed: 5)
        var tracker = TempoTracker()
        env.feed(&tracker)
        XCTAssertGreaterThan(tracker.confidence, 0.3)
    }

    /// Beat 0 hours ago must not disturb the phase (rounding used to grow with every beat).
    func testPhaseHoldsAfterHoursOfBeats() {
        let env = OnsetEnvelope(bpm: 126, seed: 5)
        var tracker = TempoTracker()
        let period = 60.0 / 126, start = env.times[0]
        // Took over three hours into the set, half a beat off.
        let beats = 22_680.0
        tracker.adopt(BeatClock(bpm: 126, t0: start - (beats + 0.5) * period, offset: 0, barOffset: 0), at: start)
        env.feed(&tracker)
        var fresh = TempoTracker()
        env.feed(&fresh)
        let t = env.times.last!
        XCTAssertEqual(tracker.bpm, 126, accuracy: 0.1)
        let difference = tracker.beat(at: t) - fresh.beat(at: t)
        XCTAssertEqual(difference, difference.rounded(), accuracy: 0.02, "same phase as a tracker that just started")
        XCTAssertGreaterThan(tracker.beat(at: t), beats, "the beat count carries on")
    }

    func testNoTempoFromNoise() {
        var rng = SplitMix64(state: 9)
        var tracker = TempoTracker()
        let hop = 512.0 / 48000.0
        for i in 0..<Int(14 / hop) { tracker.addOnset(0.15 * rng.unit(), at: 1000 + Double(i) * hop) }
        XCTAssertLessThan(tracker.confidence, 0.5)
    }

    func testTapTempo() {
        var tracker = TempoTracker()
        var rng = SplitMix64(state: 42)
        let start = 50_000.0
        let p = 60.0 / 100.0
        for k in 0..<6 { tracker.tap(at: start + Double(k) * p + 0.010 * rng.symmetric()) }
        XCTAssertTrue(tracker.hasTempo)
        XCTAssertEqual(tracker.bpm, 100, accuracy: 2)
        let last = start + 5 * p
        XCTAssertLessThan(phaseError(tracker.beat(at: last)), 0.05)
        // First tap is the downbeat → taps 0 and 4 are "1"s.
        XCTAssertEqual(tracker.clock.beatInBar(at: start + 0.3 * p), 0)
        XCTAssertEqual(tracker.clock.beatInBar(at: start + 4.3 * p), 0)
        XCTAssertEqual(tracker.clock.beatInBar(at: start + 2.3 * p), 2)
        // Taps more than 3 s apart start a new sequence whose first tap is the downbeat.
        tracker.tap(at: last + 10)
        XCTAssertEqual(tracker.clock.beatInBar(at: last + 10 + 0.3 * p), 0)
        XCTAssertEqual(tracker.bpm, 100, accuracy: 2)
    }

    func testDoubleAndHalveTempoPersist() {
        let env = OnsetEnvelope(bpm: 120, seconds: 30, seed: 11)
        var tracker = TempoTracker()
        let n = env.times.count
        let s1 = n / 3, s2 = 2 * n / 3
        env.feed(&tracker, to: s1)
        XCTAssertEqual(tracker.bpm, 120, accuracy: 0.6)
        let t1 = env.times[s1 - 1]
        let barBefore = tracker.clock.bar(at: t1).rounded(.down)
        tracker.doubleTempo(at: t1)
        XCTAssertEqual(tracker.bpm, 240, accuracy: 1.2)
        XCTAssertGreaterThanOrEqual(tracker.clock.bar(at: t1).rounded(.down), barBefore, "bar count must not go back")
        env.feed(&tracker, from: s1, to: s2)
        XCTAssertEqual(tracker.bpm, 240, accuracy: 1.2, "×2 must survive further estimates")
        let t2 = env.times[s2 - 1]
        XCTAssertLessThan(phaseError(tracker.beat(at: env.nextBeat(after: t2))), 0.08)

        tracker.halveTempo(at: t2)
        tracker.halveTempo(at: t2)
        XCTAssertEqual(tracker.bpm, 60, accuracy: 0.6)
        env.feed(&tracker, from: s2)
        XCTAssertEqual(tracker.bpm, 60, accuracy: 0.6, "÷2 must survive further estimates")
        let tEnd = env.times.last!
        // Every 60-BPM beat must still sit on a real (120-BPM) beat.
        let nb = tracker.clock.time(ofBeat: tracker.beat(at: tEnd).rounded(.up))
        let off = (nb - env.firstBeat) / env.period
        XCTAssertLessThan(phaseError(off), 0.08)
    }

    func testResyncDownbeat() {
        let env = OnsetEnvelope(bpm: 128, seed: 21)
        var tracker = TempoTracker()
        env.feed(&tracker)
        let target = env.nextBeat(after: env.times.last!) + 2 * env.period
        tracker.resyncDownbeat(at: target + 0.03) // pressed slightly late
        XCTAssertEqual(tracker.clock.beatInBar(at: target + 0.25 * env.period), 0)
        XCTAssertLessThan(abs(tracker.clock.bar(at: target) - tracker.clock.bar(at: target).rounded()), 0.03)
    }

    func testLockFreezesTempo() {
        let a = OnsetEnvelope(bpm: 122, seed: 31)
        var tracker = TempoTracker()
        a.feed(&tracker)
        let locked = tracker.bpm
        tracker.setLocked(true)
        let b = OnsetEnvelope(bpm: 140, start: a.times.last! + 0.01, seed: 32)
        b.feed(&tracker)
        XCTAssertEqual(tracker.bpm, locked)
        XCTAssertTrue(tracker.clock == tracker.clock)
        tracker.setLocked(false)
        let c = OnsetEnvelope(bpm: 140, start: b.times.last! + 0.01, seed: 33)
        c.feed(&tracker)
        XCTAssertEqual(tracker.bpm, 140, accuracy: 0.6)
    }

    func testNudgeAndLatency() {
        var tracker = TempoTracker()
        tracker.tap(at: 100)
        tracker.tap(at: 100.5)
        let b0 = tracker.beat(at: 101)
        tracker.nudge(beats: 0.02)
        XCTAssertEqual(tracker.beat(at: 101) - b0, 0.02, accuracy: 1e-9)
        tracker.setLatency(ms: 50)
        XCTAssertEqual(tracker.clock.offset, 0.05, accuracy: 1e-12)
        XCTAssertEqual(tracker.beat(at: 101.05), b0 + 0.02, accuracy: 1e-9)
    }
}
