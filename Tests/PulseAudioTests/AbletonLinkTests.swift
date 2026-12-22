import XCTest
import PulseCore
@testable import PulseAudio

/// A Link session as Ableton's library keeps it: one line of beats shared by every app in it. A tempo change takes
/// effect at a moment and leaves the beat of that moment where it was; a new session starts
/// where it is told, with nobody in it. Used from one thread at a time, like the real one.
private final class FakeLink: LinkSession {
    struct Move: Equatable { var bpm: Double; var position: Double; var time: Double }

    /// The session's clock. Tests set it; nothing here reads the wall clock.
    var now: Double
    var peers = 0
    private var bpm: Double
    private var origin: (time: Double, beat: Double)
    private(set) var reads = 0
    private(set) var left = 0
    /// What `setTempo` was called with.
    private(set) var tempos: [Double] = []
    /// The sessions founded, where the clock given for them was at that moment, and how often others were left behind.
    private(set) var moves: [Move] = []
    private(set) var abandoned = 0

    init(bpm: Double, position: Double, at now: Double) {
        self.now = now
        self.bpm = bpm
        origin = (now, position)
    }

    private func beat(at t: Double) -> Double { origin.beat + (t - origin.time) * bpm / 60 }
    private func retime(_ new: Double, at t: Double) {
        origin = (t, beat(at: t))
        bpm = new
    }

    /// Another app in the session changes the tempo.
    func peerSetsTempo(_ new: Double) { retime(new, at: now) }

    func leave() { left += 1 }

    func read() -> LinkReading? {
        reads += 1
        let p = beat(at: now).truncatingRemainder(dividingBy: 4)
        return LinkReading(time: now, bpm: bpm, position: p < 0 ? p + 4 : p, peers: peers)
    }

    func setTempo(_ new: Double) {
        tempos.append(new)
        retime(new, at: now)
    }

    func found(at clock: BeatClock?) {
        if peers > 0 { abandoned += 1 }
        let clock = clock ?? BeatClock(bpm: 120, t0: now)
        let bar = clock.bar(at: now)
        moves.append(Move(bpm: clock.bpm, position: (bar - bar.rounded(.down)) * 4, time: now))
        guard peers == 0 else { return }       // theirs is older, so it wins
        bpm = clock.bpm
        origin = (now, moves[moves.count - 1].position)
    }
}

/// A value that the source's queue and the test both touch.
private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The source on a fake session, with an `ExternalClock` that is fed the way the analysis thread feeds it.
private struct Rig {
    static let start = 1000.0
    /// What the audio has when Link takes over: another tempo and count, so that nothing agrees by coincidence.
    static let audio = BeatClock(bpm: 100, t0: 900)

    let link: FakeLink
    let source: AbletonLinkSource
    /// What `heard` returns: the tempo found in the audio, nil while there is none to trust.
    let heard: Locked<BeatClock?>
    let reports: Locked<[TimingObservation]>
    private(set) var external = ExternalClock()
    private var ticks = 0
    private var fed = 0

    init(bpm: Double, position: Double, peers: Int, hearing: BeatClock? = nil) {
        let link = FakeLink(bpm: bpm, position: position, at: Self.start)
        link.peers = peers
        let heard = Locked<BeatClock?>(hearing)
        let reports = Locked<[TimingObservation]>([])
        self.link = link
        self.heard = heard
        self.reports = reports
        source = AbletonLinkSource(session: link, heard: { heard.value }, onTiming: { reports.value.append($0) })
        external.setEnabled(true)
    }

    var now: Double { link.now }

    /// The next reading, 1/40 s after the one before (the first is at `start`).
    mutating func tick() {
        link.now = Self.start + Double(ticks) * AbletonLinkSource.interval
        ticks += 1
        source.tick()
        let all = reports.value
        for o in all[fed...] { external.observe(o, current: external.isDriving ? external.clock() : Self.audio) }
        fed = all.count
        external.update(now: link.now)
    }
}

/// How far `clock` is from bar position `beats` at `t`, in beats (±2). `beats` may count on past 4.
private func off(_ clock: BeatClock, at t: Double, from beats: Double) -> Double {
    (clock.bar(at: t) * 4 - beats).remainder(dividingBy: 4)
}

/// The expected numbers are worked out by hand from the tempo: at 150 BPM a reading comes every 1/16 of a beat.
final class AbletonLinkTests: XCTestCase {

    // MARK: Alone

