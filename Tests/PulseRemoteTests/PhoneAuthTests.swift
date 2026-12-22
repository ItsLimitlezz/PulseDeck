import XCTest
@testable import PulseRemote

/// The phone's half of pairing and sign-in, as the page does it.
struct TestPhone {
    var id = ""
    var key = Data()
    let client = PhoneCrypto.encode(PhoneCrypto.random(16))

    func pairProof(code: String, server: String, name: String) -> String {
        PhoneCrypto.encode(PhoneCrypto.pairProof(secret: PhoneCrypto.decode(code, count: 16)!, server: server, client: client, name: name))
    }
    mutating func learnKey(code: String, server: String) {
        key = PhoneCrypto.phoneKey(secret: PhoneCrypto.decode(code, count: 16)!, server: server, client: client)
    }
    func signInProof(server: String) -> String {
        PhoneCrypto.encode(PhoneCrypto.xor(key, PhoneCrypto.signature(storedKey: PhoneCrypto.hash(key), server: server, client: client, id: id)))
    }
    func session(server: String) -> Data {
        PhoneCrypto.sessionKey(storedKey: PhoneCrypto.hash(key), server: server, client: client)
    }
}

final class PhoneAuthTests: XCTestCase {
    private let server = PhoneCrypto.encode(Data(repeating: 7, count: 16))

    private func refusal(_ body: () throws -> Void) -> PhoneAuth.Refusal? {
        do { try body(); return nil } catch { return error as? PhoneAuth.Refusal }
    }

    private func pair(_ auth: inout PhoneAuth, name: String = "iPhone", now: Double = 0) throws -> TestPhone {
        var phone = TestPhone()
        let code = auth.beginPairing(now: now)
        let s = try auth.pair(server: server, client: phone.client, name: name,
                              proof: phone.pairProof(code: code, server: server, name: name), peer: "a", now: now)
        phone.id = s.phone.uuidString
        phone.learnKey(code: code, server: server)
        XCTAssertEqual(s.key, phone.session(server: server))
        return phone
    }

    func testPairThenSignIn() throws {
        var auth = PhoneAuth()
        let phone = try pair(&auth)
        XCTAssertFalse(auth.isPairing(now: 1))
        let s = try auth.signIn(server: server, client: phone.client, id: phone.id, proof: phone.signInProof(server: server), peer: "a", now: 1)
        XCTAssertEqual(s.key, phone.session(server: server))
        // What is stored is a hash, not the key.
        XCTAssertNotEqual(auth.phones[0].keyHash, phone.key)
        XCTAssertEqual(auth.phones[0].keyHash, PhoneCrypto.hash(phone.key))
    }

