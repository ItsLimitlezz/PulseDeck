import Foundation
import Network

/// A paired phone, for the UI.
public struct PhoneInfo: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var paired: Date
    public var lastSeen: Date
    public var connected: Bool
}

/// A pairing code that is waiting for a phone.
public struct PhonePairing: Sendable, Equatable {
    /// Goes in the URL fragment of the QR code. Anyone who has it can pair one phone.
    public var code: String
    public var expires: Date
}

/// Serves the phone page and its WebSocket on the local network.
///
/// `@unchecked Sendable`: every stored property after `init` is touched only on `queue`, which is also where
/// Network.framework calls back. Public methods hop onto it and return at once; `onEvent` is called on it.
public final class PhoneServer: @unchecked Sendable {
    public struct Config: Sendable {
        /// Where paired phones, the port and the on/off switch are kept.
        public var file: URL
        /// Font files the page may load, by file name.
        public var fonts: [String: Data]
        /// First port to try (0 = any, for tests).
        public var basePort: UInt16 = 7853
        /// Accept connections from this Mac only (tests).
        public var loopbackOnly = false

        public init(file: URL, fonts: [String: Data] = [:]) {
            self.file = file
            self.fonts = fonts
        }
    }

    public enum State: Sendable, Equatable {
        case off, starting, on(port: UInt16), failed(String)
    }

    public enum Event: Sendable {
        /// The saved on/off switch, once, when the file has been read.
        case loaded(enabled: Bool)
        case state(State)
        case addresses([PhoneAddress])
        case phones([PhoneInfo])
        case pairing(PhonePairing?)
        case command(RemoteCommand, from: UUID)
        /// The phone list could not be written; nil when it could again.
        case saveProblem(String?)
    }

    // Limits
    static let portCount: UInt16 = 10
    static let maxConnections = 32
    static let maxPerPeer = 8
    static let maxSignedIn = 8
    static let requestTimeout = 5.0
    static let signInTimeout = 10.0
    /// Phones answer a ping every 2 s; this long without a sound means gone.
    static let silenceTimeout = 6.0
    static let commandsPerSecond = 80.0
    static let commandBurst = 120.0

