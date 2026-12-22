import Foundation
import os
import CAbletonLink
import PulseCore

/// What `AbletonLinkSource` needs from a Link session. The real one is `LinkLibrarySession`; tests use a fake.
/// Every call is made on the source's own queue.
protocol LinkSession: AnyObject {
    /// Leaves the session, if there is one, and founds a new one at this clock's tempo and bar (nil: 120 BPM).
    /// Apps already on the network keep theirs: Link lets the older session win, so PulseDeck joins them.
    func found(at clock: BeatClock?)
    func leave()
    /// Nil while not in a session.
    func read() -> LinkReading?
    /// Changes the tempo for everyone in the session.
    func setTempo(_ bpm: Double)
}

struct LinkReading: Equatable {
    /// Host seconds this reading is true for.
    var time: Double
    var bpm: Double
    /// Beats since the downbeat, 0..<4.
    var position: Double
    var peers: Int

    var clock: BeatClock { BeatClock(bpm: bpm, t0: time - position * 60 / bpm) }
}

/// Ableton's own library.
final class LinkLibrarySession: LinkSession {
    private var link: OpaquePointer?

    deinit { leave() }

    func found(at clock: BeatClock?) {
        leave()     // first, or the new session would find the old one and join it
        let new = PDLinkCreate(clock?.bpm ?? 120)
        if let clock {
            let now = HostClock.now()
            PDLinkSeed(new, clock.bpm, clock.position(at: now), now)
        }
        PDLinkSetEnabled(new, true)
        link = new
    }

    /// Can take up to half a second: Link waits for its own threads.
    func leave() {
        if let link { PDLinkDestroy(link) }
        link = nil
    }

    func read() -> LinkReading? {
        guard let link else { return nil }
        let s = PDLinkRead(link)
        return LinkReading(time: s.hostSeconds, bpm: s.bpm, position: s.position, peers: Int(s.peers))
    }

    func setTempo(_ bpm: Double) { if let link { PDLinkSetTempo(link, bpm) } }
}

extension BeatClock {
    /// Beats since the downbeat, 0..<4.
    func position(at t: Double) -> Double {
        let b = bar(at: t)
        let p = (b - b.rounded(.down)) * 4
        return p < 4 ? p : 0
    }
}

/// The Ableton Link tempo source.
///
/// With another app in the session PulseDeck **follows**: it reads tempo and bar position 40 times a second and reports
/// them to the `ExternalClock`. Detected tempo is never sent, because it could be half or double, or come from the very
/// music Link is steering. The session's tempo changes only through `setTempo`, on the user's request.
///
/// Alone, PulseDeck keeps an empty session at the tempo it hears, so an app that switches Link on later starts in time
/// with the music. "No peers" does not make that session safe to write to: another one may be about to merge with it (a
/// Wi-Fi dropout ending, a laptop arriving), and then the **older** session's tempo wins. So a live session is never
/// moved. The heard tempo goes into a new one before it is on the network, and an empty session is replaced every
/// `renewSeconds` even if nothing changed, so it stays younger than any session a DJ brings along.
///
/// Synchronization: the session and the timer's state belong to `queue`; `shared` is behind a lock.
final class AbletonLinkSource: @unchecked Sendable {
    static let interval = 0.025
    static let tempoRange = 20.0...400.0
    /// An empty session is replaced this often, or, when the music is clearly different (a new track), after
    /// `retuneSeconds`. Small corrections wait: an app that is just joining needs the session to stay put.
    static let renewSeconds = 20.0
    static let retuneSeconds = 5.0
    /// When PulseDeck leaves one other app behind, that app founds a new session too. Sessions less than half a second
    /// apart count as equally old and chance decides, so the next one here waits until it is clearly the younger.
    static let rejoinSeconds = 1.5
    static let tolerance = (bpm: 0.5, beats: 0.15)

    private struct Shared {
        var running = false
        var reading: LinkReading?
        var aloneSince: Double?
        /// Others have been in the session, so the network and its permission work.
        var metOthers = false
    }