    func testAloneAndHearingNothingTheSessionJustRunsOn() {
        var rig = Rig(bpm: 120, position: 1.5, peers: 0)
        for _ in 0..<1000 { rig.tick() }
        XCTAssertEqual(rig.link.reads, 1000)
        XCTAssertTrue(rig.reports.value.isEmpty)
        XCTAssertTrue(rig.link.tempos.isEmpty)
        XCTAssertEqual(rig.external.state, .searching)
        // Replaced once, after 20 s, by one that carries on: 2 beats a second for 24.975 s, from 1.5.
        XCTAssertEqual(rig.link.moves.map(\.time), [1020])
        let r = rig.link.read()
        XCTAssertEqual(r?.bpm ?? 0, 120, accuracy: 1e-9)
        XCTAssertEqual(r?.position ?? 0, 3.45, accuracy: 1e-6)
    }

    /// The empty session goes where the music is, so that an app that joins later starts in time with it.
    func testAloneItFoundsASessionAtTheMusic() {
        // 150 BPM. At 1005 the music is at beat 37.25 of a count whose "1"s are beats 3, 7, …: 2.25 beats into a bar.
        var rig = Rig(bpm: 120, position: 0.4, peers: 0, hearing: BeatClock(bpm: 150, t0: 990.1, barOffset: 3))
        for _ in 0..<200 { rig.tick() }                        // to 1004.975
        XCTAssertTrue(rig.link.moves.isEmpty, "a session gets 5 s before it is replaced")
        rig.tick()
        XCTAssertEqual(rig.link.moves.count, 1)
        guard let move = rig.link.moves.first else { return }
        XCTAssertEqual(move.bpm, 150)
        XCTAssertEqual(move.position, 2.25, accuracy: 1e-9)
        XCTAssertEqual(move.time, 1005)
        for i in 1...400 {
            rig.tick()
            let r = rig.link.read()
            XCTAssertEqual(r?.bpm, 150)
            XCTAssertEqual(((r?.position ?? .nan) - (2.25 + Double(i) / 16)).remainder(dividingBy: 4), 0, accuracy: 1e-6)
        }
        XCTAssertEqual(rig.link.moves.count, 1)
        XCTAssertTrue(rig.link.tempos.isEmpty)
        XCTAssertTrue(rig.reports.value.isEmpty, "its own empty session is not a tempo source")
    }

    /// When two sessions meet, Link keeps the older one. PulseDeck's empty one must stay young, or a laptop that comes
    /// back after a Wi-Fi dropout would be pulled to the tempo PulseDeck heard.
    func testAnEmptySessionNeverGetsOld() {
        var rig = Rig(bpm: 150, position: 1.75, peers: 0, hearing: BeatClock(bpm: 150, t0: 1000 - 1.75 * 0.4))
        for _ in 0..<2600 { rig.tick() }                       // 65 s, in time with the music throughout
        XCTAssertEqual(rig.link.moves.count, 3)
        for (move, time) in zip(rig.link.moves, [1020.0, 1040, 1060]) { XCTAssertEqual(move.time, time, accuracy: 0.03) }
    }

    func testAnEmptySessionIsRetunedOnlyWhenReallyOff() {
        // 0.04 BPM faster and 0.01 of a beat ahead: well inside the tolerance.
        var rig = Rig(bpm: 150, position: 1.75, peers: 0, hearing: BeatClock(bpm: 150.04, t0: 1000 - 1.76 * 60 / 150.04))
        for _ in 0..<700 { rig.tick() }                        // to 1017.475
        XCTAssertTrue(rig.link.moves.isEmpty)
        // A quarter of a beat ahead is not.
        rig.heard.value = BeatClock(bpm: 150, t0: 1000 - 2 * 0.4)
        rig.tick()
        XCTAssertEqual(rig.link.moves.map(\.time), [rig.now])
        // The tempo changes straight after. That waits until the new session is 5 s old.
        rig.heard.value = BeatClock(bpm: 152, t0: 1000)
        for _ in 0..<198 { rig.tick() }
        XCTAssertEqual(rig.link.moves.count, 1)
        for _ in 0..<4 { rig.tick() }
        XCTAssertEqual(rig.link.moves.count, 2)
        XCTAssertEqual(rig.link.moves.last?.bpm, 152)
    }

    // MARK: With others

