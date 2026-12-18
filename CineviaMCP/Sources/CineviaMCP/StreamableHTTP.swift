#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol

/// HTTP request as the transport needs it. Header names in lowercase.
public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var header: [String: String]
    public var body: Data

    public init(method: String, path: String, header: [String: String] = [:], body: Data = Data()) {
        self.method = method.uppercased()
        self.path = path
        self.header = Dictionary(header.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }
}

/// Writes parts of a stream. `false` means: the peer is gone, stop.
public protocol StreamWriter: Sendable {
    func writeFile(_ data: Data) -> Bool
    /// true if the peer closed the connection, without having to write
    /// (for event streams that would only write at the next heartbeat).
    var peerGone: Bool { get }
}

extension StreamWriter {
    public var peerGone: Bool { false }
}

public struct HTTPResponse: Sendable {
    public enum Content: Sendable {
        case data(Data)
        /// Long-lived stream (SSE). The producer runs until it is done or `writeFile` returns false.
        case stream(@Sendable (any StreamWriter) async -> Void)
    }

    public var status: Int
    public var header: [(String, String)]
    public var content: Content

    public init(status: Int, header: [(String, String)] = [], content: Content = .data(Data())) {
        self.status = status
        self.header = header
        self.content = content
    }

    public var body: Data? {
        if case .data(let d) = content { return d }
        return nil
    }

    public func headerLine(_ name: String) -> String? {
        header.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    static func json(_ status: Int, _ value: JSONValue, header: [(String, String)] = []) -> HTTPResponse {
        .init(status: status, header: [("Content-Type", "application/json")] + header, content: .data(value.data()))
    }

    /// Problem Details (RFC 9457) with `type: about:blank`; `title` is then the HTTP status text,
    /// the message is in `detail`.
    static func problem(_ status: Int, _ code: String, _ detail: String, header: [(String, String)] = []) -> HTTPResponse {
        let w: JSONValue = [
            "type": .text("about:blank"), "title": .text(statustext(status)), "status": .whole(status),
            "code": .text(code), "detail": .text(detail),
        ]
        return .init(status: status, header: [("Content-Type", "application/problem+json")] + header, content: .data(w.data()))
    }

    static func statustext(_ status: Int) -> String {
        switch status {
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 415: "Unsupported Media Type"
        default: "Error"
        }
    }

    /// JSON-RPC error without reference to a request ID (e.g. parse error), as an HTTP error.
    static func rpcError(_ status: Int, _ f: RPCError) -> HTTPResponse {
        json(status, RPC.failure(id: .null, f))
    }
}


/// MCP "Streamable HTTP" at one path, dual era.
///
/// Modern (2026-07-28, stateless): every request is a POST with `MCP-Protocol-Version`, `Mcp-Method`,
/// for `tools/call`/`resources/read` also `Mcp-Name`, and `_meta` with version and client capabilities.
/// No session, no GET stream; notifications via the response stream of `subscriptions/listen`.
///
/// Legacy (2025-03-26 to 2025-11-25): `initialize` creates a session (`Mcp-Session-Id`),
/// `GET` opens the stream for server messages, `DELETE` ends the session.
///
/// Both: response as `application/json`, or `text/event-stream` if the client accepts SSE and
/// sends a `progressToken` (then `notifications/progress` before the response).
/// Security: `Origin` is checked against a list (DNS rebinding), optional bearer token.
public final class StreamableHTTPTransport: Sendable {
    public let server: MCPServer
    public let path: String
    let token: String?
    let allowedOrigins: [String]?
    let liveness: Duration

    static let sseHeader: [(String, String)] = [
        ("Content-Type", "text/event-stream"), ("Cache-Control", "no-cache"), ("X-Accel-Buffering", "no"),
    ]

    /// - Parameters:
    ///   - token: If set, every request must carry `Authorization: Bearer <token>`.
    ///   - allowedOrigins: `nil` = only localhost/127.0.0.1/[::1] (any port). Requests without
    ///     `Origin` (not browsers) are always allowed.
    public init(server: MCPServer, path: String = "/mcp", token: String? = nil, allowedOrigins: [String]? = nil,
                liveness: Duration = .seconds(15)) {
        self.server = server
        self.path = path
        self.token = token
        self.allowedOrigins = allowedOrigins
        self.liveness = liveness
    }