    /// One queue for every source, so the last one has left its session before the next founds one.
    static let queue = DispatchQueue(label: "PulseDeck.AbletonLink", qos: .userInteractive)
    private var queue: DispatchQueue { Self.queue }
    /// When a session with others in it was last left. Belongs to `queue`.
    nonisolated(unsafe) private static var leftOthers = -Double.infinity
    private let session: any LinkSession
    private let heard: @Sendable () -> BeatClock?
    private let onTiming: @Sendable (TimingObservation) -> Void
    private var timer: (any DispatchSourceTimer)?
    /// When the session was founded, or last had others in it (Link itself founds a new one when they leave).
    private var founded: Double?
    /// Others have been in this session. One of them may be on its way back in.
    private var wasShared = false
    private let shared = OSAllocatedUnfairLock(initialState: Shared(running: true))

    /// `heard`: the clock found in the audio, if there is one to trust. Both closures run on the source's queue;
    /// `onTiming` must not call back into the source.
    init(session: any LinkSession = LinkLibrarySession(), heard: @escaping @Sendable () -> BeatClock?,
         onTiming: @escaping @Sendable (TimingObservation) -> Void) {
        self.session = session
        self.heard = heard
        self.onTiming = onTiming
    }

    /// The audio tracker's clock without latency compensation; nil while it is unsure or an external source drives.
    static func audioClock(in frame: AudioFrame) -> BeatClock? {
        guard frame.hasTempo, !frame.externalDriving, frame.confidence >= 0.7 else { return nil }
        var c = frame.clock
        c.offset = 0
        return c
    }

    /// Returns at once, like `stop`: founding and leaving a session can take a moment.
    func start() {
        shared.withLock { $0.running = true }
        queue.async { [self] in
            guard timer == nil else { return }
            found { self.heard() }
            founded = nil
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    private func found(at clock: () -> BeatClock?) {
        let wait = Self.leftOthers + Self.rejoinSeconds - HostClock.now()
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }     // the queue has nothing else to do
        session.found(at: clock())
        wasShared = false
    }

    /// No report comes after this returns.
    func stop() {
        let together = shared.withLock {
            defer { $0 = Shared() }
            return ($0.reading?.peers ?? 0) > 0
        }
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            session.leave()
            if together { Self.leftOthers = HostClock.now() }
        }
    }

    /// Changes the tempo for every app in the session.
    func setTempo(_ bpm: Double) {
        guard bpm.isFinite else { return }
        let bpm = min(max(bpm, Self.tempoRange.lowerBound), Self.tempoRange.upperBound)
        queue.async { [self] in if timer != nil { session.setTempo(bpm) } }
    }

    /// One reading. Runs on `queue` (tests call it directly, without `start`).
    func tick() {
        guard let r = session.read() else { return }
        shared.withLock {
            guard $0.running else { return }
            $0.reading = r
            $0.aloneSince = r.peers > 0 ? nil : ($0.aloneSince ?? r.time)
            guard r.peers > 0 else { return }
            $0.metOthers = true
            // `position` can round up to exactly 4.
            onTiming(TimingObservation(time: r.time, bpm: r.bpm, position: r.position < 4 ? max(r.position, 0) : 0,
                                       playing: false))
        }
        if r.peers > 0 { wasShared = true }
        if r.peers == 0, let founded { renewIfNeeded(r, age: r.time - founded) } else { founded = r.time }
    }

    private func renewIfNeeded(_ r: LinkReading, age: Double) {
        guard age >= Self.retuneSeconds else { return }
        let music = heard()
        if age < Self.renewSeconds {
            guard let music else { return }
            let off = (music.position(at: r.time) - r.position).remainder(dividingBy: 4)
            guard abs(music.bpm - r.bpm) > Self.tolerance.bpm || abs(off) > Self.tolerance.beats else { return }
        }
        // Nothing heard: the new session carries on where this one is.
        if wasShared {
            session.leave()
            Self.leftOthers = HostClock.now()
        }
        found { music ?? r.clock }
        founded = r.time
    }

    func status(now: Double) -> TempoSourceStatus {
        var s = TempoSourceStatus()
        s.kind = .abletonLink
        let shared = shared.withLock { $0 }
        guard let r = shared.reading else { return s }
        s.peers = r.peers
        s.sessionBPM = r.bpm
        if let since = shared.aloneSince, !shared.metOthers {
            if now - since > 8 {
                s.message = "Switch on Link in the other app, put both on the same network, and allow PulseDeck under Privacy & Security → Local Network."
                s.permissionPane = .localNetwork
            } else {
                s.message = "Looking for other apps…"
            }
        }
        return s
    }
}
