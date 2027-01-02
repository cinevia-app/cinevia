import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// Small HTTP(S) client for the lookup (Wikidata, TMDB, images): one connection per fetch,
/// `Connection: close`, up to five redirects, timeout and maximum size. No further
/// library (only swift-nio and swift-nio-ssl); certificates checked against the system roots.
enum Fetch {
    struct Response: Sendable {
        var status: Int
        var type: String?
        var place: String?
        var body: [UInt8]
        /// `Retry-After` in seconds (429, 503).
        var againAfter: Int? = nil
    }

    enum Problem: Error, CustomStringConvertible, Equatable {
        case address(String), tooLarge(Int), time, canceled, redirects, incomplete(Int, Int)
        var description: String {
            switch self {
            case let .address(a): "address not usable: \(a)"
            case let .tooLarge(n): "response larger than \(n) bytes"
            case let .incomplete(present, expected): "response incomplete: \(present) of \(expected) bytes"
            case .time: "timeout"
            case .canceled: "connection closed early"
            case .redirects: "too many redirects"
            }
        }
    }

    /// Contact per the Wikimedia User-Agent policy (https://meta.wikimedia.org/wiki/User-Agent_policy):
    /// `<program>/<version> (<contact>) <library>`. From `lookupContact`, set once at startup.
    nonisolated(unsafe) static var contact = "https://github.com/cinevia-app/cinevia"
    static var identifier: String { "\(Product.name)/\(Product.version) (media server; \(contact)) swift-nio/2" }

    static let tls: NIOSSLContext? = try? NIOSSLContext(configuration: .makeClientConfiguration())
    /// Without certificate check, only for `cinevia-server health` against our own server (self-signed).
    static let tlsWithoutCheck: NIOSSLContext? = {
        var c = TLSConfiguration.makeClientConfiguration()
        c.certificateVerification = .none
        return try? NIOSSLContext(configuration: c)
    }()

    /// `trust`: custom trust for the update channel (channel trust); applies only to its host and
    /// port, also after a redirect there; otherwise the system roots.
    static func fetch(_ url: String, header: [(String, String)] = [], atMost: Int = 16 << 20,
                      timeout: TimeAmount = .seconds(30), withoutCheck: Bool = false, sink: Sink? = nil,
                      trust: ChannelTrustPolicy? = nil, method: HTTPMethod = .GET, body: [UInt8]? = nil) async throws -> Response {
        var u = url, header = header
        for _ in 0...5 {
            let a = try await once(u, header: header, atMost: atMost, timeout: timeout, withoutCheck: withoutCheck, sink: sink,
                                     trust: trust, method: method, body: body)
            guard [301, 302, 303, 307, 308].contains(a.status), let place = a.place else { return a }
            let next = resolve(place, from: u)
            if !sameOrigin(u, next) { header.removeAll { secretHeaders.contains($0.0.lowercased()) } }
            u = next
        }
        throw Problem.redirects
    }

    /// Only for the host they were given for; a redirect elsewhere does not get them.
    static let secretHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization"]

    static func sameOrigin(_ a: String, _ b: String) -> Bool {
        guard let a = parse(a), let b = parse(b) else { return false }
        return a.tls == b.tls && a.computer.lowercased() == b.computer.lowercased() && a.port == b.port
    }

    /// Target of `Location` (RFC 3986): with scheme as it is, otherwise relative to the address that redirected, whose port stays.
    static func resolve(_ place: String, from: String) -> String {
        guard let base = URL(string: from), let target = URL(string: place, relativeTo: base) else { return place }
        return target.absoluteString
    }

    /// SNI only with names (NIOSSL rejects an IP address there).
    static func sni(_ computer: String) -> String? {
        computer.contains(":") || computer.allSatisfy({ $0.isNumber || $0 == "." }) ? nil : computer
    }

    struct Target: Equatable {
        var tls: Bool
        var computer: String
        var port: Int
        var path: String
    }

    static func parse(_ url: String) -> Target? {
        let tls: Bool
        let rest: Substring
        if url.hasPrefix("https://") { tls = true; rest = url.dropFirst(8) } else if url.hasPrefix("http://") { tls = false; rest = url.dropFirst(7) } else { return nil }
        let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? rest.endIndex
        let hp = rest[..<end]
        var path = String(rest[end...])
        if path.isEmpty { path = "/" } else if path.hasPrefix("?") { path = "/" + path }
        var computer = String(hp), port = tls ? 443 : 80
        if let d = hp.lastIndex(of: ":"), let p = Int(hp[hp.index(after: d)...]) { computer = String(hp[..<d]); port = p }
        guard !computer.isEmpty else { return nil }
        return Target(tls: tls, computer: computer, port: port, path: path)
    }

