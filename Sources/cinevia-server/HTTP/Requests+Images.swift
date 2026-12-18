import CineviaProtocol
import NIOCore
import NIOHTTP1

extension RequestHandler {
    /// `GET /titles/{id}/images/poster` and `.../backdrop`: image from the lookup (Commons or
    /// TMDB), fetched on first request and stored in `images/`. If the lookup has no poster or its
    /// source delivers none, the converter's thumbnail (job `thumbnail`, server session 22), otherwise the image
    /// of the match candidate (server session 60, `Title.Images.posterOrigin` `candidate`).
    /// `backdrop` without an image from the lookup: the converter's still (server session 73). `logo`: the logo from
    /// TMDB (only with a key, server session 73). There are no other image kinds (404).
    func image(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ kind: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, store = services.store
        let preview: @Sendable () async throws -> (String, String, [UInt8])? = {
            if let v = try catalog.thumbnail(n) { return ("image/jpeg", v.etag, v.image) }
            guard let store, let url = try catalog.candidatePosterAddress(n) else { return nil }
            return try await Self.fromStore(store, url)
        }
        // Still from our own variant (server session 73, job `backdrop_image`)
        let still: @Sendable () async throws -> (String, String, [UInt8])? = {
            try catalog.backdrop(n).map { ("image/jpeg", $0.etag, $0.image) }
        }
        let fallback = kind == "poster" ? preview : kind == "backdrop" ? still : nil
        let lookup = services.lookup
        // Logo not checked yet: look it up at TMDB now (server session 73)
        let check: @Sendable () async throws -> Void = {
            if let lookup, let s = try catalog.db.withLock({ try catalog.logoKey(n) }) {
                try await catalog.logoCheck(lookup, kind: s.kind, id: s.id, now: Posix.now)
            }
        }
        imageDeliver(context, k, id, kind, fallback: fallback, before: kind == "logo" ? check : nil) {
            switch kind {
            case "backdrop": try catalog.backgroundAddress(n)
            case "logo": try catalog.logoAddress(n)
            default: try catalog.posterAddress(n)
            }
        }
    }

    /// `GET /titles/{id}/candidates/{candidate}/image`: poster of a review-list candidate, fetched and stored like
    /// the title images (server session 54). This way clients never query Wikidata, Commons or TMDB themselves.
    func candidateImage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ candidate: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog
        let p = context.eventLoop.makePromise(of: Catalog.CandidateImage.self)
        p.completeWithTask { try catalog.candidateImage(n, candidate) }
        p.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case .success(.unknown):
                self.failure(context, k, .notFound, "not_found", Message("candidate_unknown", ["title_id": .text(id), "candidate": .text(candidate)]))
            case let .success(choice):
                self.imageDeliver(context, k, id, "poster") { if case let .address(a) = choice { a } else { nil } }
            case let .failure(f):
                self.services.logger.error("Candidate image \(id) \(candidate): \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }

    /// `GET /series/{id}/images/poster` and `.../backdrop`: images of the series (lookup of the series itself).
    func seriesImage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ kind: String) {
        let catalog = services.catalog, lookup = services.lookup
        let check: @Sendable () async throws -> Void = {
            if let lookup, id.hasPrefix("ser-"), let t = Int(id.dropFirst(4)) {
                try await catalog.logoCheck(lookup, kind: "tv", id: t, now: Posix.now)
            }
        }
        imageDeliver(context, k, id, kind, before: kind == "logo" ? check : nil) {
            switch kind {
            case "backdrop": try catalog.seriesBackgroundAddress(id)
            case "logo": try catalog.seriesLogoAddress(id)
            default: try catalog.seriesPosterAddress(id)
            }
        }
    }

    /// Image for a URL from the cache (fetched the first time): type, ETag (file name), bytes.
    static func fromStore(_ store: Store, _ url: String) async throws -> (String, String, [UInt8])? {
        guard let (path, type) = try await store.image(url), let b = Posix.readFile(path, atMost: 20 << 20) else { return nil }
        return (type, "\"" + (path.split(separator: "/").last.map(String.init) ?? "image") + "\"", b)
    }

    private func imageDeliver(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ kind: String,
                                fallback: (@Sendable () async throws -> (String, String, [UInt8])?)? = nil,
                                before: (@Sendable () async throws -> Void)? = nil,
                                _ address: @escaping @Sendable () throws -> String?) {
        let store = services.store
        guard ["poster", "backdrop", "logo"].contains(kind), store != nil || fallback != nil else {
            return failure(context, k, .notFound, "not_found", Message("no_image", ["kind": .text(kind), "title_id": .text(id)]))
        }
        let p = context.eventLoop.makePromise(of: (String, String, [UInt8])?.self)
        p.completeWithTask {
            try await before?()
            if let store, let url = try address() {
                do {
                    if let r = try await Self.fromStore(store, url) { return r }
                } catch {
                    // Source unreachable: use the thumbnail (or candidate image) if there is one, otherwise 503
                    if let r = try? await fallback?() { return r }
                    throw error
                }
            }
            return try await fallback?()
        }
        p.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case let .success((type, etag, body)?):
                if self.notChanged(context, k, etag) { return }
                var h = HTTPHeaders()
                h.add(name: "content-type", value: type)
                h.add(name: "etag", value: etag)
                h.add(name: "cache-control", value: "private, max-age=86400")
                self.respond(context, k, .ok, h, body: k.method == .HEAD ? [] : body)
            case .success(nil):
                self.failure(context, k, .notFound, "not_found", kind == "poster" ? Message("no_poster", ["title_id": .text(id)])
                            : Message("no_image", ["kind": .text(kind), "title_id": .text(id)]))
            case let .failure(f):
                self.services.logger.warning("Image \(kind) \(id): \(f)")
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: "300")
                self.failure(context, k, .serviceUnavailable, "source_unreachable", Message("poster_not_fetchable", ["reason": .text("\(f)")]), header: h)
            }
        }
    }
}
