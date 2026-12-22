import XCTest
import Darwin
import PulseCore
@testable import PulseAudio

/// Packets built by hand from the layouts in the DJ Link Ecosystem Analysis (links in ProDJLinkPacket.swift).
/// No packet here was captured from a player.
private enum Fixture {
    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
    static func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v & 0xffff) }
    static func fill(_ n: Int, _ v: UInt8 = 0) -> [UInt8] { [UInt8](repeating: v, count: n) }
    static func name(_ s: String) -> [UInt8] { Array((Array(s.utf8) + fill(20)).prefix(20)) }

    // Built by appending: long array concatenations are very slow to type-check.
    static func keepAlive(_ device: Int, _ n: String = "CDJ-2000nexus", mixer: Bool = false) -> [UInt8] {
        var b = ProDJLinkPacket.magic
        b += [0x06, 0x00] as [UInt8]
        b += name(n)
        b += [0x01, 0x02] as [UInt8]
        b += be16(0x36)
        b += [UInt8(device), 0x01]
        b += [2, 0, 0, 0, 0, 1] as [UInt8]          // MAC
        b += [169, 254, 1, 2] as [UInt8]            // IP
        b += [2, 0, 0, 0] as [UInt8]                // peers, zeros
        b += [mixer ? 2 : 1, 0] as [UInt8]
        return b
    }

    /// Header of the port 50001 packets: the name starts one byte earlier, then subtype, device, remaining length.
    private static func header(_ kind: UInt8, _ n: String, subtype: UInt8 = 0, _ device: Int, remaining: Int) -> [UInt8] {
        var b = ProDJLinkPacket.magic
        b.append(kind)
        b += name(n)
        b += [0x01, subtype, UInt8(device)]
        b += be16(remaining)
        return b
    }

    /// `pitch`: 0x100000 = 0 %. `beat`: 1...4.
    static func beat(_ device: Int, bpm: Double, pitch: Int = 0x100000, beat: Int, name n: String = "CDJ-2000nexus") -> [UInt8] {
        var b = header(0x28, n, device, remaining: 0x3c)
        for ms in [500, 1000, 2000, 2000, 4000, 4000] { b += be32(ms) }
        b += fill(24, 0xff)
        b += be32(pitch)
        b += fill(2)
        b += be16(Int((bpm * 100).rounded()))
        b += [UInt8(beat), 0, 0, UInt8(device)]
        return b
    }

    static func onAir(_ flags: [Bool]) -> [UInt8] {
        let f: [UInt8] = flags.map { $0 ? 1 : 0 }
        let six = flags.count == 6
        var b = header(0x03, six ? "DJM-V10" : "DJM-900NXS2", subtype: six ? 3 : 0, 0x21, remaining: six ? 0x11 : 0x09)
        b += f[0..<4]
        b += fill(5)
        if six {
            b += f[4..<6]
            b += fill(6)
        }
        return b
    }

    static func position(_ device: Int, playheadMs: Int) -> [UInt8] {
        var b = header(0x0b, "CDJ-3000", device, remaining: 0x18)
        b += be32(300)
        b += be32(playheadMs)
        b += be32(326)
        b += fill(8)
        b += be32(1202)
        return b
    }
}

private func parse(_ bytes: [UInt8], _ port: ProDJLinkPacket.Port = .beats) -> ProDJLinkPacket? {
    bytes.withUnsafeBytes { ProDJLinkPacket.parse($0, port: port) }
}

final class ProDJLinkPacketTests: XCTestCase {

    func testFixtureLengthsMatchTheDocumentation() {
        XCTAssertEqual(Fixture.keepAlive(1).count, 0x36)
        XCTAssertEqual(Fixture.beat(1, bpm: 128, beat: 1).count, 0x60)
        XCTAssertEqual(Fixture.onAir([true, false, false, false]).count, 0x2d)
        XCTAssertEqual(Fixture.onAir([true, false, false, false, true, false]).count, 0x35)
        XCTAssertEqual(Fixture.position(1, playheadMs: 0).count, 0x3c)
    }

    func testKeepAlive() {
        XCTAssertEqual(parse(Fixture.keepAlive(3), .announcements),
                       .keepAlive(.init(device: 3, name: "CDJ-2000nexus", isMixer: false)))
        XCTAssertEqual(parse(Fixture.keepAlive(0x21, "DJM-900NXS2", mixer: true), .announcements),
                       .keepAlive(.init(device: 0x21, name: "DJM-900NXS2", isMixer: true)))
    }

