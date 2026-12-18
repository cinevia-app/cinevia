import CineviaProtocol
import Foundation

extension Check {
    /// S58: orphaned sidecars (server session 20). `GET /sources/{id}` names `orphaned_sidecars`; titles from it
    /// that are still in the catalog have a location with that path that is not reachable.
    /// `POST /sources/{id}/cleanup?probe=1` splits exactly these sidecars into `moved` and `remains`
    /// and changes nothing. Without cleaning up; read-only on the Pi.
    func s58() async throws {
        let t = try token()
        let l = try await client.request("GET", "/sources", token: t)
        if [404, 405].contains(l.status) { throw Skip(reason: "server does not know GET /sources (\(l.status))") }
        let sources = try decode(Listing<Source>.self, l, "GET /sources").items
        check(sources.allSatisfy { $0.orphanedSidecars == nil }, "GET /sources: orphaned_sidecars belongs only to GET /sources/{id}")
        var hints: [String] = []
        for q in sources where q.reachable {
            let e = try await client.request("GET", "/sources/\(q.id)", token: t)
            guard check(e.status == 200, "GET /sources/\(q.id): status \(e.status)") else { continue }
            json(e, "GET /sources/\(q.id)")
            guard let orphaned = try decode(Source.self, e, "GET /sources/\(q.id)").orphanedSidecars else {
                throw Skip(reason: "server names no orphaned_sidecars")
            }
            let paths = orphaned.map(\.path)
            check(Set(paths).count == paths.count, "\(q.id): orphaned_sidecars with a duplicate path")
            let inCatalog = orphaned.flatMap { v in v.title.filter(\.inCatalog).map { (v.path, $0) } }
            // Look up at most five titles (on the Pi there are dozens)
            for (path, x) in inCatalog.prefix(5) {
                let ti = try await client.request("GET", "/titles/\(x.id)", token: t)
                guard check(ti.status == 200, "\(q.id): title \(x.id) from orphaned_sidecars in the catalog, GET /titles: \(ti.status)") else { continue }
                let title = try decode(Title.self, ti, "GET /titles/\(x.id)")
                let places = title.variants.flatMap(\.locations).filter { $0.sourceId == q.id && $0.path == path }
                check(!places.isEmpty && places.allSatisfy { !$0.reachable }, "\(x.id): location \(path) missing or reachable")
            }
            let p = try await client.request("POST", "/sources/\(q.id)/cleanup?probe=1", token: t)
            if [404, 405].contains(p.status) {
                throw Skip(reason: "server does not know POST /sources/{id}/cleanup (\(p.status))")
            }
            if p.status == 403 { throw Skip(reason: "token without maintain (cleanup 403)") }
            guard check(p.status == 200, "POST /sources/\(q.id)/cleanup?probe=1: status \(p.status)") else { continue }
            let a = try decode(Cleanup.self, p, "POST /sources/\(q.id)/cleanup?probe=1")
            check(a.probe && a.sourceId == q.id, "cleanup?probe=1: probe \(a.probe), source_id \(a.sourceId)")
            let split = a.moved + a.remains.map(\.path)
            check(Set(split) == Set(paths) && split.count == paths.count,
                   "\(q.id): cleanup splits \(split.count) sidecars, \(paths.count) are orphaned")
            let ids = Set(inCatalog.map(\.1.id))
            check(Set(a.titleRemoved).isSubset(of: ids), "\(q.id): title_removed not from orphaned_sidecars")
            check(a.remains.allSatisfy { $0.reasonCode == "cleanup_attached" && !$0.titleIds.isEmpty }, "\(q.id): remains without reason or title")
            let after = try decode(Source.self, try await client.request("GET", "/sources/\(q.id)", token: t), "GET /sources/\(q.id)")
            check(after.orphanedSidecars?.map(\.path) == paths, "\(q.id): the preview changed orphaned_sidecars")
            let title = orphaned.reduce(0) { $0 + $1.title.count }
            hints.append("\(q.id) \(paths.count) orphaned sidecars (\(title) titles, \(ids.count) in the catalog), preview: \(a.moved.count) to \(a.target), \(a.titleRemoved.count) titles, \(a.remains.count) remain")
        }
        problem(try await client.request("POST", "/sources/qu-does-not-exist/cleanup?probe=1", token: t), 404, "not_found", "POST /sources/qu-does-not-exist/cleanup")
        if let q = sources.first {
            problem(try await client.request("POST", "/sources/\(q.id)/cleanup?probe=maybe", token: t), 400, "invalid_request", "cleanup?probe=maybe")
        }
        k.hints.append("S58: " + (hints.isEmpty ? "no reachable source" : hints.joined(separator: "; ")))
    }
}
