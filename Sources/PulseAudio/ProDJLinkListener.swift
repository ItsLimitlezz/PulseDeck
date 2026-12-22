import Foundation
import Darwin
import os
import PulseCore

/// Listens on the two PRO DJ LINK broadcast ports. **Receive-only**: this file contains no call that sends.
///
/// Plain BSD sockets rather than Network.framework: one wildcard UDP socket per port gets every broadcast on every
/// interface, keeps working when interfaces come and go, and can't be made to answer by accident.
///
/// The ports are bound exclusively, without SO_REUSEPORT. With sharing, macOS hands each unicast packet to only one
/// of the sockets, so PulseDeck could swallow packets meant for rekordbox on the same Mac.
///
/// Synchronization: `start` / `stop` on one thread (the main actor); the receive thread owns the descriptors
/// between them and is joined by `stop`.
final class ProDJLinkListener: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case portInUse(UInt16)
        case system(Int32)
    }

    /// Called on the receive thread.
    typealias Handler = @Sendable (ProDJLinkPacket, _ receivedAt: Double) -> Void

    private let handler: Handler
    private var sockets: [(fd: Int32, port: ProDJLinkPacket.Port)] = []
    private var wake: (read: Int32, write: Int32) = (-1, -1)
    private let exited = DispatchSemaphore(value: 0)

    init(handler: @escaping Handler) { self.handler = handler }

    deinit { stop() }

    /// Tests pass the loopback address and port 0 (any free port) so nothing touches the real network.
    func start(address: in_addr_t = INADDR_ANY, ports: [ProDJLinkPacket.Port: UInt16] = [:]) throws {
        guard sockets.isEmpty else { return }
        do {
            for p in ProDJLinkPacket.Port.allCases {
                let fd = try Self.open(address: address, port: ports[p] ?? p.rawValue)
                sockets.append((fd: fd, port: p))
            }
            var fds: [Int32] = [0, 0]
            guard pipe(&fds) == 0 else { throw Failure.system(errno) }
            wake = (fds[0], fds[1])
        } catch {
            for s in sockets { close(s.fd) }
            sockets = []
            throw error
        }
        let openSockets = sockets, wakeFD = wake.read
        let t = Thread { [handler, exited] in
            Self.receive(sockets: openSockets, wake: wakeFD, handler: handler)
            exited.signal()
        }
        t.name = "PulseDeck.ProDJLink"
        t.qualityOfService = .userInteractive     // the receive time is the beat time
        t.start()
    }

    func stop() {
        guard !sockets.isEmpty else { return }
        close(wake.write)                         // end-of-file wakes poll()
        exited.wait()
        close(wake.read)
        for s in sockets { close(s.fd) }
        sockets = []
    }

    /// The port actually bound (tests).
    func boundPort(_ p: ProDJLinkPacket.Port) -> UInt16? {
        guard let fd = sockets.first(where: { $0.port == p })?.fd else { return nil }
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return ok == 0 ? UInt16(bigEndian: a.sin_port) : nil
    }

    private static func open(address: in_addr_t, port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw Failure.system(errno) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = address.bigEndian
        let ok = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            let e = errno
            close(fd)
            throw e == EADDRINUSE ? Failure.portInUse(port) : Failure.system(e)
        }
        return fd
    }

    private static func receive(sockets: [(fd: Int32, port: ProDJLinkPacket.Port)], wake: Int32, handler: Handler) {
        var polls = sockets.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
        polls.append(pollfd(fd: wake, events: Int16(POLLIN), revents: 0))
        withUnsafeTemporaryAllocation(byteCount: 2048, alignment: 8) { buffer in
            while true {
                guard poll(&polls, nfds_t(polls.count), -1) >= 0 else {
                    if errno == EINTR { continue }
                    return
                }
                if polls[sockets.count].revents != 0 { return }
                for (i, s) in sockets.enumerated() where polls[i].revents != 0 {
                    // A few packets per wake-up, so a flood on one port can't starve the other or stop().
                    for _ in 0..<32 {
                        let n = recv(s.fd, buffer.baseAddress!, buffer.count, 0)
                        guard n >= 0 else { break }
                        let now = HostClock.now()
                        if let p = ProDJLinkPacket.parse(UnsafeRawBufferPointer(rebasing: buffer[0..<n]), port: s.port) {
                            handler(p, now)
                        }
                    }
                }
            }
        }
    }
}

/// The PRO DJ LINK tempo source: listener + network state + status texts.
@MainActor
final class ProDJLinkSource {
    private let network: OSAllocatedUnfairLock<ProDJLinkNetwork>
    private let listener: ProDJLinkListener
    private var failure: ProDJLinkListener.Failure?
    private var retry: Timer?
    private var listeningSince = 0.0

    /// `onTiming` is called on the receive thread.
    init(onTiming: @escaping @Sendable (TimingObservation) -> Void) {
        let network = OSAllocatedUnfairLock(initialState: ProDJLinkNetwork())
        self.network = network
        listener = ProDJLinkListener { packet, time in
            if let o = network.withLock({ $0.ingest(packet, at: time) }) { onTiming(o) }
        }
    }

    func start() {
        do {
            try listener.start()
            failure = nil
            listeningSince = HostClock.now()
            retry?.invalidate()
            retry = nil
        } catch {
            failure = error as? ProDJLinkListener.Failure ?? .system(0)
            guard retry == nil else { return }
            let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.start() }
            }
            RunLoop.main.add(t, forMode: .common)
            retry = t
        }
    }

    func stop() {
        retry?.invalidate()
        retry = nil
        listener.stop()
    }

    func select(player: Int?) { network.withLock { $0.select(player) } }

    func status(now: Double) -> TempoSourceStatus {
        let snap = network.withLock { $0.snapshot(at: now) }
        var s = TempoSourceStatus()
        s.kind = .proDJLink
        s.players = snap.players
        s.followedID = snap.followed
        s.followReason = snap.reason
        switch failure {
        case .portInUse:
            s.failed = true
            s.message = "Another app is using the PRO DJ LINK ports, most likely rekordbox on this Mac. Quit it, or run PulseDeck on another Mac. PulseDeck keeps retrying."
        case .system(let code):
            s.failed = true
            s.message = "Could not listen on the network (\(String(cString: strerror(code)))). PulseDeck keeps retrying."
        case nil:
            if snap.players.isEmpty {
                let waited = now - listeningSince > 8
                s.message = waited
                    ? "Nothing heard yet. Connect this Mac to the same network as the players, and allow PulseDeck under Privacy & Security → Local Network."
                    : "Listening for players…"
                if waited { s.permissionPane = .localNetwork }
            } else if !snap.players.contains(where: { $0.role == .player && $0.isPlaying }) {
                s.message = "No player is sending beats. Players send them only while playing a track with a beat grid (analysed by rekordbox or a CDJ-3000)."
            }
        }
        return s
    }
}