    func testBeatTempoIncludesPitch() {
        guard case .beat(let plain)? = parse(Fixture.beat(2, bpm: 128, beat: 1)) else { return XCTFail("no beat") }
        XCTAssertEqual(plain.device, 2)
        XCTAssertEqual(plain.bpm ?? 0, 128, accuracy: 1e-9)
        XCTAssertEqual(plain.beatInBar, 0)
        // 132.01 BPM track at −3.05 %.
        guard case .beat(let slow)? = parse(Fixture.beat(1, bpm: 132.01, pitch: 0xF8312, beat: 4)) else { return XCTFail("no beat") }
        XCTAssertEqual(slow.bpm ?? 0, 127.98, accuracy: 0.01)
        XCTAssertEqual(slow.beatInBar, 3)
    }

    func testBeatWithoutUsableValues() {
        var noTempo = Fixture.beat(1, bpm: 100, beat: 1)
        noTempo[0x5a] = 0xff; noTempo[0x5b] = 0xff
        guard case .beat(let a)? = parse(noTempo) else { return XCTFail("no beat") }
        XCTAssertNil(a.bpm)
        guard case .beat(let b)? = parse(Fixture.beat(1, bpm: 100, pitch: 0, beat: 0)) else { return XCTFail("no beat") }
        XCTAssertNil(b.bpm, "pitch −100 % is a standstill")
        XCTAssertNil(b.beatInBar)
        guard case .beat(let c)? = parse(Fixture.beat(1, bpm: 100, beat: 9)) else { return XCTFail("no beat") }
        XCTAssertNil(c.beatInBar)
    }

    func testOnAirFourAndSixChannels() {
        XCTAssertEqual(parse(Fixture.onAir([true, false, true, false])),
                       .onAir(.init(device: 0x21, channels: [true, false, true, false])))
        XCTAssertEqual(parse(Fixture.onAir([false, false, false, false, true, false])),
                       .onAir(.init(device: 0x21, channels: [false, false, false, false, true, false])))
    }

    func testPosition() {
        XCTAssertEqual(parse(Fixture.position(5, playheadMs: 123_456)),
                       .position(.init(device: 5, name: "CDJ-3000", playheadMs: 123_456)))
    }

    func testTheSameKindMeansNothingOnTheOtherPort() {
        XCTAssertNil(parse(Fixture.beat(1, bpm: 128, beat: 1), .announcements))
        XCTAssertNil(parse(Fixture.keepAlive(1), .beats))
    }

    func testEveryTruncationIsRejected() {
        let all: [([UInt8], ProDJLinkPacket.Port)] = [
            (Fixture.keepAlive(1), .announcements), (Fixture.beat(1, bpm: 128, beat: 1), .beats),
            (Fixture.onAir([true, true, true, true]), .beats),
            (Fixture.onAir([true, true, true, true, true, true]), .beats), (Fixture.position(1, playheadMs: 9), .beats),
        ]
        for (bytes, port) in all {
            XCTAssertNotNil(parse(bytes, port))
            for n in 0..<bytes.count { XCTAssertNil(parse(Array(bytes[..<n]), port), "\(n) of \(bytes.count) bytes") }
        }
    }

    func testRejectsWrongMagicDeviceZeroAndLyingLengths() {
        var bad = Fixture.beat(1, bpm: 128, beat: 1); bad[3] ^= 0xff
        XCTAssertNil(parse(bad))
        XCTAssertNil(parse(Fixture.beat(0, bpm: 128, beat: 1)))
        var long = Fixture.beat(1, bpm: 128, beat: 1); long[0x22] = 0xff
        XCTAssertNil(parse(long))
        var short = Fixture.beat(1, bpm: 128, beat: 1); short[0x23] = 0x04
        XCTAssertNil(parse(short))
    }

