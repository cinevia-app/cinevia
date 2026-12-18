import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
// open/pread/close: FoundationEssentials (Linux) has neither FileHandle nor ObjCBool
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// REST layer per openapi.yaml for the example catalog. Stage A: `/server`, pairing, search,
/// titles, files, negotiation, range stream, event stream. Stage B: devices, commands via the
/// event stream (only to the target device), state, `Last-Event-ID` and `stream.gap`. Stage C:
/// identity with `ETag`/`If-Match`, review list. The conformance check (`check/`) runs against it
/// as long as the real server does not have these endpoints yet.
///
/// The files are synthetic: each one delivers as many bytes as `size` says, computed from the
/// offset (`ExampleRest.byte(_:)`), so range requests can be checked without real media.
public actor ExampleRest {
    public static let prefix = "/api/v2"
    public static let codeLength = 6
    static let atMostWaiting = 8
    static let changed = "Sun, 08 Nov 2026 03:00:00 GMT"

    struct Pairing {
        var process: PairingProcess
        var request: PairingRequest
        var code: String
        var failedAttempts = 0
        var expiry: Date
    }

    /// What a token may do and whom it belongs to. `deviceId`: device token from pairing.
    struct AccessGrant: Sendable {
        var tokenId: String
        var name: String
        var permissions: [Permission]
        var deviceId: String?
    }

    let catalog: Catalog
    let proto: @Sendable (String) -> Void
    /// Start time, for `runtime_seconds` in `/health`.
    let started = Date()
    var tokens: [String: AccessGrant] = [:]
    var pairings: [String: Pairing] = [:]
    var counter = 0
    var profileInventory = ProfileInventory.demo
    /// Request limit per token as on the server (openapi, conventions): (per second, peak); nil = off.
    public var requestLimit: (perSecond: Double, peak: Double)?
    var bucket: [String: (markers: Double, snapshot: Double)] = [:]

    public func limitSet(perSecond: Int, peak: Int) {
        requestLimit = perSecond > 0 ? (Double(perSecond), Double(max(peak, perSecond))) : nil
    }

    /// `429 too_many_requests` with `Retry-After` when the token's bucket is empty; nil = allowed.
    func limited(_ tokenId: String, limit: Int?) -> HTTPResponse? {
        guard let (per, peak) = requestLimit else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        var e = bucket[tokenId] ?? (peak, now)
        e.markers = min(peak, e.markers + (now - e.snapshot) * per)
        e.snapshot = now
        let weight = min(peak, Double(max(1, ((limit ?? 1) + 49) / 50)))
        defer { bucket[tokenId] = e }
        if e.markers >= weight { e.markers -= weight; return nil }
        let waitFor = max(1, Int(((weight - e.markers) / per).rounded(.up)))
        proto("Request limit: \(tokenId) over \(Int(per)) per second")
        return Self.problem(429, .tooManyRequests, "Too many requests (at most \(Int(per)) per second); try again in \(waitFor) seconds.",
                            header: [("Retry-After", String(waitFor))], detailCode: "request_limit",
                            detailValues: ["per_second": .whole(Int(per)), "seconds": .whole(waitFor)])
    }

    /// `token`: fixed token with all permissions (like `--token` for the MCP part); without a token, only via pairing.
    public init(catalog: Catalog, token: String?, proto: @escaping @Sendable (String) -> Void = { _ in }) {
        self.catalog = catalog
        self.proto = proto
        if let token {
            tokens[token] = AccessGrant(tokenId: "tok-fest", name: "Example token", permissions: [.read, .play, .control, .maintain, .convert, .manage])
        }
    }

    /// Byte at offset `i` of every synthetic file.
    public static func byte(_ i: Int64) -> UInt8 {
        UInt8(truncatingIfNeeded: (UInt64(bitPattern: i) &* 0x9E37_79B9_7F4A_7C15) >> 56)
    }

    public static func responsible(_ a: HTTPRequest) -> Bool {
        a.path == prefix || a.path.hasPrefix(prefix + "/")
    }

    // MARK: Responses

    static func json<T: Encodable>(_ status: Int, _ value: T, header: [(String, String)] = []) -> HTTPResponse {
        let data = (try? JSONValue.off(value).data()) ?? Data("{}".utf8)
        return HTTPResponse(status: status, header: [("Content-Type", "application/json"), ("Cache-Control", "no-store")] + header,
                           content: .data(data))
    }

    static func problem(_ status: Int, _ code: ErrorCode, _ detail: String, current: JSONValue? = nil,
                        header: [(String, String)] = [], detailCode: String? = nil, detailValues: [String: JSONValue]? = nil) -> HTTPResponse {
        var f = Problem(status: status, code: code, detail: detail, current: current)
        if let detailCode { f.detailCode = detailCode; f.detailValues = detailValues }
        let data = (try? JSONValue.off(f).data()) ?? Data()
        return HTTPResponse(status: status, header: [("Content-Type", "application/problem+json")] + header, content: .data(data))
    }

    /// The same with a message code as on the server (`detail_code`, `detail_values`; server session 48).
    static func problem(_ status: Int, _ code: ErrorCode, _ m: Message, current: JSONValue? = nil, header: [(String, String)] = []) -> HTTPResponse {
        problem(status, code, m.text, current: current, header: header, detailCode: m.code, detailValues: m.valuesOrNil)
    }

    /// `400 invalid_request` with `field_invalid` as on the server.
    static func invalidField(_ field: String, _ reason: Message) -> HTTPResponse {
        problem(400, .invalidRequest, Message("field_invalid", ["field": .text(field)]).withPart("message", reason))
    }

    static func readInto<T: Decodable>(_ type: T.Type, _ a: HTTPRequest) -> T? {
        try? JSONValue.readInto(a.body).asValue(type)
    }

    // MARK: Routing

    enum Target {
        case server, health, metrics, pairing, pairingProcess(String), pairingConfirm(String)
        case title, genres, titleOne(String), poster(String), backdrop(String), logo(String), candidateImage(String, String), progressList, series, seriesEpisodes(String), file(String), stream(String), content(String, String), chapters(String), subtitles(String), subtitleTrack(String, String), negotiate, events
        case token(String), me, devices, device(String), devicePlayback(String), deviceCommands(String), deviceState(String)
        case identity(String), checkReports(String), check, duplicates, progress(String), offset(String)
        case list(String), listItem(String, String)
        case profiles, profile(String)
        case sources, source(String), sourceCleanUp(String), getSourceFindings(String)
        case jobs, job(String), jobsBatch, jobsEnqueue, jobRetry(String)
        case settings, jobsOverview
        case setup, setupDrives
        case update, checkForUpdate, installUpdate

        /// As on the server: media, images and the event stream do not count toward the request limit.
        var withoutRequestLimit: Bool {
            switch self {
            case .stream, .content, .chapters, .subtitles, .subtitleTrack, .poster, .backdrop, .logo, .candidateImage, .events: true
            default: false
            }
        }

        init?(_ parts: [String]) {
            switch parts.count {
            case 1 where parts[0] == "server": self = .server
            case 1 where parts[0] == "health": self = .health
            case 1 where parts[0] == "metrics": self = .metrics
            case 1 where parts[0] == "pairing": self = .pairing
            case 1 where parts[0] == "setup": self = .setup
            case 2 where parts[0] == "setup" && parts[1] == "drives": self = .setupDrives
            case 1 where parts[0] == "update": self = .update
            case 2 where parts == ["update", "check"]: self = .checkForUpdate
            case 2 where parts == ["update", "install"]: self = .installUpdate
            case 2 where parts[0] == "pairing": self = .pairingProcess(parts[1])
            case 3 where parts[0] == "pairing" && parts[2] == "confirm": self = .pairingConfirm(parts[1])
            case 1 where parts[0] == "titles": self = .title
            case 2 where parts[0] == "lists": self = .list(parts[1])
            case 3 where parts[0] == "lists": self = .listItem(parts[1], parts[2])
            case 1 where parts[0] == "genres": self = .genres
            case 1 where parts[0] == "sources": self = .sources
            case 1 where parts[0] == "jobs": self = .jobs
            case 2 where parts == ["jobs", "batch"]: self = .jobsBatch
            case 2 where parts == ["jobs", "enqueue"]: self = .jobsEnqueue
            case 2 where parts == ["jobs", "overview"]: self = .jobsOverview
            case 1 where parts[0] == "settings": self = .settings
            case 2 where parts[0] == "jobs" && parts[1] != "claim": self = .job(parts[1])
            case 3 where parts[0] == "jobs" && parts[2] == "retry": self = .jobRetry(parts[1])
            case 2 where parts[0] == "sources": self = .source(parts[1])
            case 3 where parts[0] == "sources" && parts[2] == "cleanup": self = .sourceCleanUp(parts[1])
            case 3 where parts[0] == "sources" && parts[2] == "findings": self = .getSourceFindings(parts[1])
            case 1 where parts[0] == "series": self = .series
            case 3 where parts[0] == "series" && parts[2] == "episodes": self = .seriesEpisodes(parts[1])
            case 2 where parts[0] == "titles": self = .titleOne(parts[1])
            case 2 where parts[0] == "files": self = .file(parts[1])
            case 3 where parts[0] == "files" && parts[2] == "stream": self = .stream(parts[1])
            case 3 where parts[0] == "files" && parts[2] == "chapters": self = .chapters(parts[1])
            case 3 where parts[0] == "files" && parts[2] == "subtitles": self = .subtitles(parts[1])
            case 4 where parts[0] == "files" && parts[2] == "subtitles": self = .subtitleTrack(parts[1], parts[3])
            case 3 where parts[0] == "files" && parts[2] == "offset": self = .offset(parts[1])
            case 4... where parts[0] == "files" && parts[2] == "content": self = .content(parts[1], parts[3...].joined(separator: "/"))
            case 2 where parts == ["playback", "negotiate"]: self = .negotiate
            case 1 where parts[0] == "events": self = .events
            case 2 where parts[0] == "tokens": self = .token(parts[1])
            case 1 where parts[0] == "devices": self = .devices
            case 2 where parts[0] == "devices": self = .device(parts[1])
            case 3 where parts[0] == "devices" && parts[2] == "playback": self = .devicePlayback(parts[1])
            case 3 where parts[0] == "devices" && parts[2] == "commands": self = .deviceCommands(parts[1])
            case 3 where parts[0] == "devices" && parts[2] == "state": self = .deviceState(parts[1])
            case 3 where parts[0] == "titles" && parts[2] == "identity": self = .identity(parts[1])
            case 4 where parts[0] == "titles" && parts[2] == "images" && parts[3] == "poster": self = .poster(parts[1])
            case 4 where parts[0] == "titles" && parts[2] == "images" && parts[3] == "backdrop": self = .backdrop(parts[1])
            case 4 where parts[0] == "titles" && parts[2] == "images" && parts[3] == "logo": self = .logo(parts[1])
            case 5 where parts[0] == "titles" && parts[2] == "candidates" && parts[4] == "image": self = .candidateImage(parts[1], parts[3])
            case 3 where parts[0] == "titles" && parts[2] == "check-reports": self = .checkReports(parts[1])
            case 1 where parts[0] == "review": self = .check
            case 1 where parts[0] == "me": self = .me
            case 1 where parts[0] == "profiles": self = .profiles
            case 2 where parts[0] == "profiles": self = .profile(parts[1])
            case 2 where parts[0] == "review" && parts[1] == "duplicates": self = .duplicates
            case 1 where parts[0] == "progress": self = .progressList
            case 2 where parts[0] == "progress": self = .progress(parts[1])
            default: return nil
            }
        }

        var methods: [String] {
            switch self {
            case .server, .health, .metrics, .file, .stream, .content, .subtitleTrack: ["GET", "HEAD"]
            case .pairingConfirm, .negotiate, .devicePlayback, .deviceCommands, .duplicates, .jobsBatch, .jobsEnqueue, .sourceCleanUp, .jobRetry, .setup: ["POST"]
            case .pairing, .sources: ["GET", "POST"]
            case .source: ["GET", "DELETE"]
            case .setupDrives, .update, .getSourceFindings: ["GET"]
            case .checkForUpdate, .installUpdate: ["POST"]
            case .pairingProcess, .title, .genres, .titleOne, .poster, .backdrop, .logo, .candidateImage, .progressList, .series, .seriesEpisodes, .events, .devices, .check, .chapters, .subtitles: ["GET"]
            case .me, .settings: ["GET", "PATCH"]
            case .jobsOverview: ["GET"]
            case .jobs: ["GET", "POST"]
            case .job: ["GET", "DELETE"]
            case .profiles: ["GET", "POST"]
            case .profile: ["GET", "PATCH", "DELETE"]
            case .token: ["DELETE"]
            case .device: ["GET", "PATCH", "DELETE"]
            case .deviceState: ["PUT"]
            case .identity, .checkReports: ["GET", "PUT"]
            case .progress, .listItem: ["GET", "PUT", "DELETE"]
            case .list: ["GET"]
            case .offset: ["GET", "PUT"]
            }
        }

        /// nil: no authentication. The endpoint itself checks own device and own token.
        func permission(_ method: String) -> Permission? {
            switch self {
            case .server, .health, .pairingProcess, .pairingConfirm, .setup: nil
            case .pairing: method == "POST" ? nil : .manage
            case .setupDrives, .update, .checkForUpdate, .installUpdate, .getSourceFindings: .manage
            case .sources, .source: method == "GET" ? .read : .manage
            case .metrics: .measure
            case .title, .genres, .titleOne, .poster, .backdrop, .logo, .candidateImage, .progressList, .series, .seriesEpisodes, .file, .chapters, .events, .devices, .device, .deviceState, .check, .token: .read
            case .me: method == "PATCH" ? .control : .read
            case .profiles, .profile: method == "GET" ? .read : .maintain
            case .identity, .checkReports: method == "PUT" ? .maintain : .read
            case .duplicates, .jobsBatch, .jobsEnqueue, .sourceCleanUp, .jobRetry: .maintain
            case .settings: .manage
            case .jobsOverview: .read
            case .jobs, .job: method == "GET" ? .read : .maintain
            case .stream, .content, .negotiate, .subtitles, .subtitleTrack: .play
            case .progress, .offset, .listItem: method == "GET" ? .read : .play
            case .list: .read
            case .devicePlayback, .deviceCommands: .control
            }
        }
    }

    public func process(_ a: HTTPRequest) async -> HTTPResponse {
        let (path, query) = Self.parse(a.path)
        let parts = path.dropFirst(Self.prefix.count).split(separator: "/").map { Self.decrypt(String($0)) }
        // detail_code as on the server: check points use it to detect an operation that does not exist here
        guard let target = Target(parts) else {
            return Self.problem(404, .notFound, "Unknown path \(path)", detailCode: "path_unknown", detailValues: ["path": .text(path)])
        }
        guard target.methods.contains(a.method) else {
            return Self.problem(405, .methodNotAllowed, "\(a.method) is not allowed here",
                                header: [("Allow", target.methods.joined(separator: ", "))])
        }
        var access: AccessGrant?
        if let permission = target.permission(a.method) {
            let bearer = Self.bearer(a.header["authorization"])
            // Short-lived access for players without headers (Offer.url); fixed in the example.
            let perAccess = {
                switch target {
                case .stream, .content, .subtitleTrack: return query["access"]?.first == "z1_example"
                default: return false
                }
            }()
            if !perAccess {
                guard let bearer else {
                    return Self.problem(401, .notRegistered, "Token missing (Authorization: Bearer ...)", header: [("WWW-Authenticate", "Bearer")])
                }
                guard let z = tokens[bearer] else {
                    return Self.problem(401, .notRegistered, "Token unknown or revoked", header: [("WWW-Authenticate", "Bearer")])
                }
                access = z
                guard z.permissions.contains(permission) else {
                    return Self.problem(403, .permissionMissing, Message("permission_needed", ["permission": .text(permission.rawValue)]))
                }
            }
        }
        if let z = access, !target.withoutRequestLimit, let g = limited(z.tokenId, limit: query["limit"]?.first.flatMap { Int($0) }) { return g }
        if let g = await mediaLocked(target, access) { return g }
        switch target {
        case .server: return await server()
        case .health:
            return Self.json(200, Health(version: ExampleServer.version, runtimeSeconds: Int(Date().timeIntervalSince(started)), catalogReady: true, setup: .done))
        case .metrics:
            // minimal: version, uptime, titles (the real server reports more, openapi `/metrics`)
            let text = """
                # HELP cinevia_info Version of the server software.
                # TYPE cinevia_info gauge
                cinevia_info{version="\(ExampleServer.version)"} 1
                # HELP cinevia_runtime_seconds Seconds since start.
                # TYPE cinevia_runtime_seconds gauge
                cinevia_runtime_seconds \(Int(Date().timeIntervalSince(started)))
                # HELP cinevia_catalog_title Titles in the catalog.
                # TYPE cinevia_catalog_title gauge
                cinevia_catalog_title \(await catalog.allTitle.count)

                """
            return HTTPResponse(status: 200, header: [("content-type", "text/plain; version=0.0.4; charset=utf-8")], content: .data(Data(text.utf8)))
        case .pairing: return a.method == "POST" ? pairing(a) : pairingWaiting()
        case .setup:
            // The example is set up from the start (fixed tokens).
            return Self.problem(409, .alreadySetUp, "The server is already set up; get a token via pairing.")
        case .setupDrives:
            // The example has no drives, only its in-memory catalog.
            return Self.json(200, Drives(items: []))
        case .update, .checkForUpdate:
            // The example has no update channel.
            return Self.json(200, ExampleServer.update)
        case .installUpdate:
            // The example also knows `despite_stream` (extension restart_announcement): wrong type 400
            if !a.body.isEmpty, Self.readInto(UpdateInstall.self, a) == nil {
                return Self.problem(400, .invalidRequest, "version as text, despite_stream as boolean")
            }
            return Self.problem(409, .noUpdate, "No update channel configured.", detailCode: "update_channel_off")
        case .sources where a.method == "POST":
            guard let creation = Self.readInto(SourceCreation.self, a) else {
                return Self.problem(400, .invalidRequest, "path is required")
            }
            // No file system in the example: no path is a folder.
            return Self.problem(400, .invalidRequest, "\(creation.path) is not a folder on this server.",
                                detailCode: "no_folder", detailValues: ["path": .text(creation.path)])
        case .source(let id) where a.method == "DELETE":
            guard await catalog.sourcesList().items.contains(where: { $0.id == id }) else {
                return Self.problem(404, .notFound, "Source \(id) does not exist.", detailCode: "source_unknown", detailValues: ["source_id": .text(id)])
            }
            return Self.problem(409, .sourceFixed, "Source \(id) is in the configuration and cannot be removed via the API.")
        case .pairingProcess(let id): return pairingStatus(id)
        case .pairingConfirm(let id): return await confirm(id, a)
        case .title: return await search(query, acceptLanguage: a.header["accept-language"], account: access.map(account), profile: activeProfile(access))
        case .sources, .source:
            // as on the server: root only with maintain or manage
            let withRoot = access.map { $0.permissions.contains(.maintain) || $0.permissions.contains(.manage) } ?? false
            let all = await catalog.sourcesList().items.map { q in var q = q; if !withRoot { q.root = nil }; return q }
            guard case let .source(id) = target else { return Self.json(200, Listing(all)) }
            guard var q = all.first(where: { $0.id == id }) else {
                return Self.problem(404, .notFound, "Source \(id) does not exist.", detailCode: "source_unknown", detailValues: ["source_id": .text(id)])
            }
            q.orphanedSidecars = await catalog.sourceSingle(id)?.orphanedSidecars
            return Self.json(200, q)
        case .sourceCleanUp(let id):
            let p = query["probe"]?.first
            if let p, !["1", "0", "true", "false"].contains(p) { return Self.problem(400, .invalidRequest, "probe: 1 or 0") }
            guard let r = await catalog.cleanup(id, probe: p == "1" || p == "true") else {
                return Self.problem(404, .notFound, "Source \(id) does not exist.", detailCode: "source_unknown", detailValues: ["source_id": .text(id)])
            }
            return Self.json(200, r)
        case .getSourceFindings(let id):
            guard let r = await catalog.findings(id) else {
                return Self.problem(404, .notFound, "Source \(id) does not exist.", detailCode: "source_unknown", detailValues: ["source_id": .text(id)])
            }
            return Self.json(200, r)
        case .genres:
            guard let s = TitleFilter.textLanguage(query["language"]?.first, acceptLanguage: a.header["accept-language"]) else {
                return Self.invalidField("language", Message("text_language"))
            }
            return Self.json(200, await catalog.genres(language: s))
        case .series:
            var l = await catalog.series()
            if let p = activeProfile(access) {   // only series with a visible episode
                var visible: [Series] = []
                for s in l where !(await visibleEpisodes(s.id, p) ?? []).isEmpty { visible.append(s) }
                l = visible
            }
            return Self.json(200, SeriesList(items: l, total: l.count))
        case .seriesEpisodes(let id):
            guard var f = await catalog.seriesEpisodes(id) else { return Self.problem(404, .notFound, Message("series_unknown", ["series_id": .text(id)])) }
            // Age rating as on the server: only visible episodes; none visible: 403
            if let p = activeProfile(access) {
                let visible = await visibleEpisodes(id, p) ?? []
                if visible.isEmpty, !f.isEmpty {
                    return Self.problem(403, .ageRating, "Series \(id) is locked for this profile (age rating).",
                                        detailCode: "age_rating", detailValues: ["profile": .text(p.name)])
                }
                f = visible
            }
            if let st = query["season"]?.first.flatMap(Int.init) { f = f.filter { $0.series?.season == st } }
            return Self.json(200, SearchResult(items: f, total: f.count))
        case .titleOne(let id):
            guard let s = TitleFilter.textLanguage(query["language"]?.first, acceptLanguage: a.header["accept-language"]) else {
                return Self.invalidField("language", Message("text_language"))
            }
            guard var t = await catalog.title(id, language: s) else { return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(id)])) }
            if let g = locked(t, access) { return g }
            // With a token: watchlisted for the account, ETag with .g as on the server
            var etag = await catalog.etag(id)
            if let z = access {
                let g = await catalog.listItem(Lists.watchlist, account: account(z), title: id) != nil
                t.watchlisted = g
                if g { etag = String(etag.dropLast()) + ".g\"" }
            }
            return Self.json(200, t, header: [("ETag", etag), ("Vary", "Accept-Language")])
        case .progressList:
            // Continue watching (openapi.yaml GET /progress): most recently changed first, filter watched, pages with o<n>
            let limit = query["limit"]?.first.flatMap(Int.init) ?? 50
            guard (1...500).contains(limit) else { return Self.invalidField("limit", Message("range_between", ["from": .whole(1), "to": .whole(500)])) }
            var all = await catalog.allProgressUpdates()
            if let g = query["watched"]?.first { all = all.filter { $0.watched == (g == "true") } }
            let start = query["after"]?.first.flatMap { Int($0.dropFirst()) } ?? 0
            let page = Array(all.dropFirst(start).prefix(limit))
            return Self.json(200, ProgressList(items: page, next: start + limit < all.count ? "o\(start + limit)" : nil))
        case .poster(let id):
            // Only in the demo catalog (--demo); otherwise no image, as before
            guard let png = await catalog.poster(id) else { return Self.problem(404, .notFound, Message("no_image", ["kind": .text("poster"), "title_id": .text(id)])) }
            return HTTPResponse(status: 200, header: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], content: .data(png))
        case .backdrop(let id):
            // Demo catalog: <folder>/backdrop/<title-id>.png (CineviaMCP/scripts/demo-backdrop.py)
            guard let png = await catalog.backdrop(id) else { return Self.problem(404, .notFound, Message("no_image", ["kind": .text("backdrop"), "title_id": .text(id)])) }
            return HTTPResponse(status: 200, header: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], content: .data(png))
        case .logo(let id):
            // Demo catalog: <folder>/logo/<title-id>.png; otherwise, like the server without a TMDB key, 404 no_image
            guard let png = await catalog.logo(id) else { return Self.problem(404, .notFound, Message("no_image", ["kind": .text("logo"), "title_id": .text(id)])) }
            return HTTPResponse(status: 200, header: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], content: .data(png))
        case .candidateImage(let id, let candidate):
            // As on the server: unknown candidate 404 candidate_unknown, no image 404 no_image
            switch await catalog.candidateImage(id, candidate) {
            case .unknown:
                return Self.problem(404, .notFound, Message("candidate_unknown", ["title_id": .text(id), "candidate": .text(candidate)]))
            case .without:
                return Self.problem(404, .notFound, Message("no_image", ["kind": .text("poster"), "title_id": .text(id)]))
            case .png(let png):
                return HTTPResponse(status: 200, header: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], content: .data(png))
            }
        case .file(let id):
            guard let d = await catalog.file(id) else { return Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(id)])) }
            return Self.json(200, d)
        case .stream(let id): return await stream(id, a)
        case .content(let id, let inner): return await stream(id, a, inner: inner)
        case .chapters(let id):
            guard let k = await catalog.chapters(id) else { return Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(id)])) }
            return Self.json(200, ["items": k])
        case .subtitles(let id):
            guard let u = await catalog.subtitles(id) else { return Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(id)])) }
            return Self.json(200, ["items": u])
        case .subtitleTrack(let id, let track):
            let format = query["format"]?.first ?? "webvtt"
            guard ["webvtt", "raw", "images"].contains(format) else {
                return Self.problem(400, .invalidRequest, "format: webvtt, raw or images")
            }
            guard let number = Int(track), let list = await catalog.subtitles(id), list.contains(where: { $0.track == number }) else {
                return Self.problem(404, .notFound, "Subtitle track \(track) of \(id) does not exist.")
            }
            // The example server does not deliver embedded tracks (no media); files only as WebVTT and original
            guard format != "images", let t = await catalog.subtitleText(id, track: number, format: format) else {
                return Self.problem(406, .formatNotAvailable, "Format \(format) not available for track \(track).")
            }
            let header = [("Content-Type", t.type), ("Content-Disposition", "inline; filename=\"\(t.name)\""), ("Cache-Control", "private, max-age=3600")]
            return HTTPResponse(status: 200, header: header, content: .data(a.method == "HEAD" ? Data() : Data(t.text.utf8)))
        case .negotiate: return await negotiate(a)
        case .events: return events(a, access, query)
        case .token(let id): return await revoke(id, access!)
        case .devices: return Self.json(200, await catalog.devicesList())
        case .device(let id): return await device(id, a, access!)
        case .devicePlayback(let id): return await start(id, a)
        case .deviceCommands(let id): return await command(id, a)
        case .deviceState(let id): return await state(id, a, access!)
        case .identity(let id): return await identity(id, a, access!)
        case .checkReports(let id): return await checkReports(id, a, query)
        case .check: return await reviewList(query)
        case .me: return a.method == "PATCH" ? meChange(a, access!) : Self.json(200, me(access!))
        case .profiles: return profileRequest(a)
        case .profile(let id): return profileRequest(id, a)
        case .duplicates:
            guard let e = Self.readInto(DuplicatesDecision.self, a) else {
                return Self.problem(400, .invalidRequest, "Body: {\"title\": [\"tit-…\", \"tit-…\"], \"decision\": \"consolidate\" | \"separated\"}")
            }
            do { return Self.json(200, try await catalog.decideSame(e)) } catch { return Self.response(error) }
        case .jobs:
            if a.method == "GET" {
                let status = query["status"]?.first, kind = query["kind"]?.first
                let l = await catalog.jobList().items.filter { (status == nil || $0.status.rawValue == status) && (kind == nil || $0.kind.rawValue == kind) }
                var m: [Job] = []
                for x in l { m.append(await catalog.withSpace(x)) }
                return Self.json(200, Listing(m))
            }
            guard let x = Self.readInto(JobCreation.self, a) else {
                return Self.problem(400, .invalidRequest, "Body: {\"kind\": \"convert_video\", \"title_id\": \"tit-…\"} or with file_id")
            }
            do {
                let e = W.JobCreateInput(kind: x.kind, titleId: x.titleId, fileId: x.fileId, target: x.target, parameter: x.parameter)
                let (job, new) = try await catalog.createJobOnOrPresent(e)
                return Self.json(new ? 201 : 200, await catalog.withSpace(job))
            } catch { return Self.response(error) }
        case .job(let id):
            await catalog.receiptRecheck()
            if a.method == "DELETE" {
                do { return Self.json(200, try await catalog.breakFrom(id)) } catch { return Self.response(error) }
            }
            guard let x = await catalog.job(id) else { return Self.problem(404, .notFound, Message("job_unknown", ["job_id": .text(id)])) }
            return Self.json(200, await catalog.withSpace(x))
        case .jobRetry(let id):
            do {
                let (x, new) = try await catalog.retry(id)
                return Self.json(new ? 201 : 200, await catalog.withSpace(x))
            } catch { return Self.response(error) }
        case .settings:
            guard a.method == "PATCH" else { return Self.json(200, await catalog.settings()) }
            guard let x = Self.readInto(SettingsChange.self, a) else {
                return Self.problem(400, .invalidRequest, "Body: {\"conversion_night_window\": \"23:00-06:30\", \"conversion_concurrent\": 1}")
            }
            // Old name instead of the new one (deprecated until protocol 1.0.0): Deprecation header as on the server
            var header: [(String, String)] = []
            if case let .object(o)? = try? JSONValue.readInto(a.body),
               Stale.oldFields(in: o.keys).contains(where: { o[Stale.fields[$0] ?? ""] == nil }) {
                header.append(("Deprecation", Stale.header))
            }
            do { return Self.json(200, try await catalog.settingsChange(x).0, header: header) } catch { return Self.response(error) }
        case .jobsOverview:
            return Self.json(200, await catalog.jobOverview())
        case .jobsEnqueue:
            var e = Enqueue()
            if !a.body.isEmpty {
                guard let x = Self.readInto(Enqueue.self, a) else { return Self.problem(400, .invalidRequest, "Body: {\"cap\": 100, \"parameter\": {...}}") }
                e = x
            }
            if let p = query["probe"]?.first { e.probe = p == "1" || p == "true" }
            do {
                let r = try await catalog.enqueue(e)
                return Self.json(!r.probe && r.new > 0 ? 201 : 200, r)
            } catch { return Self.response(error) }
        case .jobsBatch:
            // as on the server (openapi POST /jobs/batch): 201 with at least one new job, otherwise 200
            guard let s = Self.readInto(JobBatch.self, a) else {
                return Self.problem(400, .invalidRequest, "Body: {\"kind\": \"convert_video\", \"title_ids\": [\"tit-…\"]} or {\"kind\": …, \"series_id\": \"ser-…\", \"season\": 1}")
            }
            do {
                let r = try await catalog.batchCreate(s)
                return Self.json(r.new > 0 ? 201 : 200, r)
            } catch { return Self.response(error) }
        case .progress(let id): return await progress(id, a, access)
        case .list(let name): return await list(name, query, a, access!)
        case .listItem(let name, let id): return await listItem(name, id, a, access!)
        case .offset(let id): return await offset(id, a, access)
        }
    }

    static func parse(_ target: String) -> (String, [String: [String]]) {
        guard let q = target.firstIndex(of: "?") else { return (target, [:]) }
        var query: [String: [String]] = [:]
        for part in target[target.index(after: q)...].split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = decrypt(String(kv[0]))
            let value = kv.count > 1 ? decrypt(String(kv[1]), plusIsEmpty: true) : ""
            query[key, default: []].append(value)
        }
        return (String(target[..<q]), query)
    }

    /// Decode percent-encoding (FoundationEssentials has no `removingPercentEncoding`).
    /// Invalid sequences are left as they are.
    public static func decrypt(_ s: String, plusIsEmpty: Bool = false) -> String {
        var off = [UInt8]()
        var b = Array(s.utf8)[...]
        func digit(_ z: UInt8) -> UInt8? {
            switch z {
            case 0x30...0x39: z - 0x30
            case 0x41...0x46: z - 0x37
            case 0x61...0x66: z - 0x57
            default: nil
            }
        }
        while let z = b.first {
            b = b.dropFirst()
            if z == 0x25, b.count >= 2, let h = digit(b[b.startIndex]), let l = digit(b[b.startIndex + 1]) {
                off.append(h << 4 | l)
                b = b.dropFirst(2)
            } else {
                off.append(plusIsEmpty && z == 0x2B ? 0x20 : z)
            }
        }
        return String(decoding: off, as: UTF8.self)
    }

    static func bearer(_ value: String?) -> String? {
        guard let t = value?.trimmedEmpty, t.count > 7, t.prefix(7).lowercased() == "bearer " else { return nil }
        let g = t.dropFirst(7).trimmedEmpty
        return g.isEmpty ? nil : g
    }

    // MARK: Server and pairing

    func server() async -> HTTPResponse {
        Self.json(200, ServerDetails(name: await catalog.servername, serverId: "srv-example",
                                      software: Program(name: "mcp-example-server", version: ExampleServer.version),
                                      extensions: ["mcp", .findings, .update, .sourcesRuntime, .setup, .health, .metrics, .pairingWaiting, .restartAnnouncement],
                                      mcpPath: "/mcp", pairingOpen: true, setup: .done))
    }

    func cleanup() {
        let now = Date()
        for (id, k) in pairings where k.process.status == .waiting && k.expiry < now {
            pairings[id]?.process.status = .expired
        }
    }

    func pairingWaiting() -> HTTPResponse {
        cleanup()
        let w = pairings.values.filter { $0.process.status == .waiting }.sorted { $0.expiry > $1.expiry }.map { k in
            PairingWaiting(id: k.process.id, codeLength: k.process.codeLength, validUntil: k.process.validUntil,
                           deviceName: k.request.deviceName, deviceKind: k.request.deviceKind, platform: k.request.platform, code: k.code)
        }
        return Self.json(200, Listing(w))
    }

    func pairing(_ a: HTTPRequest) -> HTTPResponse {
        guard let request = Self.readInto(PairingRequest.self, a), !request.deviceName.isEmpty, !request.platform.isEmpty else {
            return Self.problem(400, .invalidRequest, "device_name, device_kind and platform are required")
        }
        cleanup()
        guard pairings.values.filter({ $0.process.status == .waiting }).count < Self.atMostWaiting else {
            return Self.problem(429, .tooManyRequests, "\(Self.atMostWaiting) pairings are already waiting.", header: [("Retry-After", "60")])
        }
        counter += 1
        let id = "pair-" + hex((0..<4).map { _ in UInt8.random(in: 0...255) })
        let code = Catalog.digits(Int.random(in: 0..<1_000_000), 6)
        let expiry = Date().addingTimeInterval(300)
        let v = PairingProcess(id: id, status: .waiting, codeLength: Self.codeLength,
                               validUntil: expiry.formatted(.iso8601), deviceName: request.deviceName)
        pairings[id] = Pairing(process: v, request: request, code: code, expiry: expiry)
        // Same line prefix as the real server, so `proto-check --pairing-log` reads both (it matches `Pairing <id>:` and `Code`).
        proto("Pairing \(id): device \"\(request.deviceName)\" (\(request.deviceKind.rawValue), \(request.platform)) requests pairing. Code \(code), valid until \(v.validUntil)")   // language-check: german-data
        return Self.json(201, v, header: [("Location", "\(Self.prefix)/pairing/\(id)")])
    }

    func pairingStatus(_ id: String) -> HTTPResponse {
        cleanup()
        guard let k = pairings[id] else { return Self.problem(404, .notFound, Message("pairing_unknown", ["pairing_id": .text(id)])) }
        return Self.json(200, k.process)
    }

    func confirm(_ id: String, _ a: HTTPRequest) async -> HTTPResponse {
        cleanup()
        guard let b = Self.readInto(PairingConfirmation.self, a) else { return Self.problem(400, .invalidRequest, "Field code missing") }
        guard var k = pairings[id] else { return Self.problem(404, .notFound, Message("pairing_unknown", ["pairing_id": .text(id)])) }
        guard k.process.status == .waiting else {
            return Self.problem(410, .pairingExpired, "Pairing \(id) is \(k.process.status.rawValue). Request again.")
        }
        guard b.code == k.code else {
            k.failedAttempts += 1
            if k.failedAttempts >= 5 { k.process.status = .discarded }
            pairings[id] = k
            return Self.problem(400, .codeWrong, "Wrong code, \(max(0, 5 - k.failedAttempts)) attempts left.")
        }
        k.process.status = .paired
        pairings[id] = k
        let token = "mh1_example_" + hex((0..<16).map { _ in UInt8.random(in: 0...255) })
        let permissions: [Permission] = await catalog.pairingPermissions ?? [.read, .play, .control]
        let g = await catalog.register(name: k.request.deviceName, kind: k.request.deviceKind, platform: k.request.platform,
                                          capabilities: k.request.capabilities)
        let tokenId = "tok-\(Catalog.digits(counter, 4))"
        tokens[token] = AccessGrant(tokenId: tokenId, name: k.request.deviceName, permissions: permissions, deviceId: g.id)
        proto("Pairing \(id): paired as \(g.id) with \(permissions.map(\.rawValue).joined(separator: ","))")
        return Self.json(200, PairingResult(deviceId: g.id, token: token, tokenId: tokenId, permissions: permissions))
    }

    // MARK: Titles

    /// If-Match from a detail response with `.g` (watchlisted) counts as without it.
    static func withoutBookmarked(_ etag: String) -> String { etag.hasSuffix(".g\"") ? String(etag.dropLast(3)) + "\"" : etag }

    /// Episodes of a series that the profile sees (age rating); nil if the series does not exist.
    func visibleEpisodes(_ series: String, _ p: Profile) async -> [TitleSummary]? {
        guard let f = await catalog.seriesEpisodes(series) else { return nil }
        var r: [TitleSummary] = []
        for t in f where p.sees(fsk: await catalog.title(t.id)?.metadata?.fsk) { r.append(t) }
        return r
    }

    func search(_ q: [String: [String]], acceptLanguage: String? = nil, account: String? = nil, profile: Profile? = nil) async -> HTTPResponse {
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 20
        // openapi.yaml: limit 1 to 500 (previously 100 here; the app queries the library with 200)
        guard (1...500).contains(limit) else { return Self.invalidField("limit", Message("range_between", ["from": .whole(1), "to": .whole(500)])) }
        let start: Int
        if q["after"] == nil, q["next"] != nil {
            return Self.problem(400, .invalidRequest, "next: the continuation parameter is after (value from next of the previous page)")
        }
        if let after = q["after"]?.first {
            guard after.hasPrefix("o"), let n = Int(after.dropFirst()), n >= 0 else {
                return Self.invalidField("after", Message("cursor"))
            }
            start = n
        } else { start = 0 }
        let status = q["status"].map { $0.map { MatchStatus(rawValue: $0) } }
        let kind = q["kind"]?.first.map { TitleKind(rawValue: $0) }
        var filter: TitleFilter
        switch TitleFilter.off(q, acceptLanguage: acceptLanguage) {
        case .success(let f): filter = f
        case .failure(let u): return Self.problem(400, .invalidRequest, u.text)
        }
        // Profile age rating like the fsk filter (titles without a rating are dropped)
        if let limit = profile?.fsk { filter.fsk = min(filter.fsk ?? limit, limit) }
        let all = await catalog.list(search: q["search"]?.first, status: status, kind: kind, filter: filter)
        var page = Array(all.items.dropFirst(start).prefix(limit))
        if let account {
            let watchlisted = await catalog.listTitle(Lists.watchlist, account: account)
            for i in page.indices { page[i].watchlisted = watchlisted.contains(page[i].id) }
        }
        let next = start + limit < all.items.count ? "o\(start + limit)" : nil
        return Self.json(200, SearchResult(items: page, next: next, total: all.total))
    }

    func negotiate(_ a: HTTPRequest) async -> HTTPResponse {
        guard let request = Self.readInto(NegotiateRequest.self, a) else {
            return Self.problem(400, .invalidRequest, "title_id and capabilities are required")
        }
        guard await catalog.title(request.titleId) != nil else {
            return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(request.titleId)]))
        }
        do {
            let response = try await catalog.handleFrom(titleID: request.titleId, capabilities: request.capabilities,
                                                      languages: request.languages ?? ["ger", "eng"])
            return Self.json(200, response)
        } catch {
            return Self.problem(400, .invalidRequest, "\(error)")
        }
    }

    // MARK: Stream

    enum ByteRange: Equatable {
        case whole
        case part(Int64, Int64)
        case unsatisfiable
    }

    /// One range per RFC 9110 14.1.2; multiple ranges or unreadable values: whole file.
    public static func range(_ value: String?, size: Int64) -> (Int64, Int64)?? {
        switch rangeInternal(value, size: size) {
        case .whole: return .some(nil)
        case .part(let a, let b): return .some((a, b))
        case .unsatisfiable: return nil
        }
    }

    static func rangeInternal(_ value: String?, size: Int64) -> ByteRange {
        guard let value, value.hasPrefix("bytes="), !value.contains(",") else { return .whole }
        let spec = value.dropFirst(6).trimmedEmpty
        guard let dash = spec.firstIndex(of: "-") else { return .whole }
        let links = spec[..<dash], right = spec[spec.index(after: dash)...]
        if links.isEmpty {
            guard let n = Int64(right), n >= 0 else { return .whole }
            if n == 0 || size == 0 { return .unsatisfiable }
            return .part(max(0, size - n), size - 1)
        }
        guard let a = Int64(links), a >= 0 else { return .whole }
        if a >= size { return .unsatisfiable }
        if right.isEmpty { return .part(a, size - 1) }
        guard let b = Int64(right), b >= a else { return .whole }
        return .part(a, min(b, size - 1))
    }

    /// `/stream` and `/content/{inner}`. Test media come from disk, all other files are a
    /// fixed byte pattern (`byte`) with the size from the catalog.
    func stream(_ id: String, _ a: HTTPRequest, inner: String? = nil) async -> HTTPResponse {
        guard var d = await catalog.file(id) else { return Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(id)])) }
        var disk: String?
        if let root = await catalog.localPath(id) {
            let folder = (try? FileManager.default.contentsOfDirectory(atPath: root)) != nil
            if let inner {
                let parts = inner.split(separator: "/")
                guard folder, !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." }) else {
                    return Self.problem(404, .notFound, "\(inner) does not exist in \(id).")
                }
                disk = Path.extra(root, parts.joined(separator: "/"))
            } else {
                guard !folder else {
                    return Self.problem(404, .notFound, "\(id) is a disc folder; individual files via /files/\(id)/content/{path}.")
                }
                disk = root
            }
            guard let p = disk, let n = (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? nil else {
                return Self.problem(404, .notFound, "\(inner ?? id) does not exist.")
            }
            d.size = n
            if inner != nil { d.kind = FileKind(rawValue: Path.suffix(p).lowercased()) }
        } else if inner != nil {
            return Self.problem(404, .notFound, "File \(id): inner files exist in the example only for test media.")
        }
        guard let place = d.locations.first else { return Self.problem(404, .notFound, "File \(id) has no storage location.") }
        let source = await catalog.sourcesList().items.first { $0.id == place.sourceId }
        if source?.reachable == false {
            return Self.problem(503, .sourceUnreachable, Message("source_unreachable", ["source_id": .text(place.sourceId)]), header: [("Retry-After", "30")])
        }
        let size = disk != nil ? (d.size ?? 0) : (d.size ?? place.size ?? 0)
        let etag = "\"\(id)-\(inner.map { $0.replacingOccurrences(of: "/", with: "_") + "-" } ?? "")\(size)\""
        var header: [(String, String)] = [
            ("Accept-Ranges", "bytes"), ("ETag", etag), ("Last-Modified", Self.changed),
            ("Content-Type", Self.contentType(d.kind.rawValue)),
        ]
        var range = Self.rangeInternal(a.header["range"], size: size)
        if let ifRange = a.header["if-range"], ifRange != etag, ifRange != Self.changed { range = .whole }
        let status: Int, from: Int64, to: Int64
        switch range {
        case .unsatisfiable:
            return Self.problem(416, .rangeUnsatisfiable, "Range outside of \(size) bytes",
                                header: [("Content-Range", "bytes */\(size)")])
        case .whole: (status, from, to) = (200, 0, size - 1)
        case .part(let x, let y):
            (status, from, to) = (206, x, y)
            header.append(("Content-Range", "bytes \(x)-\(y)/\(size)"))
        }
        header.append(("Content-Length", String(to - from + 1)))
        if a.method == "HEAD" { return HTTPResponse(status: status, header: header, content: .data(Data())) }
        if let p = disk {
            return HTTPResponse(status: status, header: header, content: .stream { writer in
                let fd = open(p, O_RDONLY)
                guard fd >= 0 else { return }
                defer { close(fd) }
                var buffer = [UInt8](repeating: 0, count: 65_536)
                var pos = from
                while pos <= to {
                    let expected = Int(min(to - pos + 1, 65_536))
                    let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, expected, off_t(pos)) }
                    guard n > 0, writer.writeFile(Data(buffer[0..<n])) else { return }
                    pos += Int64(n)
                }
            })
        }
        return HTTPResponse(status: status, header: header, content: .stream { writer in
            var pos = from
            while pos <= to {
                let end = min(to, pos + 65_535)
                let piece = Data((pos...end).map(Self.byte))
                guard writer.writeFile(piece) else { return }
                pos = end + 1
            }
        })
    }

    func progress(_ title: String, _ a: HTTPRequest, _ access: AccessGrant?) async -> HTTPResponse {
        switch a.method {
        case "GET":
            guard let f = await catalog.progress(title) else { return Self.problem(404, .notFound, "No progress for \(title).") }
            return Self.json(200, f)
        case "DELETE":
            await catalog.deleteProgress(title)
            return HTTPResponse(status: 204, header: [], content: .data(Data()))
        default:
            guard let m = Self.readInto(ProgressMessage.self, a) else {
                return Self.problem(400, .invalidRequest, "ProgressMessage expected: position, changed_at")
            }
            switch await catalog.setProgress(title, m, device: access?.deviceId) {
            case .saved(let f): return Self.json(200, f)
            case .stale(let f):
                return Self.problem(409, .progressStale, "Saved state is newer (\(f.changedAt)).", current: try? JSONValue.off(f))
            case .titleUnknown: return Self.problem(404, .notFound, Message("title_unknown", ["title_id": .text(title)]))
            }
        }
    }

    func offset(_ file: String, _ a: HTTPRequest, _ access: AccessGrant?) async -> HTTPResponse {
        let unknown = { Self.problem(404, .notFound, Message("file_unknown", ["file_id": .text(file)])) }
        guard a.method == "PUT" else { return await catalog.offset(file).map { Self.json(200, $0) } ?? unknown() }
        guard let m = Self.readInto(OffsetMessage.self, a) else {
            return Self.problem(400, .invalidRequest, "OffsetMessage expected: audio_ms, subtitle_ms (whole milliseconds)")
        }
        let g = Offset.limitMs
        for (field, w) in [("audio_ms", m.audioMs), ("subtitle_ms", m.subtitleMs)] {
            if let w, !(-g...g).contains(w) {
                let reason = Message("range_between", ["from": .whole(-g), "to": .whole(g)])
                let mel = Message("field_invalid", ["field": .text(field)]).withPart("message", reason)
                var f = Problem(status: 400, code: .invalidRequest, detail: mel.text)
                f.detailCode = mel.code
                f.detailValues = mel.valuesOrNil
                let data = (try? JSONValue.off(f).data()) ?? Data()
                return HTTPResponse(status: 400, header: [("Content-Type", "application/problem+json")], content: .data(data))
            }
        }
        return await catalog.setOffset(file, m, device: access?.deviceId).map { Self.json(200, $0) } ?? unknown()
    }

    static func contentType(_ kind: String) -> String {
        switch kind {
        case "mkv": "video/x-matroska"
        case "mp4": "video/mp4"
        case "m2ts": "video/mp2t"
        case "iso": "application/x-iso9660-image"
        case "vob": "video/mpeg"
        default: "application/octet-stream"
        }
    }
}

extension StringProtocol {
    var trimmedEmpty: String {
        var t = Substring(self)
        while let f = t.first, f == " " || f == "\t" { t.removeFirst() }
        while let l = t.last, l == " " || l == "\t" { t.removeLast() }
        return String(t)
    }
}

/// Response of `GET /progress`
struct ProgressList: Encodable {
    var items: [PlaybackProgress]
    var next: String?
}
