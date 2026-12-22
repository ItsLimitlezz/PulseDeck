import XCTest
import PulseCore
@testable import PulseAudio

/// The microphone profile in simulated rooms (see `RoomSimulator`). The
/// thresholds are the targets for the feature; do not loosen them to pass, tune
/// `RoomTuning` or state the limit instead.
final class RoomListenerTests: XCTestCase {

    // MARK: Beat tracking

    func testFourOnTheFloorInRooms() {
        for track in [RoomTrack.house, .techno] {
            for rt in [0.4, 0.8, 1.5] {
                let c = RoomCondition(track: track, rt60: rt, snr: 10)
                let s = RoomRun.score(c, analyzer: RoomRun.analyzer(c, room: true))
                print(RoomReportTests.line("\(track.rawValue) \(rt)/10", "mic ", s))
                XCTAssertGreaterThan(s.good, 0.9, "\(track) RT60 \(rt)")
                XCTAssertEqual(s.falseSections, 0, "false sections: \(track) RT60 \(rt)")
            }
        }
    }

    /// Kicks blurred by a big, hard room: only the rhythm shows that music plays.
    func testVeryEchoeyRooms() {
        for track in [RoomTrack.house, .techno] {
            for (rt, seed) in [(1.5, 3), (2.2, 3)] as [(Double, UInt64)] {
                let c = RoomCondition(track: track, rt60: rt, snr: 5, seed: seed)
                XCTAssertGreaterThan(RoomRun.score(c, analyzer: RoomRun.analyzer(c, room: true)).good, 0.9, "\(track) RT60 \(rt)")
            }
        }
    }

    func testQuietAndClippedInputStillTracks() {
        for c in [RoomCondition(levelDb: -50), RoomCondition(overloadDb: 12)] {
            let s = RoomRun.score(c, analyzer: RoomRun.analyzer(c, room: true))
            XCTAssertGreaterThan(s.good, 0.9, "level \(c.levelDb) overload \(c.overloadDb)")
        }
    }

    // MARK: Start and stop

    func testMusicStopsWhileTheCrowdGoesOn() {
        for snr in [20.0, 10, 5] {
            let c = RoomCondition(snr: snr, seconds: 50, musicFrom: 6, musicTo: 26)
            let r = RoomRun.stop(c, analyzer: RoomRun.analyzer(c, room: true))
            XCTAssertEqual(r.falseStart, 0, "crowd taken for music, SNR \(snr)")
            XCTAssertLessThan(r.heardAfter ?? 99, 3, "music not heard, SNR \(snr)")
            XCTAssertEqual(r.dropouts, 0, "blackout during the music, SNR \(snr)")
            XCTAssertLessThan(r.stoppedAfter ?? 99, 6, "stop not noticed, SNR \(snr)")
            XCTAssertLessThan(r.blackAfter ?? 99, 8, "no fade to black, SNR \(snr)")
        }
    }

    func testStopWithoutALearnedAmbience() {
        // Started mid-song. Quiet crowd: the fall is obvious. Loud crowd: only the missing kick tells.
        let quiet = RoomCondition(snr: 20, seconds: 80, musicTo: 20)
        let a = RoomRun.stop(quiet, analyzer: RoomRun.analyzer(quiet, room: true))
        XCTAssertLessThan(a.heardAfter ?? 99, 3)
        XCTAssertEqual(a.dropouts, 0)
        XCTAssertLessThan(a.stoppedAfter ?? 99, 6)
        let loud = RoomCondition(snr: 5, seconds: 80, musicTo: 20)
        let b = RoomRun.stop(loud, analyzer: RoomRun.analyzer(loud, room: true))
        XCTAssertEqual(b.dropouts, 0)
        XCTAssertLessThan(b.stoppedAfter ?? 99, RoomTuning.unknownPatience + 5)
    }

    func testCrowdAloneIsNotMusic() {
        for seed: UInt64 in [1, 2, 3, 5, 9] {
            let crowd = Room.smallMic(Room.crowd(seconds: 30, seed: seed)).map { $0 * 0.03 }
            var on = 0
            RoomRun.frames(crowd, analyzer: RoomRun.analyzer(RoomCondition(), room: true)) { f, _ in
                if f.hasSignal { on += 1 }
            }
            XCTAssertEqual(on, 0, "crowd \(seed) taken for music")
        }
    }

