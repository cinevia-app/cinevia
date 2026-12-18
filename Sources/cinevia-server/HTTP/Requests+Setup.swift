import CineviaProtocol
import NIOCore
import NIOHTTP1

/// Setup without the command line (server session 31): first management access, drives and sources,
/// waiting pairings with code. Description: openapi.yaml (`/setup`, `/sources`, `/pairing`),
/// docs/operations.md (section on getting set up on the Pi in ten minutes).
extension RequestHandler {
    /// `setup` for `/server` and `/health`; `nil` on a database error (field missing).
    func setupStatus() -> Setup? {
        (try? services.access.setUp(now: Posix.now)).map { $0 ? .done : .open }
    }

    /// Request from the local network? With `Forwarded` or `X-Forwarded-For` (a proxy in front), the address
    /// in it counts, not that of the proxy; otherwise every request behind a proxy on the Pi would be local.
    static func fromLocalNetwork(_ address: String, _ k: HTTPRequestHead) -> Bool {
        guard LocalNetwork.contains(address) else { return false }
        var forwarded: [String] = k.headers["x-forwarded-for"].flatMap { $0.split(separator: ",").map { $0.withoutBorder(" ") } }
        for f in k.headers["forwarded"] {
            for part in f.split(whereSeparator: { $0 == ";" || $0 == "," }) {
                let kv = part.withoutBorder(" ")
                guard kv.lowercased().hasPrefix("for=") else { continue }
                var a = String(kv.dropFirst(4)).withoutBorder("\"")
                if a.hasPrefix("["), let e = a.firstIndex(of: "]") { a = String(a[a.index(after: a.startIndex)..<e]) }
                forwarded.append(a)
            }
        }
        return forwarded.allSatisfy(LocalNetwork.contains)
    }

