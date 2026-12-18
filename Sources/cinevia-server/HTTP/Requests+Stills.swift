import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Approval of stills (server session 73, task 68 item 2), all with `manage`.
extension RequestHandler {
    /// `GET /stills` (`?approval=all` also approved ones).
    func stillsList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let w = Query(k.uri).earliest("approval")
        guard w == nil || w == "unchecked" || w == "all" else {
            return invalid(context, k, "approval", Message("one_of", ["values": .text("unchecked, all")]))
        }
        let catalog = services.catalog, all = w == "all"
        inPool(context, k, { try catalog.stills(all: all) }) { l in
            self.json(context, k, .ok, JSON.encode(l))
        }
    }

    /// `GET /stills/{id}/image`: the still, also before approval.
    func stillImage(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog
        inPool(context, k, { try catalog.backdrop(n, alsoUnchecked: true) }) { b in
            guard let b else { return self.failure(context, k, .notFound, "not_found", Message("still_unknown", ["title_id": .text(id)])) }
            if self.notChanged(context, k, b.etag) { return }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: "image/jpeg")
            h.add(name: "etag", value: b.etag)
            h.add(name: "cache-control", value: "private, no-cache")
            self.respond(context, k, .ok, h, body: k.method == .HEAD ? [] : b.image)
        }
    }

    /// `POST /stills/{id}/approve`
    func stillApprove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ from: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, now = Posix.now
        inPool(context, k, { try catalog.stillApprove(n, now: now) }) { r in
            guard let (s, changed) = r else {
                return self.failure(context, k, .notFound, "not_found", Message("still_unknown", ["title_id": .text(id)]))
            }
            if changed {
                self.services.logger.notice("Still \(id) approved")
                self.services.audit.writeFile("still_approved", from: from.id, "\(id) (\(s.title))")
            }
            self.json(context, k, .ok, JSON.encode(s))
        }
    }

    /// `POST /stills/{id}/discard`: deletes the image, remembers the position, creates a new job.
    func stillDiscard(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ from: AccessGrant.Token) {
        guard let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, now = Posix.now
        let p = context.eventLoop.makePromise(of: StillDiscarded?.self)
        p.completeWithTask { try await catalog.stillDiscard(n, now: now) }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case .success(nil):
                self.failure(context, k, .notFound, "not_found", Message("still_unknown", ["title_id": .text(id)]))
            case let .success(r?):
                let next = r.job.map { "new job \($0.id)" } ?? "no new job: \(r.reason ?? "?")"
                self.services.logger.notice("Still \(id) discarded, \(next)")
                self.services.audit.writeFile("still_discarded", from: from.id, "\(id): \(next)")
                self.json(context, k, .ok, JSON.encode(r))
            case let .failure(f):
                self.services.logger.error("Discard still \(id): \(f)")
                self.failure(context, k, .internalServerError, "internal", Message("internal"))
            }
        }
    }
}
