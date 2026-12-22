import XCTest
import PulseCore
@testable import PulseAudio

/// Synthetic external sources: known beat times, reported late by the "network".
final class ExternalClockTests: XCTestCase {

    private struct RNG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct TrueBeat { var time: Double; var bpm: Double; var index: Int }

    /// Beats whose tempo changes continuously from beat to beat.
    private func beats(_ count: Int, start: Double = 5000, bpm: (Int) -> Double) -> [TrueBeat] {
        var t = start
        return (0..<count).map { i in
            let b = TrueBeat(time: t, bpm: bpm(i), index: i)
            t += 60 / ((bpm(i) + bpm(i + 1)) / 2)
            return b
        }
    }

    private func phaseErrorMs(_ c: BeatClock, _ b: TrueBeat) -> Double {
        let x = c.beat(at: b.time)
        return (x - x.rounded()) * c.period * 1000
    }

    private func report(_ b: TrueBeat, delay: Double = 0, position: Int? = nil, id: Int = 1) -> TimingObservation {
        TimingObservation(time: b.time + delay, bpm: b.bpm, position: Double(position ?? b.index % 4), sourceID: id)
    }

    private func enabled() -> ExternalClock {
        var c = ExternalClock()
        c.setEnabled(true)
        return c
    }

    private let audio = BeatClock(bpm: 100, t0: 4000)

    func testAnchorsOnTheFirstBeatAndKnowsTheBar() {
        var c = enabled()
        XCTAssertFalse(c.isDriving)
        let b = beats(1) { _ in 128 }[0]
        c.observe(TimingObservation(time: b.time, bpm: 128, position: 2), current: audio)
        XCTAssertEqual(c.state, .following)
        XCTAssertEqual(c.clock().bpm, 128)
        XCTAssertEqual(phaseErrorMs(c.clock(), b), 0, accuracy: 0.001)
        XCTAssertEqual(c.clock().beatInBar(at: b.time + 0.01), 2)
        // Counts carry on from the audio clock.
        XCTAssertEqual(c.clock().beat(at: b.time), audio.beat(at: b.time), accuracy: 0.51)
        XCTAssertEqual(c.clock().bar(at: b.time), audio.bar(at: b.time), accuracy: 0.8)
    }

    func testConvergesUnderJitterAndPacketLoss() {
        var rng = RNG(s: 42)
        var c = enabled()
        var worst = 0.0
        var lastBeat: Double?
        for b in beats(200, bpm: { _ in 128 }) {
            let lost = b.index > 0 && Double.random(in: 0..<1, using: &rng) < 0.3
            // Up to 8 ms of jitter, and a 40 ms hiccup now and then. The very first beat is one of the late ones.
            let spike = b.index == 0 || Double.random(in: 0..<1, using: &rng) < 0.05
            let delay = spike ? 0.040 : Double.random(in: 0...0.008, using: &rng)
            if !lost { c.observe(report(b, delay: delay), current: audio) }
            c.update(now: b.time + 0.1)
            if b.index > 40 { worst = max(worst, abs(phaseErrorMs(c.clock(), b))) }
            let x = c.clock().beat(at: b.time + 0.1)
            if let lastBeat { XCTAssertEqual(x - lastBeat, 1, accuracy: 0.1, "no skipped or repeated beats") }
            lastBeat = x
            XCTAssertEqual(c.clock().beatInBar(at: b.time + 0.1), b.index % 4)
        }
        print(String(format: "External clock, jitter + 30%% loss: worst phase error %.1f ms", worst))
        XCTAssertLessThan(worst, 15)
    }

    func testFollowsTempoRamps() {
        var c = enabled()
        var worst = 0.0
        let ramp: (Int) -> Double = { i in
            switch i {
            case ..<16: 120
            case ..<48: 120 + Double(i - 16) * 15 / 32
            case ..<80: 135 - Double(i - 48) * 15 / 32
            default: 120
            }
        }
        for b in beats(112, bpm: ramp) {
            c.observe(report(b), current: audio)
            XCTAssertEqual(c.clock().bpm, b.bpm, accuracy: 1e-9)
            worst = max(worst, abs(phaseErrorMs(c.clock(), b)))
        }
        print(String(format: "External clock, tempo ramp: worst phase error %.1f ms", worst))
        XCTAssertLessThan(worst, 15)
    }

    func testAJumpNeedsConfirmation() {
        var c = enabled()
        let b = beats(24) { _ in 120 }
        for x in b[..<16] { c.observe(report(x), current: audio) }
        // Hot cue: the grid moves by half a beat and the bar restarts.
        let j0 = TrueBeat(time: b[16].time - 0.25, bpm: 120, index: 0)
        let j1 = TrueBeat(time: j0.time + 0.5, bpm: 120, index: 1)
        c.observe(report(j0), current: audio)
        XCTAssertEqual(phaseErrorMs(c.clock(), b[15]), 0, accuracy: 1, "one odd report must not move the clock")
        c.observe(report(j1), current: audio)
        XCTAssertEqual(phaseErrorMs(c.clock(), j1), 0, accuracy: 1)
        XCTAssertEqual(c.clock().beatInBar(at: j1.time + 0.01), 1)
    }

