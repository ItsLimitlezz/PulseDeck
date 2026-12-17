import Foundation

/// RBJ-cookbook biquad, transposed direct form II, Double precision.
struct Biquad: Sendable {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    @inline(__always) mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func resetState() { z1 = 0; z2 = 0 }

    private static func make(_ b0: Double, _ b1: Double, _ b2: Double,
                             _ a0: Double, _ a1: Double, _ a2: Double) -> Biquad {
        Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    static func lowPass(_ f: Double, q: Double, sampleRate sr: Double) -> Biquad {
        let w = 2 * Double.pi * min(f, sr * 0.45) / sr
        let alpha = sin(w) / (2 * q), c = cos(w)
        return make((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }

    static func highPass(_ f: Double, q: Double, sampleRate sr: Double) -> Biquad {
        let w = 2 * Double.pi * min(f, sr * 0.45) / sr
        let alpha = sin(w) / (2 * q), c = cos(w)
        return make((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + alpha, -2 * c, 1 - alpha)
    }

    /// Band-pass with constant 0 dB peak gain.
    static func bandPass(_ f: Double, q: Double, sampleRate sr: Double) -> Biquad {
        let w = 2 * Double.pi * min(f, sr * 0.45) / sr
        let alpha = sin(w) / (2 * q), c = cos(w)
        return make(alpha, 0, -alpha, 1 + alpha, -2 * c, 1 - alpha)
    }
}

/// Result of one 512-sample hop of the onset detector.
struct OnsetResult: Sendable {
    /// Combined onset strength `1.0·fluxL·gL + 0.45·fluxM·gM + 0.25·fluxH·gH`.
    var onset: Double
    /// Gated low-band flux `fluxL·gL` (drives the kick envelope).
    var lowOnset: Double
    /// Gated mid + high flux `0.45·fluxM·gM + 0.25·fluxH·gH` (snares, claps, hats, rolls).
    var midHighOnset: Double
    var logLow: Double, logMid: Double, logHigh: Double
}

/// Three-band log-energy flux onset detector (the tested design):
/// low = 2× LP 140 Hz (Q 0.707), mid = BP 900 Hz (Q 0.6), high = HP 5 kHz.
struct OnsetDetector: Sendable {
    private(set) var sampleRate: Double
    private var lp1: Biquad, lp2: Biquad, bp: Biquad, hp: Biquad
    private var prevL = 0.0, prevM = 0.0, prevH = 0.0
    private var primed = false

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        lp1 = .lowPass(140, q: 0.707, sampleRate: sampleRate)
        lp2 = lp1
        bp = .bandPass(900, q: 0.6, sampleRate: sampleRate)
        hp = .highPass(5000, q: 0.707, sampleRate: sampleRate)
    }

    mutating func reset() {
        lp1.resetState(); lp2.resetState(); bp.resetState(); hp.resetState()
        primed = false
    }

    @inline(__always) static func gate(_ logE: Double) -> Double { min(1, max(0, (logE + 14) / 8)) }

    mutating func process(_ x: UnsafeBufferPointer<Float>) -> OnsetResult {
        var sl = 0.0, sm = 0.0, sh = 0.0
        for v in x {
            let s = Double(v)
            let l = lp2.process(lp1.process(s))
            let m = bp.process(s)
            let h = hp.process(s)
            sl += l * l; sm += m * m; sh += h * h
        }
        let n = Double(max(x.count, 1))
        let eL = log(1e-9 + sl / n), eM = log(1e-9 + sm / n), eH = log(1e-9 + sh / n)
        var fL = 0.0, fM = 0.0, fH = 0.0
        if primed {
            fL = max(0, eL - prevL); fM = max(0, eM - prevM); fH = max(0, eH - prevH)
        }
        primed = true
        prevL = eL; prevM = eM; prevH = eH
        let low = fL * Self.gate(eL)
        let midHigh = 0.45 * fM * Self.gate(eM) + 0.25 * fH * Self.gate(eH)
        let onset = 1.0 * low + midHigh
        return OnsetResult(onset: onset, lowOnset: low, midHighOnset: midHigh, logLow: eL, logMid: eM, logHigh: eH)
    }
}
