import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif
import Dispatch

/// Small HTTP/1.1 server on POSIX sockets: one thread per connection, keep-alive,
/// Content-Length and chunked bodies, streams as chunked. Meant for the example and tests;
/// the real server uses SwiftNIO and calls `StreamableHTTPTransport.process` directly.
public final class SocketHTTPServer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (HTTPRequest) async -> HTTPResponse

    public let host: String
    public private(set) var port: UInt16
    let handler: RequestHandler
    let proto: @Sendable (String) -> Void
    private var listener: Int32 = -1
    static let maxHeader = 64 * 1024
    static let maxBody = 16 * 1024 * 1024

    public init(host: String = "127.0.0.1", port: UInt16, proto: @escaping @Sendable (String) -> Void = { _ in },
                handler: @escaping RequestHandler) {
        self.host = host
        self.port = port
        self.handler = handler
        self.proto = proto
    }

    public enum Problem: Error, CustomStringConvertible {
        case socket(String, Int32)
        public var description: String {
            switch self {
            case .socket(let location, let e): return "\(location): \(String(cString: strerror(e)))"
            }
        }
    }

    /// Binds and listens. Port 0 picks a free port (afterwards in `port`).
    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)   // Glibc: Enum __socket_type
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)                   // Darwin, Musl: Int32
        #endif
        guard fd >= 0 else { throw Problem.socket("socket", errno) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            close(fd)
            throw Problem.socket("address \(host)", EINVAL)
        }
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            let e = errno
            close(fd)
            throw Problem.socket("bind \(host):\(port)", e)
        }
        guard listen(fd, 64) == 0 else {
            let e = errno
            close(fd)
            throw Problem.socket("list", e)
        }
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: bound.sin_port)
        listener = fd

        startThread { [self] in acceptConnection() }
    }

    public func stop() {
        if listener >= 0 {
            shutdown(listener, Int32(SHUT_RDWR))
            close(listener)
            listener = -1
        }
    }

    private func acceptConnection() {
        while listener >= 0 {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            #if canImport(Darwin)
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            #endif
            startThread { [self] in connection(fd) }
        }
    }

    // MARK: Connection

    private func connection(_ fd: Int32) {
        let v = Connection(fd: fd)
        defer { v.closeHandle() }
        while true {
            let request: HTTPRequest
            switch v.readRequest() {
            case .end: return
            case .failure(let status, let text):
                v.writeSimple(status: status, text: text)
                return
            case .request(let a): request = a
            }
            let closeNow = request.header["connection"]?.lowercased() == "close"
            let response = Self.waitFor { await self.handler(request) }
            let jsonMethod = Self.rpcMethod(request)
            // HEAD: header as for GET, without body. A Content-Length of the response then stays unchanged.
            let withoutBody = request.method == "HEAD"
            let fixedLength = response.headerLine("Content-Length").flatMap(Int64.init)
            switch response.content {
            case .data(let d):
                proto("\(request.method) \(request.path)\(jsonMethod) -> \(response.status) \(response.headerLine("Content-Type") ?? "")")
                var header = response.header
                if fixedLength == nil { header.append(("Content-Length", String(d.count))) }
                header.append(("Connection", closeNow ? "close" : "keep-alive"))
                guard v.writeHeader(status: response.status, header: header), withoutBody || v.writeFile(d) else { return }
            case .stream(let generator) where fixedLength != nil:
                // Stream with known length (file bytes): raw instead of chunked. If the producer stops
                // before the length is reached, the connection is closed.
                proto("\(request.method) \(request.path) -> \(response.status) \(fixedLength!) bytes")
                var header = response.header
                header.append(("Connection", closeNow ? "close" : "keep-alive"))
                guard v.writeHeader(status: response.status, header: header) else { return }
                if withoutBody { break }
                let writer = RawWriter(v: v)
                Self.waitFor { await generator(writer) }
                guard writer.written == fixedLength! else { return }
            case .stream(let generator):
                proto("\(request.method) \(request.path)\(jsonMethod) -> \(response.status) text/event-stream (stream open)")
                var header = response.header
                header.append(("Transfer-Encoding", "chunked"))
                header.append(("Connection", closeNow ? "close" : "keep-alive"))
                guard v.writeHeader(status: response.status, header: header) else { return }
                let writer = ChunkWriter(v: v)
                Self.waitFor { await generator(writer) }
                proto("\(request.method) \(request.path)\(jsonMethod) stream closed")
                guard writer.stop() else { return }
            }
            if closeNow { return }
        }
    }

    /// Runs async code from an ordinary thread and waits for the result.
    static func waitFor<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = Box<T>()
        let signal = DispatchSemaphore(value: 0)
        Task {
            box.value = await work()
            signal.signal()
        }
        signal.wait()
        return box.value!
    }

    static func rpcMethod(_ a: HTTPRequest) -> String {
        guard a.method == "POST", let w = try? JSONValue.readInto(a.body) else { return "" }
        let list = w.list ?? [w]
        let parts = list.compactMap { n -> String? in
            guard let m = n["method"]?.text else { return n["result"] != nil ? "(response)" : nil }
            if m == "tools/call", let name = n["params"]?["name"]?.text { return "tools/call \(name)" }
            if m.hasPrefix("resources/"), let uri = n["params"]?["uri"]?.text { return "\(m) \(uri)" }
            return m
        }
        let version = a.header["mcp-protocol-version"].map { " v\($0)" } ?? ""
        let session = a.header["mcp-session-id"] != nil ? " +session" : ""
        return parts.isEmpty ? "" : " [\(parts.joined(separator: ", "))]\(version)\(session)"
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T?
}

