import Foundation
import CryptoKit

/// A protocol violation; the socket is closed with `code`.
struct WebSocketError: Error, Equatable {
    var code: UInt16
    static let `protocol` = WebSocketError(code: 1002)
    static let unsupported = WebSocketError(code: 1003)
    static let badText = WebSocketError(code: 1007)
    static let tooBig = WebSocketError(code: 1009)
}

enum WebSocketMessage: Equatable {
    case text([UInt8])
    case ping([UInt8])
    case pong
    case close
}

/// Decodes frames sent by a browser (RFC 6455, no extensions), whatever way the bytes are split.
struct WebSocketDecoder {
    /// Largest message, counted over all its fragments. Refused from the header, before the payload is stored.
    var maxMessage = 2048

    private var buffer: [UInt8] = []
    private var fragments: [UInt8]?

    init(maxMessage: Int = 2048) { self.maxMessage = maxMessage }

    mutating func append(_ bytes: [UInt8]) { buffer += bytes }

    /// The next whole message, or nil until more bytes arrive.
    mutating func next() throws -> WebSocketMessage? {
        while true {
            guard buffer.count >= 2 else { return nil }
            let final = buffer[0] & 0x80 != 0, opcode = buffer[0] & 0x0F
            guard buffer[0] & 0x70 == 0 else { throw WebSocketError.protocol }   // no extensions were agreed
            guard buffer[1] & 0x80 != 0 else { throw WebSocketError.protocol }   // browsers must mask
            var length = Int(buffer[1] & 0x7F)
            var header = 2
            let isControl = opcode & 0x08 != 0
            if isControl {
                guard final, length <= 125 else { throw WebSocketError.protocol }
            } else if length == 126 {
                guard buffer.count >= 4 else { return nil }
                length = Int(buffer[2]) << 8 | Int(buffer[3])
                guard length >= 126 else { throw WebSocketError.protocol }
                header = 4
            } else if length == 127 {
                throw WebSocketError.tooBig   // 64 KB or more
            }

            switch opcode {
            case 0x0: guard fragments != nil else { throw WebSocketError.protocol }
            case 0x1: guard fragments == nil else { throw WebSocketError.protocol }
            case 0x2: throw WebSocketError.unsupported
            case 0x8, 0x9, 0xA: break
            default: throw WebSocketError.protocol
            }
            if !isControl, (fragments?.count ?? 0) + length > maxMessage { throw WebSocketError.tooBig }

            guard buffer.count >= header + 4 + length else { return nil }
            var payload = Array(buffer[(header + 4)..<(header + 4 + length)])
            for i in payload.indices { payload[i] ^= buffer[header + (i & 3)] }
            buffer.removeFirst(header + 4 + length)

            switch opcode {
            case 0x8: return .close
            case 0x9: return .ping(payload)
            case 0xA: return .pong
            default:
                let whole = (fragments ?? []) + payload
                guard final else { fragments = whole; continue }
                fragments = nil
                guard String(bytes: whole, encoding: .utf8) != nil else { throw WebSocketError.badText }
                return .text(whole)
            }
        }
    }
}

enum WebSocketFrame {
    static func text(_ payload: Data) -> Data { frame(0x1, payload) }
    static func ping() -> Data { frame(0x9, Data()) }
    static func pong(_ payload: [UInt8]) -> Data { frame(0xA, Data(payload)) }
    static func close(_ code: UInt16) -> Data { frame(0x8, Data([UInt8(code >> 8), UInt8(code & 0xFF)])) }

    private static func frame(_ opcode: UInt8, _ payload: Data) -> Data {
        var out = Data([0x80 | opcode])
        let n = payload.count
        if n < 126 {
            out.append(UInt8(n))
        } else if n <= 0xFFFF {
            out.append(contentsOf: [126, UInt8(n >> 8), UInt8(n & 0xFF)])
        } else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: n >> shift)) }
        }
        return out + payload
    }
}

enum WebSocketHandshake {
    enum Outcome: Equatable { case accept(String), reject(Int) }

    /// `Origin` must be this very page: another site open in the phone's browser cannot reach the socket.
    /// The caller has already checked `Host` against this Mac's own addresses.
    static func check(_ request: HTTPRequest) -> Outcome {
        let h = request.headers
        guard h["upgrade"]?.lowercased() == "websocket",
              h["connection"]?.lowercased().split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "upgrade" }) == true
        else { return .reject(400) }
        guard h["sec-websocket-version"] == "13" else { return .reject(426) }
        guard let host = h["host"], h["origin"]?.lowercased() == "http://" + host.lowercased() else { return .reject(403) }
        guard let key = h["sec-websocket-key"], Data(base64Encoded: key)?.count == 16 else { return .reject(400) }
        return .accept(acceptKey(for: key))
    }

    static func acceptKey(for key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    }

    static func response(accept: String) -> Data {
        Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n".utf8)
    }
}
