import XCTest
import PulseCore
@testable import PulseAudio

/// Two real Link instances finding each other over the local network. Off by default: it would also join any Link
/// session that happens to be running nearby, it takes about 20 s of real time, and it finds nothing unless the
/// terminal (or Xcode) running it is allowed under Privacy & Security → Local Network.
///
///     PULSEDECK_LIVE_LINK=1 swift test --filter AbletonLinkLiveTests
final class AbletonLinkLiveTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var external = ExternalClock()
        init() { external.setEnabled(true) }
        func observe(_ o: TimingObservation) {
            lock.withLock { external.observe(o, current: BeatClock(bpm: 100, t0: o.time - 50)); external.update(now: o.time) }
        }
        var value: ExternalClock { lock.withLock { external } }
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PULSEDECK_LIVE_LINK"] == "1", "set PULSEDECK_LIVE_LINK=1")
    }

    private func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = HostClock.now() + seconds
        while HostClock.now() < end { if done() { return true }; usleep(20_000) }
        return done()
    }

    func testJoinsFollowsAndLeaves() throws {
        let other = LinkLibrarySession()
        other.found(at: BeatClock(bpm: 133, t0: HostClock.now()))
        defer { other.leave() }
        usleep(3_000_000)
        // Stop here rather than go on in somebody else's session: this test changes the tempo.
        guard other.read()?.peers == 0 else {
            return XCTFail("another Link app is on this network; close it for this test")
        }

        let clock = Clock()
        let source = AbletonLinkSource(heard: { nil }, onTiming: { clock.observe($0) })
        source.start()
        defer { source.stop() }
        guard wait(10, until: { clock.value.state == .following }) else { return XCTFail("never found the other session") }
        usleep(2_000_000)

        // Joining must not change the session (Ableton's TEMPO-2).
        XCTAssertEqual((other.read()?.bpm ?? 0), 133, accuracy: 0.01)
        XCTAssertEqual(clock.value.clock().bpm, 133, accuracy: 0.01)
        var worst = 0.0
        for _ in 0..<100 {
            let r = try XCTUnwrap(other.read())
            let off = (clock.value.clock().bar(at: r.time) * 4 - r.position).remainder(dividingBy: 4)
            worst = max(worst, abs(off) * 60 / 133 * 1000)
            usleep(20_000)
        }
        print(String(format: "Link: worst difference from the other app %.2f ms", worst))
        XCTAssertLessThan(worst, 5)

        // The other app changes the tempo; then we do (TEMPO-1).
        other.setTempo(97)
        XCTAssertTrue(wait(3) { abs(clock.value.clock().bpm - 97) < 0.01 })
        source.setTempo(141.5)
        XCTAssertTrue(wait(3) { abs((other.read()?.bpm ?? 0) - 141.5) < 0.01 })

        other.leave()
        XCTAssertTrue(wait(12) { source.status(now: HostClock.now()).peers == 0 })
    }

    /// An app that joins PulseDeck's empty session gets the tempo and bar of the music, not a default.
    func testALaterAppStartsInTimeWithTheMusic() throws {
        let music = BeatClock(bpm: 127.3, t0: HostClock.now() - 100.1)
        let source = AbletonLinkSource(heard: { music }, onTiming: { _ in })
        source.start()
        defer { source.stop() }
        usleep(3_000_000)
        guard source.status(now: HostClock.now()).peers == 0 else {
            return XCTFail("another Link app is on this network; close it for this test")
        }
        let other = LinkLibrarySession()
        other.found(at: BeatClock(bpm: 90, t0: HostClock.now()))
        defer { other.leave() }
        guard wait(10, until: { other.read()?.peers == 1 }) else { return XCTFail("the two never found each other") }
        usleep(2_000_000)
        let r = try XCTUnwrap(other.read())
        XCTAssertEqual(r.bpm, 127.3, accuracy: 0.05)
        let off = (music.bar(at: r.time) * 4 - r.position).remainder(dividingBy: 4)
        XCTAssertEqual(off, 0, accuracy: 0.05)
    }

    /// However often Link is switched off and on here, with the audio sure of other tempos, the laptop keeps its own.
    func testAnExistingSessionKeepsItsTempo() throws {
        let laptop = LinkLibrarySession()
        defer { laptop.leave() }
        laptop.found(at: BeatClock(bpm: 133, t0: HostClock.now()))
        usleep(2_000_000)
        guard laptop.read()?.peers == 0 else { return XCTFail("another Link app is on this network; close it for this test") }
        for bpm in [90.0, 101, 174, 87, 150, 66] {
            let music = BeatClock(bpm: bpm, t0: HostClock.now())
            let source = AbletonLinkSource(heard: { music }, onTiming: { _ in })
            source.start()
            defer { source.stop() }
            guard wait(10, until: { source.status(now: HostClock.now()).peers == 1 }) else {
                return XCTFail("the two never found each other")
            }
            usleep(500_000)
            XCTAssertEqual(laptop.read()?.bpm ?? 0, 133, accuracy: 0.01)
            XCTAssertEqual(source.status(now: HostClock.now()).sessionBPM ?? 0, 133, accuracy: 0.01)
        }
    }

    /// An empty session is replaced again and again all night.
    func testReplacingTheSessionLeaksNothing() {
        func openFiles() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }
        func threads() -> Int {
            var list: thread_act_array_t?
            var n: mach_msg_type_number_t = 0
            guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return -1 }
            for i in 0..<Int(n) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(n) * MemoryLayout<thread_t>.stride))
            return Int(n)
        }
        let link = LinkLibrarySession()
        func cycle(_ n: Int) {
            for i in 0..<n {
                link.found(at: BeatClock(bpm: 120 + Double(i % 9), t0: HostClock.now()))
                usleep(100_000)
            }
            link.leave()
        }
        cycle(5)
        let before = (openFiles(), threads())
        cycle(150)
        let after = (openFiles(), threads())
        print("Link: files \(before.0) -> \(after.0), threads \(before.1) -> \(after.1)")
        XCTAssertLessThanOrEqual(after.0, before.0 + 3)
        XCTAssertLessThanOrEqual(after.1, before.1 + 5)
    }
}
