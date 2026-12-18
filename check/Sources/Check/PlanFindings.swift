import CineviaProtocol
import Foundation

extension Check {
    /// S67 (server session 34): `GET /sources/{id}/findings` lists exactly the orphaned sidecars from
    /// `GET /sources/{id}`, sorted by `path`, with consistent counts, and every suggestion matches candidate and
    /// titles. Candidates (at most five) exist as a reachable location of their variant. Read-only:
    /// afterwards the orphaned sidecars are the same.
    func s67() async throws {
        let t = try token()
        let l = try await client.request("GET", "/sources", token: t)
        if [404, 405].contains(l.status) { throw Skip(reason: "server does not know GET /sources (\(l.status))") }
        let sources = try decode(Listing<Source>.self, l, "GET /sources").items
        let ids = Set(sources.map(\.id))
        var hints: [String] = []
        var lookedUp = 0
        for q in sources where q.reachable {
            let before = try decode(Source.self, try await client.request("GET", "/sources/\(q.id)", token: t), "GET /sources/\(q.id)")
            let paths = (before.orphanedSidecars ?? []).map(\.path)
            let r = try await client.request("GET", "/sources/\(q.id)/findings", token: t)
            if [404, 405].contains(r.status) && hints.isEmpty { throw Skip(reason: "server does not know GET /sources/{id}/findings (\(r.status))") }
            if r.status == 403 { throw Skip(reason: "token without manage (findings 403)") }
            guard check(r.status == 200, "GET /sources/\(q.id)/findings: status \(r.status)") else { continue }
            json(r, "GET /sources/\(q.id)/findings")
            let b = try decode(SourceFindings.self, r, "GET /sources/\(q.id)/findings")
            let bp = b.findings.map(\.path)
            check(b.sourceId == q.id, "findings: source_id \(b.sourceId) instead of \(q.id)")
            check(bp == bp.sorted() && Set(bp).count == bp.count, "\(q.id): findings not sorted by path or duplicated")
            check(Set(bp) == Set(paths), "\(q.id): findings lists \(bp.count) paths, orphaned_sidecars \(paths.count)")
            check(b.discImageMissing + b.sidecarOrphaned == bp.count && b.discImageMissing == b.findings.filter { $0.reason == "disc_image_missing" }.count,
                   "\(q.id): disc_image_missing \(b.discImageMissing) + sidecar_orphaned \(b.sidecarOrphaned) does not match \(bp.count) findings")
            check(b.titlesInCatalog == Set(b.findings.flatMap { $0.title.filter(\.inCatalog).map(\.id) }).count, "\(q.id): titles_in_catalog is wrong")
            check(b.withCandidate == b.findings.filter { $0.candidate != nil }.count, "\(q.id): with_candidate is wrong")
            check(b.suggestions.values.reduce(0, +) == bp.count, "\(q.id): suggestions count \(b.suggestions.values.reduce(0, +)) instead of \(bp.count)")
            for x in b.findings {
                check(SourceFinding.reasonValues.contains(x.reason) && SourceFinding.suggestionValues.contains(x.suggestion), "\(x.path): reason \(x.reason), suggestion \(x.suggestion)")
                check((x.reason == "disc_image_missing") == x.title.contains(where: \.inCatalog), "\(x.path): reason \(x.reason) does not match in_catalog")
                check(x.suggestionCode == "finding_" + x.suggestion && !x.suggestionText.isEmpty, "\(x.path): suggestion_code \(x.suggestionCode ?? "-")")
                let attached = x.title.contains { !($0.attached ?? []).isEmpty }
                let expected: String
                if let k = x.candidate {
                    check(ids.contains(k.sourceId) && SourceFinding.Candidate.matchesValues.contains(k.matches) && x.candidates >= 1,
                           "\(x.path): candidate \(k.sourceId):\(k.path) matches \(k.matches), candidates \(x.candidates)")
                    expected = k.matches == "name_and_size" ? "move" : "recompute"
                } else {
                    check(x.candidates == 0, "\(x.path): without candidate, but candidates \(x.candidates)")
                    expected = attached ? "keep" : "sidecar_orphan"
                }
                check(x.suggestion == expected, "\(x.path): suggestion \(x.suggestion), expected \(expected)")
                // Candidate as a reachable location of its variant (look up at most five)
                if let k = x.candidate, let d = k.fileIds?.first, lookedUp < 5 {
                    lookedUp += 1
                    let dr = try await client.request("GET", "/files/\(d)", token: t)
                    guard check(dr.status == 200, "\(x.path): GET /files/\(d) of the candidate: \(dr.status)") else { continue }
                    let places = try decode(File.self, dr, "GET /files/\(d)").locations
                    check(places.contains { $0.sourceId == k.sourceId && $0.path == k.path && $0.reachable },
                           "\(x.path): candidate \(k.sourceId):\(k.path) is not a reachable location of \(d)")
                }
            }
            let after = try decode(Source.self, try await client.request("GET", "/sources/\(q.id)", token: t), "GET /sources/\(q.id)")
            check(after.orphanedSidecars?.map(\.path) ?? [] == paths, "\(q.id): findings changed orphaned_sidecars")
            let v = b.suggestions.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            hints.append("\(q.id) \(bp.count) findings (\(b.discImageMissing) disc_image_missing, \(b.sidecarOrphaned) sidecar_orphaned), \(b.titlesInCatalog) titles in catalog, \(b.withCandidate) with candidate\(v.isEmpty ? "" : ", " + v)")
        }
        problem(try await client.request("GET", "/sources/qu-nonexistent/findings", token: t), 404, "not_found", "GET /sources/qu-nonexistent/findings")
        k.hints.append("S67: " + (hints.isEmpty ? "no reachable source" : hints.joined(separator: "; ")))
    }
}