    public func process(_ a: HTTPRequest) async -> HTTPResponse {
        let purePath = a.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? a.path
        guard purePath == path else {
            return .problem(404, "not_found", "Only \(path) exists here.")
        }
        if let origin = a.header["origin"], !originAllowed(origin) {
            return .problem(403, "origin_rejected", "Origin \(origin) is not allowed.")
        }
        if let token {
            let expected = "Bearer \(token)"
            guard a.header["authorization"] == expected else {
                return .problem(401, "not_authenticated", "Bearer token missing or wrong.",
                                header: [("WWW-Authenticate", "Bearer")])
            }
        }
        switch a.method {
        case "POST": return await post(a)
        case "GET": return get(a)
        case "DELETE": return delete(a)
        case "OPTIONS": return .init(status: 204, header: [("Allow", "GET, POST, DELETE, OPTIONS")])
        default: return .init(status: 405, header: [("Allow", "GET, POST, DELETE")])
        }
    }

    // MARK: POST

    private func post(_ a: HTTPRequest) async -> HTTPResponse {
        let accept = a.header["accept"]?.lowercased() ?? "*/*"
        let takesJSON = accept.contains("application/json") || accept.contains("*/*")
        let takesSSE = accept.contains("text/event-stream")
        guard takesJSON || takesSSE else {
            return .rpcError(406, .invalidRequest("Accept must contain application/json and text/event-stream"))
        }
        if let ct = a.header["content-type"], !ct.lowercased().hasPrefix("application/json") {
            return .rpcError(415, .invalidRequest("Content-Type must be application/json"))
        }
        let message: JSONValue
        do { message = try JSONValue.readInto(a.body) } catch {
            return .rpcError(400, .parse("JSON not readable"))
        }
        if case .object = message, Self.isModern(message, a) {
            return await modernPost(message, a, takesJSON: takesJSON, takesSSE: takesSSE)
        }
        return await legacyPost(message, a, takesJSON: takesJSON, takesSSE: takesSSE)
    }

    /// Era of a message: `initialize` is legacy; `_meta` with a protocol version, the methods that exist
    /// only in the modern era, or a modern version header without a session are modern.
    static func isModern(_ n: JSONValue, _ a: HTTPRequest) -> Bool {
        let m = n["method"]?.text
        if m == "initialize" { return false }
        if n["params"]?["_meta"]?[Meta.protocolVersion] != nil { return true }
        if m == "server/discover" || m == "subscriptions/listen" { return true }
        if a.header["mcp-session-id"] == nil, let v = a.header["mcp-protocol-version"], MCPServer.modernVersions.contains(v) {
            return true
        }
        return false
    }

    // MARK: POST modern (2026-07-28)

    private func modernPost(_ n: JSONValue, _ a: HTTPRequest, takesJSON: Bool, takesSSE: Bool) async -> HTTPResponse {
        guard let method = n["method"]?.text else {
            return .rpcError(400, .invalidRequest("From 2026-07-28 on the client sends no JSON-RPC responses"))
        }
        guard let id = n["id"], !id.isZero else {
            // Notification: none defined over HTTP in 2026-07-28; accept and ignore.
            return .init(status: 202)
        }
        func failure(_ status: Int, _ f: RPCError) -> HTTPResponse {
            server.proto("modern \(method): \(status) \(f.code) \(f.message)")
            return .json(status, RPC.failure(id: id, f))
        }
        let meta = n["params"]?["_meta"]
        guard let headerVersion = a.header["mcp-protocol-version"] else {
            return failure(400, .headerMismatch("MCP-Protocol-Version missing"))
        }
        guard let metaVersion = meta?[Meta.protocolVersion]?.text else {
            return failure(400, .invalidParameter("_meta[\(Meta.protocolVersion)] missing"))
        }
        guard headerVersion == metaVersion else {
            return failure(400, .headerMismatch("MCP-Protocol-Version '\(headerVersion)' does not match _meta '\(metaVersion)'"))
        }
        guard let headerMethod = a.header["mcp-method"] else { return failure(400, .headerMismatch("Mcp-Method missing")) }
        guard headerMethod == method else {
            return failure(400, .headerMismatch("Mcp-Method '\(headerMethod)' does not match method '\(method)'"))
        }
        if ["tools/call", "resources/read", "prompts/get"].contains(method) {
            let bodyName = method == "resources/read" ? n["params"]?["uri"]?.text : n["params"]?["name"]?.text
            guard let raw = a.header["mcp-name"] else { return failure(400, .headerMismatch("Mcp-Name missing")) }
            guard let headerName = Self.decodeHeaderValue(raw) else { return failure(400, .headerMismatch("Mcp-Name unreadable")) }
            guard headerName == bodyName else {
                return failure(400, .headerMismatch("Mcp-Name '\(headerName)' does not match '\(bodyName ?? "-")'"))
            }
        }
        guard MCPServer.modernVersions.contains(metaVersion) else {
            return failure(400, .versionNotSupported(metaVersion))
        }
        guard meta?[Meta.clientCapabilities]?.object != nil else {
            return failure(400, .invalidParameter("_meta[\(Meta.clientCapabilities)] missing"))
        }
        guard MCPServer.modernMethods.contains(method) else {
            return failure(404, .unknownMethod(method))
        }

        let context = RequestContext(era: .modern, clientName: meta?[Meta.clientInfo]?["name"]?.text)
        if method == "subscriptions/listen" { return listenOn(n, id: id) }
        let willProgress = meta?["progressToken"] != nil
        if takesSSE && (willProgress || !takesJSON) {
            return sseResponse([n], single: true, context: context, header: [])
        }
        return .json(200, await server.processRequest(n, context: context))
    }