    func testFollowsASessionWithOthersInIt() {
        var rig = Rig(bpm: 150, position: 2.5, peers: 2)
        var errors: [Double] = []
        for i in 0..<800 {
            rig.tick()
            let beats = 2.5 + Double(i) / 16
            XCTAssertEqual(rig.reports.value.count, i + 1, "one report for each reading")
            guard let o = rig.reports.value.last else { return }
            XCTAssertEqual(o.time, rig.now)
            XCTAssertEqual(o.bpm, 150)
            XCTAssertTrue((0..<4).contains(o.position))
            XCTAssertEqual((o.position - beats).remainder(dividingBy: 4), 0, accuracy: 1e-9)

            XCTAssertEqual(rig.external.state, .following)
            XCTAssertEqual(rig.external.clock().bpm, 150, accuracy: 1e-9)
            errors.append(off(rig.external.clock(), at: rig.now, from: beats))
        }
        XCTAssertTrue(errors.allSatisfy { abs($0) < 1e-9 }, "the bar position is off by more than a billionth of a beat")
    }

    func testFollowsATempoChangeWithoutLosingTheBar() {
        var rig = Rig(bpm: 150, position: 2.5, peers: 1)
        for _ in 0...200 { rig.tick() }                        // to 1005, where the session is at beat 15
        // Between two readings another app changes the tempo, twice. Each time the beat carries on from where it was:
        // 15 + 0.01 s × 2.5 beats a second = 15.025, then 15.025 + 5 s × 3 = 30.025.
        for change in [(bpm: 180.0, time: 1005.01, beat: 15.025), (bpm: 120.0, time: 1010.01, beat: 30.025)] {
            rig.link.now = change.time
            rig.link.peerSetsTempo(change.bpm)
            var errors: [Double] = []
            for _ in 0..<200 {
                rig.tick()
                XCTAssertEqual(rig.external.clock().bpm, change.bpm, accuracy: 1e-9, "the new tempo is taken at once")
                let beats = change.beat + (rig.now - change.time) * change.bpm / 60
                errors.append(off(rig.external.clock(), at: rig.now, from: beats))
            }
            XCTAssertEqual(rig.external.state, .following)
            // The change is seen 15 ms late, which is at most 0.015 of a beat here, and that is smoothed away.
            XCTAssertTrue(errors.allSatisfy { abs($0) < 0.02 }, "the bar slipped when the tempo went to \(change.bpm)")
            XCTAssertTrue(errors[120...].allSatisfy { abs($0) < 1e-6 }, "not exact again 3 s after going to \(change.bpm)")
        }
        XCTAssertEqual(rig.reports.value.count, 601)
    }

    func testHoldsThenFallsBackToAudioWhenTheOthersLeave() {
        var rig = Rig(bpm: 150, position: 2.5, peers: 1)
        for _ in 0...120 { rig.tick() }                        // the last report is at 1003
        XCTAssertEqual(rig.external.state, .following)
        rig.link.peers = 0

        // The documented times: it holds after 2.5 beats (1 s at 150 BPM), and audio takes over after 5 s.
        XCTAssertEqual(ExternalClock.holdBeats, 2.5)
        XCTAssertEqual(ExternalClock.fallbackSeconds, 5)
        var states: [ExternalClockState] = []
        var errors: [Double] = []
        for _ in 0..<240 {                                     // 0.025 … 6 s after the last report
            rig.tick()
            states.append(rig.external.state)
            if rig.external.isDriving {
                errors.append(off(rig.external.clock(), at: rig.now, from: 2.5 + (rig.now - 1000) * 2.5))
            }
        }
        XCTAssertEqual(rig.reports.value.count, 121, "an empty session is not reported")
        XCTAssertTrue(states[..<39].allSatisfy { $0 == .following }, "following until 0.975 s")
        XCTAssertTrue(states[40..<199].allSatisfy { $0 == .holding }, "holding from 1.025 to 4.975 s")
        XCTAssertTrue(states[200...].allSatisfy { $0 == .searching }, "audio from 5.025 s")
        // For as long as it drives, the clock runs on at the session's tempo and bar.
        XCTAssertGreaterThanOrEqual(errors.count, 199)
        XCTAssertTrue(errors.allSatisfy { abs($0) < 1e-9 })
        XCTAssertTrue(rig.link.moves.isEmpty)

        // Once the audio is trusted again, a new session starts at what it has.
        rig.heard.value = BeatClock(bpm: 126, t0: 990)
        rig.tick()
        XCTAssertEqual(rig.link.moves.count, 1)
        XCTAssertEqual(rig.link.moves.first?.bpm, 126)
    }

