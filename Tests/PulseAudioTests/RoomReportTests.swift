import XCTest
import PulseCore
@testable import PulseAudio

/// Tempo accuracy over one simulated recording, sampled every 0.25 s after `from`.
struct RoomScore {
    var hits = 0, count = 0
    var bpmErrors: [Double] = []
    var phaseErrors: [Double] = []
    /// Signed distance of our beat from the kick in ms (positive = we are late), BPM within 1 % only.
    var bias: [Double] = []
    var falseSections = 0
    /// First time from which the tempo stays within 1 % for 2 s.
    var lockTime: Double?

    /// Share of samples with BPM within 1 % and phase within 0.1 beat.
    var good: Double { Double(hits) / Double(max(1, count)) }
    static func percentile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * p))]
    }
    mutating func merge(_ o: RoomScore) {
        hits += o.hits; count += o.count; falseSections += o.falseSections
        bpmErrors += o.bpmErrors; phaseErrors += o.phaseErrors
        bias += o.bias
    }
}

enum RoomRun {
    static let start = 5_000.25

    static func frames(_ audio: [Float], analyzer: HopAnalyzer, _ body: (AudioFrame, Double) -> Void) {
        let hop = HopAnalyzer.hopSize
        audio.withUnsafeBufferPointer { p in
            for h in 0..<(p.count / hop) {
                let t = Double(h * hop) / Room.sampleRate
                let f = analyzer.process(hop: UnsafeBufferPointer(rebasing: p[(h * hop)..<((h + 1) * hop)]), startTime: start + t)
                body(f, t + Double(hop) / Room.sampleRate)
            }
        }
    }

    static func analyzer(_ c: RoomCondition, room: Bool, gain: MicGain = MicGain()) -> HopAnalyzer {
        let a = HopAnalyzer(sampleRate: Room.sampleRate, bpmRange: c.track.bpmRange)
        if room {
            a.apply(.profile(.room))
            a.apply(.micGain(gain))
        }
        return a
    }

    /// What happens when the music ends at `c.musicTo` while the crowd goes on.
    struct StopResult {
        /// Share of the time before `musicFrom` + 0.5 s with "music playing" (false starts).
        var falseStart = 0.0
        /// Seconds from the first beat until the music is recognised.
        var heardAfter: Double?
        /// Share of the music (after it was recognised) reported as stopped.
        var dropouts = 0.0
        /// Seconds from the end of the music until "stopped" and until the screens are black, for good.
        var stoppedAfter: Double?, blackAfter: Double?
    }

    static func stop(_ c: RoomCondition, analyzer: HopAnalyzer) -> StopResult {
        var r = StopResult()
        var before = 0, beforeOn = 0, during = 0, duringOff = 0
        let dynamics = DynamicsSettings()
        frames(c.render(), analyzer: analyzer) { f, t in
            if t < c.musicFrom {
                before += 1
                if f.hasSignal { beforeOn += 1 }
            } else if t < c.musicTo {
                if f.hasSignal, r.heardAfter == nil { r.heardAfter = t - c.musicFrom }
                if r.heardAfter != nil {
                    during += 1
                    if !f.hasSignal { duringOff += 1 }
                }
            } else {
                let black = Dynamics.evaluate(frame: f, settings: dynamics, at: f.time).brightness < 0.01
                if f.hasSignal { r.stoppedAfter = nil } else if r.stoppedAfter == nil { r.stoppedAfter = t - c.musicTo }
                if !black { r.blackAfter = nil } else if r.blackAfter == nil { r.blackAfter = t - c.musicTo }
            }
        }
        r.falseStart = Double(beforeOn) / Double(max(1, before))
        r.dropouts = Double(duringOff) / Double(max(1, during))
        return r
    }

    static func score(_ c: RoomCondition, analyzer: HopAnalyzer, from: Double = 12) -> RoomScore {
        var s = RoomScore()
        let p = c.track.period
        var next = from, okSince: Double?
        var section = SongSection.normal
        frames(c.render(), analyzer: analyzer) { f, t in
            let err = f.hasTempo ? abs(f.bpm - c.track.bpm) / c.track.bpm : 1
            if err < 0.01 { okSince = okSince ?? t } else { okSince = nil }
            if s.lockTime == nil, let o = okSince, t - o >= 2 { s.lockTime = o }
            if f.section != section { section = f.section; if section != .normal { s.falseSections += 1 } }
            guard t >= next else { return }
            next += 0.25
            // Distance between our beat grid and the true kick nearest to now.
            let k = ((t - c.musicFrom) / p).rounded()
            let b = f.clock.beat(at: start + c.musicFrom + k * p)
            let ph = f.hasTempo ? abs(b - b.rounded()) : 0.5
            s.count += 1
            s.bpmErrors.append(err * 100); s.phaseErrors.append(ph)
            if err < 0.01 { s.bias.append((b.rounded() - b) * p * 1000) }
            if err < 0.01, ph < 0.1 { s.hits += 1 }
        }
        return s
    }
}

