import XCTest
import Network
import PulseCore
@testable import PulseRemote

/// The whole server over loopback, with its file in a temporary folder.
final class PhoneServerTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneServer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func startServer() async throws -> (PhoneServer, EventLog, UInt16) {
        let log = EventLog()
        var config = PhoneServer.Config(file: folder.appendingPathComponent("Phones.json"), fonts: ["HankenGrotesk-Regular.ttf": Data("font".utf8)])
        config.basePort = 0
        config.loopbackOnly = true
        let server = PhoneServer(config: config) { log.add($0) }
        server.load()
        server.setEnabled(true)
        let port = try await log.port()
        return (server, log, port)
    }

    func testOffUntilSwitchedOn() async throws {
        let log = EventLog()
        let server = PhoneServer(config: .init(file: folder.appendingPathComponent("Phones.json"))) { log.add($0) }
        server.load()
        let enabled = try await log.first { e -> Bool? in if case .loaded(let on) = e { return on }; return nil }
        XCTAssertFalse(enabled)
        XCTAssertFalse(log.all.contains { if case .state = $0 { true } else { false } })
    }

    func testPageFontsAndHostCheck() async throws {
        let (server, _, port) = try await startServer()
        defer { server.shutdown() }
        let page = try await http(port, "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
        XCTAssertTrue(page.hasPrefix("HTTP/1.1 200"))
        XCTAssertTrue(page.contains("connect-src ws://127.0.0.1:\(port);"))
        XCTAssertTrue(page.contains("Cache-Control: no-store"))
        XCTAssertFalse(page.contains("https://"), "nothing from outside")
        let font = try await http(port, "GET /fonts/HankenGrotesk-Regular.ttf HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
        XCTAssertTrue(font.hasSuffix("font"))
        for (request, status) in [
            ("GET / HTTP/1.1\r\nHost: evil.example\r\n\r\n", 403),
            ("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", 403),
            ("GET /fonts/../Phones.json HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", 404),
            ("GET /?p=1 HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", 404),
            ("rubbish\r\n\r\n", 400),
            (upgrade(port, origin: "http://evil.example"), 403),
        ] {
            let answer = try await http(port, request)
            XCTAssertTrue(answer.hasPrefix("HTTP/1.1 \(status) "), "\(request) → \(answer.prefix(40))")
        }
    }

    func testPairCommandReconnectAndRevoke() async throws {
        let (server, log, port) = try await startServer()
        defer { server.shutdown() }

        // Pair.
        server.beginPairing()
        let code = try await log.first { e -> String? in if case .pairing(let p?) = e { return p.code }; return nil }
        var phone = TestPhone()
        var socket = Socket(port)
        let nonce = try await socket.next("hello")["n"] as? String ?? ""
        try await socket.send(["t": "pair", "cn": phone.client, "name": "iPhone", "proof": phone.pairProof(code: code, server: nonce, name: "iPhone")])
        phone.id = try await socket.next("paired")["id"] as? String ?? ""
        phone.learnKey(code: code, server: nonce)
        _ = try await socket.next("catalog")
        let id = try XCTUnwrap(UUID(uuidString: phone.id))

        // State arrives, then a command goes the other way.
        server.publish(layout: RemoteLayout(generation: 1, bank: 0, banks: ["A"], layers: ["L"], cells: [[nil]], looks: [nil]), live: live(), beat: 1)
        _ = try await socket.next("layout")
        _ = try await socket.next("live")
        try await socket.command(#"{"k":"flash"}"#, 1, phone.session(server: nonce))
        let first = try await log.first { e -> (RemoteCommand, UUID)? in if case .command(let c, let from) = e { return (c, from) }; return nil }
        XCTAssertEqual(first.0, .flash)
        XCTAssertEqual(first.1, id)
        socket.close()

        // The same phone comes back on a new connection, without a code, and gets the state again.
        socket = Socket(port)
        let again = try await socket.next("hello")["n"] as? String ?? ""
        XCTAssertNotEqual(again, nonce)
        try await socket.send(["t": "auth", "cn": phone.client, "id": phone.id, "proof": phone.signInProof(server: again)])
        _ = try await socket.next("ok")
        server.publish(layout: RemoteLayout(generation: 1, bank: 0, banks: ["A"], layers: ["L"], cells: [[nil]], looks: [nil]), live: live(), beat: 0)
        _ = try await socket.next("layout")
        try await socket.command(#"{"k":"tap"}"#, 1, phone.session(server: again))
        _ = try await log.first { e -> Bool? in if case .command(.tap, _) = e { return true }; return nil }

        // Removed: cut off at once, and not let back in.
        server.revoke(id)
        let denied = try await socket.next("denied")
        XCTAssertEqual(denied["m"] as? String, "unknown")
        socket = Socket(port)
        let last = try await socket.next("hello")["n"] as? String ?? ""
        try await socket.send(["t": "auth", "cn": phone.client, "id": phone.id, "proof": phone.signInProof(server: last)])
        _ = try await socket.next("denied")
    }

    func testCommandsNeedASignInAValidMACAndTheNextNumber() async throws {
        let (server, log, port) = try await startServer()
        defer { server.shutdown() }
        // Before signing in.
        let stranger = Socket(port)
        _ = try await stranger.next("hello")
        try await stranger.command(#"{"k":"flash"}"#, 1, Data(count: 32))
        await stranger.assertClosed()

        for bad in ["mac", "number", "command"] {
            let before = log.all.count
            server.beginPairing()
            let code = try await log.first(after: before) { e -> String? in if case .pairing(let p?) = e { return p.code }; return nil }
            let phone = TestPhone(), socket = Socket(port)
            let nonce = try await socket.next("hello")["n"] as? String ?? ""
            var known = phone
            known.learnKey(code: code, server: nonce)
            try await socket.send(["t": "pair", "cn": phone.client, "name": bad, "proof": phone.pairProof(code: code, server: nonce, name: bad)])
            _ = try await socket.next("catalog")
            let session = known.session(server: nonce)
            switch bad {
            case "mac": try await socket.command(#"{"k":"flash"}"#, 1, Data(count: 32))
            case "number": try await socket.command(#"{"k":"flash"}"#, 2, session)
            default: try await socket.command(#"{"k":"open","n":"/etc/passwd"}"#, 1, session)
            }
            await socket.assertClosed()
        }
        XCTAssertFalse(log.all.contains { if case .command = $0 { true } else { false } })
    }

    func testStopClosesEverything() async throws {
        let (server, log, port) = try await startServer()
        let socket = Socket(port)
        _ = try await socket.next("hello")
        let before = log.all.count
        server.setEnabled(false)
        _ = try await log.first(after: before) { e -> Bool? in if case .state(.off) = e { return true }; return nil }
        await socket.assertClosed()
    }

    /// A port another app listens on is skipped; one that is free is taken.
    func testPortConflictIsNoticed() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(Darwin.bind(fd, $0, size), 0)
                XCTAssertEqual(listen(fd, 1), 0)
                XCTAssertEqual(getsockname(fd, $0, &size), 0)
            }
        }
        XCTAssertFalse(LocalNetwork.isFree(port: UInt16(bigEndian: address.sin_port)))
    }

    // MARK: Helpers

    private func live() -> RemoteLive {
        RemoteLive(play: [nil], fx: FXSettings(), preset: nil, bpm: 126, hasTempo: true, autoVJ: false, next: nil, safety: SafetySettings())
    }

    private func upgrade(_ port: UInt16, origin: String) -> String {
        "GET /ws HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: \(origin)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
    }

    /// Sends raw text and returns everything until the server closes.
    private func http(_ port: UInt16, _ text: String) async throws -> String {
        let c = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        c.send(content: Data(text.utf8), completion: .idempotent)
        var all = Data()
        while true {
            let (data, done): (Data?, Bool) = await withCheckedContinuation { k in
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    k.resume(returning: (data, complete || error != nil))
                }
            }
            if let data { all += data }
            if done { return String(decoding: all, as: UTF8.self) }
        }
    }
}

/// Collects server events and waits for one.
private final class EventLog: @unchecked Sendable {
    struct TimedOut: Error {}
    private let lock = NSLock()
    private var events: [PhoneServer.Event] = []

    func add(_ e: PhoneServer.Event) { lock.withLock { events.append(e) } }
    var all: [PhoneServer.Event] { lock.withLock { events } }

    /// The first event `pick` accepts, looking from position `after`.
    func first<T>(after: Int = 0, _ pick: (PhoneServer.Event) -> T?) async throws -> T {
        for _ in 0..<500 {
            for e in all.dropFirst(max(0, after)) { if let v = pick(e) { return v } }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut()
    }

    func port() async throws -> UInt16 { 
        try await first { e -> UInt16? in if case .state(.on(let port)) = e { return port }; return nil }
    }
}

/// A browser's WebSocket.
private final class Socket {
    private let task: URLSessionWebSocketTask

    init(_ port: UInt16) {
        var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/ws")!)
        r.setValue("http://127.0.0.1:\(port)", forHTTPHeaderField: "Origin")
        task = URLSession(configuration: .ephemeral).webSocketTask(with: r)
        task.resume()
    }

    func send(_ message: [String: Any]) async throws {
        try await task.send(.string(String(decoding: JSONSerialization.data(withJSONObject: message), as: UTF8.self)))
    }

    func command(_ body: String, _ sequence: Int, _ session: Data) async throws {
        let mac = PhoneCrypto.encode(PhoneCrypto.commandMAC(session: session, sequence: sequence, body: body))
        try await send(["t": "c", "s": sequence, "b": body, "m": mac])
    }

    /// The next message of a type, skipping others.
    func next(_ type: String) async throws -> [String: Any] {
        while true {
            guard case .string(let s) = try await task.receive() else { continue }
            let m = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] ?? [:]
            if m["t"] as? String == type { return m }
        }
    }

    func assertClosed(file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await next("nothing has this type")
            XCTFail("still open", file: file, line: line)
        } catch {}
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}