    func testFuzzedInputNeverCrashesAndNeverLeaksBadValues() {
        var rng = SystemRandomNumberGenerator()
        let seeds = [Fixture.keepAlive(1), Fixture.beat(1, bpm: 128, beat: 1), Fixture.onAir([true, true, true, true]),
                     Fixture.position(1, playheadMs: 9)]
        var network = ProDJLinkNetwork()
        for i in 0..<20_000 {
            var bytes: [UInt8]
            if i % 2 == 0 {
                bytes = i % 4 == 0 ? ProDJLinkPacket.magic : []
                let extra = Int.random(in: 0...300, using: &rng)
                for _ in 0..<extra { bytes.append(UInt8.random(in: 0...255, using: &rng)) }
            } else {
                bytes = seeds[i / 2 % seeds.count]
                for _ in 0..<Int.random(in: 1...8, using: &rng) {
                    bytes[Int.random(in: 10..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                }
            }
            for port in ProDJLinkPacket.Port.allCases {
                guard let p = parse(bytes, port) else { continue }
                if let o = network.ingest(p, at: 100 + Double(i) * 0.01) {
                    XCTAssertTrue(ExternalClock.validBPM.contains(o.bpm))
                    XCTAssertTrue((0..<4).contains(o.position))
                }
            }
        }
    }
}

final class ProDJLinkNetworkTests: XCTestCase {
    private var net = ProDJLinkNetwork()

    override func setUp() { net = ProDJLinkNetwork() }

    @discardableResult
    private func feed(_ bytes: [UInt8], _ t: Double, _ port: ProDJLinkPacket.Port = .beats) -> TimingObservation? {
        guard let p = parse(bytes, port) else { XCTFail("fixture did not parse"); return nil }
        return net.ingest(p, at: t)
    }

    /// Beats every half second (120 BPM) from the given players, `from` ..< `to`.
    private func play(_ ids: [Int], from: Double, to: Double, bpm: [Int: Double] = [:], also: ((Double) -> Void)? = nil) {
        var t = from
        var i = 0
        while t < to {
            also?(t)
            for id in ids { feed(Fixture.beat(id, bpm: bpm[id] ?? 120, beat: i % 4 + 1), t + Double(id) * 0.01) }
            t += 0.5
            i += 1
        }
    }

    func testFindsPlayersAndForgetsThem() {
        feed(Fixture.keepAlive(1), 0, .announcements)
        feed(Fixture.keepAlive(0x21, "DJM-900NXS2", mixer: true), 0, .announcements)
        var s = net.snapshot(at: 1)
        XCTAssertEqual(s.players.map(\.id), [1, 0x21])
        XCTAssertEqual(s.players.map(\.role), [.player, .mixer])
        XCTAssertFalse(s.players[0].isPlaying)
        XCTAssertNil(s.followed)
        feed(Fixture.keepAlive(1), 9, .announcements)
        s = net.snapshot(at: 11)
        XCTAssertEqual(s.players.map(\.id), [1], "the mixer was last heard 11 s ago")
    }

    func testReportsBeatsOfTheOnlyPlayer() {
        let o = feed(Fixture.beat(2, bpm: 128, beat: 3), 10)
        XCTAssertEqual(o, TimingObservation(time: 10, bpm: 128, position: 2, knowsBar: true, sourceID: 2))
        XCTAssertNil(feed(Fixture.beat(2, bpm: 128, beat: 3), 10.002), "the same beat over a second interface")
        XCTAssertTrue(net.snapshot(at: 10.5).players[0].isPlaying)
        XCTAssertFalse(net.snapshot(at: 12).players[0].isPlaying)
    }

    /// The mixer beats all the time, at 120 BPM when nothing plays, so it is never followed.
    func testNeverFollowsTheMixer() {
        for i in 0..<8 { XCTAssertNil(feed(Fixture.beat(0x21, bpm: 120, beat: i % 4 + 1, name: "DJM-900NXS2"), Double(i) * 0.5)) }
        XCTAssertNil(net.snapshot(at: 4).followed)
    }

    func testAutomaticPrefersTheDeckOnAirButOnlyAfterItStaysSo() {
        play([1, 2], from: 0, to: 4)
        XCTAssertEqual(net.snapshot(at: 4).followed, 1)
        play([1, 2], from: 4, to: 5) { self.feed(Fixture.onAir([false, true, false, false]), $0) }
        XCTAssertEqual(net.snapshot(at: 5).followed, 1, "no switch before two seconds")
        play([1, 2], from: 5, to: 8) { self.feed(Fixture.onAir([false, true, false, false]), $0) }
        let s = net.snapshot(at: 8)
        XCTAssertEqual(s.followed, 2)
        XCTAssertEqual(s.reason, "on air")
        XCTAssertEqual(s.players.first { $0.id == 2 }?.onAir, true)
        XCTAssertEqual(s.players.first { $0.id == 1 }?.onAir, false)
    }

    func testAutomaticMatchesTheMixerTempo() {
        play([1, 2], from: 0, to: 6, bpm: [1: 124, 2: 126]) { t in
            self.feed(Fixture.beat(0x21, bpm: 126, beat: 1, name: "DJM-2000nexus"), t)
        }
        let s = net.snapshot(at: 6)
        XCTAssertEqual(s.followed, 2)
        XCTAssertEqual(s.reason, "same tempo as the mixer")
    }

    func testMovesOnWhenTheFollowedPlayerStops() {
        play([1, 2], from: 0, to: 4)
        XCTAssertEqual(net.snapshot(at: 4).followed, 1)
        play([2], from: 4, to: 6)
        XCTAssertEqual(net.snapshot(at: 6).followed, 2)
    }

    func testAPickedPlayerIsNeverSwapped() {
        net.select(2)
        play([1, 2], from: 0, to: 4)
        XCTAssertEqual(net.snapshot(at: 4).followed, 2)
        play([1], from: 4, to: 20)
        XCTAssertEqual(net.snapshot(at: 20).followed, 2)
        XCTAssertNil(feed(Fixture.beat(1, bpm: 120, beat: 1), 20))
        XCTAssertNotNil(feed(Fixture.beat(2, bpm: 120, beat: 1), 20.1))
        net.select(nil)
        XCTAssertNotNil(feed(Fixture.beat(1, bpm: 120, beat: 2), 20.5))
    }

    func testAStillPlayheadMeansPaused() {
        feed(Fixture.beat(1, bpm: 120, beat: 1), 0)
        for i in 0..<20 { feed(Fixture.position(1, playheadMs: 1000), Double(i) * 0.03) }
        XCTAssertFalse(net.snapshot(at: 0.6).players[0].isPlaying)
        for i in 0..<20 { feed(Fixture.position(1, playheadMs: 1000 + i * 30), 0.6 + Double(i) * 0.03) }
        XCTAssertTrue(net.snapshot(at: 1.18).players[0].isPlaying)
    }
}

/// Real sockets, on 127.0.0.1 and free ports only: nothing leaves this Mac.
final class ProDJLinkListenerTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(ProDJLinkPacket, Double)] = []
        func add(_ p: ProDJLinkPacket, _ t: Double) { lock.withLock { items.append((p, t)) } }
        var all: [(ProDJLinkPacket, Double)] { lock.withLock { items } }
    }

    private let freePorts: [ProDJLinkPacket.Port: UInt16] = [.announcements: 0, .beats: 0]

    private func send(_ bytes: [UInt8], to port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = in_addr_t(0x7f00_0001).bigEndian
        let n = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(n, bytes.count)
    }

    func testReceivesOverLoopbackAndSurvivesGarbage() throws {
        let box = Box()
        let listener = ProDJLinkListener { box.add($0, $1) }
        try listener.start(address: in_addr_t(0x7f00_0001), ports: freePorts)
        defer { listener.stop() }
        let announcements = try XCTUnwrap(listener.boundPort(.announcements))
        let beats = try XCTUnwrap(listener.boundPort(.beats))

        let before = HostClock.now()
        send([], to: beats)
        send([1, 2, 3], to: beats)
        send([UInt8](repeating: 0xff, count: 4000), to: beats)
        send(Fixture.keepAlive(1), to: announcements)
        send(Fixture.beat(1, bpm: 128, beat: 1), to: beats)
        let deadline = Date().addingTimeInterval(3)
        while box.all.count < 2, Date() < deadline { usleep(5000) }

        let got = box.all
        XCTAssertEqual(got.count, 2)
        XCTAssertTrue(got.contains { if case .keepAlive(let k) = $0.0 { k.device == 1 } else { false } })
        XCTAssertTrue(got.contains { if case .beat(let b) = $0.0 { b.bpm == 128 } else { false } })
        for (_, t) in got { XCTAssertTrue(t >= before && t <= HostClock.now()) }
    }

    func testPortInUseIsReportedAndFreedByStop() throws {
        let first = ProDJLinkListener { _, _ in }
        try first.start(address: in_addr_t(0x7f00_0001), ports: freePorts)
        let taken = try XCTUnwrap(first.boundPort(.beats))
        let second = ProDJLinkListener { _, _ in }
        let ports: [ProDJLinkPacket.Port: UInt16] = [.announcements: 0, .beats: taken]
        XCTAssertThrowsError(try second.start(address: in_addr_t(0x7f00_0001), ports: ports)) {
            XCTAssertEqual($0 as? ProDJLinkListener.Failure, .portInUse(taken))
        }
        first.stop()
        XCTAssertNoThrow(try second.start(address: in_addr_t(0x7f00_0001), ports: ports))
        second.stop()
        second.stop()
    }
}