    /// `Mcp-Name`/`Mcp-Param-*`: plain text or `=?base64?...?=` (UTF-8).
    static func decodeHeaderValue(_ s: String) -> String? {
        guard s.hasPrefix("=?base64?"), s.hasSuffix("?="), s.count >= 11 else { return s }
        let inner = String(s.dropFirst(9).dropLast(2))
        guard let d = Data(base64Encoded: inner) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// `subscriptions/listen`: acknowledgment, then changes of the subscribed resources, until the
    /// client closes the stream (which is also the unsubscription).
    private func listenOn(_ n: JSONValue, id: JSONValue) -> HTTPResponse {
        let filter = n["params"]?["notifications"]
        let uris = filter?["resourceSubscriptions"]?.list?.compactMap(\.text) ?? []
        var confirmed: [String: JSONValue] = [:]
        // The tool and resource lists never change here; only resource subscriptions are acknowledged.
        if !uris.isEmpty { confirmed["resourceSubscriptions"] = .list(uris.map { .text($0) }) }
        let confirmedFilter = JSONValue.object(confirmed)
        let server = self.server
        let tick = liveness
        server.proto("subscriptions/listen \(id.jsonText()): \(uris.joined(separator: ", "))")
        return .init(status: 200, header: Self.sseHeader, content: .stream { writer in
            let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(256))
            let key = server.listener.addTo(Listener(id: id, uris: Set(uris), continuation: continuation))
            defer { server.listener.removeItem(key) }
            let ack = RPC.notification("notifications/subscriptions/acknowledged",
                                           ["_meta": .object([Meta.subscription: id]), "notifications": confirmedFilter])
            guard writer.writeFile(SSE.frame(id: nil, data: ack)) else { return }
            await Self.forward(stream, on: writer, tick: tick) { server.listener.removeItem(key) }
        })
    }

