import Foundation
import CryptoKit

// MARK: - Pairing and sign-in
//
// The page comes over plain HTTP, so nothing secret is ever sent:
//
// - The QR code holds a random 128-bit `secret` in the URL fragment, which browsers keep to themselves.
//   Phone and Mac both derive the phone's own 256-bit key from it and from two nonces. The Mac forgets the
//   secret as soon as it is used, replaced or two minutes old.
// - The Mac stores only the SHA-256 of that key. To sign in, the phone sends the key XOR an HMAC made with the
//   stored hash and fresh nonces (the SCRAM construction). A recording of that cannot be replayed, and reading
//   the Mac's file is not enough to sign in.
// - Every command carries a counter and an HMAC under a per-connection key.
//
// This does not protect against someone who can change traffic while the page itself is loading.

enum PhoneCrypto {
    static func random(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }

    static func hmac(_ key: Data, _ message: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
    }

    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func xor(_ a: Data, _ b: Data) -> Data { Data(zip(a, b).map { $0 ^ $1 }) }

    /// Takes the same time wherever the first difference is.
    static func equal(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Nil unless `s` is unpadded base64url for exactly `count` bytes.
    static func decode(_ s: String, count: Int) -> Data? {
        guard s.utf8.count == (count * 4 + 2) / 3 else { return nil }
        guard s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        let std = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let d = Data(base64Encoded: std + String(repeating: "=", count: (4 - std.utf8.count % 4) % 4))
        return d?.count == count ? d : nil
    }

    // The strings both sides sign. PhonePage.swift has the JavaScript half.
    static func pairProof(secret: Data, server: String, client: String, name: String) -> Data {
        hmac(secret, "pulsedeck-pair|\(server)|\(client)|\(name)")
    }
    static func phoneKey(secret: Data, server: String, client: String) -> Data {
        hmac(secret, "pulsedeck-key|\(server)|\(client)")
    }
    static func signature(storedKey: Data, server: String, client: String, id: String) -> Data {
        hmac(storedKey, "pulsedeck-auth|\(server)|\(client)|\(id)")
    }
    static func sessionKey(storedKey: Data, server: String, client: String) -> Data {
        hmac(storedKey, "pulsedeck-session|\(server)|\(client)")
    }
    static func commandMAC(session: Data, sequence: Int, body: String) -> Data {
        Data(hmac(session, "\(sequence)|\(body)").prefix(16))
    }
}

/// A paired phone as stored on disk. `keyHash` cannot be turned back into the phone's key.
struct PairedPhone: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var keyHash: Data
    var paired: Date
    var lastSeen: Date
}

/// The rules for who may connect. Pure state with the clock passed in; owned by the server's queue.
struct PhoneAuth {
    static let codeLifetime: Double = 120
    static let maxPhones = 16
    /// Wrong tries from one address before it has to wait out `lockout`.
    static let maxPeerFailures = 5
    static let lockout: Double = 60
    /// Wrong tries from everyone together that void a code.
    static let maxCodeFailures = 50

    enum Refusal: String, Error { case expired, wrong, unknown, blocked, full }

    struct Session: Equatable {
        var phone: UUID
        var key: Data
    }

    private struct Code { var secret: Data; var expires: Double; var failures = 0 }
    private struct Peer { var failures: Int; var until: Double }

    private(set) var phones: [PairedPhone]
    private var code: Code?
    private var peers: [String: Peer] = [:]

    init(phones: [PairedPhone] = []) { self.phones = phones }

    // MARK: Pairing code

    /// Makes a new code, replacing any other.
    mutating func beginPairing(now: Double) -> String {
        let secret = PhoneCrypto.random(16)
        code = Code(secret: secret, expires: now + Self.codeLifetime)
        return PhoneCrypto.encode(secret)
    }

    mutating func cancelPairing() { code = nil }

    /// Whether a code can still be used; forgets one that has run out.
    mutating func isPairing(now: Double) -> Bool {
        if let c = code, now >= c.expires { code = nil }
        return code != nil
    }

    // MARK: Phones

