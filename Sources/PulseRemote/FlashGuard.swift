import Foundation
import PulseCore

/// Keeps phones inside the strobe limiter. The renderer already limits the effects that flash by themselves; this
/// covers what a phone could do by hand: tapping Flash, or switching blackout, brightness, clips or presets back and
/// forth fast enough to look like a strobe.
///
/// One flash is two opposite changes (dark to light and back), so at most `2 × maxFlashesPerSecond` changes per
/// second get through, counted over all phones together. With the limiter off on the Mac everything passes.
public struct RemoteFlashGuard: Sendable {
    /// Moving a slider back by less than this share of its range does not count as a change.
    static let smallMove = 0.1

    private struct Track: Sendable { var direction: Double; var turn: Double }

    private var changes: [Double] = []
    private var tracks: [RemoteFX: Track] = [:]

    public init() {}

    /// Takes `cost` changes if there is room for them.
    public mutating func allow(_ cost: Int, now: Double, safety: SafetySettings) -> Bool {
        guard safety.strobeLimiterEnabled else { return true }
        let rate = max(Double(safety.maxFlashesPerSecond), 0.05)
        let window = max(1, 1 / rate)
        let room = max(2, 2 * Int((rate * window + 1e-6).rounded(.down)))
        changes.removeAll { now - $0 >= window }
        guard changes.count + cost <= room else { return false }
        note(cost, now: now)
        return true
    }

    /// Counts a change that must never be refused (going dark).
    public mutating func note(_ cost: Int, now: Double) {
        changes.append(contentsOf: repeatElement(now, count: cost))
        if changes.count > 256 { changes.removeFirst(changes.count - 256) }
    }

    /// Dragging one way is free; turning back costs a change.
    public mutating func allowValue(_ field: RemoteFX, from: Double, to: Double, now: Double, safety: SafetySettings) -> Bool {
        guard from != to else { return true }
        if field.options != nil { return allow(1, now: now, safety: safety) }
        let direction: Double = to > from ? 1 : -1
        if let t = tracks[field], t.direction != direction {
            let span = field.range.upperBound - field.range.lowerBound
            if abs(to - t.turn) < Self.smallMove * span { return true }
            guard allow(1, now: now, safety: safety) else { return false }
        }
        tracks[field] = Track(direction: direction, turn: to)
        return true
    }
}
