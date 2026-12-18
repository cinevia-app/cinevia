import CineviaProtocol
import NIOCore
import NIOHTTP1

/// `/lists/{list}` and `/lists/{list}/{title_id}`: lists per account (device, otherwise token).
extension RequestHandler {
    /// Active profile of the token (device, otherwise token, otherwise default profile). Call in the pool.
    static func profile(_ t: AccessGrant.Token, _ d: Services) throws -> ProfileLine {
        try d.catalog.effectiveProfile(try d.access.profileNumber(t))
    }

    func profile(_ t: AccessGrant.Token) throws -> ProfileLine { try Self.profile(t, services) }

    /// Known list, otherwise 404 (the response has then been sent).
    private func knownList(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String) -> Bool {
        guard Lists.known.contains(name) else {
            failure(context, k, .notFound, "not_found", Message("list_unknown", ["list": .text(name)]))
            return false
        }
        return true
    }

    func listRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ t: AccessGrant.Token) {
        guard knownList(context, k, name) else { return }
        let q = Query(k.uri)
        guard let (limit, fromPoint) = page(context, k, q), let language = textLanguage(context, k, q) else { return }
        let catalog = services.catalog, d = services
        catalogInPool(context, k, {
            let p = try Self.profile(t, d)
            return try catalog.listItems(name, account: p.account, without: try catalog.lockedTitle(p), limit: limit, fromPoint: fromPoint, reachable: catalog.reachability(), language: language) }) { e, total in
            self.json(context, k, .ok, JSON.encode(Listing(e, next: fromPoint + limit < total ? "s\(fromPoint + limit)" : nil)))
        }
    }

    func listItemRead(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: AccessGrant.Token) {
        guard knownList(context, k, name), let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services
        inPool(context, k, { let account = try Self.profile(t, d).account; return try catalog.listItem(name, account: account, title: n) }) { e in
            guard let e else { return self.failure(context, k, .notFound, "not_found", Message("not_on_list", ["title_id": .text(id), "list": .text(name)])) }
            self.json(context, k, .ok, JSON.encode(e))
        }
    }

    /// `PUT`: add, without body; 201 the first time, otherwise 200 with the old timestamp.
    func listAdd(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: AccessGrant.Token) {
        guard knownList(context, k, name), let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services, now = Posix.now
        inPool(context, k, { let account = try Self.profile(t, d).account; return try catalog.listAdd(name, account: account, title: n, now: now) }) { e in
            switch e {
            case .titleMissing: self.failure(context, k, .notFound, "not_found", Message("title_unknown", ["title_id": .text(id)]))
            case let .saved(x, new): self.json(context, k, new ? .created : .ok, JSON.encode(x))
            }
        }
    }

    /// `DELETE`: 204, even if the title was not on the list (like `DELETE /progress/{id}`).
    func listRemove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: AccessGrant.Token) {
        guard knownList(context, k, name), let n = titleNumber(context, k, id) else { return }
        let catalog = services.catalog, d = services
        inPool(context, k, { let account = try Self.profile(t, d).account; return try catalog.listRemove(name, account: account, title: n) }) { _ in
            self.respond(context, k, .noContent, HTTPHeaders(), body: [])
        }
    }
}
