import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

@Suite("Series: GET /series and /series/{id}/episodes", .timeLimit(.minutes(3)))
struct SeriesTests {
    @Test func identifier() {
        #expect(Catalog.seriesId(SeriesReference(tmdbId: 1408, wikidataId: "Q23558", title: "Dr. House", season: 1, episode: 1)) == "ser-1408")
        #expect(Catalog.seriesId(SeriesReference(wikidataId: "Q23558", title: "Dr. House", season: 1, episode: 1)) == "ser-Q23558")
        #expect(Catalog.seriesId(SeriesReference(title: "Ein Colt für alle Fälle", season: 1, episode: 1)) == "ser-n-ein-colt-fuer-alle-faelle")   // language-check: german-data (umlaut folding)
        #expect(Catalog.seriesId(SeriesReference(title: "24", season: 1, episode: 1)) == "ser-n-24")
        // written along in the JSON as `id`, ignored when reading
        let json = String(decoding: try! JSONEncoder().encode(SeriesReference(tmdbId: 1408, title: "Dr. House", season: 1, episode: 1)), as: UTF8.self)
        #expect(json.contains("\"id\":\"ser-1408\""))
        let read = try! JSONDecoder().decode(SeriesReference.self, from: Data(#"{"id":"ser-1","title":"Misfits","season":1,"episode":2}"#.utf8))
        #expect(read.id == "ser-n-misfits" && read == SeriesReference(title: "Misfits", season: 1, episode: 2))
        #expect(Catalog.namePart(" ... ") == "untitled")
    }

    /// Four episodes, two seasons, one series without TMDB; progress determines the next episode.
    @Test func fromTheCatalog() async throws {
        try await withTempDirectory { v in
            let q = v + "/series"
            for n in ["a", "b", "c", "d", "m", "movie"] { try writeFile(q + "/\(n).mkv", [1]) }
            let k = try Catalog(path: v + "/k.sqlite")
            try await k.ingest(Catalog.sources(off: [q]))
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            func number(_ name: String) throws -> Int64 {
                let t = try #require(all.first { $0.title == name })
                return try #require(AccessGrant.number(t.id, prefix: "tit-"))
            }
            let episodes: [(String, Int, Int)] = [("a", 2, 1), ("b", 1, 2), ("c", 1, 1), ("d", 2, 2)]
            for (name, season, episode) in episodes {
                let reference = SeriesReference(tmdbId: 1408, title: "Dr. House", season: season, episode: episode)
                guard case .changed = try k.identityChange(try number(name), IdentityChange(kind: .episode, series: .set(reference)),
                                                                ifEqual: nil, from: "test", now: 1) else { Issue.record("\(name)"); return }
            }
            _ = try k.identityChange(try number("m"), IdentityChange(kind: .episode, series: .set(SeriesReference(title: "Misfits", season: 1, episode: 1))),
                                        ifEqual: nil, from: "test", now: 1)
            var l = try k.series(limit: 10, fromPoint: 0, reachable: [:])
            #expect(l.total == 2 && l.items.map(\.id) == ["ser-1408", "ser-n-misfits"])
            // GET /titles?series= with the id from /series (session 4, item 6)
            func number(_ identifier: String) throws -> Int? {
                try k.titleSearch(search: nil, status: [], kind: nil, series: nil, seriesId: identifier, limit: 10, fromPoint: 0, reachable: [:]).total
            }
            #expect(try number("ser-1408") == 4 && number("ser-n-misfits") == 1 && number("ser-999") == 0)
            var h = l.items[0]
            #expect(h.title == "Dr. House" && h.tmdbId == 1408 && h.episodes == 4 && h.watched == 0)
            #expect(h.seasons == [.init(number: 1, episodes: 2), .init(number: 2, episodes: 2)])
            #expect(h.firstEpisode.title == "c" && h.nextEpisode?.title == "c" && h.poster == nil && !h.available)
            let f = try #require(try k.seriesEpisodes("ser-1408", season: nil, limit: 10, fromPoint: 0, reachable: [:]))
            #expect(f.items.map(\.title) == ["c", "b", "a", "d"] && f.total == 4)
            let s2 = try #require(try k.seriesEpisodes("ser-1408", season: 2, limit: 1, fromPoint: 0, reachable: [:]))
            #expect(s2.items.map(\.title) == ["a"] && s2.next == "s1" && s2.total == 2)
            #expect(try k.seriesEpisodes("ser-1", season: nil, limit: 10, fromPoint: 0, reachable: [:]) == nil)

            // b watched: continue with a (the next after b); then a started: a; then d watched: end
            func snapshot(_ n: String, watched: Bool, _ t: Int64) throws {
                _ = try k.progressSet(title: try number(n), profile: try k.effectiveProfile(nil).number, ProgressMessage(position: 10, duration: 100, watched: watched, changedAt: TimeFormat.iso(t)),
                                            changed: t, variant: nil, device: nil)
            }
            try snapshot("b", watched: true, 100)
            h = try k.series(limit: 10, fromPoint: 0, reachable: [:]).items[0]
            #expect(h.nextEpisode?.title == "a" && h.watched == 1)
            try snapshot("a", watched: false, 200)
            #expect(try k.series(limit: 10, fromPoint: 0, reachable: [:]).items[0].nextEpisode?.title == "a")
            try snapshot("d", watched: true, 300)
            h = try k.series(limit: 10, fromPoint: 0, reachable: [:]).items[0]
            #expect(h.nextEpisode == nil && h.watched == 2)
            l = try k.series(limit: 1, fromPoint: 1, reachable: [:])
            #expect(l.items.map(\.title) == ["Misfits"] && l.next == nil)
        }
    }
}
