import Foundation
import Accelerate
@testable import PulseAudio

/// Deterministic noise source (xorshift64).
struct RoomRNG {
    private var s: UInt64
    init(seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1; for _ in 0..<8 { _ = uniform() } }
    /// −1...1
    mutating func uniform() -> Double {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Double(s >> 11) / Double(1 << 52) - 1
    }
    mutating func unit() -> Double { 0.5 * (uniform() + 1) }
    mutating func gaussian() -> Double { (uniform() + uniform() + uniform() + uniform()) * 0.866 }
}

/// Dry, music-like loops with known beat times (sample 0 = beat 0 = downbeat).
enum RoomTrack: String, CaseIterable {
    case house, techno, hipHop, drumAndBass

    var bpm: Double {
        switch self {
        case .house: 124
        case .techno: 133
        case .hipHop: 93
        case .drumAndBass: 174
        }
    }
    var bpmRange: ClosedRange<Double> { self == .drumAndBass ? 120...200 : 80...160 }
    var period: Double { 60 / bpm }

    /// Kick positions within a bar, in beats.
    private var kicks: [Double] {
        switch self {
        case .house, .techno: [0, 1, 2, 3]
        case .hipHop: [0, 1.5, 2.5]
        case .drumAndBass: [0, 2.5]
        }
    }
    private var snares: [Double] { self == .techno ? [] : [1, 3] }
    private var hats: [Double] {
        self == .house || self == .techno ? [0.5, 1.5, 2.5, 3.5] : [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5]
    }
    private var bass: [Double] {
        switch self {
        case .house: [0.5, 1.5, 2.5, 2.75, 3.5]
        case .techno: [0.25, 0.5, 0.75, 1.25, 1.5, 1.75, 2.25, 2.5, 2.75, 3.25, 3.5, 3.75]
        case .hipHop: [0, 1.5, 2.5, 3.5]
        case .drumAndBass: [0, 0.75, 1.5, 2.5, 3.25]
        }
    }

    func render(seconds: Double, sampleRate sr: Double = 48000, seed: UInt64 = 7) -> [Float] {
        let n = Int(seconds * sr)
        var out = [Double](repeating: 0, count: n)
        var rng = RoomRNG(seed: seed)
        let bar = 4 * period
        func add(_ positions: [Double], length: Double, _ gen: (Double) -> Double) {
            var b = 0
            while Double(b) * bar < seconds {
                for p in positions {
                    let start = Int(((Double(b) * bar + p * period) * sr).rounded())
                    for i in 0..<Int(length * sr) where start + i < n { out[start + i] += gen(Double(i) / sr) }
                }
                b += 1
            }
        }
        add(kicks, length: 0.45) { t in
            let ph = 2 * Double.pi * (50 * t + 120 * 0.025 * (1 - exp(-t / 0.025)))
            return 0.8 * exp(-t / 0.12) * sin(ph) + 0.12 * exp(-t / 0.004) * sin(2 * .pi * 2200 * t)
        }
        var snareBP = Biquad.bandPass(1800, q: 0.6, sampleRate: sr)
        add(snares, length: 0.3) { t in
            0.7 * exp(-t / 0.07) * snareBP.process(rng.uniform()) + 0.2 * exp(-t / 0.05) * sin(2 * .pi * 190 * t)
        }
        var hatHP = Biquad.highPass(7000, q: 0.707, sampleRate: sr)
        add(hats, length: 0.12) { t in 0.2 * exp(-t / 0.028) * hatHP.process(rng.uniform()) }
        let bassLevel = self == .techno ? 0.25 : 0.38
        add(bass, length: period * 0.45) { t in
            bassLevel * min(1, t / 0.006) * exp(-t / 0.16) * (sin(2 * .pi * 55 * t) + 0.3 * sin(2 * .pi * 110 * t))
        }
        // A pad that changes chord every bar.
        let chords: [[Double]] = [[220, 261.6, 329.6], [174.6, 220, 261.6], [196, 246.9, 293.7], [164.8, 207.7, 246.9]]
        for i in 0..<n {
            let t = Double(i) / sr
            var s = 0.0
            for f in chords[Int(t / bar) % 4] { s += sin(2 * .pi * f * t) }
            out[i] += 0.045 * s
        }
        return out.map { Float($0) }
    }
}

/// A synthetic room + crowd + small microphone.
enum Room {
    static let sampleRate = 48000.0

