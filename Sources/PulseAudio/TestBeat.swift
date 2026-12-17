import Foundation
import PulseCore

/// Built-in synth: kick on every beat, closed hat on the 8th-note offbeat.
/// Sample 0 is a kick onset. Pure value type (used offline by tests too).
struct TestBeatSynth: Sendable {
    var bpm: Double
    let sampleRate: Double
    /// Position in beats within the current beat, 0..<1.
    private(set) var beatPhase = 0.0
    private var kickOsc = 0.0
    private var rng: UInt64 = 0x1234_5678_9ABC_DEF0
    private var hatHP = Biquad.highPass(7000, q: 0.707, sampleRate: 48000)

    init(bpm: Double, sampleRate: Double = 48000) {
        self.bpm = bpm
        self.sampleRate = sampleRate
        hatHP = .highPass(7000, q: 0.707, sampleRate: sampleRate)
    }

    @inline(__always) private mutating func noise() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng >> 11) / Double(1 << 52) - 1
    }

    mutating func render(into out: UnsafeMutablePointer<Float>, count: Int) {
        let sr = sampleRate
        let period = 60 / max(bpm, 1)
        let inc = 1 / (period * sr)
        for i in 0..<count {
            let tk = beatPhase * period
            let kEnv = exp(-tk / 0.11)
            let freq = 48 + 110 * exp(-tk / 0.03)
            kickOsc += 2 * Double.pi * freq / sr
            var s = 0.85 * kEnv * sin(kickOsc)
            let hn = hatHP.process(noise())
            if beatPhase >= 0.5 {
                let th = (beatPhase - 0.5) * period
                s += 0.35 * exp(-th / 0.022) * hn
            }
            out[i] = Float(s)
            beatPhase += inc
            if beatPhase >= 1 {
                beatPhase -= 1
                kickOsc = 0
            }
        }
    }
}

/// Silent test-beat source: a generator thread paced by the host clock renders
/// the synth and writes it, with exact host timestamps, into the capture sink
/// (nothing is played to the speakers).
///
/// Synchronization: `bpm` and `running` are atomics; the synth and the render
/// buffer are owned by the generator thread. The generator is the sink's only producer.
final class TestBeatCapture: AudioCapture, @unchecked Sendable {
    let bpm: AtomicDouble
    private let sink: CaptureSink
    private let running = AtomicBool(true)
    private let exited = DispatchSemaphore(value: 0)
    let sampleRate = 48000.0

    init(bpm: Double, sink: CaptureSink) {
        self.bpm = AtomicDouble(bpm)
        self.sink = sink
    }

    var sourceName: String { "Test beat (silent)" }

    func start() {
        let t = Thread { [self] in self.generate() }
        t.name = "PulseDeck.TestBeat"
        t.qualityOfService = .userInteractive
        t.start()
    }

    func stop() {
        guard running.load() else { return }
        running.store(false)
        exited.wait()
    }

    private func generate() {
        defer { exited.signal() }
        let block = 256
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { buf.deallocate() }
        var synth = TestBeatSynth(bpm: bpm.load(), sampleRate: sampleRate)
        var start = HostClock.now()
        var produced = 0
        while running.load() {
            let now = HostClock.now()
            var due = Int((now - start) * sampleRate) - produced
            if due > Int(sampleRate) {
                // Fell far behind (e.g. the machine slept): restart the timeline at now.
                start = now
                produced = 0
                due = 0
            }
            while due >= block {
                synth.bpm = bpm.load()
                synth.render(into: buf, count: block)
                sink.push(mono: buf, count: block, hostTime: start + Double(produced) / sampleRate, sampleRate: sampleRate)
                produced += block
                due -= block
            }
            usleep(2000)
        }
    }
}
