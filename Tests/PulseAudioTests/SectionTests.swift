import XCTest
import PulseCore
@testable import PulseAudio

/// Synthetic EDM arrangement rendered sample by sample at 48 kHz.
struct TrackSynth {
    enum Part { case groove, halfTimeGroove, breakdown, buildup, gap }

    let bpm: Double
    let sampleRate = 48000.0
    /// Part of each bar (index = bar number).
    let bars: [Part]
    /// Build-up progress per bar (0…1 over the build-up bars).
    let buildupProgress: [Double]
    /// Louder sub bass in half-time grooves (dubstep drop).
    let heavySub: Bool

    private var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
    private var hatHP: Biquad
    private var clapBP: Biquad
    private var snareBP: Biquad
    private var riserBP: Biquad
    private var padLP: Biquad
    private var sample = 0

    init(bpm: Double, bars: [Part], heavySub: Bool = false) {
        self.bpm = bpm
        self.bars = bars
        self.heavySub = heavySub
        var progress = [Double](repeating: 0, count: bars.count)
        var i = 0
        while i < bars.count {
            if bars[i] == .buildup {
                var j = i
                while j < bars.count, bars[j] == .buildup { j += 1 }
                for k in i..<j { progress[k] = Double(k - i) / Double(j - i) }
                i = j
            } else { i += 1 }
        }
        buildupProgress = progress
        hatHP = .highPass(7000, q: 0.707, sampleRate: 48000)
        clapBP = .bandPass(1500, q: 0.8, sampleRate: 48000)
        snareBP = .bandPass(2000, q: 0.7, sampleRate: 48000)
        riserBP = .bandPass(400, q: 1.5, sampleRate: 48000)
        padLP = .lowPass(300, q: 0.9, sampleRate: 48000)
    }

    var period: Double { 60 / bpm }
    var totalSamples: Int { Int(Double(bars.count) * 4 * period * sampleRate) }

    private mutating func noise() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng >> 11) / Double(1 << 52) - 1
    }

    private static func retune(_ b: inout Biquad, _ n: Biquad) {
        b.b0 = n.b0; b.b1 = n.b1; b.b2 = n.b2; b.a1 = n.a1; b.a2 = n.a2
    }

    private func kick(_ tk: Double) -> Double {
        let ph = 2 * Double.pi * (48 * tk + 110 * 0.03 * (1 - exp(-tk / 0.03)))
        return 0.8 * exp(-tk / 0.11) * sin(ph)
    }

    mutating func render(into out: UnsafeMutablePointer<Float>, count: Int) {
        let sr = sampleRate
        let p = period
        for i in 0..<count {
            let t = Double(sample) / sr
            sample += 1
            let beatPos = t / p
            let barIndex = min(bars.count - 1, Int(beatPos / 4))
            let beatInBar = Int(beatPos) % 4
            let ph = beatPos - beatPos.rounded(.down)       // phase within the beat
            let tb = ph * p                                  // seconds since the beat
            let part = bars[barIndex]
            let barPhase = (beatPos / 4) - Double(Int(beatPos / 4))
            let n1 = noise(), n2 = noise(), n3 = noise(), n4 = noise()
            if sample % 256 == 0, part == .buildup {
                let prog = buildupProgress[barIndex] + barPhase / Double(max(1, bars.filter { $0 == .buildup }.count))
                Self.retune(&riserBP, .bandPass(400 * pow(20, prog), q: 1.5, sampleRate: sr))
                Self.retune(&padLP, .lowPass(300 * pow(20, prog), q: 0.9, sampleRate: sr))
            }
            let hat = hatHP.process(n1)
            let clapN = clapBP.process(n2)
            let snareN = snareBP.process(n3)
            let riserN = riserBP.process(n4)
            let saw = 2 * ((110 * t) - (110 * t).rounded(.down)) - 1
            let padSaw = padLP.process(saw)
            let chord = (sin(2 * .pi * 220 * t) + sin(2 * .pi * 277.18 * t) + sin(2 * .pi * 329.63 * t) + sin(2 * .pi * 440 * t)) * 0.05

            var s = 0.0
            switch part {
            case .groove:
                s += kick(tb)
                if ph >= 0.5 {
                    let tt = (ph - 0.5) * p
                    s += 0.45 * min(1, tt / 0.005) * exp(-tt / 0.15) * sin(2 * .pi * 55 * tt)
                    s += 0.2 * exp(-tt / 0.03) * hat
                }
                if beatInBar % 2 == 1 { s += 0.4 * exp(-tb / 0.08) * clapN }
                s += 0.3 * chord
            case .halfTimeGroove:
                if beatInBar == 0 { s += kick(tb) }
                if beatInBar == 2 { s += 0.6 * exp(-tb / 0.12) * clapN }
                let t8 = (ph < 0.5 ? ph : ph - 0.5) * p
                s += 0.15 * exp(-t8 / 0.03) * hat
                let wob = 0.6 + 0.4 * sin(2 * .pi * beatPos / 2)
                s += (heavySub ? 0.55 : 0.35) * wob * sin(2 * .pi * 45 * t)
            case .breakdown:
                s += chord * 1.4
            case .buildup:
                let prog = buildupProgress[barIndex]
                let barsIn = Int((prog * 8).rounded())
                let perBeat = barsIn < 2 ? 1.0 : barsIn < 4 ? 2.0 : barsIn < 6 ? 4.0 : 8.0
                let sub = ph * perBeat
                let ts = (sub - sub.rounded(.down)) * p / perBeat
                let amp = 0.25 + 0.2 * prog
                s += amp * exp(-ts / 0.035) * snareN
                let q = prog + barPhase / 8
                s += (0.02 + 0.25 * q * q) * riserN
                s += 0.25 * padSaw + chord
            case .gap:
                s += 1e-4 * n1
            }
            out[i] = Float(max(-1, min(1, s)))
        }
    }
}

