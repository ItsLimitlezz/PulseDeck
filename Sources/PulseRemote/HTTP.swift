import Foundation

/// One GET request. Header names are lowercased; a repeated header is refused, so each has one value.
struct HTTPRequest: Equatable, Sendable {
    var method: String
    var target: String
    var headers: [String: String]
}

/// A deliberately small HTTP/1.1 request parser: no bodies, no folding, no lone line feeds, and hard limits on everything.
struct HTTPRequestParser {
    static let maxHead = 8192
    static let maxTarget = 256
    static let maxHeaders = 64

    enum Outcome: Equatable {
        case needMore
        /// `rest` is whatever followed the blank line.
        case request(HTTPRequest, rest: [UInt8])
        /// Answer with this status and close.
        case reject(Int)
    }

    private var buffer: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> Outcome {
        // The blank line can be split across reads, so look a little way back.
        var i = max(0, buffer.count - 3)
        buffer += bytes
        while i + 3 < buffer.count {
            if buffer[i] == 13, buffer[i + 1] == 10, buffer[i + 2] == 13, buffer[i + 3] == 10 {
                guard i <= Self.maxHead else { return .reject(431) }
                return Self.parse(buffer[..<i], rest: Array(buffer[(i + 4)...]))
            }
            i += 1
        }
        return buffer.count > Self.maxHead ? .reject(431) : .needMore
    }

    private static func parse(_ head: ArraySlice<UInt8>, rest: [UInt8]) -> Outcome {
        guard let lines = lines(of: head), let first = lines.first else { return .reject(400) }

        let parts = first.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, isToken(parts[0]) else { return .reject(400) }
        guard parts[2] == "HTTP/1.1" else { return .reject(505) }
        guard parts[0] == "GET" else { return .reject(405) }
        guard parts[1].utf8.count <= maxTarget else { return .reject(414) }
        guard parts[1].hasPrefix("/") else { return .reject(400) }

        guard lines.count - 1 <= maxHeaders else { return .reject(431) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .reject(400) }
            // A leading space (an old folded header) or a space before the colon fails the token check.
            let name = String(line[..<colon]).lowercased()
            guard isToken(name), headers[name] == nil else { return .reject(400) }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        }
        guard headers["host"] != nil else { return .reject(400) }
        guard headers["transfer-encoding"] == nil, (headers["content-length"] ?? "0") == "0" else { return .reject(413) }
        return .request(HTTPRequest(method: parts[0], target: parts[1], headers: headers), rest: rest)
    }

    /// Splits on CRLF. Nil if there is a lone CR or LF, a control character or anything outside ASCII.
    private static func lines(of head: ArraySlice<UInt8>) -> [String]? {
        var out: [String] = []
        var line: [UInt8] = []
        var i = head.startIndex
        while i < head.endIndex {
            let b = head[i]
            if b == 13 {
                guard i + 1 < head.endIndex, head[i + 1] == 10 else { return nil }
                out.append(String(decoding: line, as: UTF8.self))
                line.removeAll(keepingCapacity: true)
                i += 2
                continue
            }
            guard b == 9 || (32...126).contains(b) else { return nil }
            line.append(b)
            i += 1
        }
        out.append(String(decoding: line, as: UTF8.self))
        return out
    }

    private static func isToken(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || "!#$%&'*+-.^_`|~".utf8.contains(b)
        }
    }
}

enum HTTPResponse {
    static func make(_ status: Int, type: String? = nil, headers: [(String, String)] = [], body: Data = Data()) -> Data {
        var head = "HTTP/1.1 \(status) \(reason(status))\r\n"
        if let type { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n"
        head += "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n"
        head += "Cross-Origin-Resource-Policy: same-origin\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Content Too Large"
        case 414: "URI Too Long"
        case 426: "Upgrade Required"
        case 431: "Request Header Fields Too Large"
        case 505: "HTTP Version Not Supported"
        default: "Error"
        }
    }
}
