import XCTest
import PulseCore
@testable import PulseRemote

final class HTTPParserTests: XCTestCase {
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    private func parse(_ s: String) -> HTTPRequestParser.Outcome {
        var p = HTTPRequestParser()
        return p.append(bytes(s))
    }

    func testPlainRequest() {
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nHost: 10.0.0.2:7853\r\nAccept:  */* \r\n\r\n"),
                       .request(HTTPRequest(method: "GET", target: "/", headers: ["host": "10.0.0.2:7853", "accept": "*/*"]), rest: []))
    }

    func testEverySplitGivesTheSameRequest() {
        let all = bytes("GET /ws HTTP/1.1\r\nHost: a:1\r\n\r\nrest")
        let headEnd = all.count - 4
        for cut in 1..<headEnd {
            var p = HTTPRequestParser()
            XCTAssertEqual(p.append(Array(all[..<cut])), .needMore, "cut at \(cut)")
            XCTAssertEqual(p.append(Array(all[cut...])),
                           .request(HTTPRequest(method: "GET", target: "/ws", headers: ["host": "a:1"]), rest: bytes("rest")), "cut at \(cut)")
        }
        var p = HTTPRequestParser()
        for b in all[..<(headEnd - 1)] { XCTAssertEqual(p.append([b]), .needMore) }
        guard case .request = p.append([all[headEnd - 1]]) else { return XCTFail("no request") }
    }

    func testMalformedRequestsAreRefused() {
        let bad: [(String, Int)] = [
            ("GET /\r\nHost: a\r\n\r\n", 400),
            ("GET  / HTTP/1.1\r\nHost: a\r\n\r\n", 400),
            ("GET / HTTP/1.0\r\nHost: a\r\n\r\n", 505),
            ("POST / HTTP/1.1\r\nHost: a\r\n\r\n", 405),
            ("GET http://a/ HTTP/1.1\r\nHost: a\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\n\r\n", 400),                                    // no Host
            ("GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", 400),              // two
            ("GET / HTTP/1.1\r\nHost : a\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: a\r\n folded\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: a\nX: b\r\n\r\n", 400),                   // lone LF
            ("GET / HTTP/1.1\r\nHost: a\rX: b\r\n\r\n", 400),                   // lone CR
            ("GET / HTTP/1.1\r\nHost: a\u{0}\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: é\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: a\r\nnocolon\r\n\r\n", 400),
            ("GET / HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello", 413),
            ("GET / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n", 413),
            ("\r\n\r\n", 400),
        ]
        for (text, status) in bad { XCTAssertEqual(parse(text), .reject(status), text.debugDescription) }
    }

    func testLimits() {
        XCTAssertEqual(parse("GET /\(String(repeating: "a", count: 300)) HTTP/1.1\r\nHost: a\r\n\r\n"), .reject(414))
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nHost: a\r\nX: \(String(repeating: "a", count: 9000))\r\n\r\n"), .reject(431))
        let many = (0..<70).map { "X\($0): 1\r\n" }.joined()
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nHost: a\r\n\(many)\r\n"), .reject(431))
        // A request that never ends is refused too, not stored for ever.
        var p = HTTPRequestParser()
        var outcome = HTTPRequestParser.Outcome.needMore
        for _ in 0..<9 where outcome == .needMore { outcome = p.append([UInt8](repeating: 65, count: 1000)) }
        XCTAssertEqual(outcome, .reject(431))
    }
}

final class WebSocketTests: XCTestCase {
    func testTextAcrossEverySplit() throws {
        let f = clientFrame(0x1, Array("héllo".utf8)) + clientFrame(0x9, [1, 2])
        for cut in 0...f.count {
            var d = WebSocketDecoder()
            var got: [WebSocketMessage] = []
            for part in [Array(f[..<cut]), Array(f[cut...])] {
                d.append(part)
                while let m = try d.next() { got.append(m) }
            }
            XCTAssertEqual(got, [.text(Array("héllo".utf8)), .ping([1, 2])], "cut at \(cut)")
        }
    }

    func testFragmentsWithAControlFrameBetween() throws {
        var d = WebSocketDecoder()
        d.append(clientFrame(0x1, Array("ab".utf8), final: false) + clientFrame(0xA, []) + clientFrame(0x0, Array("cd".utf8)))
        XCTAssertEqual(try d.next(), .pong)
        XCTAssertEqual(try d.next(), .text(Array("abcd".utf8)))
        XCTAssertNil(try d.next())
    }

    func testLongerPayload() throws {
        let text = [UInt8](repeating: 97, count: 1500)
        var d = WebSocketDecoder()
        d.append(clientFrame(0x1, text))
        XCTAssertEqual(try d.next(), .text(text))
    }