/// One analysed hop.
struct SectionSample {
    var time: Double
    var section: SongSection
    var buildup: Float
    var lastDrop: Double
    var bpm: Double
    var hasTempo: Bool
    var energy: Float
}

final class SectionTests: XCTestCase {
    static let start = 912_345.25

    /// Runs a whole track through `HopAnalyzer`; returns per-hop samples.
    private func analyse(_ synth: inout TrackSynth, bpmRange: ClosedRange<Double> = 80...160,
                         sensitivity: Double = 0.5, hold: Bool = true) -> [SectionSample] {
        let hop = HopAnalyzer.hopSize
        let analyzer = HopAnalyzer(sampleRate: synth.sampleRate, bpmRange: bpmRange)
        analyzer.setSectionOptions(holdTempo: hold, sensitivity: sensitivity)
        var buf = [Float](repeating: 0, count: hop)
        var out: [SectionSample] = []
        let hops = synth.totalSamples / hop
        out.reserveCapacity(hops)
        for h in 0..<hops {
            buf.withUnsafeMutableBufferPointer { synth.render(into: $0.baseAddress!, count: hop) }
            let t = Self.start + Double(h * hop) / synth.sampleRate
            let f = buf.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            out.append(SectionSample(time: f.time, section: f.section, buildup: f.buildup,
                                     lastDrop: f.lastDropTime, bpm: f.bpm, hasTempo: f.hasTempo, energy: f.energy))
        }
        return out
    }

    /// Logs every section change.
    private func transitions(_ s: [SectionSample], period: Double) -> String {
        var log: [String] = []
        var prev = SongSection.normal
        for x in s where x.section != prev {
            let beat = (x.time - Self.start) / period
            log.append(String(format: "bar %.2f %@", beat / 4, x.section.displayName))
            prev = x.section
        }
        return log.joined(separator: " → ")
    }