    func testBreakdownAndDropInARoom() {
        let parts: [TrackSynth.Part] = Array(repeating: .groove, count: 12) + Array(repeating: .breakdown, count: 6)
            + Array(repeating: .buildup, count: 8) + Array(repeating: .groove, count: 8)
        var synth = TrackSynth(bpm: 128, bars: parts)
        var dry = [Float](repeating: 0, count: synth.totalSamples)
        dry.withUnsafeMutableBufferPointer { synth.render(into: $0.baseAddress!, count: $0.count) }
        let c = RoomCondition(track: .house, rt60: 0.8, snr: 15, seconds: Double(dry.count) / Room.sampleRate)
        let bar = 4 * synth.period
        var drops = Set<Double>(), early = 0, off = 0
        RoomRun.frames(c.render(dry: dry), analyzer: RoomRun.analyzer(c, room: true)) { f, t in
            if f.lastDropTime > 0 { drops.insert(f.lastDropTime) }
            if t < 12 * bar, f.section != .normal { early += 1 }
            if t > 5, !f.hasSignal { off += 1 }
        }
        XCTAssertEqual(early, 0, "false section in the groove")
        XCTAssertEqual(off, 0, "the breakdown counted as stopped")
        XCTAssertEqual(drops.count, 1, "drops: \(drops.sorted())")
        // Echo hides the first kick after the build-up, so the drop may be called on the second one.
        XCTAssertGreaterThan(drops.first ?? 0, RoomRun.start + 26 * bar - 0.1)
        XCTAssertLessThan(drops.first ?? .infinity, RoomRun.start + 26 * bar + synth.period + 0.1)
    }

    // MARK: Gain

    /// The gain must not touch the beat envelope or the stop detection: same input, any gain, same result.
    func testGainNeverChangesBeatsOrStopDetection() {
        let c = RoomCondition(seconds: 40, musicFrom: 5, musicTo: 25)
        let audio = c.render()
        func run(_ g: MicGain) -> [[Double]] {
            var out: [[Double]] = []
            RoomRun.frames(audio, analyzer: RoomRun.analyzer(c, room: true, gain: g)) { f, _ in
                out.append([Double(f.onset), Double(f.kick), f.bpm, f.clock.t0, f.hasSignal ? 1 : 0, Double(f.sectionRaw)])
            }
            return out
        }
        let auto = run(MicGain(automatic: true))
        XCTAssertEqual(auto, run(MicGain(manualDb: 0, automatic: false)))
        XCTAssertEqual(auto, run(MicGain(manualDb: 30, automatic: false)))
        XCTAssertGreaterThan(auto.map { $0[1] }.max() ?? 0, 0.8, "kick envelope")
    }

    func testAutoGainFollowsTheMusicSlowly() {
        let c = RoomCondition(levelDb: -50, seconds: 30, musicTo: 20)
        var gains: [Double] = []
        RoomRun.frames(c.render(), analyzer: RoomRun.analyzer(c, room: true)) { f, _ in gains.append(Double(f.inputGainDb)) }
        let hop = Double(HopAnalyzer.hopSize) / Room.sampleRate
        let steps = zip(gains.dropFirst(), gains).map { abs($0 - $1) }
        XCTAssertLessThanOrEqual(steps.max() ?? 99, RoomTuning.autoFirstRateDb * hop + 1e-4)
        XCTAssertEqual(gains[Int(18 / hop)], 30, accuracy: 4, "−50 dBFS music + crowd should be brought to about −20")
        // It must not turn the crowd up after the music.
        XCTAssertEqual(gains.last ?? 99, gains[Int(24 / hop)], accuracy: 0.01)
    }

    func testClipIndicator() {
        func clipTime(_ c: RoomCondition) -> Double {
            var t = 0.0
            RoomRun.frames(c.render(), analyzer: RoomRun.analyzer(c, room: true)) { f, _ in t = max(t, f.inputClipTime) }
            return t
        }
        XCTAssertEqual(clipTime(RoomCondition(seconds: 6)), 0)
        XCTAssertGreaterThan(clipTime(RoomCondition(overloadDb: 6, seconds: 6)), 0)
    }

    func testSilentMicrophone() {
        var last = AudioFrame()
        RoomRun.frames([Float](repeating: 0, count: 48000 * 5), analyzer: RoomRun.analyzer(RoomCondition(), room: true)) { f, _ in last = f }
        XCTAssertFalse(last.hasSignal)
        XCTAssertFalse(last.hasTempo)
        XCTAssertEqual(last.kick, 0)
    }

    // MARK: Other sources

    /// Going through the microphone profile and back leaves nothing behind for the other sources.
    func testLineProfileIsUntouched() {
        let c = RoomCondition(seconds: 12)
        let audio = c.render()
        func run(_ a: HopAnalyzer) -> [[Double]] {
            var out: [[Double]] = []
            RoomRun.frames(audio, analyzer: a) { f, _ in
                out.append([Double(f.onset), Double(f.kick), Double(f.level), Double(f.bass), f.bpm, f.clock.t0,
                            Double(f.confidence), f.loudTime, f.hasSignal ? 1 : 0])
            }
            return out
        }
        let used = RoomRun.analyzer(c, room: true, gain: MicGain(manualDb: 20, automatic: false))
        RoomRun.frames(Array(audio.prefix(48000 * 4)), analyzer: used) { _, _ in }
        used.resetSignalState()
        used.apply(.profile(.line))
        XCTAssertEqual(run(used), run(RoomRun.analyzer(c, room: false)))
    }
}
