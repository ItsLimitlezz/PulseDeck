import Foundation
import os
import PulseCore

/// A tiny wrapper around a heap-allocated `os_unfair_lock` (a stable address is
/// required, so it must not live inline in a Swift struct/class property).
///
/// Synchronization: this *is* the synchronization primitive; it is safe to share.
final class UnfairLock: @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }

    @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(pointer)
        defer { os_unfair_lock_unlock(pointer) }
        return try body()
    }
}

/// Errors thrown by `RenderEngine.init`.
public enum RenderEngineError: Error, CustomStringConvertible, LocalizedError, Sendable {
    case noMetalDevice
    case unsupportedGPU(String)
    case shaderCompilation(log: String)
    case pipeline(function: String, message: String)
    case resource(String)

    public var description: String {
        switch self {
        case .noMetalDevice:
            "No Metal device is available on this Mac."
        case .unsupportedGPU(let name):
            "The GPU \"\(name)\" is not supported (PulseDeck needs an Apple Silicon GPU, Apple7 family or newer)."
        case .shaderCompilation(let log):
            "Metal shader compilation failed:\n\(log)"
        case .pipeline(let function, let message):
            "Could not create the Metal pipeline for \(function): \(message)"
        case .resource(let what):
            "Could not create a Metal resource: \(what)"
        }
    }

    public var errorDescription: String? { description }
}

/// Non-negative modulo.
@inline(__always) func posMod(_ a: Int, _ m: Int) -> Int {
    let r = a % m
    return r < 0 ? r + m : r
}

/// Clamps a Double to a range that safely converts to Int.
@inline(__always) func safeFloorInt(_ x: Double) -> Int {
    guard x.isFinite else { return 0 }
    return Int(max(-1e15, min(1e15, x.rounded(.down))))
}

/// Stable per-clip seed derived from the clip's UUID bytes.
func clipSeed(_ id: UUID) -> Int {
    let (a, b) = withUnsafeBytes(of: id.uuid) { raw in
        (raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self),
         raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
    }
    return Int(truncatingIfNeeded: Playback.hash(Int(truncatingIfNeeded: a), Int(truncatingIfNeeded: b)))
}

/// Beat/bar timing evaluated at one presentation time, pre-wrapped for float precision.
struct BeatInfo {
    /// Continuous beat relative to the bar offset (beat 0 = a downbeat).
    var beatRel: Double
    var beatCount: Int
    var phase: Double
    var barRel: Double
    var barCount: Int
    var barPhase: Double
    var period: Double
    var bpm: Double

    init(clock: BeatClock, at t: Double) {
        var b = clock.beat(at: t) - Double(clock.barOffset)
        if !b.isFinite { b = 0 }
        beatRel = b
        beatCount = safeFloorInt(b)
        phase = b - b.rounded(.down)
        barRel = b / 4
        barCount = safeFloorInt(barRel)
        barPhase = barRel - barRel.rounded(.down)
        bpm = max(clock.bpm, 1)
        period = 60.0 / bpm
    }

    /// Beat count wrapped for shaders (exact in Float, continuous for 16384 beats).
    var wrappedBeatCount: Int32 { Int32(posMod(beatCount, 16384)) }
    var wrappedBarCount: Int32 { Int32(posMod(barCount, 4096)) }
    var shaderBeat: Float { Float(wrappedBeatCount) + Float(phase) }
    var shaderBar: Float { Float(wrappedBarCount) + Float(barPhase) }

    /// Flash timing for an effect with `requested` flashes per beat, after the strobe limiter.
    func flash(requested: Double, safety: SafetySettings) -> FlashInfo {
        let rate = Playback.limitedFlashesPerBeat(requested: requested, bpm: bpm, safety: safety)
        guard rate > 0 else { return FlashInfo(rate: 0, index: 0, seconds: 1000, period: 1) }
        let x = beatRel * rate
        let idx = x.rounded(.down)
        let flashPeriod = period / rate
        return FlashInfo(rate: rate, index: posMod(safeFloorInt(idx), 1 << 16),
                         seconds: (x - idx) * flashPeriod, period: flashPeriod)
    }
}

struct FlashInfo {
    /// Limited flashes per beat (0 = disabled by the limiter or not requested).
    var rate: Double
    /// Index of the current flash (wrapped, non-negative).
    var index: Int
    /// Seconds since the current flash started.
    var seconds: Double
    /// Seconds between flashes.
    var period: Double
}
