import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Browser client under `/web/` (static files from `webFolder`) and CORS for web clients from
/// other origins (protocol/reconciliation.md R1). Under `/web` the page is on the same origin
/// as the API; CORS is only needed for pages hosted elsewhere (list `corsOrigins`).
enum Web {
    static let prefix = "/web"

    /// Path without query if it is under `/web`: `""` for `/web` itself, otherwise the rest after `/web/`.
    static func rest(_ uri: String) -> String? {
        let path = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if path == prefix { return "" }
        guard path.hasPrefix(prefix + "/") else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    /// Relative file path in the folder, or nil for escape attempts, hidden files and control characters.
    static func filePath(_ rest: String) -> String? {
        var r = Query.decode(Substring(rest.replacingPlus()))
        if r.hasSuffix("/") { r += "index.html" }
        var parts: [String] = []
        for t in r.split(separator: "/", omittingEmptySubsequences: true) {
            guard !t.hasPrefix("."), !t.contains("\\"), !t.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return nil }
            parts.append(String(t))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    static let types: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8",
        "map": "application/json; charset=utf-8", "webmanifest": "application/manifest+json",
        "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "webp": "image/webp", "gif": "image/gif", "ico": "image/x-icon",
        "woff2": "font/woff2", "woff": "font/woff", "txt": "text/plain; charset=utf-8",
        "wasm": "application/wasm",
    ]

    static func type(_ path: String) -> String {
        guard let point = path.lastIndex(of: "."), !path[point...].contains("/") else { return "application/octet-stream" }
        return types[path[path.index(after: point)...].lowercased()] ?? "application/octet-stream"
    }

    /// First existing folder: configured, `<data>/web`, `web` next to the program, `clients/reference-web`.
    static func folder(configured: String?, dataDirectory: String, program: String) -> String? {
        if let k = configured { return Posix.info(k)?.isDirectory == true ? Posix.absolute(k) : nil }
        let beside = Posix.absolute(program).split(separator: "/").dropLast().joined(separator: "/")
        for o in [dataDirectory + "/web", "/" + beside + "/web", "clients/reference-web"]
        where Posix.info(o + "/index.html")?.isFile == true { return Posix.absolute(o) }
        return nil
    }

    static let maxSize = 16 << 20
}

/// Who is allowed via CORS. The server's own address always, otherwise the list; `*` for all.
struct Cors: Sendable {
    var origins: [String] = []

    static let allowedHeaderLines = "Authorization, Content-Type, If-Match, If-None-Match, If-Range, Range, Last-Event-ID"
    static let visibleHeaderLines = "ETag, Location, Retry-After, Content-Range, Accept-Ranges, Content-Length, WWW-Authenticate"

    static func normal(_ s: String) -> String {
        var r = s.withoutBorder(" ").lowercased()
        while r.hasSuffix("/") { r.removeLast() }
        return r
    }

    func allowed(_ origin: String, host: String?, tls: Bool) -> Bool {
        let o = Self.normal(origin)
        if let host, o == Self.normal((tls ? "https://" : "http://") + host) { return true }
        return origins.contains { $0 == "*" || Self.normal($0) == o }
    }
}

extension RequestHandler {
    func corsAllowed(_ k: HTTPRequestHead) -> String? {
        guard let o = k.headers.first(name: "origin"), o != "null" else { return nil }
        return services.cors.allowed(o, host: k.headers.first(name: "host"), tls: services.fingerprint != nil) ? o : nil
    }

    /// Additional headers for every response to an allowed origin.
    func corsHeader(_ k: HTTPRequestHead, _ h: inout HTTPHeaders) {
        guard k.headers.contains(name: "origin") else { return }
        h.add(name: "vary", value: "Origin")
        guard let o = corsAllowed(k) else { return }
        h.replaceOrAdd(name: "access-control-allow-origin", value: o)
        h.replaceOrAdd(name: "access-control-expose-headers", value: Cors.visibleHeaderLines)
    }

    /// `OPTIONS`: preflight (with `Access-Control-Request-Method`) or a simple query for `Allow`.
    func preflightRequest(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let methods: [HTTPMethod]
        if let z = Target(uri: k.uri) { methods = z.methods } else if MCPIntegration.isPath(k.uri) { methods = [.GET, .POST, .DELETE] } else if Web.rest(k.uri) != nil { methods = [.GET, .HEAD] } else {
            let path = k.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text(path)]))
        }
        let list = (methods + [.OPTIONS]).map(\.rawValue).joined(separator: ", ")
        var h = HTTPHeaders()
        h.add(name: "allow", value: list)
        h.add(name: "cache-control", value: "no-store")
        if corsAllowed(k) != nil, k.headers.contains(name: "access-control-request-method") {
            h.add(name: "access-control-allow-methods", value: list)
            h.add(name: "access-control-allow-headers", value: Cors.allowedHeaderLines)
            h.add(name: "access-control-max-age", value: "600")
        }
        respond(context, k, .noContent, h, body: [])
    }

    /// `GET /web/...`: files from the web folder; `/web` redirects to `/web/`.
    func web(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ rest: String) {
        guard k.method == .GET || k.method == .HEAD else {
            var h = HTTPHeaders()
            h.add(name: "allow", value: "GET, HEAD, OPTIONS")
            return failure(context, k, .methodNotAllowed, "method_not_allowed", Message("method_not_allowed", ["method": .text(k.method.rawValue)]), header: h)
        }
        guard let folder = services.webFolder else {
            return failure(context, k, .notFound, "not_found", Message("no_web_client"))
        }
        if rest.isEmpty {
            var h = HTTPHeaders()
            h.add(name: "location", value: Web.prefix + "/")
            h.add(name: "cache-control", value: "no-cache")
            return respond(context, k, .movedPermanently, h, body: [])
        }
        guard let relative = Web.filePath(rest) else {
            return failure(context, k, .notFound, "not_found", Message("web_file_missing"))
        }
        let full = folder + "/" + relative
        inPool(context, k, { () -> (Posix.FileInfo, [UInt8])? in
            // Do not follow links out of the folder: only real files
            guard let i = Posix.info(full, episodeLinks: false), i.isFile, i.size <= Web.maxSize,
                  let b = Posix.readFile(full, atMost: Web.maxSize) else { return nil }
            return (i, b)
        }) { read in
            guard let (info, content) = read else {
                return self.failure(context, k, .notFound, "not_found", Message("web_file_missing"))
            }
            let etag = "\"w\(info.size)-\(info.changed)\""
            if self.notChanged(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: Web.type(relative))
            // Always revalidate: the client changes with the server, 304 makes it cheap
            h.add(name: "cache-control", value: "no-cache")
            h.add(name: "etag", value: etag)
            h.add(name: "last-modified", value: TimeFormat.http(info.changed))
            h.add(name: "x-content-type-options", value: "nosniff")
            // The page has buttons that change things: no other site may show it in a frame
            h.add(name: "content-security-policy", value: "frame-ancestors 'self'")
            h.add(name: "referrer-policy", value: "no-referrer")
            h.add(name: "x-frame-options", value: "DENY")
            self.respond(context, k, .ok, h, body: content)
        }
    }
}

private extension String {
    /// `+` is a character in the path, not a space (unlike in the query).
    func replacingPlus() -> String { split(separator: "+", omittingEmptySubsequences: false).joined(separator: "%2B") }
}