    /// Detected tempo is never sent to others: it could be half or double, or come from the music Link is steering.
    func testNeverMovesASessionWithOthersInIt() {
        var rig = Rig(bpm: 120, position: 0.4, peers: 0, hearing: BeatClock(bpm: 150, t0: 990.1, barOffset: 3))
        for _ in 0...200 { rig.tick() }                        // founded at 1005: 150 BPM, bar position 2.25
        XCTAssertEqual(rig.link.moves.count, 1)

        // Another app joins. Then the audio is sure of quite another tempo and downbeat.
        rig.link.peers = 1
        rig.heard.value = BeatClock(bpm: 126, t0: 990.3)
        for _ in 0..<1200 { rig.tick() }                       // 30 s
        XCTAssertEqual(rig.reports.value.count, 1200, "it follows instead")
        XCTAssertEqual(rig.link.moves.count, 1)
        XCTAssertEqual(rig.link.abandoned, 0)
        XCTAssertTrue(rig.link.tempos.isEmpty)
        // The session is where the others have it: 1200 readings (75 beats) on from 2.25.
        let r = rig.link.read()
        XCTAssertEqual(r?.bpm, 150)
        XCTAssertEqual(r?.position ?? .nan, 1.25, accuracy: 1e-6)
        XCTAssertEqual(rig.external.state, .following)
        XCTAssertEqual(rig.external.clock().bpm, 150, accuracy: 1e-9)
        XCTAssertEqual(off(rig.external.clock(), at: rig.now, from: 1.25), 0, accuracy: 1e-6)
    }

    // MARK: Running (the real timer and queue)

    private func poll(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = HostClock.now() + seconds
        while HostClock.now() < end { if done() { return true }; usleep(5_000) }
        return done()
    }

    func testReadsTheSessionOnlyWhileRunning() {
        let rig = Rig(bpm: 150, position: 2.5, peers: 1)
        rig.source.start()
        rig.source.start()                                     // a second start changes nothing
        let ran = poll(5) { rig.reports.value.count >= 3 }
        let running = rig.source.status(now: Rig.start)
        rig.source.stop()
        let count = rig.reports.value.count                    // `stop` returns at once, but nothing is reported after it
        AbletonLinkSource.queue.sync {}                        // from here on the queue is idle, so `link` is ours again
        let reads = rig.link.reads
        XCTAssertTrue(ran, "the timer never fired")
        XCTAssertEqual(running.peers, 1)
        XCTAssertEqual(running.sessionBPM, 150)

        usleep(80_000)
        XCTAssertEqual(rig.reports.value.count, count, "still reading after stop")
        XCTAssertEqual(rig.link.reads, reads)
        XCTAssertEqual(rig.link.left, 1)
        XCTAssertEqual(rig.source.status(now: Rig.start).peers, 0, "a stopped source has no session to show")
        XCTAssertNil(rig.source.status(now: Rig.start).sessionBPM)
    }

    /// The session's tempo changes only through `setTempo`, which is the user's own request.
    func testSetTempoReachesTheSessionOnlyWhenAskedAndRunning() {
        let rig = Rig(bpm: 150, position: 2.5, peers: 1, hearing: BeatClock(bpm: 126, t0: 990))
        let source = rig.source
        source.setTempo(100)                                   // not running: there is no session to change
        source.start()
        source.setTempo(141.5)
        source.setTempo(1000)
        source.setTempo(-3)
        source.setTempo(.nan)
        source.setTempo(.infinity)
        source.stop()                                          // runs after everything queued above
        source.setTempo(90)
        AbletonLinkSource.queue.sync {}
        XCTAssertEqual(rig.link.moves.count, 1, "founded once, at the start")
        XCTAssertEqual(rig.link.left, 1)
        XCTAssertEqual(AbletonLinkSource.tempoRange, 20...400)
        XCTAssertEqual(rig.link.tempos, [141.5, 400, 20], "what was asked for, inside the range, and nothing else")
        XCTAssertEqual(rig.link.read()?.bpm, 20)
    }

    // MARK: Audio clock and status