    func testEDMBreakdownBuildupDrop() {
        let bpm = 128.0
        let parts: [TrackSynth.Part] = Array(repeating: .groove, count: 16) + Array(repeating: .breakdown, count: 8)
            + Array(repeating: .buildup, count: 8) + Array(repeating: .groove, count: 16)
        var synth = TrackSynth(bpm: bpm, bars: parts)
        let p = synth.period, bar = 4 * p
        // The last beat of the build-up is near-silence (gap before the drop).
        let gapStartBeat = 32 * 4 - 1
        let samples = analyseWithGap(&synth, gapBeat: gapStartBeat)
        let bdStart = Self.start + 16 * bar
        let buStart = Self.start + 24 * bar
        let drop = Self.start + 32 * bar
        print("EDM 128 sections: " + transitions(samples, period: p))

        // Intro groove: nothing but normal.
        XCTAssertTrue(samples.filter { $0.time < bdStart }.allSatisfy { $0.section == .normal }, "false section in intro")
        // Breakdown within 2 bars.
        let firstQuiet = samples.first { $0.time >= bdStart && ($0.section == .breakdown || $0.section == .buildup) }
        XCTAssertNotNil(firstQuiet)
        let bdLatency = ((firstQuiet?.time ?? .infinity) - bdStart) / bar
        XCTAssertLessThan(bdLatency, 2, "breakdown latency (bars)")
        // Build-up detected during the build-up, progress rising past 0.7 before the drop.
        let firstBuild = samples.first { $0.section == .buildup }
        XCTAssertNotNil(firstBuild)
        let buLatency = ((firstBuild?.time ?? .infinity) - buStart) / bar
        XCTAssertGreaterThan(firstBuild?.time ?? 0, buStart - bar)
        let preDrop = samples.filter { $0.time < drop && $0.section == .buildup }
        let maxProgress = preDrop.map(\.buildup).max() ?? 0
        XCTAssertGreaterThan(maxProgress, 0.7)
        var monotonic = true
        for (a, b) in zip(preDrop, preDrop.dropFirst()) where b.buildup < a.buildup - 1e-6 { monotonic = false }
        XCTAssertTrue(monotonic, "build-up progress must not decrease")
        // Gap keeps .buildup (no flip to breakdown in the last beat).
        XCTAssertTrue(samples.filter { $0.time > drop - p + 0.05 && $0.time < drop }.allSatisfy { $0.section == .buildup },
                      "gap before the drop must stay in build-up")
        // Drop: detected within 1 beat, timed within ±60 ms.
        let firstDrop = samples.first { $0.section == .drop }
        XCTAssertNotNil(firstDrop)
        let detectDelay = (firstDrop?.time ?? .infinity) - drop
        let dropErr = (firstDrop?.lastDrop ?? 0) - drop
        XCTAssertLessThan(detectDelay, p)
        XCTAssertGreaterThan(detectDelay, -0.05)
        XCTAssertLessThan(abs(dropErr), 0.060)
        // Exactly one drop; post-drop groove normal after the 4-bar drop section.
        let dropTimes = Set(samples.map(\.lastDrop).filter { $0 > 0 })
        XCTAssertEqual(dropTimes.count, 1, "false drops: \(dropTimes.sorted())")
        XCTAssertTrue(samples.filter { $0.time > drop + 4.2 * bar }.allSatisfy { $0.section == .normal }, "false section after drop")
        // Tempo held through the breakdown / build-up.
        let held = samples.filter { $0.time >= bdStart && $0.time < drop + bar }
        let worst = held.map { abs($0.bpm - bpm) }.max() ?? 99
        XCTAssertLessThan(worst, 0.3)
        print(String(format: "EDM 128: breakdown latency %.2f bars, build-up detected %+.2f bars after its start, max progress %.2f, drop detected %+.1f ms after the downbeat, lastDropTime error %+.1f ms, worst BPM error in breakdown %.3f",
                     bdLatency, buLatency, maxProgress, detectDelay * 1000, dropErr * 1000, worst))
    }

    /// Same as `analyse`, but silences beat `gapBeat` (near-silence before the drop).
    private func analyseWithGap(_ synth: inout TrackSynth, gapBeat: Int, bpmRange: ClosedRange<Double> = 80...160) -> [SectionSample] {
        let hop = HopAnalyzer.hopSize
        let analyzer = HopAnalyzer(sampleRate: synth.sampleRate, bpmRange: bpmRange)
        analyzer.setSectionOptions(holdTempo: true, sensitivity: 0.5)
        var buf = [Float](repeating: 0, count: hop)
        var out: [SectionSample] = []
        let gapA = Int(Double(gapBeat) * synth.period * synth.sampleRate)
        let gapB = Int(Double(gapBeat + 1) * synth.period * synth.sampleRate)
        for h in 0..<(synth.totalSamples / hop) {
            buf.withUnsafeMutableBufferPointer { synth.render(into: $0.baseAddress!, count: hop) }
            for i in 0..<hop where (gapA..<gapB).contains(h * hop + i) { buf[i] = Float((h * hop + i) * 7919 % 201 - 100) * 1e-6 }
            let t = Self.start + Double(h * hop) / synth.sampleRate
            let f = buf.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            out.append(SectionSample(time: f.time, section: f.section, buildup: f.buildup,
                                     lastDrop: f.lastDropTime, bpm: f.bpm, hasTempo: f.hasTempo, energy: f.energy))
        }
        return out
    }