    mutating func pair(server: String, client: String, name: String, proof: String, peer: String,
                       now: Double, date: Date = Date()) throws(Refusal) -> Session {
        try checkPeer(peer, now: now)
        guard isPairing(now: now), let c = code else {
            noteFailure(peer, now: now)
            throw .expired
        }
        let expected = PhoneCrypto.pairProof(secret: c.secret, server: server, client: client, name: name)
        guard PhoneCrypto.decode(client, count: 16) != nil, let given = PhoneCrypto.decode(proof, count: 32),
              PhoneCrypto.equal(given, expected) else {
            noteFailure(peer, now: now)
            code?.failures += 1
            if (code?.failures ?? 0) >= Self.maxCodeFailures { code = nil }
            throw .wrong
        }
        guard phones.count < Self.maxPhones else { throw .full }
        code = nil   // one phone per code
        peers[peer] = nil
        let hash = PhoneCrypto.hash(PhoneCrypto.phoneKey(secret: c.secret, server: server, client: client))
        let phone = PairedPhone(id: UUID(), name: uniqueName(name), keyHash: hash, paired: date, lastSeen: date)
        phones.append(phone)
        return Session(phone: phone.id, key: PhoneCrypto.sessionKey(storedKey: hash, server: server, client: client))
    }

    mutating func signIn(server: String, client: String, id: String, proof: String, peer: String,
                         now: Double, date: Date = Date()) throws(Refusal) -> Session {
        try checkPeer(peer, now: now)
        guard PhoneCrypto.decode(client, count: 16) != nil, let given = PhoneCrypto.decode(proof, count: 32),
              let uuid = UUID(uuidString: id), let i = phones.firstIndex(where: { $0.id == uuid }) else {
            noteFailure(peer, now: now)
            throw .unknown
        }
        let stored = phones[i].keyHash
        let key = PhoneCrypto.xor(given, PhoneCrypto.signature(storedKey: stored, server: server, client: client, id: id))
        guard PhoneCrypto.equal(PhoneCrypto.hash(key), stored) else {
            noteFailure(peer, now: now)
            throw .unknown   // the same answer as for an id that does not exist
        }
        peers[peer] = nil
        phones[i].lastSeen = date
        return Session(phone: uuid, key: PhoneCrypto.sessionKey(storedKey: stored, server: server, client: client))
    }

    mutating func revoke(_ id: UUID) { phones.removeAll { $0.id == id } }

    // MARK: Attempt limits

    private mutating func checkPeer(_ peer: String, now: Double) throws(Refusal) {
        guard let p = peers[peer] else { return }
        if now >= p.until { peers[peer] = nil } else if p.failures >= Self.maxPeerFailures { throw .blocked }
    }

    private mutating func noteFailure(_ peer: String, now: Double) {
        if peers.count >= 256 { peers = peers.filter { now < $0.value.until } }
        let failures = (peers[peer]?.failures ?? 0) + 1
        peers[peer] = Peer(failures: failures, until: now + Self.lockout)
    }

    // MARK: Names

    /// Printable, short, and different from the other phones' names.
    private func uniqueName(_ raw: String) -> String {
        var clean = ""
        for u in raw.unicodeScalars where !CharacterSet.controlCharacters.contains(u) && !CharacterSet.illegalCharacters.contains(u) {
            clean.unicodeScalars.append(u)
        }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? "Phone" : String(clean.prefix(32))
        var name = base, n = 2
        while phones.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        return name
    }
}

// MARK: - The file

/// `Phones.json`: readable by this user only.
struct PhoneFile: Codable, Sendable, Equatable {
    var enabled = false
    /// The port used last. Browsers tie a phone's key to address and port, so it is tried first next time.
    var port: UInt16?
    var phones: [PairedPhone] = []

    static func load(_ url: URL) -> PhoneFile {
        guard let data = try? Data(contentsOf: url) else { return PhoneFile() }
        if let file = try? JSONDecoder().decode(PhoneFile.self, from: data) { return file }
        // Unreadable: keep it aside and start with no phones.
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: url, to: aside)
        return PhoneFile()
    }

    func save(to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        // Private before it takes the real name.
        guard fm.createFile(atPath: temp.path, contents: try JSONEncoder().encode(self), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