    func testViolations() {
        let bad: [([UInt8], UInt16, String)] = [
            ([0x81, 0x01, 0x61], 1002, "not masked"),
            ([0xC1, 0x80, 0, 0, 0, 0], 1002, "reserved bit"),
            ([0x83, 0x80, 0, 0, 0, 0], 1002, "unknown opcode"),
            ([0x80, 0x80, 0, 0, 0, 0], 1002, "continuation of nothing"),
            ([0x09, 0x80, 0, 0, 0, 0], 1002, "split ping"),
            ([0x89, 0xFE, 0, 126, 0, 0, 0, 0], 1002, "long ping"),
            ([0x81, 0xFE, 0, 5, 0, 0, 0, 0], 1002, "length not in its shortest form"),
            ([0x82, 0x80, 0, 0, 0, 0], 1003, "binary"),
            (clientFrame(0x1, [0xFF, 0xFE]), 1007, "bad UTF-8"),
            (clientFrame(0x1, [97], final: false) + clientFrame(0x1, [97]), 1002, "new message inside another"),
        ]
        for (bytes, code, what) in bad {
            var d = WebSocketDecoder()
            d.append(bytes)
            XCTAssertThrowsError(try { while try d.next() != nil {} }(), what) { XCTAssertEqual(($0 as? WebSocketError)?.code, code, what) }
        }
    }

    /// Refused as soon as the length is known, before any payload arrives.
    func testOversizedIsRefusedFromTheHeader() {
        for header: [UInt8] in [[0x81, 0xFE, 0x08, 0x01], [0x81, 0xFF]] {
            var d = WebSocketDecoder()
            d.append(header)
            XCTAssertThrowsError(try d.next()) { XCTAssertEqual($0 as? WebSocketError, .tooBig) }
        }
        // Fragments are counted together.
        var d = WebSocketDecoder()
        d.append(clientFrame(0x1, [UInt8](repeating: 97, count: 1500), final: false))
        XCTAssertNil(try d.next())
        d.append(clientFrame(0x0, [UInt8](repeating: 97, count: 1500)))
        XCTAssertThrowsError(try d.next()) { XCTAssertEqual($0 as? WebSocketError, .tooBig) }
    }

    func testServerFrames() {
        XCTAssertEqual([UInt8](WebSocketFrame.text(Data("hi".utf8))), [0x81, 2, 104, 105])
        XCTAssertEqual([UInt8](WebSocketFrame.text(Data(count: 300)).prefix(4)), [0x81, 126, 1, 44])
        XCTAssertEqual([UInt8](WebSocketFrame.text(Data(count: 70_000)).prefix(10)), [0x81, 127, 0, 0, 0, 0, 0, 1, 0x11, 0x70])
        XCTAssertEqual([UInt8](WebSocketFrame.close(1008)), [0x88, 2, 0x03, 0xF0])
    }

