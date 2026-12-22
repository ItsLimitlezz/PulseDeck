import Foundation
import PulseCore

/// Who is on the DJ network, who is playing, and whose beats the clock should follow. Pure state fed with parsed
/// packets and their receive times.
///
/// Which player to follow: the tempo-master flag travels only in the unicast status packets, so a listener never
/// sees it. "Automatic" works from what is broadcast, in this order:
/// 1. players that are on air (needs a mixer that reports it): an audience should see the deck it hears;
/// 2. among those, the one whose tempo equals the mixer's, because the mixer repeats the tempo master's BPM
///    (footnote 3 of the beats page). With Sync on, several decks match, and then they also share the beat;
/// 3. the one already followed, else the one that has been playing longest.
struct ProDJLinkNetwork: Sendable {
    /// Players drop a silent peer after about ten seconds (startup page).
    static let vanishSeconds = 10.0
    /// A better candidate must stay better for this long before the clock switches.
    static let switchSeconds = 2.0
    /// On-air flags and mixer tempo older than this are ignored.
    static let mixerFreshSeconds = 5.0

    private struct Device: Sendable {
        var name = ""
        var isMixer = false
        var lastSeen = 0.0
        var bpm: Double?
        var lastBeat = -Double.infinity
        var beatInBar: Int?
        var playingSince = 0.0
        var playhead: (ms: Int, changed: Double)?
        var lastPosition = -Double.infinity

        func isBeating(at now: Double) -> Bool {
            guard let bpm, now - lastBeat < ExternalClock.holdBeats * 60 / bpm else { return false }
            // CDJ-3000: a playhead that stands still is a pause, long before the beats are missed.
            if let playhead, now - lastPosition < 0.3, now - playhead.changed > 0.3 { return false }
            return true
        }
    }

    private var devices: [Int: Device] = [:]
    private var onAir: (channels: [Bool], time: Double)?
    /// nil = automatic.
    private(set) var selected: Int?
    private(set) var followed: Int?
    private(set) var reason: String?
    private var challenger: (id: Int, since: Double)?

    static let mixerNumber = 0x21

    /// Device numbers 1–6 are decks; 21 (hex) is the mixer, rekordbox and software use others.
    private static func isPlayer(_ id: Int, _ d: Device) -> Bool { (1...6).contains(id) && !d.isMixer }

    mutating func select(_ player: Int?) {
        guard player != selected else { return }
        selected = player
        followed = player
        reason = nil
        challenger = nil
    }

    /// Feeds one packet. Returns a report when it is a beat of the followed player.
    mutating func ingest(_ packet: ProDJLinkPacket, at now: Double) -> TimingObservation? {
        expire(now)
        switch packet {
        case .keepAlive(let k):
            touch(k.device, name: k.name, now)
            if k.isMixer { devices[k.device]?.isMixer = true }
        case .onAir(let o):
            touch(o.device, name: nil, now)
            devices[o.device]?.isMixer = true
            onAir = (o.channels, now)
        case .position(let p):
            touch(p.device, name: p.name, now)
            if devices[p.device]?.playhead?.ms != p.playheadMs { devices[p.device]?.playhead = (p.playheadMs, now) }
            devices[p.device]?.lastPosition = now
        case .beat(let b):
            touch(b.device, name: b.name, now)
            guard let bpm = b.bpm, var d = devices[b.device] else { return nil }
            // The same beat seen twice, e.g. on Wi-Fi and Ethernet at once.
            if now - d.lastBeat < 0.25 * 60 / bpm, d.beatInBar == b.beatInBar { return nil }
            if !d.isBeating(at: now) { d.playingSince = now }
            d.playhead?.changed = now
            d.bpm = bpm
            d.beatInBar = b.beatInBar
            d.lastBeat = now
            devices[b.device] = d
            choose(now)
            guard b.device == followed, Self.isPlayer(b.device, d) else { return nil }
            return TimingObservation(time: now, bpm: bpm, position: Double(b.beatInBar ?? 0),
                                     knowsBar: b.beatInBar != nil, sourceID: b.device)
        }
        return nil
    }

    private mutating func touch(_ id: Int, name: String?, _ now: Double) {
        devices[id, default: Device()].lastSeen = now
        if let name, !name.isEmpty { devices[id]?.name = name }
        if id == Self.mixerNumber { devices[id]?.isMixer = true }
    }

    private mutating func expire(_ now: Double) {
        devices = devices.filter { now - $0.value.lastSeen < Self.vanishSeconds }
        if selected == nil, let f = followed, devices[f] == nil { followed = nil; reason = nil }
    }

    private func isOnAir(_ id: Int, _ now: Double) -> Bool? {
        guard let onAir, now - onAir.time < Self.mixerFreshSeconds, onAir.channels.indices.contains(id - 1) else { return nil }
        return onAir.channels[id - 1]
    }

    private mutating func choose(_ now: Double) {
        guard selected == nil else { return }
        var pool = devices.filter { Self.isPlayer($0.key, $0.value) && $0.value.isBeating(at: now) }
        // Nobody plays: stay with the last one, so a brief stop resumes where it was.
        guard !pool.isEmpty else { return }
        var why = pool.count == 1 ? "the only one playing" : "playing longest"
        func narrow(_ text: String, _ keep: (Int, Device) -> Bool) {
            let kept = pool.filter { keep($0.key, $0.value) }
            guard !kept.isEmpty, kept.count < pool.count else { return }
            pool = kept
            why = text
        }
        narrow("on air") { id, _ in isOnAir(id, now) == true }
        let mixerBPM = devices.values.first { $0.isMixer && now - $0.lastBeat < Self.mixerFreshSeconds }?.bpm
        if let mixerBPM { narrow("same tempo as the mixer") { _, d in abs((d.bpm ?? 0) - mixerBPM) < 0.05 } }

        if let f = followed, pool[f] != nil {
            challenger = nil
            reason = why
            return
        }
        guard let best = pool.min(by: { ($0.value.playingSince, $0.key) < ($1.value.playingSince, $1.key) })?.key else { return }
        if let f = followed, devices[f]?.isBeating(at: now) == true {
            if challenger?.id != best { challenger = (best, now) }
            guard let c = challenger, now - c.since >= Self.switchSeconds else { return }
        }
        followed = best
        reason = why
        challenger = nil
    }

    /// Snapshot for the UI.
    mutating func snapshot(at now: Double) -> (players: [TempoPlayer], followed: Int?, reason: String?) {
        expire(now)
        let list = devices.sorted { $0.key < $1.key }.map { id, d in
            let role: TempoPlayer.Role = d.isMixer ? .mixer : (Self.isPlayer(id, d) ? .player : .other)
            return TempoPlayer(id: id, name: d.name, role: role, bpm: d.bpm, isPlaying: d.isBeating(at: now),
                               onAir: role == .player ? isOnAir(id, now) : nil)
        }
        return (list, followed, reason)
    }
}