/// Raw connection with a read buffer. Writing is locked so that streams and responses do not mix.
final class Connection: @unchecked Sendable {
    let fd: Int32
    private var buffer = [UInt8]()
    private let writeLock = LockBox()
    private var broken = false

    init(fd: Int32) {
        self.fd = fd
        var time = timeval(tv_sec: 300, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    func closeHandle() {
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
    }

    /// Peer has closed (recv with MSG_PEEK returns 0), without blocking.
    var peerGone: Bool {
        if writeLock.withLock({ broken }) { return true }
        var b: UInt8 = 0
        let n = recv(fd, &b, 1, Int32(MSG_PEEK | MSG_DONTWAIT))
        return n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }

    enum Outcome {
        case request(HTTPRequest)
        case end
        case failure(Int, String)
    }

    private func fill() -> Bool {
        var piece = [UInt8](repeating: 0, count: 16 * 1024)
        let n = piece.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if n <= 0 { return false }
        buffer.append(contentsOf: piece[0..<n])
        return true
    }

    private func line() -> String? {
        while true {
            if let i = buffer.firstIndex(of: 0x0A) {
                var z = Array(buffer[..<i])
                buffer.removeFirst(i + 1)
                if z.last == 0x0D { z.removeLast() }
                return String(decoding: z, as: UTF8.self)
            }
            if buffer.count > SocketHTTPServer.maxHeader || !fill() { return nil }
        }
    }

    private func bytes(_ n: Int) -> [UInt8]? {
        while buffer.count < n { if !fill() { return nil } }
        let part = Array(buffer[..<n])
        buffer.removeFirst(n)
        return part
    }

    func readRequest() -> Outcome {
        guard let start = line() else { return .end }
        if start.isEmpty { return readRequest() }
        let parts = start.split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return .failure(400, "start line unreadable") }
        var header: [String: String] = [:]
        while true {
            guard let z = line() else { return .end }
            if z.isEmpty { break }
            guard let colon = z.firstIndex(of: ":") else { return .failure(400, "header line unreadable") }
            let name = z[..<colon].lowercased()
            let value = z[z.index(after: colon)...].trimmed
            header[name] = header[name].map { "\($0), \(value)" } ?? value
        }
        var body = [UInt8]()
        if header["transfer-encoding"]?.lowercased().contains("chunked") == true {
            while true {
                guard let z = line(), let length = Int(z.split(separator: ";")[0].trimmed, radix: 16) else {
                    return .failure(400, "chunked body unreadable")
                }
                if length == 0 {
                    while let z = line(), !z.isEmpty {}
                    break
                }
                guard body.count + length <= SocketHTTPServer.maxBody, let part = bytes(length) else { return .failure(413, "body too large") }
                body += part
                _ = line()
            }
        } else if let cl = header["content-length"] {
            guard let n = Int(cl), n >= 0 else { return .failure(400, "Content-Length unreadable") }
            guard n <= SocketHTTPServer.maxBody else { return .failure(413, "body too large") }
            guard let part = bytes(n) else { return .end }
            body = part
        }
        return .request(HTTPRequest(method: String(parts[0]), path: String(parts[1]), header: header, body: Data(body)))
    }

    func writeFile(_ d: Data) -> Bool {
        writeLock.withLock {
            if broken { return false }
            var rest = d[...]
            while !rest.isEmpty {
                let n = rest.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 {
                    broken = true
                    return false
                }
                rest = rest.dropFirst(n)
            }
            return true
        }
    }

    func writeHeader(status: Int, header: [(String, String)]) -> Bool {
        var s = "HTTP/1.1 \(status) \(Self.statusText(status))\r\n"
        for (n, w) in header { s += "\(n): \(w)\r\n" }
        s += "\r\n"
        return writeFile(Data(s.utf8))
    }

    func writeSimple(status: Int, text: String) {
        let d = Data(text.utf8)
        _ = writeHeader(status: status, header: [("Content-Type", "text/plain; charset=utf-8"), ("Content-Length", String(d.count)), ("Connection", "close")])
        _ = writeFile(d)
    }

    static func statusText(_ s: Int) -> String {
        switch s {
        case 200: return "OK"
        case 201: return "Created"
        case 202: return "Accepted"
        case 206: return "Partial Content"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 410: return "Gone"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 503: return "Service Unavailable"
        case 406: return "Not Acceptable"
        case 413: return "Content Too Large"
        case 415: return "Unsupported Media Type"
        case 500: return "Internal Server Error"
        default: return "Status"
        }
    }
}

/// Writes the pieces unchanged (body with Content-Length) and counts along.
final class RawWriter: StreamWriter, @unchecked Sendable {
    let v: Connection
    private let lock = LockBox()
    private var count: Int64 = 0
    init(v: Connection) { self.v = v }

    var written: Int64 { lock.withLock { count } }

    func writeFile(_ data: Data) -> Bool {
        guard v.writeFile(data) else { return false }
        lock.withLock { count += Int64(data.count) }
        return true
    }
}

/// Writes each piece as an HTTP chunk.
final class ChunkWriter: StreamWriter, @unchecked Sendable {
    let v: Connection
    init(v: Connection) { self.v = v }

    func writeFile(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        var d = Data(String(data.count, radix: 16).utf8)
        d.append(contentsOf: [0x0D, 0x0A])
        d.append(data)
        d.append(contentsOf: [0x0D, 0x0A])
        return v.writeFile(d)
    }

    func stop() -> Bool { v.writeFile(Data("0\r\n\r\n".utf8)) }

    var peerGone: Bool { v.peerGone }
}