    func testHandshake() {
        // The example from RFC 6455.
        XCTAssertEqual(WebSocketHandshake.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        let good = ["host": "10.0.0.2:7853", "origin": "http://10.0.0.2:7853", "upgrade": "websocket", "connection": "keep-alive, Upgrade",
                    "sec-websocket-version": "13", "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ=="]
        func check(_ change: [String: String?]) -> WebSocketHandshake.Outcome {
            var h = good
            for (k, v) in change { h[k] = v }
            return WebSocketHandshake.check(HTTPRequest(method: "GET", target: "/ws", headers: h))
        }
        XCTAssertEqual(check([:]), .accept("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
        for origin in ["http://evil.example", "https://10.0.0.2:7853", "http://10.0.0.2", "null", nil] {
            XCTAssertEqual(check(["origin": origin]), .reject(403), origin ?? "no origin")
        }
        XCTAssertEqual(check(["sec-websocket-version": "8"]), .reject(426))
        XCTAssertEqual(check(["sec-websocket-key": "c2hvcnQ="]), .reject(400))
        XCTAssertEqual(check(["upgrade": nil]), .reject(400))
        XCTAssertEqual(check(["connection": "close"]), .reject(400))
    }
}

final class CommandTests: XCTestCase {
    private func decode(_ s: String) -> RemoteCommand? { RemoteCommand.decode(Data(s.utf8)) }

    func testKnownCommands() {
        XCTAssertEqual(decode(#"{"k":"column","g":3,"c":9}"#), .column(9, layout: 3))
        XCTAssertEqual(decode(#"{"k":"cell","g":3,"l":1,"c":9}"#), .cell(layer: 1, column: 9, layout: 3))
        XCTAssertEqual(decode(#"{"k":"clear","g":3,"l":1}"#), .clear(layer: 1, layout: 3))
        XCTAssertEqual(decode(#"{"k":"bank","g":3,"b":2}"#), .bank(2, layout: 3))
        XCTAssertEqual(decode(#"{"k":"look","n":"Techno"}"#), .look("Techno"))
        XCTAssertEqual(decode(#"{"k":"preset","n":"Clean"}"#), .preset("Clean"))
        XCTAssertEqual(decode(#"{"k":"fx","n":"glitch","v":0.5}"#), .fx(.glitch, 0.5))
        XCTAssertEqual(decode(#"{"k":"auto","on":true}"#), .autoVJ(true))
        XCTAssertEqual(decode(#"{"k":"blackout","on":false}"#), .blackout(false))
        XCTAssertEqual(decode(#"{"k":"flash"}"#), .flash)
        XCTAssertEqual(decode(#"{"k":"tap"}"#), .tap)
    }

    func testEverythingElseIsRefused() {
        for s in ["", "[]", "null", "{}", #"{"k":"quit"}"#, #"{"k":"column","c":1}"#, #"{"k":"column","g":1,"c":-1}"#,
                  #"{"k":"column","g":1,"c":256}"#, #"{"k":"column","g":1,"c":1.5}"#, #"{"k":"column","g":1,"c":99999999999999999999}"#,
                  #"{"k":"cell","g":1,"l":8,"c":0}"#, #"{"k":"clear","g":1,"l":-1}"#, #"{"k":"bank","g":1,"b":32}"#,
                  #"{"k":"look","n":"/etc/passwd"}"#, #"{"k":"preset","n":""}"#, #"{"k":"blackout"}"#, #"{"k":"blackout","on":1}"#,
                  #"{"k":"fx","n":"glitch","v":1.01}"#, #"{"k":"fx","n":"glitch","v":-0.1}"#, #"{"k":"fx","n":"glitch","v":"1"}"#,
                  #"{"k":"fx","n":"glitch","v":1e999}"#, #"{"k":"fx","n":"glitch"}"#, #"{"k":"fx","n":"strobe","v":1.5}"#,
                  #"{"k":"fx","n":"strobe","v":5}"#, #"{"k":"fx","n":"blackout","v":1}"#,
                  #"{"k":"fx","n":"strobeLimiterEnabled","v":0}"#, #"{"k":"fx","n":"maxFlashesPerSecond","v":10}"#] {
            XCTAssertNil(decode(s), s)
        }
    }

    func testEveryEffectReadsBackWhatWasSet() {
        for field in RemoteFX.allCases {
            var fx = FXSettings()
            for v in [field.range.lowerBound, field.range.upperBound] {
                field.set(v, in: &fx)
                XCTAssertEqual(field.value(in: fx), v, accuracy: 0.001, field.rawValue)
            }
            let before = fx
            field.set(field.range.upperBound + 1, in: &fx)
            field.set(.nan, in: &fx)
            XCTAssertEqual(fx, before, field.rawValue)
        }
    }
}

final class FlashGuardTests: XCTestCase {
    func testNeverMoreThanTheLimitInAnySecond() {
        let safety = SafetySettings()   // 3 a second = 6 changes
        var g = RemoteFlashGuard()
        var passed: [Double] = []
        for i in 0..<400 {
            let t = Double(i) * 0.01
            if g.allow(1, now: t, safety: safety) { passed.append(t) }
        }
        for t in passed { XCTAssertLessThanOrEqual(passed.filter { $0 >= t && $0 < t + 1 - 1e-6 }.count, 6) }
        XCTAssertGreaterThan(passed.count, 18)   // and it lets that many through
    }

    func testSlowLimitsStillAllowSomething() {
        var safety = SafetySettings()
        safety.maxFlashesPerSecond = 0.5
        var g = RemoteFlashGuard()
        XCTAssertTrue(g.allow(2, now: 0, safety: safety))
        XCTAssertFalse(g.allow(2, now: 1.9, safety: safety))
        XCTAssertTrue(g.allow(2, now: 2, safety: safety))
    }

    func testWavingASliderCountsButDraggingDoesNot() {
        let safety = SafetySettings()
        var g = RemoteFlashGuard()
        var level = 0.0
        for i in 1...100 {
            XCTAssertTrue(g.allowValue(.brightness, from: level, to: Double(i) / 50, now: Double(i) * 0.005, safety: safety))
            level = Double(i) / 50
        }
        var turns = 0
        for i in 0..<50 {   // full swings within half a second
            let to = level > 1 ? 0.0 : 2.0
            if g.allowValue(.brightness, from: level, to: to, now: 1 + Double(i) * 0.01, safety: safety) { level = to; turns += 1 }
        }
        XCTAssertEqual(turns, 6)
    }

    func testLimiterOffOnTheMacMeansNoGuard() {
        var safety = SafetySettings()
        safety.strobeLimiterEnabled = false
        var g = RemoteFlashGuard()
        for _ in 0..<50 { XCTAssertTrue(g.allow(2, now: 0, safety: safety)) }
    }
}

/// A frame as a browser sends it.
func clientFrame(_ opcode: UInt8, _ payload: [UInt8], final: Bool = true) -> [UInt8] {
    let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
    var out: [UInt8] = [(final ? 0x80 : 0) | opcode]
    if payload.count < 126 {
        out.append(0x80 | UInt8(payload.count))
    } else {
        out += [0x80 | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
    }
    return out + mask + payload.enumerated().map { $1 ^ mask[$0 & 3] }
}