    func testShortLoopsDoNotScrambleTheBar() {
        var c = enabled()
        for b in beats(40, bpm: { _ in 126 }) {
            // From beat 16 on a one-beat loop repeats beat 3 of the bar.
            c.observe(report(b, position: b.index < 16 ? nil : 2), current: audio)
            XCTAssertEqual(c.clock().beatInBar(at: b.time + 0.05), b.index % 4)
        }
    }

    func testABarCorrectionIsAcceptedAfterAWholeBar() {
        var c = enabled()
        for b in beats(32, bpm: { _ in 126 }) {
            c.observe(report(b, position: (b.index + (b.index < 16 ? 0 : 2)) % 4), current: audio)
        }
        XCTAssertEqual(c.clock().beatInBar(at: beats(32, bpm: { _ in 126 })[31].time + 0.05), (31 + 2) % 4)
    }

    func testHoldsThenFallsBackWhenBeatsStop() {
        var c = enabled()
        let b = beats(9) { _ in 120 }
        for x in b { c.observe(report(x), current: audio) }
        let end = b[8].time
        c.update(now: end + 1.0)
        XCTAssertEqual(c.state, .following)
        c.update(now: end + 2.0)
        XCTAssertEqual(c.state, .holding)
        XCTAssertTrue(c.isDriving)
        XCTAssertEqual(c.clock().beat(at: end + 2) - c.clock().beat(at: end), 4, accuracy: 1e-6)
        c.update(now: end + 5.1)
        XCTAssertEqual(c.state, .searching)
        XCTAssertFalse(c.isDriving)
    }

    func testSwitchingPlayerReanchorsAtOnceWithoutLosingCount() {
        var c = enabled()
        let a = beats(16) { _ in 126 }
        for x in a { c.observe(report(x), current: audio) }
        let t = a[15].time + 0.2
        let before = c.clock()
        c.observe(TimingObservation(time: t, bpm: 130, position: 0, sourceID: 2), current: before)
        XCTAssertEqual(c.clock().bpm, 130)
        XCTAssertEqual(c.clock().beatInBar(at: t + 0.01), 0)
        XCTAssertEqual(c.clock().beat(at: t), before.beat(at: t), accuracy: 0.51)
        XCTAssertEqual(c.clock().bar(at: t), before.bar(at: t), accuracy: 0.7)
    }

    func testOperatorControls() {
        var c = enabled()
        let b = beats(24) { _ in 120 }
        for x in b[..<8] { c.observe(report(x), current: audio) }

        // Nudge stays on top of the source.
        c.nudge(beats: 0.1)
        for x in b[8..<12] { c.observe(report(x), current: audio) }
        XCTAssertEqual(phaseErrorMs(c.clock(), b[11]), 50, accuracy: 1)
        c.nudge(beats: -0.1)

        // "1" moves the downbeat, and the source doesn't move it back.
        c.resyncDownbeat(at: b[11].time + 0.02)
        for x in b[12..<20] { c.observe(report(x), current: audio) }
        XCTAssertEqual(c.clock().beatInBar(at: b[19].time + 0.01), 0)

        // Only the first tap of a series moves it, and taps leave the tempo alone.
        c.tap(at: b[18].time)
        c.tap(at: b[19].time)
        XCTAssertEqual(c.clock().beatInBar(at: b[18].time + 0.01), 0)
        XCTAssertEqual(c.clock().bpm, 120)

        // ÷2 keeps following at half tempo, with beats on the source's beats.
        c.scaleTempo(0.5, at: b[19].time + 0.01)
        for x in b[20...] { c.observe(report(x), current: audio) }
        XCTAssertEqual(c.clock().bpm, 60)
        let half = c.clock().beat(at: b[22].time)
        XCTAssertEqual(half, half.rounded(), accuracy: 0.01)
        c.scaleTempo(2, at: b[23].time + 0.01)
        XCTAssertEqual(c.clock().bpm, 120)
    }

    func testLockFreezesAndUnlockPicksUpAgain() {
        var c = enabled()
        let b = beats(8) { _ in 120 }
        for x in b { c.observe(report(x), current: audio) }
        c.setLocked(true)
        let frozen = c.clock()
        c.observe(TimingObservation(time: b[7].time + 0.3, bpm: 140, position: 1), current: frozen)
        c.update(now: b[7].time + 60)
        XCTAssertEqual(c.clock(), frozen)
        XCTAssertEqual(c.state, .locked)
        c.setLocked(false)
        c.resume(at: b[7].time + 60)
        c.observe(TimingObservation(time: b[7].time + 60.3, bpm: 140, position: 1), current: frozen)
        XCTAssertEqual(c.clock().bpm, 140)
        XCTAssertEqual(c.state, .following)
    }