    /// Values computed by the page's own JavaScript, so both halves agree byte for byte.
    func testMatchesThePage() {
        let secret = Data(0..<16), sn = "AAAAAAAAAAAAAAAAAAAAAA", cn = "AQEBAQEBAQEBAQEBAQEBAQ"
        XCTAssertEqual(PhoneCrypto.encode(PhoneCrypto.pairProof(secret: secret, server: sn, client: cn, name: "iPhone")),
                       "tcTCxVlvieIAjMANnMOh9mo6iDsm0INp7ugIedYzou4")
        let key = PhoneCrypto.phoneKey(secret: secret, server: sn, client: cn), stored = PhoneCrypto.hash(key)
        XCTAssertEqual(PhoneCrypto.encode(key), "xvWJd1Y0X1_Rb2p0Tn1yKtOvMMGGnWlxdiNmCm57Ie8")
        XCTAssertEqual(PhoneCrypto.encode(PhoneCrypto.xor(key, PhoneCrypto.signature(storedKey: stored, server: sn, client: cn, id: "ID"))),
                       "Sez7PMTvoGINFyFWaVAkWIp_ENMrISs2buznCwG6J9Y")
        let session = PhoneCrypto.sessionKey(storedKey: stored, server: sn, client: cn)
        XCTAssertEqual(PhoneCrypto.encode(session), "SyqK_zAj7zeXiKZm1KGTr7I7cuJMnbpD_tzbjgQPV1I")
        XCTAssertEqual(PhoneCrypto.encode(PhoneCrypto.commandMAC(session: session, sequence: 1, body: #"{"k":"flash"}"#)), "BKAOFT1AEAVHI2ld4VFS-Q")
    }

    func testCodesExpireAndWorkOnce() {
        var auth = PhoneAuth()
        let phone = TestPhone()
        let code = auth.beginPairing(now: 0)
        let proof = phone.pairProof(code: code, server: server, name: "a")
        XCTAssertTrue(auth.isPairing(now: 119.9))
        XCTAssertEqual(refusal { _ = try auth.pair(server: server, client: phone.client, name: "a", proof: proof, peer: "p", now: 120) }, .expired)

        let second = auth.beginPairing(now: 200)
        let good = phone.pairProof(code: second, server: server, name: "a")
        XCTAssertEqual(refusal { _ = try auth.pair(server: server, client: phone.client, name: "a", proof: proof, peer: "p", now: 201) }, .wrong)
        XCTAssertNil(refusal { _ = try auth.pair(server: server, client: phone.client, name: "a", proof: good, peer: "p", now: 201) })
        XCTAssertEqual(refusal { _ = try auth.pair(server: server, client: phone.client, name: "a", proof: good, peer: "p", now: 202) }, .expired)
        XCTAssertEqual(auth.phones.count, 1)
    }

    /// A recorded proof is tied to the Mac's nonce, so it is useless on another connection.
    func testRecordedProofsCannotBeReplayed() throws {
        var auth = PhoneAuth()
        let phone = try pair(&auth)
        let other = PhoneCrypto.encode(Data(repeating: 8, count: 16))
        XCTAssertEqual(refusal {
            _ = try auth.signIn(server: other, client: phone.client, id: phone.id, proof: phone.signInProof(server: server), peer: "x", now: 1)
        }, .unknown)
    }

    /// Someone who reads the Mac's file still can't sign in with it.
    func testStoredHashIsNotEnough() throws {
        var auth = PhoneAuth()
        var thief = try pair(&auth)
        thief.key = auth.phones[0].keyHash
        XCTAssertEqual(refusal {
            _ = try auth.signIn(server: server, client: thief.client, id: thief.id, proof: thief.signInProof(server: server), peer: "x", now: 1)
        }, .unknown)
    }

    func testRevokedPhoneIsUnknown() throws {
        var auth = PhoneAuth()
        let phone = try pair(&auth)
        auth.revoke(UUID(uuidString: phone.id)!)
        XCTAssertEqual(refusal {
            _ = try auth.signIn(server: server, client: phone.client, id: phone.id, proof: phone.signInProof(server: server), peer: "a", now: 1)
        }, .unknown)
    }

    func testAttemptsAreLimitedPerAddress() throws {
        var auth = PhoneAuth()
        let phone = try pair(&auth)
        func tryBad(_ peer: String, _ now: Double) -> PhoneAuth.Refusal? {
            refusal { _ = try auth.signIn(server: server, client: phone.client, id: phone.id, proof: "nonsense", peer: peer, now: now) }
        }
        for i in 0..<5 { XCTAssertEqual(tryBad("bad", Double(i)), .unknown) }
        XCTAssertEqual(tryBad("bad", 5), .blocked)
        // Others are not affected, and the wait ends.
        XCTAssertNil(refusal {
            _ = try auth.signIn(server: server, client: phone.client, id: phone.id, proof: phone.signInProof(server: server), peer: "good", now: 5)
        })
        XCTAssertEqual(tryBad("bad", 65), .unknown)
    }

    func testTooManyWrongTriesVoidTheCode() {
        var auth = PhoneAuth()
        let phone = TestPhone()
        _ = auth.beginPairing(now: 0)
        for i in 0..<PhoneAuth.maxCodeFailures {
            XCTAssertTrue(auth.isPairing(now: 1))
            XCTAssertEqual(refusal { _ = try auth.pair(server: server, client: phone.client, name: "x", proof: "bad", peer: "p\(i)", now: 1) }, .wrong)
        }
        XCTAssertFalse(auth.isPairing(now: 1))
    }

    func testNamesAreCleanedAndNumberedAndPhonesAreCapped() throws {
        var auth = PhoneAuth()
        _ = try pair(&auth, name: "\u{202E}iPh\none\u{0}")
        _ = try pair(&auth, name: "iPhone")
        _ = try pair(&auth, name: "  ")
        XCTAssertEqual(auth.phones.map(\.name), ["iPhone", "iPhone 2", "Phone"])
        while auth.phones.count < PhoneAuth.maxPhones { _ = try pair(&auth) }
        XCTAssertEqual(refusal { _ = try self.pair(&auth) }, .full)
    }

    func testBase64URLIsStrict() {
        XCTAssertNil(PhoneCrypto.decode("AAAA", count: 16))
        XCTAssertNil(PhoneCrypto.decode("AAAAAAAAAAAAAAAAAAAAA=", count: 16))
        XCTAssertNil(PhoneCrypto.decode("AAAAAAAAAAAAAAAAAAAA+/", count: 16))
        for n in [16, 32] {
            let d = PhoneCrypto.random(n)
            XCTAssertEqual(PhoneCrypto.decode(PhoneCrypto.encode(d), count: n), d)
        }
    }

    func testFileIsPrivateAndSurvivesARoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhoneFile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Phones.json")
        XCTAssertEqual(PhoneFile.load(url), PhoneFile())   // off, nobody paired
        var auth = PhoneAuth()
        let phone = try pair(&auth)
        var file = PhoneFile()
        file.enabled = true; file.port = 7853; file.phones = auth.phones
        try file.save(to: url)
        try file.save(to: url)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains(phone.key.base64EncodedString()))
        let back = PhoneFile.load(url)
        XCTAssertEqual(back.phones.map(\.id), file.phones.map(\.id))
        XCTAssertEqual(back.port, 7853)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Phones.json"])

        try Data("{broken".utf8).write(to: url)
        XCTAssertEqual(PhoneFile.load(url), PhoneFile())
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Phones.unreadable.json").path))
    }

    func testOnlyLocalPeers() {
        let here = [LocalNetwork.Interface(name: "en0", address: 0x8D171E05, mask: 0xFFFFFF00)]   // 141.23.30.5/24
        XCTAssertTrue(LocalNetwork.isLocalPeer(0xC0A80105, interfaces: []))        // 192.168.1.5
        XCTAssertTrue(LocalNetwork.isLocalPeer(0xAC1F0001, interfaces: []))        // 172.31.0.1
        XCTAssertFalse(LocalNetwork.isLocalPeer(0xAC200001, interfaces: []))       // 172.32.0.1
        XCTAssertTrue(LocalNetwork.isLocalPeer(0x8D171E63, interfaces: here))      // same subnet
        XCTAssertFalse(LocalNetwork.isLocalPeer(0x08080808, interfaces: here))
        XCTAssertEqual(LocalNetwork.text(0xC0A80105), "192.168.1.5")
    }
}
