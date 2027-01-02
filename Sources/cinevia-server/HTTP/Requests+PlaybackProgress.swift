import CineviaMCP
import CineviaProtocol
import NIOCore
import NIOHTTP1

/// `/progress` (continue watching) and `/review` (review list).
extension Catalog {
    /// Variants of a title and the subtitle files next to them (one look into the folder per reachable variant);
    /// for `POST /playback/negotiate` and the MCP tool `start_playback`.
    func variantsToNegotiate(title n: Int64) throws -> ([File]?, [String: [SubtitleTrack]]) {
        let f = try variants(title: n, reachable: reachability())
        var ut: [String: [SubtitleTrack]] = [:]
        for d in f ?? [] where d.locations.contains(where: \.reachable) {
            guard let nr = AccessGrant.number(d.id, prefix: "dat-"), let place = try place(variant: nr) else { continue }
            let s = SubtitleFiles.tracks(SubtitleFiles.find(video: place.fullPath))
            if !s.isEmpty { ut[d.id] = s }
        }
        return (f, ut)
    }
}

extension RequestHandler {
    func progressList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q) else { return }
        var watched: Bool?
        if let g = q.earliest("watched") {
            guard g == "true" || g == "false" else { return invalid(context, k, "watched", Message("boolean")) }
            watched = g == "true"
        }
        let catalog = services.catalog, d = services
        let only = watched
        catalogInPool(context, k, { () throws -> ([PlaybackProgress], Int) in
            let p = try Self.profile(t, d)
            return try catalog.progressUpdates(watched: only, profile: p.number, without: try catalog.lockedTitle(p), limit: limit, fromPoint: fromPoint)
        }) { (e, total) in
            self.json(context, k, .ok, JSON.encode(Listing(e, next: fromPoint + limit < total ? "s\(fromPoint + limit)" : nil)))
        }
    }

    func progressRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services
        inPool(context, k, { try catalog.progress(title: n, profile: try Self.profile(t, d).number) }) { f in
            guard let f else { return self.failure(context, k, .notFound, "not_found", Message("never_played", ["title_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(f))
        }
    }

    func progressSet(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        guard let m = readInto(ProgressMessage.self, context, k, content) else { return }
        for (field, s) in [("position", m.position), ("duration", m.duration ?? 0)] {
            guard s >= 0 else { return invalid(context, k, field, Message("seconds_from_zero")) }
            guard PlaybackSeconds.plausible(s) else { return invalid(context, k, field, PlaybackSeconds.message) }
        }
        guard let time = TimeFormat.fromISO(m.changedAt) else { return invalid(context, k, "changed_at", Message("timestamp")) }
        var variant: Int64?
        if let d = m.fileId {
            guard let x = AccessGrant.number(d, prefix: "dat-") else { return invalid(context, k, "file_id", Message("does_not_exist", ["id": .text(d)])) }
            variant = x
        }
        let catalog = services.catalog, d = services
        let f = variant
        inPool(context, k, { () throws -> Catalog.ProgressSet? in
            if let f { guard try catalog.file(f, reachable: [:])?.titleId == id else { return nil } }
            let p = try Self.profile(t, d)
            let r = try catalog.progressSet(title: n, profile: p.number, m, changed: time, variant: f, device: t.device)
            if case .saved = r { try catalog.kidsReport(p, title: n, position: m.position, duration: m.duration, changed: time, now: Posix.now) }
            return r
        }) { e in
            switch e {
            case nil: self.invalid(context, k, "file_id", Message("file_not_from_title", ["file_id": .text(m.fileId ?? ""), "title_id": .text(id)]))
            case .titleMissing?: self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            case let .saved(x)?: self.json(context, k, .ok, JSON.encode(x))
            case let .stale(x)?:
                var p = Problem(status: 409, code: .progressStale, detail: "The saved state is newer (\(x.changedAt)).",
                               title: HTTPResponseStatus.conflict.reasonPhrase)
                p.current = try? JSONValue.off(x)
                var h = HTTPHeaders()
                h.add(name: "content-type", value: "application/problem+json")
                h.add(name: "cache-control", value: "no-store")
                self.respond(context, k, .conflict, h, body: JSON.encode(p))
            }
        }
    }

    func progressDelete(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services
        inPool(context, k, { try catalog.progressDelete(title: n, profile: try Self.profile(t, d).number) }) { _ in
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
        }
    }

    func getOffset(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        let catalog = services.catalog, d = services
        inPool(context, k, { try catalog.offset(variant: n, profile: try Self.profile(t, d).number) }) { v in
            guard let v else { return self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(v))
        }
    }

    /// `PUT /files/{id}/offset`: whole milliseconds, plus/minus `Offset.limitMs`.
    func offsetSet(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let n = AccessGrant.number(id, prefix: "dat-") else {
            return failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)]))
        }
        guard let m = readInto(OffsetMessage.self, context, k, content) else { return }
        let g = Offset.limitMs
        for (field, value) in [("audio_ms", m.audioMs), ("subtitle_ms", m.subtitleMs)] {
            if let w = value, !(-g...g).contains(w) {
                return invalid(context, k, field, Message("range_between", ["from": .whole(-g), "to": .whole(g)]))
            }
        }
        let catalog = services.catalog, d = services
        let now = Posix.now
        inPool(context, k, { try catalog.offsetSet(variant: n, profile: try Self.profile(t, d).number, m, now: now, device: t.device) }) { v in
            guard let v else { return self.failure(context, k, .notFound, "not_found", Message("file_unknown", ["file_id": .text(id)])) }
            self.json(context, k, .ok, JSON.encode(v))
        }
    }

    func negotiate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let a = readInto(NegotiateRequest.self, context, k, content) else { return }
        guard let n = titleNumber(context, k, a.titleId) else { return }
        let catalog = services.catalog, media = services.access.media, d = services
        let now = Posix.now
        inPool(context, k, { () throws -> (f: [File]?, locked: ProfileLine?, time: Catalog.KidsRefusal?, ut: [String: [SubtitleTrack]]) in
            let p = try Self.profile(t, d)
            guard try catalog.sees(p, title: n) else { return (nil, p, nil, [:]) }
            if let r = try catalog.kidsRefuses(p, .start(title: n), now: now) { return (nil, p, r, [:]) }
            let (f, ut) = try catalog.variantsToNegotiate(title: n)
            return (f, nil, nil, ut)
        }) { r in
            if let p = r.locked {
                if let time = r.time { return self.kidsTimeOver(context, k, p, time) }
                return self.failure(context, k, .forbidden, "age_rating", Message("age_rating_title", ["title_id": .text(a.titleId)]))
            }
            guard let f = r.f else { return self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(a.titleId)])) }
            let responses = { (inner: [String: DiscImageClip.Inner]) in
                let e = Negotiate.response(titleId: a.titleId, variants: f, a.capabilities, languages: a.languages ?? [], frameRate: a.frameRate,
                                           hls: HLS.possible, hlsWithoutAudio: HLS.possibleWithoutAudio, inner: { inner[$0.id] }, access: { id in
                                                AccessGrant.number(id, prefix: "dat-").map { media.issue(file: $0, token: t.number, now: now) }
                                            }, subtitleFiles: { r.ut[$0.id] ?? [] })
                self.json(context, k, .ok, JSON.encode(e))
            }
            // disc_image_content: only look for inner M2TS when the client needs them (reads the playlists of the disc image)
            let asked = f.filter { DiscImageClip.asked($0, a.capabilities) }
            guard !asked.isEmpty else { return responses([:]) }
            let p = context.eventLoop.makePromise(of: [String: DiscImageClip.Inner].self)
            p.completeWithTask {
                var r: [String: DiscImageClip.Inner] = [:]
                for d in asked {
                    guard let nr = AccessGrant.number(d.id, prefix: "dat-"), let place = try catalog.place(variant: nr),
                          let inner = await DiscImageClip.inner(place.fullPath, d) else { continue }
                    r[d.id] = inner
                }
                return r
            }
            p.futureResult.assumeIsolated().whenComplete { responses((try? $0.get()) ?? [:]) }
        }
    }

    /// `GET /review`: `open` before `suggestion`, otherwise in the order of the title list (stable across pages).
    func reviewList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: AccessGrant.Token) {
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q) else { return }
        let requested = q.all("status").map(MatchStatus.init(rawValue:))
        if let x = requested.first(where: { $0 != .open && $0 != .suggestion }) {
            return invalid(context, k, "status", Message("not_one_of", ["values": .list([.text("open"), .text("suggestion")]), "value": .text(x.rawValue)]))
        }
        let status = requested.isEmpty ? [MatchStatus.open, .suggestion] : requested
        let onlyTitle = Set(q.all("title"))
        let catalog = services.catalog, d = services
        inPool(context, k, { () throws -> ReviewList in
            let p = try Self.profile(t, d)
            let all = try catalog.titleSearch(search: nil, status: [.open, .suggestion], kind: nil, series: nil, profile: p,
                                              limit: Int.max, fromPoint: 0, reachable: catalog.reachability()).items
            let list = (all.filter { $0.status == .open && status.contains(.open) }
                + all.filter { $0.status == .suggestion && status.contains(.suggestion) })
                .filter { onlyTitle.isEmpty || onlyTitle.contains($0.id) }
            var items: [CheckItem] = []
            for t in list.dropFirst(fromPoint).prefix(limit) {
                let n = AccessGrant.number(t.id, prefix: "tit-")
                let i = try n.flatMap { try catalog.identity($0)?.0 }
                items.append(MCPTools.checkItem(t, i, mismatched: i.map { MCPTools.mismatched($0).count } ?? 0,
                                                           candidates: try n.flatMap { try catalog.checkCandidates($0) }))
            }
            let same = try catalog.duplicatesList(onlyTitle: Set(onlyTitle), profile: p)
            return ReviewList(items: items, next: fromPoint + limit < list.count ? "s\(fromPoint + limit)" : nil, total: list.count,
                              perStatus: .init(open: all.filter { $0.status == .open }.count,
                                              suggestion: all.filter { $0.status == .suggestion }.count),
                              duplicates: same)
        }) { p in self.json(context, k, .ok, JSON.encode(p)) }
    }

    /// `POST /review/duplicates`: consolidate or keep separated.
    func duplicatesDecide(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ token: AccessGrant.Token) {
        guard let e = readInto(DuplicatesDecision.self, context, k, content) else { return }
        guard e.decision == .consolidate || e.decision == .separated else {
            return invalid(context, k, "decision", Message("not_one_of", ["values": .list([.text("consolidate"), .text("separated")]), "value": .text(e.decision.rawValue)]))
        }
        var numbers: [Int64] = []
        for id in e.title {
            guard let n = AccessGrant.number(id, prefix: "tit-") else {
                return failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            }
            if !numbers.contains(n) { numbers.append(n) }
        }
        guard numbers.count >= 2 else { return invalid(context, k, "title", Message("at_least_two_titles")) }
        let catalog = services.catalog
        let choice = e.decision, title = numbers
        inPool(context, k, { try catalog.duplicatesDecide(title, consolidate: choice == .consolidate) }) { r in
            switch r {
            case let .notFound(n):
                self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(Catalog.titleId(n))]))
            case let .notCompatible(m):
                self.failure(context, k, .conflict, "not_compatible", m)
            case .separated:
                self.services.logger.info("Duplicates \(e.title.joined(separator: ", ")): separated by \(token.name)")
                self.services.audit.writeFile("duplicates", from: token.id, target: e.title.joined(separator: ","), "separated")
                self.json(context, k, .ok, JSON.encode(DuplicatesResult(decision: .separated)))
            case let .consolidated(remains, method):
                self.services.logger.info("Duplicates \(e.title.joined(separator: ", ")): consolidated by \(token.name)")
                self.services.audit.writeFile("duplicates", from: token.id, target: e.title.joined(separator: ","), "consolidated")
                self.json(context, k, .ok, JSON.encode(DuplicatesResult(decision: .consolidate, remains: Catalog.titleId(remains),
                                                                               removed: method.map(Catalog.titleId))))
            }
        }
    }
}