    func testSteadyGrooveHasNoSections() {
        var synth = TrackSynth(bpm: 124, bars: Array(repeating: .groove, count: 64))
        let samples = analyse(&synth)
        let bad = samples.filter { $0.section != .normal }
        print("Steady 64 bars: " + (transitions(samples, period: synth.period).isEmpty ? "no section changes" : transitions(samples, period: synth.period)))
        XCTAssertTrue(bad.isEmpty, "false sections: \(transitions(samples, period: synth.period))")
        XCTAssertTrue(samples.allSatisfy { $0.lastDrop == 0 })
        XCTAssertGreaterThan(samples.last?.energy ?? 0, 0.7)
    }

    func testDubstepHalfTimeDrop() {
        let bpm = 140.0
        let parts: [TrackSynth.Part] = Array(repeating: .halfTimeGroove, count: 16) + Array(repeating: .breakdown, count: 8)
            + Array(repeating: .buildup, count: 8) + Array(repeating: .halfTimeGroove, count: 16)
        var synth = TrackSynth(bpm: bpm, bars: parts, heavySub: true)
        let p = synth.period, bar = 4 * p
        let samples = analyseWithGap(&synth, gapBeat: 32 * 4 - 1)
        let drop = Self.start + 32 * bar
        print("Dubstep 140 sections: " + transitions(samples, period: p) + String(format: " (bpm at end %.2f)", samples.last?.bpm ?? 0))
        XCTAssertTrue(samples.filter { $0.time < Self.start + 16 * bar }.allSatisfy { $0.section == .normal }, "false section in intro")
        let firstDrop = samples.first { $0.section == .drop }
        XCTAssertNotNil(firstDrop, "dubstep drop not detected")
        let delay = (firstDrop?.time ?? .infinity) - drop
        let err = (firstDrop?.lastDrop ?? 0) - drop
        XCTAssertLessThan(delay, p)
        XCTAssertLessThan(abs(err), 0.060)
        print(String(format: "Dubstep 140: drop detected %+.1f ms after the downbeat, lastDropTime error %+.1f ms", delay * 1000, err * 1000))
    }

    func testSensitivityExtremesStillWork() {
        let parts: [TrackSynth.Part] = Array(repeating: .groove, count: 12) + Array(repeating: .breakdown, count: 6)
            + Array(repeating: .buildup, count: 8) + Array(repeating: .groove, count: 8)
        for sens in [0.0, 1.0] {
            var synth = TrackSynth(bpm: 126, bars: parts)
            let bar = 4 * synth.period
            let samples = analyse(&synth, sensitivity: sens)
            let drop = Self.start + 26 * bar
            print(String(format: "Sensitivity %.1f: ", sens) + transitions(samples, period: synth.period))
            XCTAssertTrue(samples.filter { $0.time < Self.start + 12 * bar }.allSatisfy { $0.section == .normal })
            let d = samples.first { $0.section == .drop }
            XCTAssertNotNil(d, "no drop at sensitivity \(sens)")
            XCTAssertLessThan(abs((d?.lastDrop ?? 0) - drop), 0.06)
        }
    }

    func testOneBarKickOutFillsAreNotDrops() {
        let g = TrackSynth.Part.groove, f = TrackSynth.Part.breakdown
        let parts: [TrackSynth.Part] = Array(repeating: g, count: 12) + [f] + Array(repeating: g, count: 7) + [f] + Array(repeating: g, count: 8)
        var synth = TrackSynth(bpm: 128, bars: parts)
        let samples = analyse(&synth)
        print("1-bar fills: " + transitions(samples, period: synth.period))
        XCTAssertTrue(samples.allSatisfy { $0.section != .drop && $0.lastDrop == 0 }, "fill treated as a drop")
        XCTAssertTrue(samples.allSatisfy { $0.section == .normal }, "fill treated as a breakdown")
    }

    func testHoldCanBeDisabled() {
        let analyzer = HopAnalyzer()
        analyzer.setSectionOptions(holdTempo: false, sensitivity: 0.5)
        XCTAssertFalse(analyzer.holdTempoInBreakdowns)
        XCTAssertFalse(analyzer.tracker.isHeld)
    }
}