    /// Direct sound at sample 0, early reflections, and a diffuse tail in three
    /// bands (lows ring longer than highs). The reverberant energy grows with
    /// RT60, as it does for a listener at a fixed distance.
    static func impulseResponse(rt60: Double, seed: UInt64 = 11) -> [Float] {
        let sr = sampleRate
        guard rt60 > 0 else { return [1] }
        var rng = RoomRNG(seed: seed)
        let n = Int(rt60 * 1.3 * sr)
        var ir = [Double](repeating: 0, count: n)
        var lp = Biquad.lowPass(250, q: 0.707, sampleRate: sr)
        var bp = Biquad.bandPass(1000, q: 0.4, sampleRate: sr)
        var hp = Biquad.highPass(4000, q: 0.707, sampleRate: sr)
        var bands = [[Double]](repeating: [Double](repeating: 0, count: n), count: 3)
        for i in 0..<n {
            let t = Double(i) / sr
            guard t > 0.012 else { continue }
            let x = rng.gaussian()
            bands[0][i] = lp.process(x) * pow(10, -3 * t / (rt60 * 1.3))
            bands[1][i] = bp.process(x) * pow(10, -3 * t / rt60)
            bands[2][i] = hp.process(x) * pow(10, -3 * t / (rt60 * 0.6))
        }
        // White noise has energy ∝ bandwidth: normalise every band to the same gain as the direct path.
        let tailEnergy = 1.6 * rt60 / 0.8     // direct-to-reverberant ≈ +1 / −2 / −5 dB at 0.4 / 0.8 / 1.5 s
        let share = [250.0 / 24000, 2400.0 / 24000, 20000.0 / 24000]
        let decay = [1.0, 1.0 / 1.3, 0.6 / 1.3]
        for b in 0..<3 {
            let e = bands[b].reduce(0) { $0 + $1 * $1 }
            let g = (tailEnergy * share[b] * decay[b] / e).squareRoot()
            for i in 0..<n { ir[i] += g * bands[b][i] }
        }
        for _ in 0..<8 {
            let t = 0.004 + 0.055 * rng.unit()
            ir[Int(t * sr)] += (rng.uniform() > 0 ? 1 : -1) * 0.45 * (1 - t / 0.09)
        }
        ir[0] += 1
        return ir.map { Float($0) }
    }

    /// FFT convolution, truncated to the length of `x`.
    static func convolve(_ x: [Float], _ h: [Float]) -> [Float] {
        if h.count == 1 { return x.map { $0 * h[0] } }
        var log2n: vDSP_Length = 1
        while (1 << log2n) < x.count + h.count { log2n += 1 }
        let n = 1 << Int(log2n)
        let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetupD(setup) }
        func forward(_ v: [Float]) -> ([Double], [Double]) {
            var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
            for (i, s) in v.enumerated() { re[i] = Double(s) }
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
                var sc = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &sc, 1, log2n, FFTDirection(FFT_FORWARD))
            } }
            return (re, im)
        }
        let (ar, ai) = forward(x), (br, bi) = forward(h)
        var re = [Double](repeating: 0, count: n), im = re
        for i in 0..<n { re[i] = ar[i] * br[i] - ai[i] * bi[i]; im[i] = ar[i] * bi[i] + ai[i] * br[i] }
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
            var sc = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft_zipD(setup, &sc, 1, log2n, FFTDirection(FFT_INVERSE))
        } }
        return (0..<x.count).map { Float(re[$0] / Double(n)) }
    }

    /// Crowd-like noise: 20 babbling voices with syllable-rate envelopes, a low
    /// rumble (feet, ventilation), and random claps and cheers. RMS ≈ 1.
    static func crowd(seconds: Double, seed: UInt64) -> [Float] {
        let sr = sampleRate
        let n = Int(seconds * sr)
        var rng = RoomRNG(seed: seed)
        var out = [Double](repeating: 0, count: n)
        for _ in 0..<20 {
            var bp = Biquad.bandPass(250 * pow(10, rng.unit()), q: 1.2, sampleRate: sr)
            let gain = 0.5 + rng.unit()
            var env = 0.0, target = 0.0, left = 0
            for i in 0..<n {
                if left <= 0 {
                    left = Int((0.12 + 0.2 * rng.unit()) * sr)      // 3...8 syllables per second
                    target = rng.unit() > 0.35 ? rng.unit() : 0
                }
                left -= 1
                env += (target - env) / (0.02 * sr)
                out[i] += gain * env * bp.process(rng.uniform())
            }
        }
        var rumble = Biquad.lowPass(90, q: 0.707, sampleRate: sr)
        for i in 0..<n { out[i] += 2.5 * rumble.process(rng.uniform()) }
        var t = 0.3
        while t < seconds {
            let start = Int(t * sr)
            if rng.unit() < 0.75 {                                   // a clap
                var bp = Biquad.bandPass(1200 + 1200 * rng.unit(), q: 1, sampleRate: sr)
                let g = 2 * rng.unit()
                for i in 0..<Int(0.08 * sr) where start + i < n {
                    out[start + i] += g * exp(-Double(i) / sr / 0.015) * bp.process(rng.uniform())
                }
            } else {                                                 // a cheer
                let len = 0.6 + rng.unit(), f = 500 + 900 * rng.unit(), g = 0.35 * rng.unit()
                var ph = 0.0
                for i in 0..<Int(len * sr) where start + i < n {
                    let u = Double(i) / (len * sr)
                    ph += 2 * .pi * f * (1 + 0.3 * u) / sr
                    out[start + i] += g * sin(.pi * u) * sin(ph)
                }
            }
            t += 0.15 + 0.9 * rng.unit()
        }
        let rms = (out.reduce(0) { $0 + $1 * $1 } / Double(n)).squareRoot()
        return out.map { Float($0 / rms) }
    }

    /// Small-mic response: 2nd-order roll-off below `lowCut` Hz and above 9 kHz.
    static func smallMic(_ x: [Float], lowCut: Double = 130) -> [Float] {
        var hp = Biquad.highPass(lowCut, q: 0.707, sampleRate: sampleRate)
        var lp = Biquad.lowPass(9000, q: 0.707, sampleRate: sampleRate)
        return x.map { Float(lp.process(hp.process(Double($0)))) }
    }

    /// Rendered parts shared by the conditions of a sweep (tests in this target run serially).
    nonisolated(unsafe) private static var cache: [String: [Float]] = [:]

    static func cached(_ key: String?, _ make: () -> [Float]) -> [Float] {
        guard let key else { return make() }
        if let hit = cache[key] { return hit }
        if cache.count > 24 { cache.removeAll() }
        let v = make()
        cache[key] = v
        return v
    }

    static func rms(_ x: ArraySlice<Float>) -> Double {
        (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))).squareRoot()
    }
}