    func testIgnoresNonsense() {
        var c = enabled()
        for o in [TimingObservation(time: .nan, bpm: 120, position: 0), TimingObservation(time: 1, bpm: .infinity, position: 0),
                  TimingObservation(time: 1, bpm: 0, position: 0), TimingObservation(time: 1, bpm: 120, position: 4),
                  TimingObservation(time: 1, bpm: 120, position: -1), TimingObservation(time: 1, bpm: 120, position: .nan)] {
            c.observe(o, current: audio)
        }
        XCTAssertEqual(c.state, .searching)
        var off = ExternalClock()
        off.observe(TimingObservation(time: 1, bpm: 120, position: 0), current: audio)
        XCTAssertEqual(off.state, .off)
    }

    /// The whole analysis pipeline: a 126 BPM test beat is audible while external beats arrive half a beat off it.
    func testPipelineUsesTheSourceAndReturnsToAudio() {
        let sr = 48000.0, hop = HopAnalyzer.hopSize, start = 9000.0, period = 60.0 / 126
        let analyzer = HopAnalyzer(sampleRate: sr)
        analyzer.apply(.externalEnabled(true))
        var synth = TestBeatSynth(bpm: 126, sampleRate: sr)
        var buf = [Float](repeating: 0, count: hop)
        var nextBeat = 0
        var last: (t: Double, beat: Double)?
        var kickWhileFollowing: Float = 0
        var f = AudioFrame()
        for h in 0..<Int(14 * sr) / hop {
            let t = start + Double(h * hop) / sr
            while nextBeat < 14, start + (Double(nextBeat) + 0.5) * period <= t {     // 14 beats ≈ 6.7 s
                analyzer.apply(.external(TimingObservation(time: start + (Double(nextBeat) + 0.5) * period, bpm: 126,
                                                           position: Double(nextBeat % 4))))
                nextBeat += 1
            }
            buf.withUnsafeMutableBufferPointer { synth.render(into: $0.baseAddress!, count: hop) }
            f = buf.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            if let last {
                let expected = (f.time - last.t) / period
                XCTAssertEqual(f.beat - last.beat, expected, accuracy: 0.55, "beat count jumped at \(f.time - start) s")
            }
            last = (f.time, f.beat)
            if analyzer.external.state == .following {
                XCTAssertTrue(f.externalPlaying)
                XCTAssertTrue(f.hasTempo)
                kickWhileFollowing = max(kickWhileFollowing, f.kick)
                let x = f.clock.beat(at: start + 0.5 * period)
                XCTAssertEqual(x, x.rounded(), accuracy: 0.02, "phase must be the source's, not the audio's")
            }
        }
        XCTAssertGreaterThan(kickWhileFollowing, 0.8, "bands and kick still come from the audio")
        XCTAssertEqual(analyzer.external.state, .searching)
        XCTAssertFalse(f.externalPlaying)
        XCTAssertEqual(f.bpm, 126, accuracy: 0.6)
        let x = f.clock.beat(at: start + 20 * period)
        XCTAssertEqual(x, x.rounded(), accuracy: 0.08, "after the fallback the phase is the audio's")
    }

    /// No audio at all: when the beats stop, the last tempo carries on.
    func testFallbackWithoutAudioKeepsTheTempo() {
        let analyzer = HopAnalyzer()
        analyzer.apply(.externalEnabled(true))
        for i in 0..<8 {
            analyzer.apply(.external(TimingObservation(time: 100 + Double(i) * 0.5, bpm: 120, position: Double(i % 4))))
        }
        let before = analyzer.idleFrame(decay: 0.85, now: 103.6).clock
        let after = analyzer.idleFrame(decay: 0.85, now: 110)
        XCTAssertEqual(analyzer.external.state, .searching)
        XCTAssertTrue(after.hasTempo)
        XCTAssertEqual(after.clock.bpm, 120)
        XCTAssertEqual(after.clock.beat(at: 110), before.beat(at: 110), accuracy: 1e-6)
        XCTAssertEqual(after.clock.beatInBar(at: 104.01), 0)
    }

    func testLatencyAppliesToTheExternalClock() {
        let analyzer = HopAnalyzer()
        analyzer.apply(.externalEnabled(true))
        analyzer.apply(.latencyMs(80))
        analyzer.apply(.external(TimingObservation(time: 100, bpm: 120, position: 0)))
        let c = analyzer.idleFrame(decay: 0.85, now: 100.1).clock
        let x = c.beat(at: 100.08)
        XCTAssertEqual(x, x.rounded(), accuracy: 1e-6)
    }
}