    private static func once(_ url: String, header: [(String, String)], atMost: Int, timeout: TimeAmount,
                               withoutCheck: Bool = false, sink: Sink? = nil, trust: ChannelTrustPolicy? = nil,
                               method: HTTPMethod = .GET, body: [UInt8]? = nil) async throws -> Response {
        // without the query: it may contain the TMDB key (`api_key`), which never belongs in a log
        guard let z = parse(url) else { throw Problem.address(String(url.prefix { $0 != "?" })) }
        var context: NIOSSLContext?
        let own = trust.flatMap { $0.applies(z) ? $0 : nil }
        if z.tls && own == nil {
            guard let t = withoutCheck ? tlsWithoutCheck : tls else { throw Problem.address("TLS not available") }
            context = t
        }
        if let e = own, let p = e.caFile, e.fingerprint == nil { _ = try ChannelTrustPolicy.caContext(p) }   // if it is missing: its own error
        let k = context
        let group = MultiThreadedEventLoopGroup.singleton
        let loop = group.next()
        let promised = loop.makePromise(of: Response.self)
        let collector = Collector(promised, atMost: atMost, sink: sink)
        let sni = sni(z.computer)
        let bootstrap = ClientBootstrap(group: loop)
            .connectTimeout(min(.seconds(10), timeout))
            .channelInitializer { ch in
                do {
                    if let e = own { try ch.pipeline.syncOperations.addHandler(try e.handler(sni: sni)) }
                    else if let k { try ch.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: k, serverHostname: sni)) }
                    try ch.pipeline.syncOperations.addHTTPClientHandlers()
                    try ch.pipeline.syncOperations.addHandler(collector)
                    return ch.eventLoop.makeSucceededVoidFuture()
                } catch { return ch.eventLoop.makeFailedFuture(error) }
            }
        let channel: Channel
        do { channel = try await bootstrap.connect(host: z.computer, port: z.port).get() } catch {
            // otherwise the promise stays open (NIO reports that as a leak in debug builds)
            promised.fail(error)
            throw error
        }
        var h = HTTPHeaders([("Host", z.port == (z.tls ? 443 : 80) ? z.computer : "\(z.computer):\(z.port)"), ("User-Agent", identifier),
                             ("Connection", "close"), ("Accept-Encoding", "identity")])
        for (n, w) in header { h.replaceOrAdd(name: n, value: w) }
        if let body { h.replaceOrAdd(name: "Content-Length", value: String(body.count)) }
        let request = HTTPRequestHead(version: .http1_1, method: method, uri: z.path, headers: h)
        channel.write(HTTPClientRequestPart.head(request), promise: nil)
        if let body, !body.isEmpty { channel.write(HTTPClientRequestPart.body(.byteBuffer(ByteBuffer(bytes: body))), promise: nil) }
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        let clock = channel.eventLoop.scheduleTask(in: timeout) { promised.fail(Problem.time); channel.close(promise: nil) }
        defer { clock.cancel(); channel.close(promise: nil) }
        return try await promised.futureResult.get()
    }

    /// Collects a response; runs only on the channel's event loop.
    final class Collector: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPClientResponsePart
        private let promised: EventLoopPromise<Response>
        private let atMost: Int
        private var response = Response(status: 0, body: [])
        /// `Content-Length` of the response; without it (end when the connection closes) the caller checks the content.
        private var length: Int?
        private var done = false
        /// With a sink, the body of a `200` response goes to the file instead of memory.
        private let sink: Sink?
        private var inSink = false
        private var receive = 0

        init(_ p: EventLoopPromise<Response>, atMost: Int, sink: Sink? = nil) {
            promised = p
            self.atMost = atMost
            self.sink = sink
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !done else { return }
            switch unwrapInboundIn(data) {
            case let .head(k):
                response.status = Int(k.status.code)
                response.type = k.headers.first(name: "Content-Type")
                response.place = k.headers.first(name: "Location")
                response.againAfter = k.headers.first(name: "Retry-After").flatMap { Int($0.withoutBorder(" ")) }
                length = k.headers.first(name: "Content-Length").flatMap { Int($0.withoutBorder(" ")) }
                if let sink, k.status == .ok {
                    do { try sink.begin(); inSink = true } catch { end(.failure(error)); context.close(promise: nil) }
                }
            case var .body(b):
                guard receive + b.readableBytes <= atMost else {
                    end(.failure(Problem.tooLarge(atMost)))
                    context.close(promise: nil)
                    return
                }
                receive += b.readableBytes
                if inSink, let sink {
                    do { try b.withUnsafeReadableBytes { try sink.writeFile($0) } } catch {
                        end(.failure(error))
                        context.close(promise: nil)
                    }
                } else {
                    response.body += b.readBytes(length: b.readableBytes) ?? []
                }
            case .end:
                // Pi, session 10: a response broke off after 256 KiB and arrived as 200
                if let l = length, l != receive { end(.failure(Problem.incomplete(receive, l))) }
                else { end(.success(response)) }
                context.close(promise: nil)
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            end(.failure(error))
            context.close(promise: nil)
        }

        func channelInactive(context: ChannelHandlerContext) {
            end(.failure(Problem.canceled))
        }

        private func end(_ r: Result<Response, Error>) {
            guard !done else { return }
            done = true
            promised.completeWith(r)
        }
    }

    /// Writes the body to a file and computes SHA-256 along the way (self-update archives). Writes
    /// on the fetch's event loop (one connection, its own channel; not the one serving requests).
    final class Sink: @unchecked Sendable {
        let path: String
        private var fd: CInt = -1
        private var sum = SHA256()
        private(set) var size = 0
        /// Progress in bytes, at most about once per MiB.
        var progress: (@Sendable (Int) -> Void)?
        /// More than this many bytes: abort (self-update: the signed size, not only at 512 MiB).
        var atMost: Int?
        private var reported = 0

        init(path: String) { self.path = path }
        deinit { if fd >= 0 { close(fd) } }

        func begin() throws {
            if fd >= 0 { close(fd) }
            fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
            guard fd >= 0 else { throw Problem.address("\(path): \(String(cString: strerror(errno)))") }
            sum = SHA256()
            size = 0
            reported = 0
        }

        func writeFile(_ b: UnsafeRawBufferPointer) throws {
            if let h = atMost, size + b.count > h { throw Problem.address("\(path): more than the announced \(h) bytes") }
            var rest = b
            while !rest.isEmpty {
                let n = write(fd, rest.baseAddress, rest.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Problem.address("\(path): \(String(cString: strerror(errno)))")
                }
                rest = UnsafeRawBufferPointer(rebasing: rest[n...])
            }
            sum.update(UnsafeBufferPointer(start: b.baseAddress?.assumingMemoryBound(to: UInt8.self), count: b.count))
            size += b.count
            if size - reported >= 1 << 20 { reported = size; progress?(size) }
        }

        /// Closes the file; returns the checksum.
        func complete() -> [UInt8] {
            if fd >= 0 { fsync(fd); close(fd); fd = -1 }
            return sum.finalize()
        }
    }

    /// Percent-encoding for query parts (RFC 3986, unreserved characters stay).
    static func encoded(_ s: String) -> String {
        var r = ""
        for b in s.utf8 {
            switch b {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: r.append(Character(Unicode.Scalar(b)))
            default: r += "%" + hex([b])
            }
        }
        return r
    }
}

/// Minimum interval per host (Wikidata: one query per second). After `429` the host gets
/// double the interval (at most 8 s) and the pause from `Retry-After`.
actor Tick {
    private var freeSpace: [String: ContinuousClock.Instant] = [:]
    private var factor: [String: Int] = [:]

    func throttle(_ computer: String, pause: Int) {
        factor[computer] = min(8, (factor[computer] ?? 1) * 2)
        let to = ContinuousClock.now + .seconds(min(max(pause, 1), 120))
        freeSpace[computer] = max(freeSpace[computer] ?? to, to)
    }

    func waitFor(_ computer: String, distance: Duration) async {
        let now = ContinuousClock.now
        let start = max(now, freeSpace[computer] ?? now)
        freeSpace[computer] = start + distance * (factor[computer] ?? 1)
        if start > now { try? await Task.sleep(until: start, clock: .continuous) }
    }
}
