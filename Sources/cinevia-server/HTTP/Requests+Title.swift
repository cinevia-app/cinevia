import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Catalog: titles, identity, variants, file (tags `title`, `match`, `files`).
extension RequestHandler {
    /// Largest cursor: far above any catalog, and `cursor + limit` never overflows.
    static let atMostCursor = 1_000_000_000

    /// `limit` (1...500, default 50) and `after` (cursor `s<n>`); nil if the response (400) has already been sent.
    func page(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Query) -> (limit: Int, fromPoint: Int)? {
        var limit = 50
        if let l = q.earliest("limit") {
            guard let n = Int(l), (1...500).contains(n) else { invalid(context, k, "limit", Message("range_between", ["from": .whole(1), "to": .whole(500)])); return nil }
            limit = n
        }
        var fromPoint = 0
        // `next` is the name of the response field; whoever sends it as a parameter would otherwise silently get the
        // first page (finding on the Pi, server session 16). Other unknown parameters stay ignored.
        if q.earliest("after") == nil, q.earliest("next") != nil {
            invalid(context, k, "next", Message("cursor_param_is_after")); return nil
        }
        if let c = q.earliest("after"), !c.isEmpty {
            guard c.first == "s", let n = Int(c.dropFirst()), (0...Self.atMostCursor).contains(n) else { invalid(context, k, "after", Message("cursor")); return nil }
            fromPoint = n
        }
        return (limit, fromPoint)
    }