    /// Forwards a stream to the writer, with heartbeats; ends when the stream ends
    /// or the peer is gone.
    static func forward(_ stream: AsyncStream<Data>, on writer: any StreamWriter, tick: Duration,
                      onCancel: @escaping @Sendable () -> Void) async {
        let pulse = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                if Task.isCancelled { break }
                if !writer.writeFile(SSE.comment("alive")) { onCancel(); break }
            }
        }
        defer { pulse.cancel() }
        for await frame in stream {
            if !writer.writeFile(frame) { break }
        }
    }

    // MARK: POST legacy (2025-03-26 to 2025-11-25)

    private func legacyPost(_ message: JSONValue, _ a: HTTPRequest, takesJSON: Bool, takesSSE: Bool) async -> HTTPResponse {
        if let v = a.header["mcp-protocol-version"], !MCPServer.protocolVersions.contains(v) {
            return .rpcError(400, .invalidRequest("Unsupported MCP protocol version \(v)"))
        }
        let single: Bool
        let messages: [JSONValue]
        switch message {
        case .list(let l) where !l.isEmpty:
            single = false
            messages = l
        case .object:
            single = true
            messages = [message]
        default:
            return .rpcError(400, .invalidRequest("JSON-RPC object expected"))
        }
        for n in messages where n["jsonrpc"]?.text != "2.0" {
            return .rpcError(400, .invalidRequest("jsonrpc must be \"2.0\""))
        }

        // Session: initialize creates one, everything else needs Mcp-Session-Id.
        let isInit = messages.contains { $0["method"]?.text == "initialize" }
        let session: AppSession
        var responseHeader: [(String, String)] = []
        if isInit {
            guard single else { return .rpcError(400, .invalidRequest("initialize must not be in a batch")) }
            server.sessions.cleanOn(olderAs: 3600)
            session = server.sessions.new()
            responseHeader.append(("Mcp-Session-Id", session.id))
        } else {
            guard let id = a.header["mcp-session-id"] else {
                return .rpcError(400, .invalidRequest("Mcp-Session-Id missing (initialize first)"))
            }
            guard let s = server.sessions.find(id) else {
                return .rpcError(404, .invalidRequest("Session unknown or expired, please initialize again"))
            }
            session = s
        }

        let requests = messages.filter { $0["method"] != nil && $0["id"] != nil }
        for n in messages where n["method"] != nil && n["id"] == nil {
            server.processNotification(n, session: session)
        }
        // Client responses to server requests: this server sends none, so ignore them.
        if requests.isEmpty { return .init(status: 202, header: responseHeader) }

        let context = RequestContext(era: .legacy, session: session, clientName: session.clientName)
        let willProgress = requests.contains { $0["params"]?["_meta"]?["progressToken"] != nil }
        if takesSSE && (willProgress || !takesJSON) {
            return sseResponse(requests, single: single, context: context, header: responseHeader)
        }
        var responses: [JSONValue] = []
        for n in requests { responses.append(await server.processRequest(n, context: context)) }
        return .json(200, single ? responses[0] : .list(responses), header: responseHeader)
    }

    /// Response as SSE: first notifications (progress), then the response(s), then the end.
    /// Event IDs only in the legacy era (2026-07-28 has no resumption anymore).
    private func sseResponse(_ requests: [JSONValue], single: Bool, context: RequestContext, header: [(String, String)]) -> HTTPResponse {
        let server = self.server
        let session = context.session
        return .init(
            status: 200,
            header: Self.sseHeader + header,
            content: .stream { writer in
                let sendMessage: @Sendable (JSONValue) async -> Void = { n in
                    _ = writer.writeFile(SSE.frame(id: session?.nextEventID(), data: n))
                }
                var responses: [JSONValue] = []
                for n in requests { responses.append(await server.processRequest(n, context: context, sendMessage: sendMessage)) }
                let result: JSONValue = single ? responses[0] : .list(responses)
                _ = writer.writeFile(SSE.frame(id: session?.nextEventID(), data: result))
            })
    }

    // MARK: GET (legacy only)

    private func get(_ a: HTTPRequest) -> HTTPResponse {
        guard a.header["accept"]?.lowercased().contains("text/event-stream") == true else {
            return .init(status: 405, header: [("Allow", "POST, DELETE")])
        }
        // 2026-07-28 has no GET; so without a session 405 (legacy clients always have one).
        guard let id = a.header["mcp-session-id"] else { return .init(status: 405, header: [("Allow", "POST")]) }
        guard let session = server.sessions.find(id) else {
            return .rpcError(404, .invalidRequest("Session unknown or expired"))
        }
        let tick = liveness
        return .init(
            status: 200,
            header: Self.sseHeader + [("Mcp-Session-Id", session.id)],
            content: .stream { writer in
                let (key, stream) = session.openStream()
                defer { session.closeStream(key) }
                guard writer.writeFile(SSE.comment("connected")) else { return }
                await Self.forward(stream, on: writer, tick: tick) { session.closeStream(key) }
            })
    }

    // MARK: DELETE (legacy only)

    private func delete(_ a: HTTPRequest) -> HTTPResponse {
        guard let id = a.header["mcp-session-id"] else { return .init(status: 405, header: [("Allow", "POST")]) }
        guard let s = server.sessions.removeItem(id) else {
            return .rpcError(404, .invalidRequest("Session unknown"))
        }
        s.closeEverything()
        return .init(status: 204)
    }

    // MARK: Origin

    func originAllowed(_ origin: String) -> Bool {
        if let allowedOrigins { return allowedOrigins.contains(origin) }
        guard let url = URL(string: origin), let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }
}
