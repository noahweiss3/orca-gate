import Foundation

public struct HTTPRequest: Equatable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Incremental HTTP/1.1 request parser. Feed bytes as they arrive; it reports when
/// a complete request (headers plus Content-Length or chunked body) is available.
public struct HTTPRequestParser {
    public enum State: Equatable {
        case incomplete
        case complete(HTTPRequest)
        case invalid(String)
    }

    public static let maxHeaderBytes = 64 * 1024
    public static let maxBodyBytes = 8 * 1024 * 1024

    private var buffer = Data()
    private var head: (method: String, path: String, headers: [String: String], bodyStart: Int)?

    public init() {}

    /// True once headers are parsed, the client asked for `Expect: 100-continue`
    /// and the body is not complete yet.
    public var expectsContinue: Bool {
        guard let head else { return false }
        let expect = head.headers.first { $0.key.caseInsensitiveCompare("Expect") == .orderedSame }?.value
        return expect?.lowercased() == "100-continue"
    }

    public var headersComplete: Bool { head != nil }

    public mutating func append(_ data: Data) -> State {
        buffer.append(data)
        return parse()
    }

    private mutating func parse() -> State {
        if head == nil {
            guard let range = Self.headerTerminator(in: buffer) else {
                return buffer.count > Self.maxHeaderBytes ? .invalid("headers too large") : .incomplete
            }
            let headerText = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
            var lines = headerText.components(separatedBy: "\n").map {
                $0.hasSuffix("\r") ? String($0.dropLast()) : $0
            }
            while lines.first?.isEmpty == true { lines.removeFirst() }
            guard let requestLine = lines.first else { return .invalid("empty request") }
            let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { return .invalid("bad request line") }
            let target = String(parts[1])
            let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? target

            var headers: [String: String] = [:]
            for line in lines.dropFirst() where !line.isEmpty {
                guard let colon = line.firstIndex(of: ":") else { return .invalid("bad header") }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return .invalid("bad header") }
                if let existing = headers[name] {
                    headers[name] = existing + ", " + value
                } else {
                    headers[name] = value
                }
            }
            head = (String(parts[0]).uppercased(), path, headers, range.upperBound - buffer.startIndex)
        }
        guard let head else { return .incomplete }

        let body = buffer.dropFirst(head.bodyStart)
        let headerValue: (String) -> String? = { name in
            head.headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        if headerValue("Transfer-Encoding")?.lowercased().contains("chunked") == true {
            switch Self.decodeChunked(Data(body)) {
            case .incomplete:
                return body.count > Self.maxBodyBytes ? .invalid("body too large") : .incomplete
            case let .invalid(reason):
                return .invalid(reason)
            case let .complete(decoded):
                return .complete(HTTPRequest(method: head.method, path: head.path, headers: head.headers, body: decoded))
            }
        }

        let length: Int
        if let raw = headerValue("Content-Length") {
            guard let value = Int(raw.trimmingCharacters(in: .whitespaces)), value >= 0 else {
                return .invalid("bad Content-Length")
            }
            length = value
        } else {
            length = 0
        }
        guard length <= Self.maxBodyBytes else { return .invalid("body too large") }
        guard body.count >= length else { return .incomplete }
        return .complete(HTTPRequest(
            method: head.method, path: head.path, headers: head.headers, body: Data(body.prefix(length))
        ))
    }

    private static func headerTerminator(in data: Data) -> Range<Int>? {
        let crlf = Data("\r\n\r\n".utf8)
        let lf = Data("\n\n".utf8)
        let a = data.range(of: crlf)
        let b = data.range(of: lf)
        switch (a, b) {
        case let (a?, b?): return a.lowerBound <= b.lowerBound ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    private enum ChunkResult {
        case incomplete
        case invalid(String)
        case complete(Data)
    }

    private static func decodeChunked(_ data: Data) -> ChunkResult {
        var output = Data()
        var index = data.startIndex
        let newline = Data("\r\n".utf8)
        while true {
            guard let lineEnd = data.range(of: newline, in: index..<data.endIndex) else { return .incomplete }
            let sizeLine = String(decoding: data[index..<lineEnd.lowerBound], as: UTF8.self)
            let sizeText = sizeLine.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(sizeText, radix: 16), size >= 0 else { return .invalid("bad chunk size") }
            let chunkStart = lineEnd.upperBound
            if size == 0 {
                // Skip optional trailers up to the final blank line.
                var cursor = chunkStart
                while true {
                    guard let end = data.range(of: newline, in: cursor..<data.endIndex) else { return .incomplete }
                    if end.lowerBound == cursor { return .complete(output) }
                    cursor = end.upperBound
                }
            }
            guard output.count + size <= maxBodyBytes else { return .invalid("body too large") }
            let chunkEnd = chunkStart + size
            guard data.endIndex >= chunkEnd + 2 else { return .incomplete }
            output.append(data[chunkStart..<chunkEnd])
            index = chunkEnd + 2
        }
    }
}

public enum HTTPResponse {
    public static func make(status: Int, body: Data, contentType: String = "application/json") -> Data {
        let reason: String
        switch status {
        case 100: reason = "Continue"
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 413: reason = "Payload Too Large"
        case 503: reason = "Service Unavailable"
        default: reason = "Status"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    public static let continueLine = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
    public static let emptyJSON = Data("{}".utf8)
}