    private let config: Config
    private let onEvent: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "PulseRemote.server", qos: .userInitiated)

    private var file = PhoneFile()
    private var auth = PhoneAuth()
    private var state = State.off
    private var listener: NWListener?
    /// Bumped on every start and stop, so late callbacks from an old listener are ignored.
    private var run = 0
    private var monitor: NWPathMonitor?
    private var ticker: DispatchSourceTimer?
    private var ticks = 0
    private var interfaces: [LocalNetwork.Interface] = []
    private var hosts: Set<String> = []
    private var links: [ObjectIdentifier: Link] = [:]
    private var pairing: PhonePairing?
    private var shownPhones: [PhoneInfo] = []
    private var shownAddresses: [PhoneAddress] = []

    private var layout = Data()
    private var live = Data()
    private var layoutVersion = 0
    private var liveVersion = 0

    private lazy var catalog = ServerMessage.catalog(RemoteCatalog())
    private lazy var page = PhonePage()

    public init(config: Config, onEvent: @escaping @Sendable (Event) -> Void) {
        self.config = config
        self.onEvent = onEvent
    }

    // MARK: - Control (any thread)

    /// Reads the file and starts serving if it was left on.
    public func load() {
        queue.async { [self] in
            file = PhoneFile.load(config.file)
            auth = PhoneAuth(phones: file.phones)
            onEvent(.loaded(enabled: file.enabled))
            emitPhones()
            if file.enabled { start() }
        }
    }

    public func setEnabled(_ on: Bool) {
        queue.async { [self] in
            if file.enabled != on { file.enabled = on; save() }
            if on { start() } else { stop() }
        }
    }

    /// Stops serving without changing the saved switch (the app is quitting).
    public func shutdown() { queue.async { [self] in stop() } }

    public func beginPairing() {
        queue.async { [self] in
            guard case .on = state else { return }
            let code = auth.beginPairing(now: RemoteClock.now())
            setPairing(PhonePairing(code: code, expires: Date().addingTimeInterval(PhoneAuth.codeLifetime)))
        }
    }

    public func cancelPairing() {
        queue.async { [self] in
            auth.cancelPairing()
            setPairing(nil)
        }
    }

    /// Forgets a phone and cuts it off.
    public func revoke(_ id: UUID) {
        queue.async { [self] in
            auth.revoke(id)
            save()
            for link in links.values where link.phone == id {
                link.phone = nil
                deny(link, "unknown")
            }
            emitPhones()
        }
    }

    /// Sends the current state to every phone. A phone that is still busy with the last update gets only the newest.
    public func publish(layout: RemoteLayout?, live: RemoteLive, beat: Double) {
        queue.async { [self] in
            if let layout {
                self.layout = ServerMessage.layout(layout)
                layoutVersion += 1
            }
            self.live = ServerMessage.live(live, beat: beat)
            liveVersion += 1
            for link in links.values { flush(link) }
        }
    }

    /// A short message on one phone's screen.
    public func note(_ text: String, to phone: UUID) {
        queue.async { [self] in
            let data = ServerMessage.note(text)
            for link in links.values where link.phone == phone { send(link, WebSocketFrame.text(data)) }
        }
    }

    // MARK: - Listening

    private func start() {
        guard listener == nil else { return }
        run += 1
        set(.starting)
        startTicker()
        startMonitor()
        refreshAddresses()
        if config.basePort == 0 {
            open(ports: [0])
        } else {
            let range = (0..<Self.portCount).map { config.basePort + $0 }
            open(ports: (file.port.map { [$0] } ?? []) + range.filter { $0 != file.port })
        }
    }

    private func stop() {
        run += 1
        listener?.cancel(); listener = nil
        monitor?.cancel(); monitor = nil
        ticker?.cancel(); ticker = nil
        for link in links.values { link.connection.cancel() }
        links = [:]
        auth.cancelPairing()
        setPairing(nil)
        emitPhones()
        set(.off)
    }

    /// Tries the ports in order until one works.
    private func open(ports: [UInt16]) {
        guard let i = ports.firstIndex(where: { $0 == 0 || LocalNetwork.isFree(port: $0) }) else {
            fail("Ports \(config.basePort) to \(config.basePort + Self.portCount - 1) are in use by other apps.")
            return
        }
        let rest = Array(ports[(i + 1)...])
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        // `isFree` has already refused a port another app listens on; this only skips the wait after a restart.
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let port = NWEndpoint.Port(rawValue: ports[i]) ?? .any

        let new: NWListener
        do {
            if config.loopbackOnly {
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
                new = try NWListener(using: parameters)
            } else {
                new = try NWListener(using: parameters, on: port)
            }
        } catch {
            open(ports: rest)
            return
        }
        listener = new
        let current = run
        new.newConnectionHandler = { [weak self] connection in
            guard let self, self.run == current else { connection.cancel(); return }
            self.accept(connection)
        }
        new.stateUpdateHandler = { [weak self] update in
            guard let self, self.run == current, self.listener === new else { return }
            switch update {
            case .ready:
                let port = new.port?.rawValue ?? 0
                if self.config.basePort != 0, self.file.port != port { self.file.port = port; self.save() }
                self.set(.on(port: port))
                self.refreshAddresses()
            case .failed(let error):
                new.cancel()
                self.listener = nil
                if case .posix(.EADDRINUSE) = error, !rest.isEmpty {
                    self.open(ports: rest)
                } else {
                    self.fail("The phone server stopped: \(error.localizedDescription)")
                }
            case .waiting(let error):
                self.set(.failed("Waiting for the network: \(error.localizedDescription)"))
            case .setup, .cancelled: break
            @unknown default: break
            }
        }
        new.start(queue: queue)
    }

    /// Shows the problem and tries again in a while (the network may come back, or the port may free up).
    private func fail(_ message: String) {
        for link in links.values { link.connection.cancel() }
        links = [:]
        auth.cancelPairing()
        setPairing(nil)
        emitPhones()
        set(.failed(message))
        let current = run
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.run == current, self.listener == nil else { return }
            self.start()
        }
    }

    private func startMonitor() {
        monitor?.cancel()
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in self?.refreshAddresses() }
        m.start(queue: queue)
        monitor = m
    }

    /// The addresses to offer, and the only `Host` values that are answered. The listener itself is on every
    /// interface, so it survives a change of address.
    private func refreshAddresses() {
        interfaces = LocalNetwork.interfaces()
        let addresses = LocalNetwork.addresses(interfaces)
        if case .on(let port) = state {
            hosts = Set((config.loopbackOnly ? ["127.0.0.1"] : addresses.map(\.host)).map { "\($0):\(port)" })
        } else {
            hosts = []
        }
        if addresses != shownAddresses {
            shownAddresses = addresses
            onEvent(.addresses(addresses))
        }
    }

    // MARK: - Once a second

    private func startTicker() {
        ticker?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        ticker = t
    }

    private func tick() {
        ticks &+= 1
        let now = RemoteClock.now()
        for link in Array(links.values) {
            switch link.stage {
            case .request where now - link.since > Self.requestTimeout: drop(link)
            case .closing where now - link.since > Self.requestTimeout: drop(link)
            case .socket where link.phone == nil && now - link.since > Self.signInTimeout: drop(link)
            case .socket where link.phone != nil && now - link.heard > Self.silenceTimeout: drop(link)
            case .socket where ticks % 2 == 0: send(link, WebSocketFrame.ping())
            default: break
            }
        }
        if pairing != nil, !auth.isPairing(now: now) { setPairing(nil) }
        if ticks % 5 == 0 { refreshAddresses() }
    }

    // MARK: - Connections

    /// One TCP connection. Used only on `queue`.
    private final class Link: @unchecked Sendable {
        enum Stage {
            case request(HTTPRequestParser)
            case socket(WebSocketDecoder)
            case closing
        }

        let connection: NWConnection
        let peer: UInt32
        var stage = Stage.request(HTTPRequestParser())
        /// Start of the current stage.
        var since: Double
        var heard: Double
        let nonce = PhoneCrypto.encode(PhoneCrypto.random(16))
        /// Set once the phone has proved who it is.
        var phone: UUID?
        var key = Data()
        var sequence = 0
        var tokens = PhoneServer.commandBurst
        var refilled: Double
        /// Sends the network stack has not taken yet.
        var sending = 0
        var sentLayout = 0
        var sentLive = 0

        init(_ connection: NWConnection, peer: UInt32, now: Double) {
            self.connection = connection
            self.peer = peer
            since = now; heard = now; refilled = now
        }
    }

    private func accept(_ connection: NWConnection) {
        guard let peer = LocalNetwork.peerAddress(connection.endpoint),
              config.loopbackOnly || LocalNetwork.isLocalPeer(peer, interfaces: interfaces),
              links.values.filter({ $0.peer == peer }).count < Self.maxPerPeer else {
            connection.cancel()
            return
        }
        if links.count >= Self.maxConnections {
            // Strangers can't crowd out paired phones: the oldest connection that has not signed in makes room.
            guard let oldest = links.values.filter({ $0.phone == nil }).min(by: { $0.since < $1.since }) else {
                connection.cancel()
                return
            }
            drop(oldest)
        }
        let link = Link(connection, peer: peer, now: RemoteClock.now())
        links[ObjectIdentifier(link)] = link
        connection.stateUpdateHandler = { [weak self, weak link] update in
            guard let self, let link else { return }
            switch update {
            case .failed, .cancelled: self.drop(link)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(link)
    }

    private func isCurrent(_ link: Link) -> Bool { links[ObjectIdentifier(link)] === link }

    private func drop(_ link: Link) {
        guard links.removeValue(forKey: ObjectIdentifier(link)) != nil else { return }
        link.connection.stateUpdateHandler = nil
        link.connection.cancel()
        if link.phone != nil { emitPhones() }
    }

    private func receive(_ link: Link) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak link] data, _, complete, error in
            guard let self, let link, self.isCurrent(link) else { return }
            if let data, !data.isEmpty {
                link.heard = RemoteClock.now()
                self.handle([UInt8](data), on: link)
            }
            guard self.isCurrent(link) else { return }
            if complete || error != nil {
                // An answer that is on its way out finishes first; `finish` drops the link then.
                if case .closing = link.stage { return }
                self.drop(link)
            } else {
                self.receive(link)
            }
        }
    }

    private func handle(_ bytes: [UInt8], on link: Link) {
        switch link.stage {
        case .closing: break
        case .request(var parser):
            let outcome = parser.append(bytes)
            link.stage = .request(parser)
            switch outcome {
            case .needMore: break
            case .reject(let status): finish(link, HTTPResponse.make(status))
            case .request(let request, let rest): answer(request, rest: rest, on: link)
            }
        case .socket(var decoder):
            decoder.append(bytes)
            link.stage = .socket(decoder)
            readMessages(link)
        }
    }

    /// Sends the last bytes of a connection and closes it.
    private func finish(_ link: Link, _ data: Data) {
        link.stage = .closing
        link.since = RemoteClock.now()
        link.connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                             completion: .contentProcessed { [weak self, weak link] _ in
            guard let self, let link else { return }
            self.drop(link)
        })
    }

    // MARK: HTTP

    private func answer(_ request: HTTPRequest, rest: [UInt8], on link: Link) {
        // Only this Mac's own addresses: a web page whose name was re-pointed here (DNS rebinding) gets nothing.
        guard let host = request.headers["host"]?.lowercased(), hosts.contains(host) else {
            finish(link, HTTPResponse.make(403))
            return
        }
        switch request.target {
        case "/":
            finish(link, HTTPResponse.make(200, type: "text/html; charset=utf-8",
                                           headers: [("Content-Security-Policy", page.policy(host: host)), ("Cache-Control", "no-store")],
                                           body: page.html))
        case "/ws":
            switch WebSocketHandshake.check(request) {
            case .reject(let status):
                finish(link, HTTPResponse.make(status, headers: status == 426 ? [("Sec-WebSocket-Version", "13")] : []))
            case .accept(let key):
                // A browser waits for the answer before it sends frames.
                guard rest.isEmpty else { finish(link, HTTPResponse.make(400)); return }
                link.stage = .socket(WebSocketDecoder())
                link.since = RemoteClock.now()
                send(link, WebSocketHandshake.response(accept: key))
                send(link, WebSocketFrame.text(ServerMessage.hello(nonce: link.nonce)))
            }
        default:
            if request.target.hasPrefix("/fonts/"), let font = config.fonts[String(request.target.dropFirst(7))] {
                finish(link, HTTPResponse.make(200, type: "font/ttf", headers: [("Cache-Control", "max-age=86400")], body: font))
            } else {
                finish(link, HTTPResponse.make(404))
            }
        }
    }

    // MARK: WebSocket

    private func readMessages(_ link: Link) {
        do {
            while isCurrent(link), case .socket(var decoder) = link.stage {
                let message = try decoder.next()
                link.stage = .socket(decoder)
                switch message {
                case nil: return
                case .text(let text): received(Data(text), on: link)
                case .ping(let payload): send(link, WebSocketFrame.pong(payload))
                case .pong: break
                case .close: close(link, 1000)
                }
            }
        } catch {
            close(link, (error as? WebSocketError)?.code ?? 1002)
        }
    }

    private func close(_ link: Link, _ code: UInt16) {
        // Signed out at once, so nothing that is still arriving counts.
        let wasIn = link.phone != nil
        link.phone = nil
        finish(link, WebSocketFrame.close(code))
        if wasIn { emitPhones() }
    }

    private func deny(_ link: Link, _ why: String) {
        guard case .socket = link.stage else { return }
        send(link, WebSocketFrame.text(ServerMessage.denied(why)))
        close(link, 1008)
    }

    private func received(_ data: Data, on link: Link) {
        guard let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else { close(link, 1008); return }
        if link.phone != nil {
            guard message.t == "c" else { close(link, 1008); return }
            command(message, on: link)
        } else {
            signIn(message, on: link)
        }
    }

    private func signIn(_ m: ClientMessage, on link: Link) {
        guard let client = m.cn, let proof = m.proof else { close(link, 1008); return }
        let now = RemoteClock.now(), peer = LocalNetwork.text(link.peer)
        guard links.values.filter({ $0.phone != nil }).count < Self.maxSignedIn else { deny(link, "busy"); return }
        do throws(PhoneAuth.Refusal) {
            let session: PhoneAuth.Session
            if m.t == "pair", let name = m.name, name.utf8.count <= 200 {
                session = try auth.pair(server: link.nonce, client: client, name: name, proof: proof, peer: peer, now: now)
                setPairing(nil)
                send(link, WebSocketFrame.text(ServerMessage.paired(session.phone)))
            } else if m.t == "auth", let id = m.id {
                session = try auth.signIn(server: link.nonce, client: client, id: id, proof: proof, peer: peer, now: now)
                send(link, WebSocketFrame.text(ServerMessage.signedIn()))
            } else {
                close(link, 1008)
                return
            }
            link.phone = session.phone
            link.key = session.key
            link.heard = now
            save()
            send(link, WebSocketFrame.text(catalog))
            // What is stored may be old: wait for the update that follows the new phone list.
            link.sentLayout = layoutVersion
            link.sentLive = liveVersion
            emitPhones()
        } catch {
            if !auth.isPairing(now: now) { setPairing(nil) }   // too many wrong tries void the code
            deny(link, error.rawValue)
        }
    }

    private func command(_ m: ClientMessage, on link: Link) {
        guard let phone = link.phone, let sequence = m.s, let body = m.b, let mac = m.m.flatMap({ PhoneCrypto.decode($0, count: 16) }),
              sequence == link.sequence + 1,
              PhoneCrypto.equal(mac, PhoneCrypto.commandMAC(session: link.key, sequence: sequence, body: body)) else {
            close(link, 1008)
            return
        }
        link.sequence = sequence
        let now = RemoteClock.now()
        link.tokens = min(Self.commandBurst, link.tokens + (now - link.refilled) * Self.commandsPerSecond)
        link.refilled = now
        guard link.tokens >= 1 else { return }   // too many: ignored
        link.tokens -= 1
        guard let command = RemoteCommand.decode(Data(body.utf8)) else { close(link, 1008); return }
        onEvent(.command(command, from: phone))
    }

    // MARK: Sending

    private func send(_ link: Link, _ data: Data) {
        link.sending += 1
        link.connection.send(content: data, completion: .contentProcessed { [weak self, weak link] error in
            guard let self, let link, self.isCurrent(link) else { return }
            link.sending -= 1
            if error != nil { self.drop(link) } else { self.flush(link) }
        })
    }

    private func flush(_ link: Link) {
        guard link.phone != nil, link.sending == 0, case .socket = link.stage else { return }
        if link.sentLayout != layoutVersion {
            link.sentLayout = layoutVersion
            send(link, WebSocketFrame.text(layout))
        }
        if link.sentLive != liveVersion {
            link.sentLive = liveVersion
            send(link, WebSocketFrame.text(live))
        }
    }

    // MARK: - Reporting

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        onEvent(.state(new))
    }

    private func setPairing(_ new: PhonePairing?) {
        guard new != pairing else { return }
        pairing = new
        onEvent(.pairing(new))
    }

    private func emitPhones() {
        let online = Set(links.values.compactMap(\.phone))
        let phones = auth.phones.map {
            PhoneInfo(id: $0.id, name: $0.name, paired: $0.paired, lastSeen: $0.lastSeen, connected: online.contains($0.id))
        }
        guard phones != shownPhones else { return }
        shownPhones = phones
        onEvent(.phones(phones))
    }

    private func save() {
        file.phones = auth.phones
        do {
            try file.save(to: config.file)
            onEvent(.saveProblem(nil))
        } catch {
            onEvent(.saveProblem("The phone list could not be saved, so changes to it last only until you quit. \(error.localizedDescription)"))
        }
    }
}
