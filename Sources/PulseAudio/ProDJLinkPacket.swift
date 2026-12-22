import Foundation

/// Packets of the PRO DJ LINK protocol that players and mixers **broadcast**, i.e. everything that can be read
/// without joining the network.
///
/// There is no public specification. This is an independent implementation of the packet facts documented by the
/// Deep Symmetry "DJ Link Ecosystem Analysis"; the comments name the page each layout comes from:
/// - packets:  https://djl-analysis.deepsymmetry.org/djl-analysis/packets.html (header, kinds, ports)
/// - startup:  https://djl-analysis.deepsymmetry.org/djl-analysis/startup.html (keep-alive)
/// - beats:    https://djl-analysis.deepsymmetry.org/djl-analysis/beats.html (beat, absolute position)
/// - mixer:    https://djl-analysis.deepsymmetry.org/djl-analysis/mixer_integration.html (channels on air)
///
/// Device status (port 50002: play state, tempo-master flag, loaded track) is left out on purpose: players send it
/// only to devices that have announced themselves, and PulseDeck never announces itself.
///
/// All multi-byte fields are big-endian. Parsing is pure and total: anything malformed or truncated gives nil.
enum ProDJLinkPacket: Equatable, Sendable {
    case keepAlive(KeepAlive)
    case beat(Beat)
    case onAir(OnAir)
    case position(Position)

    /// "I am still here", every 1.5 s (mixers) to 2 s (players) on port 50000.
    struct KeepAlive: Equatable, Sendable {
        var device: Int
        var name: String
        var isMixer: Bool
    }

    /// Sent at the moment a beat starts, on port 50001. Players send it only while playing a track with a beat grid.
    struct Beat: Equatable, Sendable {
        var device: Int
        var name: String
        /// Tempo with the pitch applied: what the player's display shows. Nil when unknown or stopped.
        var bpm: Double?
        /// 0...3 (0 = downbeat); nil when the packet has no valid value.
        var beatInBar: Int?
    }

    /// Which channels can be heard in the mix, broadcast by the mixer on port 50001.
    struct OnAir: Equatable, Sendable {
        var device: Int
        /// Index 0 = channel 1. Four or six channels.
        var channels: [Bool]
    }

    /// Playhead report of CDJ-3000 and newer, every 30 ms while a track is loaded, port 50001.
    struct Position: Equatable, Sendable {
        var device: Int
        var name: String
        var playheadMs: Int
    }

    /// The first ten bytes of every packet ("Qspt1WmJOL").
    static let magic: [UInt8] = [0x51, 0x73, 0x70, 0x74, 0x31, 0x57, 0x6d, 0x4a, 0x4f, 0x4c]

    /// Announcements (keep-alive) and beats arrive on different ports, and the same kind byte means different things
    /// on each.
    enum Port: UInt16, CaseIterable, Sendable {
        case announcements = 50000
        case beats = 50001
    }

    static func parse(_ data: UnsafeRawBufferPointer, port: Port) -> ProDJLinkPacket? {
        let r = Reader(data)
        guard data.count >= 0x24, data.prefix(magic.count).elementsEqual(magic) else { return nil }
        switch (port, r.u8(0x0a)) {
        case (.announcements, 0x06): return parseKeepAlive(r)
        case (.beats, 0x28): return parseBeat(r)
        case (.beats, 0x03): return parseOnAir(r)
        case (.beats, 0x0b): return parsePosition(r)
        default: return nil
        }
    }

    /// startup: name 0c–1f, total length 22–23 (0036), device 24, MAC 26–2b, IP 2c–2f, device type 34 (1 = player,
    /// 2 = mixer).
    private static func parseKeepAlive(_ r: Reader) -> ProDJLinkPacket? {
        guard r.count >= 0x36, r.u16(0x22) <= r.count, r.u8(0x24) != 0 else { return nil }
        return .keepAlive(KeepAlive(device: r.u8(0x24), name: r.string(0x0c, 20), isMixer: r.u8(0x34) == 2))
    }

    /// beats: name 0b–1e, device 21, remaining length 22–23 (003c), pitch 54–57, track BPM × 100 at 5a–5b,
    /// beat in bar 5c (1...4).
    private static func parseBeat(_ r: Reader) -> ProDJLinkPacket? {
        guard r.hasRemaining(0x3c), r.u8(0x21) != 0 else { return nil }
        let track = r.u16(0x5a)                                  // ffff = no tempo
        let bpm = Double(track) / 100 * Double(r.u32(0x54)) / Double(0x100000)
        let b = r.u8(0x5c)
        return .beat(Beat(device: r.u8(0x21), name: r.string(0x0b, 20),
                          bpm: track != 0xffff && ExternalClock.validBPM.contains(bpm) ? bpm : nil,
                          beatInBar: (1...4).contains(b) ? b - 1 : nil))
    }

    /// mixer: device 21, flags 24–27; the six-channel form (subtype 03 at byte 20) adds two at 2d–2e.
    private static func parseOnAir(_ r: Reader) -> ProDJLinkPacket? {
        let six = r.u8(0x20) == 3
        guard r.hasRemaining(six ? 0x11 : 0x09), r.u8(0x21) != 0 else { return nil }
        let offsets = [0x24, 0x25, 0x26, 0x27] + (six ? [0x2d, 0x2e] : [])
        return .onAir(OnAir(device: r.u8(0x21), channels: offsets.map { r.u8($0) != 0 }))
    }

    /// beats: device 21, track length (s) 24–27, playhead (ms) 28–2b, pitch 2c–2f, BPM × 10 at 38–3b.
    private static func parsePosition(_ r: Reader) -> ProDJLinkPacket? {
        guard r.hasRemaining(0x18), r.u8(0x21) != 0 else { return nil }
        return .position(Position(device: r.u8(0x21), name: r.string(0x0b, 20), playheadMs: r.u32(0x28)))
    }

    /// Bounds-checked big-endian access (0 outside the packet).
    private struct Reader {
        let data: UnsafeRawBufferPointer
        var count: Int { data.count }

        init(_ data: UnsafeRawBufferPointer) { self.data = data }

        func u8(_ i: Int) -> Int { data.indices.contains(i) ? Int(data[i]) : 0 }
        func u16(_ i: Int) -> Int { u8(i) << 8 | u8(i + 1) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }

        /// The packet declares at least `n` bytes after the length field (22–23) and really holds what it declares.
        func hasRemaining(_ n: Int) -> Bool {
            let declared = u16(0x22)
            return declared >= n && count >= 0x24 + declared
        }

        /// A zero-padded device name; only printable ASCII is kept.
        func string(_ start: Int, _ length: Int) -> String {
            let bytes = (start..<start + length).map { u8($0) }.prefix { $0 != 0 }.filter { (0x20...0x7e).contains($0) }
            return String(bytes.map { Character(UnicodeScalar(UInt8($0))) }).trimmingCharacters(in: .whitespaces)
        }
    }
}