/// Opt-in sweeps that print the before ("line" profile) / after ("mic" profile) tables.
///
///     PULSEDECK_ROOM_REPORT=1 swift test -c release -Xswiftc -enable-testing --filter RoomReportTests
///
/// "ok" = share of time (from 12 s on) with BPM within 1 % and the beat within 0.1 beat of the kick.
/// All tunable values are in `Sources/PulseAudio/RoomTuning.swift`.
final class RoomReportTests: XCTestCase {
    private func requireOptIn() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PULSEDECK_ROOM_REPORT"] == "1", "set PULSEDECK_ROOM_REPORT=1")
    }

    func testTempoReport() throws {
        try requireOptIn()
        var rows: [(String, (RoomTrack, UInt64) -> RoomCondition)] = []
        for rt in [0.0, 0.4, 0.8, 1.5] {
            for snr in [nil, 20, 10, 5, 0, -5] as [Double?] {
                rows.append((String(format: "RT60 %.1f  SNR %@", rt, snr.map { String(format: "%3.0f", $0) } ?? "  –"),
                             { RoomCondition(track: $0, rt60: rt, snr: snr, seed: $1) }))
            }
        }
        rows.append(("0.8 / 10, quiet −50 dBFS", { RoomCondition(track: $0, levelDb: -50, seed: $1) }))
        rows.append(("0.8 / 10, clipped +12 dB", { RoomCondition(track: $0, overloadDb: 12, seed: $1) }))
        rows.append(("0.8 / 10, mic cut 250 Hz", { RoomCondition(track: $0, lowCut: 250, seed: $1) }))
        for tracks in [[RoomTrack.house, .techno], [.hipHop, .drumAndBass]] {
            print("\n== \(tracks.map(\.rawValue).joined(separator: " + ")), 3 rooms and crowds each")
            for (name, make) in rows {
                for room in [false, true] {
                    var a = RoomScore()
                    for tr in tracks {
                        for seed: UInt64 in [1, 2, 3] {
                            let c = make(tr, seed)
                            a.merge(RoomRun.score(c, analyzer: RoomRun.analyzer(c, room: room)))
                        }
                    }
                    print(Self.line(name, room ? "mic " : "line", a))
                }
            }
        }
    }

    func testStopReport() throws {
        try requireOptIn()
        print("\n== Music stops, crowd continues (house). −: never")
        for intro in [6.0, 0.0] {
            for rt in [0.4, 0.8, 1.5] {
                for snr in [20.0, 10, 5, 0] {
                    for room in [false, true] {
                        let c = RoomCondition(rt60: rt, snr: snr, seconds: intro > 0 ? 50 : 80, musicFrom: intro, musicTo: intro + 20)
                        let r = RoomRun.stop(c, analyzer: RoomRun.analyzer(c, room: room))
                        func s(_ v: Double?) -> String { v.map { String(format: "%5.1f s", $0) } ?? "      −" }
                        let start = intro > 0 ? "crowd first" : "mid-song   "
                        let condition = String(format: "RT60 %.1f SNR %2.0f", rt, snr)
                        let shares = String(format: "false start %3.0f%%  dropouts %3.0f%%", r.falseStart * 100, r.dropouts * 100)
                        print("\(start) \(condition) \(room ? "mic " : "line") heard \(s(r.heardAfter))  stopped \(s(r.stoppedAfter))  black \(s(r.blackAfter))  \(shares)")
                    }
                }
            }
        }
    }

    static func line(_ name: String, _ profile: String, _ s: RoomScore) -> String {
        let title: String = name.padding(toLength: 26, withPad: " ", startingAt: 0)
        let numbers = String(format: "ok %3.0f%%  bpm err p50 %5.2f%% p90 %5.2f%%  phase p50 %.3f p90 %.3f  bias %+5.1f ms  sections %d", s.good * 100,
                     RoomScore.percentile(s.bpmErrors, 0.5), RoomScore.percentile(s.bpmErrors, 0.9),
                     RoomScore.percentile(s.phaseErrors, 0.5), RoomScore.percentile(s.phaseErrors, 0.9),
                     RoomScore.percentile(s.bias, 0.5), s.falseSections)
        return "\(title) \(profile) \(numbers)"
    }
}