    /// `POST /setup`: first token with `manage`, as long as there is none, only from the local network.
    func setUp(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8]) {
        let source = Self.source(context)
        if locked(context, k, source) { return }
        guard Self.fromLocalNetwork(source, k) else {
            services.audit.writeFile("setup_rejected", from: "address:" + source, "not from the local network")
            return failure(context, k, .forbidden, "only_local_network", Message("only_local_network", ["address": .text(source)]))
        }
        guard let a = readInto(SetupRequest.self, context, k, content) else { return }
        if services.attemptLimit.request(source, now: Posix.now) { return lock(context, k, source, "too many setup attempts") }
        let name = a.name.withoutBorder(" ")
        guard !name.isEmpty, name.count <= 64 else { return invalid(context, k, "name", Message("length", ["from": .whole(1), "to": .whole(64)])) }
        let access = services.access
        inPool(context, k, { try access.setUp(name: name, now: Posix.now) }) { new in
            guard let (t, secret) = new else {
                return self.failure(context, k, .conflict, "already_set_up", Message("already_set_up"))
            }
            let permissions = t.permissions.map(\.rawValue).joined(separator: ",")
            self.services.logger.notice("Setup: first management access \(t.id) \"\(t.name)\" from \(source) with \(permissions)")
            self.services.audit.writeFile("setup", from: "address:" + source, target: t.id, "\"\(t.name)\" with \(permissions)")
            let e = SetupResult(token: secret, tokenId: t.id, name: t.name, permissions: t.permissions,
                                        fingerprint: self.services.fingerprint, keyFingerprint: self.services.keyFingerprint)
            self.json(context, k, .created, JSON.encode(e))
        }
    }

    /// `GET /setup/drives` (permission `manage`): reads directories, hence in the pool.
    func drivesSuggest(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let searchPlaces = services.setupSearchPlaces
        let management = services.sourceManagement, catalog = services.catalog
        inPool(context, k, { () -> Drives in
            let paths = management?.paths ?? catalog.sourcesPaths()
            let isSource: (String) -> Bool = { p in paths.contains { SourceManagement.liesIn(p, $0) } }
            return Drives(items: DriveSearch.drives(searchPlaces: searchPlaces, isSource: isSource))
        }) { l in self.json(context, k, .ok, JSON.encode(l)) }
    }

    /// `GET /pairing` (permission `manage`): waiting pairings with code, newest first.
    func pairingWaiting(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let v = services.pairings.waiting(now: Posix.now).map { v in
            PairingWaiting(id: v.id, validUntil: TimeFormat.iso(v.validUntil), deviceName: v.deviceName,
                           deviceKind: DeviceKind(rawValue: v.deviceKind), platform: v.platform, code: v.code,
                           fingerprint: services.fingerprint, keyFingerprint: services.keyFingerprint,
                           identifier: v.identifier, approved: v.approved ? true : nil)
        }
        json(context, k, .ok, JSON.encode(Listing(v)))
    }

    /// `POST /pairing/{id}/approve` (permission `manage`, also `cinevia-server pairing confirm`): the device fetches
    /// the code with `GET /pairing/{id}` and confirms itself (server session 86). Response like an item of
    /// `GET /pairing`.
    func pairingApprove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        switch services.pairings.approve(id, now: Posix.now) {
        case .unknown:
            failure(context, k, .notFound, "not_found", Message("pairing_unknown", ["pairing_id": .text(id)]))
        case let .finished(status):
            let code = switch status {
            case .paired: "pairing_completed"
            case .discarded: "pairing_discarded"
            default: "pairing_timed_out"
            }
            failure(context, k, .gone, "pairing_expired", Message(code, ["pairing_id": .text(id)]))
        case let .approved(v):
            services.logger.notice("Pairing \(v.id): device \"\(v.deviceName)\" (identifier \(v.identifier)) approved by \(t.name) (\(t.id))")
            services.audit.writeFile("pairing_approved", from: t.id, target: v.id, "\"\(v.deviceName)\", identifier \(v.identifier)")
            let w = PairingWaiting(id: v.id, validUntil: TimeFormat.iso(v.validUntil), deviceName: v.deviceName,
                                   deviceKind: DeviceKind(rawValue: v.deviceKind), platform: v.platform, code: v.code,
                                   fingerprint: services.fingerprint, keyFingerprint: services.keyFingerprint,
                                   identifier: v.identifier, approved: true)
            json(context, k, .ok, JSON.encode(w))
        }
    }

    /// `POST /sources` (permission `manage`): add a folder, without restart.
    func sourceCreate(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ content: [UInt8], _ t: AccessGrant.Token) {
        guard let management = services.sourceManagement else {
            return failure(context, k, .notFound, "not_found", Message("path_unknown", ["path": .text("/sources")]))
        }
        guard let a = readInto(SourceCreation.self, context, k, content) else { return }
        let catalog = services.catalog
        inPool(context, k, { () -> Result<CineviaProtocol.Source, SourceManagement.Problem> in
            do {
                let q = try management.add(a.path)
                var info = try catalog.sourcesInfo(withRoot: true).first { $0.id == q.id }
                    ?? CineviaProtocol.Source(id: q.id, name: q.name, kind: .local, root: q.path, reachable: true)
                info.removable = true
                return .success(info)
            } catch let f as SourceManagement.Problem { return .failure(f) }
        }) { e in
            switch e {
            case let .success(q):
                self.services.logger.notice("Source \(q.id) added: \(q.root ?? "") (\(t.name), \(t.id)); ingesting")
                self.services.audit.writeFile("source_created", from: t.id, target: q.id, q.root ?? "")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Product.apiVersion)/sources/\(q.id)")
                self.json(context, k, .created, JSON.encode(q), header: h)
            case let .failure(f): self.sourcesError(context, k, f)
            }
        }
    }

    /// `DELETE /sources/{id}` (permission `manage`): only those added with `POST /sources`.
    func sourceRemove(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: AccessGrant.Token) {
        guard let management = services.sourceManagement else {
            if services.catalog.source(id) != nil { return failure(context, k, .conflict, "source_fixed", Message("source_fixed", ["source_id": .text(id)])) }
            return failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(id)]))
        }
        inPool(context, k, { () -> Result<Catalog.Source, SourceManagement.Problem> in
            do { return .success(try management.removeItem(id: id)) } catch let f as SourceManagement.Problem { return .failure(f) }
        }) { e in
            switch e {
            case let .success(q):
                self.services.logger.notice("Source \(q.id) removed: \(q.path) (\(t.name), \(t.id)); ingesting")
                self.services.audit.writeFile("source_removed", from: t.id, target: q.id, q.path)
                self.respond(context, k, .noContent, HTTPHeaders(), body: [])
            case let .failure(f): self.sourcesError(context, k, f)
            }
        }
    }

    private func sourcesError(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ f: SourceManagement.Problem) {
        switch f {
        case let .field(m): invalid(context, k, "path", m)
        case let .overlap(path, source):
            failure(context, k, .conflict, "source_overlap", Message("source_overlap", ["path": .text(path), "source_id": .text(source)]))
        case let .fixed(id): failure(context, k, .conflict, "source_fixed", Message("source_fixed", ["source_id": .text(id)]))
        case let .unknown(id): failure(context, k, .notFound, "not_found", Message("source_unknown", ["source_id": .text(id)]))
        }
    }
}
