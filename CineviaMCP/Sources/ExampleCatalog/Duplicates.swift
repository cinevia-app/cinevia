import CineviaProtocol
import Foundation

// Identical movies for the check list (`duplicates`) and `POST /review/duplicates`, like the real server
// (protocol/openapi.yaml). The groups come from the demo catalog; the example catalog itself has none.
extension Catalog {
    /// Groups whose titles all still exist; with `title` only groups that contain one of them.
    func duplicates(title filter: [String] = []) -> [Duplicates] {
        sameGroups.compactMap { g in
            let t = g.title.compactMap { existing[$0] }
            guard t.count == g.title.count, t.count > 1 else { return nil }
            if !filter.isEmpty, !g.title.contains(where: filter.contains) { return nil }
            // Reason with code as on the server (server session 48); the demo data name only the TMDB ID
            guard let id = g.tmdb_id else { return Duplicates(title: t.map { short($0) }, tmdbId: nil, reason: g.reason) }
            let m = Message("same_id_other_name", ["ids": .list([.text("TMDB-ID \(id)")])])
            return Duplicates(title: t.map { short($0) }, tmdbId: id, reason: m.text, reasonCode: m.code, reasonValues: m.valuesOrNil)
        }
    }

    /// `consolidate`: the first title stays and gets the variants and progress of the others;
    /// `separated`: the group is dropped. Both only for titles of a known group.
    func decideSame(_ e: DuplicatesDecision) throws -> DuplicatesResult {
        guard e.decision.isKnown else {
            throw invalid("decision", Message("not_one_of", ["values": .list([.text("consolidate"), .text("separated")]), "value": .text(e.decision.rawValue)]))
        }
        guard e.title.count > 1 else { throw invalid("title", Message("at_least_two_titles")) }
        for id in e.title where existing[id] == nil { throw failure(404, .notFound, Message("title_unknown", ["title_id": .text(id)])) }
        for id in e.title where existing[id]?.kind != .movie {
            throw failure(409, .notCompatible, Message("no_movie_without_series", ["title_id": .text(id)]))
        }
        guard let n = sameGroups.firstIndex(where: { Set($0.title) == Set(e.title) }) else {
            throw failure(409, .notCompatible, "\(e.title.joined(separator: ", ")) are not listed as identical movies in the check list.")
        }
        let group = sameGroups.remove(at: n)
        switch e.decision {
        case .consolidate:
            let remains = group.title[0]
            let method = Array(group.title.dropFirst())
            for id in method {
                guard let t = existing[id] else { continue }
                existing[remains]?.variants += t.variants
                for d in t.variants { files[d]?.titleId = remains }
                if progressUpdates[remains] == nil, let f = progressUpdates[id] { progressUpdates[remains] = f; progressUpdates[remains]?.titleId = remains }
                progressUpdates[id] = nil
                existing[id] = nil
                order.removeAll { $0 == id }
            }
            return DuplicatesResult(decision: .consolidate, remains: remains, removed: method)
        default:
            return DuplicatesResult(decision: e.decision, remains: nil, removed: nil)
        }
    }
}
