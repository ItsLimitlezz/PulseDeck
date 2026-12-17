import Foundation
import Accelerate

/// FFT-based band envelopes (bass / mid / high / level) and a 64-bin log-spaced
/// spectrum. 2048-point Hann-windowed real FFT over the most recent samples,
/// evaluated once per hop.
///
/// Synchronization: not thread-safe; owned and used only by the analysis thread
/// (or a test). All buffers are allocated in `init` and reused.
final class SpectralAnalyzer: @unchecked Sendable {
    static let fftSize = 2048
    static let log2n: vDSP_Length = 11
    static let bins = 64

    private(set) var sampleRate: Double
    private let setup: FFTSetup
    private let history: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>
    private let power: UnsafeMutablePointer<Float>

    // Log-band mapping (fractional FFT bin ranges).
    private var bandLo = [Int](repeating: 0, count: SpectralAnalyzer.bins)
    private var bandHi = [Int](repeating: 0, count: SpectralAnalyzer.bins)
    private var bandCenter = [Double](repeating: 0, count: SpectralAnalyzer.bins)
    private var bandTilt = [Double](repeating: 0, count: SpectralAnalyzer.bins)
    private var bassRange = 0..<1, midRange = 0..<1, highRange = 0..<1

    // Envelope state
    private(set) var bass: Float = 0, mid: Float = 0, high: Float = 0, level: Float = 0
    private(set) var spectrum = SIMD64<Float>(repeating: 0)
    /// Spectral centroid (Hz) of the latest hop (power-weighted, 30 Hz … 16 kHz).
    private(set) var centroidHz = 1000.0
    /// Share of power above 4 kHz in the latest hop (0…1).
    private(set) var highShare = 0.0
    /// Total power of the latest hop (same units as the band powers).
    private(set) var totalPower = 0.0
    private var centroidRange = 1..<2
    private var highShareStart = 1
    private var peakBass = 0.0, peakMid = 0.0, peakHigh = 0.0, peakLevel = 0.0
    private var peakDb = 0.0
    private var hopSeconds = 512.0 / 48000.0

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let n = Self.fftSize
        guard let s = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2)) else {
            fatalError("SpectralAnalyzer: vDSP_create_fftsetup failed")
        }
        setup = s
        history = .allocate(capacity: n); history.initialize(repeating: 0, count: n)
        window = .allocate(capacity: n); window.initialize(repeating: 0, count: n)
        windowed = .allocate(capacity: n); windowed.initialize(repeating: 0, count: n)
        real = .allocate(capacity: n / 2); real.initialize(repeating: 0, count: n / 2)
        imag = .allocate(capacity: n / 2); imag.initialize(repeating: 0, count: n / 2)
        power = .allocate(capacity: n / 2); power.initialize(repeating: 0, count: n / 2)
        vDSP_hann_window(window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        configure(sampleRate: sampleRate)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        history.deallocate(); window.deallocate(); windowed.deallocate()
        real.deallocate(); imag.deallocate(); power.deallocate()
    }

    func configure(sampleRate sr: Double) {
        sampleRate = sr
        let df = sr / Double(Self.fftSize)
        let half = Self.fftSize / 2
        func bin(_ f: Double) -> Int { min(half - 1, max(1, Int((f / df).rounded()))) }
        let fMin = 30.0, fMax = min(16000.0, sr * 0.45)
        for b in 0..<Self.bins {
            let lo = fMin * pow(fMax / fMin, Double(b) / Double(Self.bins))
            let hi = fMin * pow(fMax / fMin, Double(b + 1) / Double(Self.bins))
            bandLo[b] = bin(lo)
            bandHi[b] = max(bandLo[b], bin(hi) - 1)
            bandCenter[b] = (lo * hi).squareRoot() / df
            // +3 dB/octave tilt around 1 kHz so typical music reads flat.
            bandTilt[b] = 3 * log2((lo * hi).squareRoot() / 1000)
        }
        centroidRange = bin(30)..<max(bin(30) + 1, bin(min(16000, sr * 0.45)))
        highShareStart = bin(4000)
        bassRange = bin(20)..<max(bin(20) + 1, bin(150))
        midRange = bin(150)..<max(bin(150) + 1, bin(2500))
        highRange = bin(2500)..<max(bin(2500) + 1, bin(min(16000, sr * 0.45)))
    }

    func reset() {
        history.update(repeating: 0, count: Self.fftSize)
        bass = 0; mid = 0; high = 0; level = 0
        spectrum = .init(repeating: 0)
        peakBass = 0; peakMid = 0; peakHigh = 0; peakLevel = 0; peakDb = 0
    }

    @inline(__always) private static func envelope(_ y: Float, _ x: Float, attack: Float, release: Float) -> Float {
        y + (x - y) * (x > y ? attack : release)
    }

    /// Auto-gain against a slowly decaying max (τ ≈ 6 s) with an absolute floor.
    @inline(__always) private func autoGain(_ v: Double, peak: inout Double, floor: Double) -> Float {
        let decay = exp(-hopSeconds / 6.0)
        peak = max(v, peak * decay, floor)
        return Float(min(1, v / peak))
    }

    /// Feeds one hop (any length ≤ fftSize) and updates the envelopes.
    func process(_ hop: UnsafeBufferPointer<Float>) {
        let n = Self.fftSize
        let h = min(hop.count, n)
        guard h > 0, let src = hop.baseAddress else { return }
        hopSeconds = Double(h) / sampleRate
        // Slide history.
        if h < n { memmove(history, history + h, (n - h) * MemoryLayout<Float>.stride) }
        (history + (n - h)).update(from: src + (hop.count - h), count: h)

        // Time-domain level (RMS of the hop).
        var ms: Float = 0
        vDSP_measqv(src, 1, &ms, vDSP_Length(hop.count))
        let rms = Double(ms).squareRoot()

        // FFT power spectrum.
        vDSP_vmul(history, 1, window, 1, windowed, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: real, imagp: imag)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
        imag[0] = 0 // packed Nyquist
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(n / 2))

        var tot = 0.0, wsum = 0.0, hi = 0.0
        let df = sampleRate / Double(n)
        for k in centroidRange {
            let p = Double(power[k])
            tot += p
            wsum += p * Double(k)
            if k >= highShareStart { hi += p }
        }
        totalPower = tot
        if tot > 1e-9 {
            centroidHz = wsum / tot * df
            highShare = hi / tot
        }

        func sum(_ r: Range<Int>) -> Double {
            var s = 0.0
            for k in r { s += Double(power[k]) }
            return s
        }
        // Full-scale sine ≈ 1e3 amplitude here; floor ≈ −60 dBFS.
        let ampFloor = 1.0
        let bA = autoGain(sum(bassRange).squareRoot(), peak: &peakBass, floor: ampFloor)
        let mA = autoGain(sum(midRange).squareRoot(), peak: &peakMid, floor: ampFloor)
        let hA = autoGain(sum(highRange).squareRoot(), peak: &peakHigh, floor: ampFloor * 0.5)
        let lA = autoGain(rms, peak: &peakLevel, floor: 1e-3)

        let attack: Float = 0.7
        let release = Float(1 - exp(-hopSeconds / 0.18))
        bass = Self.envelope(bass, bA, attack: attack, release: release)
        mid = Self.envelope(mid, mA, attack: attack, release: release)
        high = Self.envelope(high, hA, attack: attack, release: release)
        level = Self.envelope(level, lA, attack: attack, release: release)

        // 64 log bands in dB, normalised to a slowly decaying peak (50 dB range).
        var maxDb = -200.0
        withUnsafeTemporaryAllocation(of: Double.self, capacity: Self.bins) { dbs in
            for b in 0..<Self.bins {
                let lo = bandLo[b], hi = bandHi[b]
                var p: Double
                if hi - lo < 2 {
                    // Narrow band: interpolate power at the centre frequency.
                    let c = min(Double(n / 2 - 2), max(1, bandCenter[b]))
                    let k = Int(c), fr = c - Double(k)
                    p = Double(power[k]) * (1 - fr) + Double(power[k + 1]) * fr
                } else {
                    p = 0
                    for k in lo...hi { p += Double(power[k]) }
                    p /= Double(hi - lo + 1)
                }
                let d = 10 * log10(p + 1e-12) + bandTilt[b]
                dbs[b] = d
                maxDb = max(maxDb, d)
            }
            peakDb = max(maxDb, peakDb - 3 * hopSeconds, 0)
            let range = 50.0
            let floorDb = peakDb - range
            let rel = Float(1 - exp(-hopSeconds / 0.12))
            for b in 0..<Self.bins {
                let v = Float(min(1, max(0, (dbs[b] - floorDb) / range)))
                spectrum[b] = Self.envelope(spectrum[b], v, attack: 0.8, release: rel)
            }
        }
    }

    /// Decays all envelopes (used while no audio arrives).
    func decay(_ factor: Float) {
        bass *= factor; mid *= factor; high *= factor; level *= factor
        spectrum *= factor
    }
}