    func testAudioClockNeedsATrustedTempo() {
        var f = AudioFrame()
        XCTAssertNil(AbletonLinkSource.audioClock(in: f), "nothing analysed yet")
        f.clock = BeatClock(bpm: 126, t0: 12.5, offset: 0.08, barOffset: 3)
        f.hasTempo = true
        f.confidence = 0.7
        XCTAssertEqual(AbletonLinkSource.audioClock(in: f), BeatClock(bpm: 126, t0: 12.5, offset: 0, barOffset: 3),
                       "the clock, without the latency setting")
        f.confidence = 0.69
        XCTAssertNil(AbletonLinkSource.audioClock(in: f))
        f.confidence = 1
        f.hasTempo = false
        XCTAssertNil(AbletonLinkSource.audioClock(in: f))
        f.hasTempo = true
        f.externalDriving = true
        XCTAssertNil(AbletonLinkSource.audioClock(in: f), "the session's own tempo must not come back as heard")
        f.externalDriving = false
        XCTAssertNotNil(AbletonLinkSource.audioClock(in: f))
    }

    /// LOCK keeps the session's clock, maybe doubled or nudged, after the others have left. That is not what the audio has.
    func testAFollowedOrLockedClockIsNotHeardAndDoesNotMeanMusic() {
        let analyzer = HopAnalyzer(sampleRate: 48_000)
        let silence = [Float](repeating: 0, count: 512)
        analyzer.apply(.externalEnabled(true))
        for i in 0..<20 {
            let t = 1000 + Double(i) * 512 / 48_000
            analyzer.apply(.external(TimingObservation(time: t, bpm: 120, position: (Double(i) * 512 / 24_000)
                .truncatingRemainder(dividingBy: 4), playing: false)))
            _ = silence.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
        }
        var f = silence.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: 1000.3) }
        XCTAssertEqual(analyzer.external.state, .following)
        XCTAssertTrue(f.externalDriving)
        XCTAssertTrue(f.externalPlaying, "nothing was ever heard: the audio is not connected, so the show goes on")
        XCTAssertNil(AbletonLinkSource.audioClock(in: f))
        analyzer.apply(.lock(true))
        f = silence.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: 1010) }
        XCTAssertEqual(analyzer.external.state, .locked)
        XCTAssertEqual(f.confidence, 1)
        XCTAssertNil(AbletonLinkSource.audioClock(in: f))
        analyzer.apply(.lock(false))

        // Once music has been heard, silence means that it stopped, although the session counts on.
        var noise = SystemRandomNumberGenerator()
        var t = 1010.1
        for _ in 0..<200 {
            let loud = (0..<512).map { _ in Float.random(in: -0.8...0.8, using: &noise) }
            f = loud.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            t += 512 / 48_000
        }
        XCTAssertGreaterThan(f.loudTime, 0)
        for i in 0..<8 {
            let o = TimingObservation(time: t, bpm: 120, position: Double(i) * 512 / 24_000, playing: false)
            analyzer.apply(.external(o))
            f = silence.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            t += 512 / 48_000
        }
        XCTAssertEqual(analyzer.external.state, .following)
        XCTAssertFalse(f.externalPlaying)
    }

    func testStatusShowsTheSessionAndHelpsWhenNobodyIsFound() {
        let rig = Rig(bpm: 124, position: 0, peers: 0)
        let link = rig.link, source = rig.source
        var s = source.status(now: 1000)
        XCTAssertEqual(s.kind, .abletonLink)
        XCTAssertEqual(s.peers, 0)
        XCTAssertNil(s.sessionBPM)
        XCTAssertNil(s.message)
        XCTAssertNil(s.permissionPane)

        source.tick()                                          // alone since 1000
        link.now = 1007
        source.tick()
        s = source.status(now: 1008)
        XCTAssertEqual(s.peers, 0)
        XCTAssertEqual(s.sessionBPM, 124)
        let looking = s.message
        XCTAssertNotNil(looking)
        XCTAssertNil(s.permissionPane, "8 s is still looking")
        s = source.status(now: 1008.1)
        XCTAssertEqual(s.permissionPane, .localNetwork)
        XCTAssertNotEqual(s.message, looking)
        XCTAssertEqual(s.message?.contains("Local Network"), true)
        XCTAssertFalse(s.failed)

        link.peers = 3
        link.now = 1009
        source.tick()
        s = source.status(now: 1030)
        XCTAssertEqual(s.peers, 3)
        XCTAssertEqual(s.sessionBPM, 124)
        XCTAssertNil(s.message)
        XCTAssertNil(s.permissionPane)

        // The others leave. They were here, so the network and the permission work: nothing to help with.
        link.peers = 0
        link.now = 1040
        source.tick()
        s = source.status(now: 1060)
        XCTAssertEqual(s.peers, 0)
        XCTAssertEqual(s.sessionBPM, 124)
        XCTAssertNil(s.message)
        XCTAssertNil(s.permissionPane)
    }
}
