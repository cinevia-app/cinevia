import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

/// `GET /sources`, `GET /sources/{id}` and the continuation `after` instead of `next` (server session 16).
@Suite("Sources and continuation", .serialized, .timeLimit(.minutes(3)))
struct SourcesTests {
    @Test func sourcesWithAndWithoutRoot() async throws {
        try await H.withServer { u in
            let a = try await H.curl(u, "/api/v2/sources")
            #expect(a.status == 200)
            let all = try WireProtocol.decoder.decode(Listing<Source>.self, from: Data(a.body)).items
            let q = try #require(all.first)
            #expect(all.count == 1 && q.id.hasPrefix("qu-") && q.reachable && q.root?.hasSuffix("/source") == true && (q.files ?? 0) >= 3)
            // the same ID as in Location.source_id
            let file = try await H.curl(u, "/api/v2/files/\(u.ids["klein.mkv"]!)") // language-check: german-data
            #expect(String(decoding: file.body, as: UTF8.self).contains("\"source_id\":\"\(q.id)\""))
            let one = try await H.curl(u, "/api/v2/sources/\(q.id)")
            let read = try WireProtocol.decoder.decode(Source.self, from: Data(one.body))
            #expect(one.status == 200 && read.id == q.id)
            let missing = try await H.curl(u, "/api/v2/sources/qu-doesnotexist")
            #expect(missing.status == 404 && String(decoding: missing.body, as: UTF8.self).contains("source_unknown"))
            // read only: without the server's folders
            let (_, readFile) = try u.services.access.create(name: "read only", permissions: [.read], now: Posix.now)
            let b = try await H.curl(u, "/api/v2/sources", ["-H", "Authorization: Bearer \(readFile)"], register: false)
            let without = try WireProtocol.decoder.decode(Listing<Source>.self, from: Data(b.body)).items
            #expect(b.status == 200 && without.first?.root == nil && without.first?.reachable == true)
            let (_, play) = try u.services.access.create(name: "play only", permissions: [.play], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/sources", ["-H", "Authorization: Bearer \(play)"], register: false).status == 403)
            #expect(try await H.curl(u, "/api/v2/sources", register: false).status == 401)
        }
    }

    @Test func nextInsteadOfAfter() async throws {
        try await H.withServer { u in
            let first = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?limit=1").body))
            let next = try #require(first.next)
            let wrong = try await H.curl(u, "/api/v2/titles?limit=1&next=\(next)")
            let text = String(decoding: wrong.body, as: UTF8.self)
            #expect(wrong.status == 400 && text.contains("cursor_param_is_after") && text.contains("\"field\":\"next\""), "\(text)")
            let second = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?limit=1&after=\(next)").body))
            #expect(second.items.first?.id != first.items.first?.id)
            // both: after applies
            #expect(try await H.curl(u, "/api/v2/titles?limit=1&after=\(next)&next=x").status == 200)
            #expect(try await H.curl(u, "/api/v2/series?next=s1").status == 400)
            #expect(try await H.curl(u, "/api/v2/titles?conversion=soon").status == 400)
            // without a DVD: no title, no field
            let none = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?conversion=possible").body))
            #expect(none.items.isEmpty && first.items.allSatisfy { $0.conversion == nil })
        }
    }

    @Test func conversionStatus() {
        var m = VariantFeature()
        m.take(kind: "mkv", role: "original", videoCodec: "mpeg2", label: nil)
        #expect(!m.dvd)
        m.take(kind: "iso", role: "original", videoCodec: "mpeg2", label: nil)
        #expect(m.dvd && !m.converted)
        m.take(kind: "mkv", role: "conversion", videoCodec: "hevc", label: "60 fps")
        #expect(!m.converted)
        m.take(kind: "mkv", role: "conversion", videoCodec: "h264", label: "converted")
        #expect(m.converted)
        var z = TitleLine(id: 1, kind: .movie, identity: Identity(title: "x", status: .open), sort: "x", target: TitleSearch.SearchForm(title: "x"), sources: [])
        #expect(Catalog.conversion(z, job: nil) == nil)
        z.dvd = true
        #expect(Catalog.conversion(z, job: nil) == .possible && Catalog.conversion(z, job: .waiting) == .waiting && Catalog.conversion(z, job: .running) == .running)
        z.converted = true
        #expect(Catalog.conversion(z, job: .running) == .done)
    }
}