/// One simulated microphone recording.
struct RoomCondition {
    var track: RoomTrack = .house
    var rt60 = 0.8
    /// Music-to-crowd ratio at the microphone, broadband, in dB (nil = no crowd, only mic self-noise).
    var snr: Double? = 10
    /// Level of the music at the microphone (dBFS RMS).
    var levelDb = -26.0
    /// Overload before the hard clip, in dB (0 = clean).
    var overloadDb = 0.0
    var lowCut = 130.0
    var seconds = 30.0
    /// Music plays in this range; the crowd never stops.
    var musicFrom = 0.0
    var musicTo = Double.infinity
    var seed: UInt64 = 1

    /// The raw microphone signal. `dry` replaces the built-in loop (e.g. a full arrangement).
    func render(dry: [Float]? = nil) -> [Float] {
        let sr = Room.sampleRate
        let total = Int(seconds * sr)
        var src = [Float](repeating: 0, count: total)
        let loop = dry ?? track.render(seconds: min(musicTo, seconds) - musicFrom)
        let at = Int(musicFrom * sr)
        for i in 0..<min(loop.count, total - at) { src[at + i] = loop[i] }
        let key = "\(track.rawValue) \(seed) \(rt60) \(lowCut) \(seconds) \(musicFrom) \(musicTo)"
        let music = Room.cached(dry == nil ? key : nil) {
            Room.smallMic(Room.convolve(src, Room.impulseResponse(rt60: rt60, seed: 10 + seed)), lowCut: lowCut)
        }
        let end = min(total, Int(min(musicTo, seconds) * sr))
        let g = pow(10, levelDb / 20) / Room.rms(music[at..<end])
        var crowdGain = 0.0
        var noise = [Float](repeating: 0, count: total)
        if let snr {
            noise = Room.cached("crowd \(seconds) \(seed) \(lowCut)") {
                Room.smallMic(Room.crowd(seconds: seconds, seed: seed), lowCut: lowCut)
            }
            crowdGain = pow(10, (levelDb - snr) / 20) / Room.rms(noise[...])
        }
        var rng = RoomRNG(seed: seed &+ 99)
        let selfNoise = pow(10, -78.0 / 20)
        var out = [Float](repeating: 0, count: total)
        var peak = 0.0
        for i in 0..<total {
            let v = g * Double(music[i]) + crowdGain * Double(noise[i]) + selfNoise * rng.gaussian()
            out[i] = Float(v)
            peak = max(peak, abs(v))
        }
        if overloadDb > 0 {
            let k = Float(pow(10, overloadDb / 20) / peak)
            for i in 0..<total { out[i] = max(-1, min(1, out[i] * k)) }
        }
        return out
    }
}
