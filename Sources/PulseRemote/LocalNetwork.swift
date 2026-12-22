import Foundation
import Network
import SystemConfiguration

/// An address phones can open. The page's origin (and with it a phone's stored key) belongs to one of these.
public struct PhoneAddress: Sendable, Equatable, Identifiable {
    /// "192.168.1.20" or "studio.local".
    public var host: String
    /// "Wi-Fi or Ethernet (en0)", "This Mac's name".
    public var detail: String
    public var id: String { host }
}

enum LocalNetwork {
    struct Interface: Equatable {
        var name: String
        var address: UInt32
        var mask: UInt32
    }

    /// Wired, Wi-Fi and shared-internet interfaces with an IPv4 address. VPN tunnels and AirDrop links are left out.
    static func interfaces() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var found: [Interface] = []
        var next = head
        while let entry = next {
            let e = entry.pointee
            next = e.ifa_next
            let flags = Int32(bitPattern: e.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = e.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET), let mask = e.ifa_netmask else { continue }
            let name = String(cString: e.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            found.append(Interface(name: name, address: ipv4(address), mask: ipv4(mask)))
        }
        // Self-assigned addresses last, then by name, so the likeliest one is offered first.
        return found.sorted { (isSelfAssigned($0.address) ? 1 : 0, $0.name) < (isSelfAssigned($1.address) ? 1 : 0, $1.name) }
    }

    private static func ipv4(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
        p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
    }

    static func text(_ a: UInt32) -> String { "\(a >> 24).\(a >> 16 & 255).\(a >> 8 & 255).\(a & 255)" }

    static func isSelfAssigned(_ a: UInt32) -> Bool { a >> 16 == 0xA9FE }

    static func isPrivate(_ a: UInt32) -> Bool {
        a >> 24 == 10 || a >> 20 == 0xAC1 || a >> 16 == 0xC0A8 || isSelfAssigned(a)
    }

    /// Phones come from a private address or from a network this Mac is on. Nothing from the open internet.
    static func isLocalPeer(_ a: UInt32, interfaces: [Interface]) -> Bool {
        isPrivate(a) || interfaces.contains { $0.address & $0.mask == a & $0.mask }
    }

    static func peerAddress(_ endpoint: NWEndpoint) -> UInt32? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        let ip: IPv4Address? = switch host {
        case .ipv4(let v4): v4
        case .ipv6(let v6): v6.asIPv4
        default: nil
        }
        return ip?.rawValue.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// "studio.local", from Sharing settings.
    static func bonjourName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name.lowercased() + ".local"
    }

    static func addresses(_ interfaces: [Interface]) -> [PhoneAddress] {
        guard !interfaces.isEmpty else { return [] }
        var out = interfaces.map { PhoneAddress(host: text($0.address), detail: $0.name.hasPrefix("bridge") ? "Internet Sharing (\($0.name))" : $0.name) }
        if let name = bonjourName() { out.append(PhoneAddress(host: name, detail: "this Mac's name")) }
        return out
    }

    /// True if nothing is listening on the port. Sockets that are only winding down don't count, so switching the
    /// server off and on keeps the same port.
    static func isFree(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = 0   // every interface
        return withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }
}

/// Seconds that keep counting while the Mac sleeps and never jump when the date is changed.
enum RemoteClock {
    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
}
