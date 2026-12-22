import Foundation
import os
import CAbletonLink
import PulseCore

/// What `AbletonLinkSource` needs from a Link session. The real one is `LinkLibrarySession`; tests use a fake.
/// Every call is made on the source's own queue.
protocol LinkSession: AnyObject {
    func setEnabled(_ on: Bool)
    func read() -> LinkReading
    func setTempo(_ bpm: Double)
    /// Moves an empty session to this tempo and bar position. Does nothing and returns false if another app is in it.
    @discardableResult func prepareAlone(bpm: Double, position: Double, at time: Double) -> Bool
}

struct LinkReading: Equatable {
    /// Host seconds this reading is true for.
    var time: Double
    var bpm: Double
    /// Beats since the downbeat, 0..<4.
    var position: Double
    var peers: Int
}

/// Ableton's own library.
final class LinkLibrarySession: LinkSession {
    private let link: OpaquePointer

    init(bpm: Double = 120) { link = PDLinkCreate(bpm) }
    deinit { PDLinkDestroy(link) }

    func setEnabled(_ on: Bool) { PDLinkSetEnabled(link, on) }
    func read() -> LinkReading {
        let s = PDLinkRead(link)
        return LinkReading(time: s.hostSeconds, bpm: s.bpm, position: s.position, peers: Int(s.peers))
    }
    func setTempo(_ bpm: Double) { PDLinkSetTempo(link, bpm) }
    func prepareAlone(bpm: Double, position: Double, at time: Double) -> Bool { PDLinkPrepareAlone(link, bpm, position, time) }
}

/// The Ableton Link tempo source.
///
/// With another app in the session PulseDeck **follows**: it reads tempo and bar position 40 times a second and reports
/// them to the `ExternalClock`. Detected tempo is never sent, because it could be half or double, or come from the very
/// music Link is steering. The session's tempo changes only through `setTempo`, on the user's request.
///
/// Alone, PulseDeck keeps its own empty session at the tempo it hears, so an app that joins later starts in time
/// with the music instead of at some default.
///
/// Synchronization: the session and the timer's state belong to `queue`; `latest` is shared through a lock.
final class AbletonLinkSource: @unchecked Sendable {
    static let interval = 0.025
    static let tempoRange = 20.0...400.0
    /// How often an empty session may be moved, and how far off it must be (BPM, beats).
    static let prepareSeconds = 1.0
    static let prepareTolerance = (bpm: 0.05, beats: 0.03)

    private let queue = DispatchQueue(label: "PulseDeck.AbletonLink", qos: .userInteractive)
    private let session: any LinkSession
    private let heard: @Sendable () -> BeatClock?
    private let onTiming: @Sendable (TimingObservation) -> Void
    private var timer: (any DispatchSourceTimer)?
    private var lastPrepared = -Double.infinity
    private let latest = OSAllocatedUnfairLock<LinkReading?>(initialState: nil)
    private let aloneSince = OSAllocatedUnfairLock<Double?>(initialState: nil)

    /// `heard`: the clock found in the audio, if there is one to trust. Both closures run on the source's queue.
    init(session: any LinkSession = LinkLibrarySession(), heard: @escaping @Sendable () -> BeatClock?,
         onTiming: @escaping @Sendable (TimingObservation) -> Void) {
        self.session = session
        self.heard = heard
        self.onTiming = onTiming
    }

    /// The audio tracker's clock without latency compensation; nil while it is unsure or an external source drives.
    static func audioClock(in frame: AudioFrame) -> BeatClock? {
        guard frame.hasTempo, !frame.externalPlaying, frame.confidence >= 0.7 else { return nil }
        var c = frame.clock
        c.offset = 0
        return c
    }

    func start() {
        queue.sync {
            guard timer == nil else { return }
            session.setEnabled(true)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            session.setEnabled(false)
        }
        latest.withLock { $0 = nil }
        aloneSince.withLock { $0 = nil }
    }

    /// Changes the tempo for every app in the session.
    func setTempo(_ bpm: Double) {
        guard bpm.isFinite else { return }
        let bpm = min(max(bpm, Self.tempoRange.lowerBound), Self.tempoRange.upperBound)
        queue.async { [self] in if timer != nil { session.setTempo(bpm) } }
    }

    /// One reading. Runs on `queue` (tests call it directly, without `start`).
    func tick() {
        let r = session.read()
        latest.withLock { $0 = r }
        aloneSince.withLock { $0 = r.peers > 0 ? nil : ($0 ?? r.time) }
        if r.peers > 0 {
            // `position` can round up to exactly 4.
            onTiming(TimingObservation(time: r.time, bpm: r.bpm, position: r.position < 4 ? max(r.position, 0) : 0))
        } else if r.time - lastPrepared >= Self.prepareSeconds, let c = heard() {
            let bar = c.bar(at: r.time)
            let position = (bar - bar.rounded(.down)) * 4
            let off = (position - r.position).remainder(dividingBy: 4)
            guard abs(c.bpm - r.bpm) > Self.prepareTolerance.bpm || abs(off) > Self.prepareTolerance.beats else { return }
            lastPrepared = r.time
            session.prepareAlone(bpm: c.bpm, position: position, at: r.time)
        }
    }

    func status(now: Double) -> TempoSourceStatus {
        var s = TempoSourceStatus()
        s.kind = .abletonLink
        guard let r = latest.withLock({ $0 }) else { return s }
        s.peers = r.peers
        s.sessionBPM = r.bpm
        if r.peers == 0, let since = aloneSince.withLock({ $0 }) {
            if now - since > 8 {
                s.message = "No other apps found. Switch on Link in the other app, put both on the same network, and allow PulseDeck under Privacy & Security → Local Network."
                s.permissionPane = .localNetwork
            } else {
                s.message = "Looking for other apps…"
            }
        }
        return s
    }
}