    func titleList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q) else { return }
        let status = q.all("status").map(MatchStatus.init(rawValue:))
        let kind = q.earliest("kind").map(TitleKind.init(rawValue:))
        // TMDB ID of the series or `id` from `GET /series` (`ser-1408`, `ser-Q23558`, `ser-n-misfits`)
        var series: Int?, identifier: String?
        if let s = q.earliest("series") {
            if let n = Int(s) { series = n }
            else if s.hasPrefix("ser-"), s.count > 4 { identifier = s }
            else { return invalid(context, k, "series", Message("series_id")) }
        }
        let search = q.earliest("search").flatMap { $0.withoutBorder(" ").isEmpty ? nil : $0 }
        guard let filter = titleFilter(context, k, q) else { return }
        let catalog = services.catalog
        let onlySeries = series, onlyId = identifier
        let d = services
        catalogInPool(context, k, { () throws -> SearchResult in
            let p = try Self.profile(t, d)
            var e = try catalog.titleSearch(search: search, status: status, kind: kind, series: onlySeries, seriesId: onlyId, filter: filter,
                                            profile: p, limit: limit, fromPoint: fromPoint, reachable: catalog.reachability())
            let watchlisted = try catalog.listTitle(Lists.watchlist, account: p.account)
            for i in e.items.indices {
                e.items[i].watchlisted = AccessGrant.number(e.items[i].id, prefix: "tit-").map(watchlisted.contains) ?? false
            }
            return e
        }) { e in self.json(context, k, .ok, JSON.encode(e)) }
    }

    /// `language=`, otherwise Accept-Language, otherwise de; nil if the response (400) has already been sent.
    func textLanguage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Query) -> String? {
        if let p = q.earliest("language"), !["ger", "eng"].contains(LanguageCode.normalize(p) ?? "") {
            invalid(context, k, "language", Message("text_language"))
            return nil
        }
        return Catalog.textLanguage(parameter: q.earliest("language"), acceptLanguage: k.headers.first(name: "accept-language"))
    }

    /// `genre`, `year_from`, `year_to`, `fsk`, `sort`, `conversion`, `available`, `format`, `hdr`, `damaged`, `language`.
    func titleFilter(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Query) -> TitleFilter? {
        var f = TitleFilter()
        f.genre = q.earliest("genre").flatMap { $0.withoutBorder(" ").isEmpty ? nil : String($0.withoutBorder(" ")) }
        for (field, path) in [("year_from", \TitleFilter.yearFrom), ("year_to", \TitleFilter.yearTo)] {
            guard let w = q.earliest(field) else { continue }
            guard w.count == 4, let j = Int(w) else { invalid(context, k, field, Message("year_number")); return nil }
            f[keyPath: path] = j
        }
        if let v = f.yearFrom, let b = f.yearTo, v > b { invalid(context, k, "year_from", Message("year_order")); return nil }
        if let w = q.earliest("fsk") {
            guard let n = Int(w), [0, 6, 12, 16, 18].contains(n) else {
                invalid(context, k, "fsk", Message("fsk_level", ["tiers": .text("0, 6, 12, 16, 18")])); return nil
            }
            f.fsk = n
        }
        if let w = q.earliest("sort"), !w.isEmpty {
            let fromPoint = w.hasPrefix("-")
            guard let s = TitleFilter.Sort(rawValue: String(fromPoint ? w.dropFirst() : w[...])) else {
                invalid(context, k, "sort", Message("sort_value", ["values": .text(TitleFilter.Sort.allCases.map(\.rawValue).joined(separator: ", "))]))
                return nil
            }
            f.sort = s
            f.descending = fromPoint
        }
        for w in q.all("conversion") {
            let u = ConversionStatus(rawValue: w)
            guard ConversionStatus.known.contains(u) else {
                invalid(context, k, "conversion", Message("one_of", ["values": .text(ConversionStatus.known.map(\.rawValue).joined(separator: ", "))])); return nil
            }
            f.conversion.append(u)
        }
        if let w = q.earliest("available") {
            guard w == "true" || w == "false" else { invalid(context, k, "available", Message("boolean")); return nil }
            f.available = w == "true"
        }
        for w in q.all("format") {
            guard TitleSummary.formatValues.contains(w) else {
                invalid(context, k, "format", Message("one_of", ["values": .text(TitleSummary.formatValues.joined(separator: ", "))])); return nil
            }
            f.format.append(w)
        }
        if let w = q.earliest("hdr") {
            guard w == "true" || w == "false" else { invalid(context, k, "hdr", Message("boolean")); return nil }
            f.hdr = w == "true"
        }
        if let w = q.earliest("damaged") {
            guard w == "true" || w == "false" else { invalid(context, k, "damaged", Message("boolean")); return nil }
            f.damaged = w == "true"
        }
        guard let s = textLanguage(context, k, q) else { return nil }
        f.language = s
        return f
    }

    /// `GET /sources` (all) and `GET /sources/{id}` (`only`); `root` only with `maintain` or `manage`.
    func sourcesList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token, only: String?) {
        let catalog = services.catalog, management = services.sourceManagement, d = services
        let root = t.may(.maintain) || t.may(.manage)
        inPool(context, k, { () throws -> ([CineviaProtocol.Source], CineviaProtocol.Source?) in
            // `removable`: added with POST /sources (server session 31)
            let p = try Self.profile(t, d)
            let all = try catalog.sourcesInfo(withRoot: root, profile: p).map { q in
                var q = q
                q.removable = catalog.source(q.id).map { management?.removable($0.path) ?? false } ?? false
                return q
            }
            // Single source with the orphaned sidecars (reads them, hence not in the list)
            guard let only, var q = all.first(where: { $0.id == only }) else { return (all, nil) }
            // They name films whose file is gone: not with an age rating
            if p.seesEverything, let k = catalog.source(only) { q.orphanedSidecars = try catalog.orphanedInfo(k) }
            return (all, q)
        }) { all, q in
            guard let only else { return self.json(context, k, .ok, JSON.encode(Listing(all))) }
            guard let q else {
                return self.failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(only)]))
            }
            self.json(context, k, .ok, JSON.encode(q))
        }
    }

    /// `POST /sources/{id}/cleanup` (permission `maintain`, server session 20): orphaned sidecars to
    /// `.orphaned/`, titles without progress and watchlist out of the catalog; `?probe=1` only counts.
    func sourceCleanUp(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        var probe = false
        if let p = Query(k.uri).earliest("probe") {
            guard ["1", "0", "true", "false"].contains(p) else { return invalid(context, k, "probe", Message("one_of", ["values": .list([.text("1"), .text("0")])])) }
            probe = p == "1" || p == "true"
        }
        var kept = false
        if let p = Query(k.uri).earliest("kept") {
            guard ["1", "0", "true", "false"].contains(p) else { return invalid(context, k, "kept", Message("one_of", ["values": .list([.text("1"), .text("0")])])) }
            kept = p == "1" || p == "true"
        }
        let catalog = services.catalog
        guard let q = catalog.source(id) else {
            return failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(id)]))
        }
        let onlyCount = probe, alsoKept = kept
        inPool(context, k, { try catalog.cleanup(q, probe: onlyCount, kept: alsoKept) }) { a in
            if !a.probe {
                self.services.logger.notice("Cleanup \(q.name): \(a.message)")
                self.services.audit.writeFile("cleanup", from: t.id, target: q.id,
                                             "\(a.moved.count) sidecars to \(a.target), titles removed: \(a.titleRemoved.joined(separator: ", ")), remaining: \(a.remains.count)")
            }
            self.json(context, k, .ok, JSON.encode(a))
        }
    }

    /// Check the `path` of a source; on an error the response (400/404) has already been written.
    private func subfolder(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Catalog.Source, _ path: String?) -> String?? {
        do { return .some(try Catalog.subfolder(q, path, followed: services.catalog.followedFolder)) } catch ScanError.folderMissing(let p) {
            failure(context, k, .notFound, "not_found", Message("folder_unknown", ["path": .text(p), "source_id": .text(q.id)]))
        } catch {
            invalid(context, k, "path", Message("subfolder"))
        }
        return nil
    }

    /// Source for the identifier, if reachable; otherwise 404 or 503 (already written).
    private func reachableSource(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Catalog.Source? {
        guard let q = services.catalog.source(id) else {
            failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(id)]))
            return nil
        }
        guard Posix.info(q.path)?.isDirectory == true else {
            var h = HTTPHeaders()
            h.add(name: "retry-after", value: "60")
            failure(context, k, .serviceUnavailable, "source_unreachable", Message("source_unreachable", ["source_id": .text(q.id)]), header: h)
            return nil
        }
        return q
    }

    /// `POST /sources/{id}/scan` (permission `maintain`, server session 26): creates a scan (`202` with
    /// the job and `Location`) and ingests the source in the background as soon as no other ingest
    /// is running; `409 scan_running` with `job_id` if one is already open for the source.
    func sourceScan(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        var request = ScanRequest()
        if !content.isEmpty {
            guard let a = readInto(ScanRequest.self, context, k, content) else { return }
            request = a
        }
        guard let q = reachableSource(context, k, id), let u = subfolder(context, k, q, request.path) else { return }
        let catalog = services.catalog
        let checksums = request.checksums == true
        let p = context.eventLoop.makePromise(of: Job.self)
        p.completeWithTask { try await self.services.pool.runIfActive { try catalog.scanCreate(q, subfolder: u, checksums: checksums, now: Posix.now) } }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(a):
                self.services.logger.notice("Scan \(a.id): \(q.name)\(u.map { "/" + $0 } ?? "") created (\(t.id))")
                self.services.audit.writeFile("scan", from: t.id, target: q.id, "\(a.id)\(u.map { ", path " + $0 } ?? "")")
                Task.detached { await catalog.scanRun(a, q) }
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Product.apiVersion)/jobs/\(a.id)")
                self.json(context, k, .accepted, JSON.encode(a), header: h)
            case let .failure(ScanError.alreadyRunning(a)):
                self.failure(context, k, .conflict, "scan_running", Message("scan_already_running", ["source_id": .text(q.id), "job_id": .text(a.id)]), jobId: a.id)
            case let .failure(ScanError.spaceLow(m)):
                self.failure(context, k, .insufficientStorage, "internal", m)
            case let .failure(f):
                self.services.logger.error("Scan \(q.name): \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    /// `GET /sources/{id}/content` (permission `manage`, server session 26): files of the source as on the
    /// storage medium, with variants, sidecar state and `available_reason`; filters `path`, `media_kind`
    /// (repeated or comma-separated), `sidecar`; pages with `limit` and `after`.
    func sourceContent(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        let a = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, a) else { return }
        let kinds = Set(a.all("media_kind"))
        if kinds.contains(where: { !CineviaProtocol.MediaKind.known.map(\.rawValue).contains($0) }) {
            return invalid(context, k, "media_kind", Message("one_of", ["values": .list(CineviaProtocol.MediaKind.known.map { .text($0.rawValue) })]))
        }
        let sidecar = a.earliest("sidecar")
        if let sidecar, !SourceItem.sidecarValues.contains(sidecar) {
            return invalid(context, k, "sidecar", Message("one_of", ["values": .list(SourceItem.sidecarValues.map { .text($0) })]))
        }
        guard let q = reachableSource(context, k, id), let u = subfolder(context, k, q, a.earliest("path")) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.sourceContent(q, subfolder: u, mediaKinds: kinds, sidecar: sidecar, limit: limit, fromPoint: fromPoint) }) { l in
            self.json(context, k, .ok, JSON.encode(l))
        }
    }

    /// `GET /sources/{id}/findings` (permission `manage`, server session 34): orphaned sidecars with reason,
    /// candidate and suggestion; read-only.
    func getSourceFindings(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let q = reachableSource(context, k, id) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.findings(q) }) { b in self.json(context, k, .ok, JSON.encode(b)) }
    }

    func genreList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let language = textLanguage(context, k, Query(k.uri)) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.genres(language: language) }) { e in self.json(context, k, .ok, JSON.encode(e)) }
    }

    func seriesList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        guard let (limit, fromPoint) = page(context, k, Query(k.uri)) else { return }
        let catalog = services.catalog, d = services
        catalogInPool(context, k, { try catalog.series(limit: limit, fromPoint: fromPoint, reachable: catalog.reachability(), profile: try Self.profile(t, d)) }) { e in
            self.json(context, k, .ok, JSON.encode(e))
        }
    }

    func seriesEpisodes(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q) else { return }
        var season: Int?
        if let s = q.earliest("season") {
            guard let n = Int(s), n >= 0 else { return invalid(context, k, "season", Message("season_number")) }
            season = n
        }
        let catalog = services.catalog, d = services
        let onlySeason = season
        catalogInPool(context, k, {
            try catalog.seriesEpisodes(id, season: onlySeason, limit: limit, fromPoint: fromPoint, reachable: catalog.reachability(), profile: try Self.profile(t, d))
        }) { e in
            guard let e else { return self.failure(context, k, .notFound, "not_found", Message("series_unknown", ["series_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(e))
        }
    }

    func titleNumber(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = AccessGrant.number(id, prefix: "tit-") else {
            failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            return nil
        }
        return n
    }

    /// `GET /titles/{id}`. With a token the response carries `watchlisted` for the account; the ETag then gets
    /// `.g` if the title is watchlisted, so that one account does not take another's version from the cache.
    func titleRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ token: AccessGrant.Token?) {
        guard let n = titleNumber(context, k, id), let language = textLanguage(context, k, Query(k.uri)) else { return }
        let catalog = services.catalog
        let d = services
        inPool(context, k, { () throws -> (Title, String)?? in
            let p = try token.map { try Self.profile($0, d) }
            if let p, try !catalog.sees(p, title: n) { return .some(nil) }
            guard var (t, etag) = try catalog.title(n, reachable: catalog.reachability(), language: language) else { return nil }
            if let p {
                let g = try catalog.listItem(Lists.watchlist, account: p.account, title: n) != nil
                t.watchlisted = g
                if g { etag = String(etag.dropLast()) + ".g\"" }
            }
            return (t, etag)
        }) { t in
            guard let t else { return self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)])) }
            guard let (t, etag) = t else { return self.failure(context, k, .forbidden, "age_rating", Message("age_rating_title", ["title_id": .text(id)])) }
            if self.notChanged(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "etag", value: etag)
            h.add(name: "vary", value: "Accept-Language")
            var shown = t
            shown.variants = t.variants.map(self.shown)
            self.json(context, k, .ok, JSON.encode(shown), header: h)
        }
    }

    /// `If-None-Match` with the same ETag: `304` without body. true if the response has been sent.
    func notChanged(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ etag: String) -> Bool {
        guard let w = k.headers.first(name: "if-none-match"),
              w.withoutBorder(" ") == "*" || w.split(separator: ",").contains(where: { $0.withoutBorder(" ") == etag }) else { return false }
        var h = HTTPHeaders()
        h.add(name: "etag", value: etag)
        writeHeader(context, k, .notModified, h)
        stop(context, k, status: .notModified, bytes: 0)
        return true
    }

    func identityRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.identity(n) }) { i in
            guard let (i, etag) = i else { return self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)])) }
            if self.notChanged(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "etag", value: etag)
            self.json(context, k, .ok, JSON.encode(i), header: h)
        }
    }

    func identitySet(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        guard let a = readInto(IdentityChange.self, context, k, content) else { return }
        let catalog = services.catalog
        let ifEqual = k.headers.first(name: "if-match")
        inPool(context, k, { () throws -> IdentityResult in
            let r = try catalog.identityChange(n, a, ifEqual: ifEqual, from: token.name, now: Posix.now)
            if case .changed = r { catalog.sidecarsWrite(title: n) }
            return r
        }) { r in
            switch r {
            case .notFound:
                self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            case let .stale(etag):
                var h = HTTPHeaders()
                h.add(name: "etag", value: etag)
                self.failure(context, k, .preconditionFailed, "etag_stale",
                            Message("etag_stale", ["title_id": .text(id), "etag": .text(etag)]), header: h)
            case let .locked(i):
                var w: [String: JSONValue] = [:]
                if let a = i.lockedAt { w["at"] = .text(String(a.prefix(10))) }
                if let v = i.lockedBy { w["from"] = .text(v) }
                self.failure(context, k, .conflict, "title_locked", Message(w.isEmpty ? "title_locked" : w["from"] == nil ? "title_locked_at" : w["at"] == nil ? "title_locked_by" : "title_locked_at_by", w))
            case let .invalid(field, message):
                self.invalid(context, k, field, message)
            case let .changed(i, etag):
                self.services.logger.info("Title \(id): identity changed by \(token.name) (\(i.status), locked \(i.locked))")
                self.services.audit.writeFile("identity", from: token.id, target: id, "\(i.title) (\(i.status.rawValue)\(i.wikidataId.map { ", " + $0 } ?? ""))")
                var h = HTTPHeaders()
                h.add(name: "etag", value: etag)
                self.json(context, k, .ok, JSON.encode(i), header: h)
            }
        }
    }

    func variantsRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.variants(title: n, reachable: catalog.reachability()) }) { f in
            guard let f else { return self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(Listing(f.map(self.shown))))
        }
    }

    func fileRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        let catalog = services.catalog
        inPool(context, k, { try catalog.file(n, reachable: catalog.reachability()) }) { d in
            guard let d else { return self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(self.shown(d)))
        }
    }
}
