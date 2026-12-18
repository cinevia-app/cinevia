import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// `GET /sources/{id}/findings` (server session 34, brief 28 item 3): one finding per orphaned sidecar with
/// reason, candidate and suggestion; read-only.
@Suite("Findings of a source", .serialized, .timeLimit(.minutes(3)))
struct FindingsTests {
    typealias H = HTTPTests

    @Test func suggestionsPerCase() async throws {
        try await withTempDirectory { v in
            let m = v + "/library", a = v + "/archive"
            let mib = 1 << 20
            try writeFile(m + "/Alpha (2001).iso", [1, 2, 3])
            try writeFile(a + "/alpha/Alpha (2001).iso", [9, 9, 9])          // copy: same name, same size
            try writeFile(m + "/Beta (2002).iso", [4, 5, 6, 7])
            try writeFile(a + "/Beta (2002).iso", [4, 5])                      // same name, different size
            try writeFile(m + "/Gamma (2003).iso", [8, 8])                     // gone, on the watchlist
            try writeFile(m + "/Delta (2004).iso", [7])                        // gone, nothing
            try writeFile(m + "/Epsilon (2005).iso", [UInt8](repeating: 1, count: 2 * mib))
            try writeFile(a + "/renamed.iso", [UInt8](repeating: 2, count: 2 * mib))   // same size only
            let k = try Catalog(path: v + "/catalog.sqlite")
            let sources = Catalog.sources(off: [m, a])
            try await k.ingest(sources)
            for name in ["alpha", "beta", "gamma", "delta", "epsilon"] {
                let t = try ExportTests.number(k, name)
                #expect(k.sidecarsWrite(title: t) >= 1, "\(name)")
            }
            let gamma = try ExportTests.number(k, "gamma")
            try k.db.run("INSERT INTO list_item (list, account, title, added) VALUES ('watchlist', 'tok-1', \(gamma), 1)")
            // Sidecar without a title in the catalog (file vanished before the catalog recorded it)
            try FileManager.default.copyItem(atPath: m + "/Delta (2004).iso" + WireProtocol.sidecarSuffix,
                                             toPath: m + "/Zeta (2006).iso" + WireProtocol.sidecarSuffix)
            for n in ["Alpha (2001)", "Beta (2002)", "Gamma (2003)", "Delta (2004)", "Epsilon (2005)"] {
                try FileManager.default.removeItem(atPath: m + "/\(n).iso")
            }
            try await k.ingest(sources)
            let q = try #require(k.source("qu-library"))
            let before = try String(contentsOfFile: m + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix, encoding: .utf8)

            let b = try k.findings(q, now: 1_800_000_000)
            let per = Dictionary(uniqueKeysWithValues: b.findings.map { ($0.path, $0) })
            #expect(b.findings.map(\.path) == ["Alpha (2001).iso", "Beta (2002).iso", "Delta (2004).iso", "Epsilon (2005).iso",
                                              "Gamma (2003).iso", "Zeta (2006).iso"], "\(b.findings.map(\.path))")
            let alpha = try #require(per["Alpha (2001).iso"])
            #expect(alpha.suggestion == "move" && alpha.suggestionCode == "finding_move" && alpha.reason == "disc_image_missing")
            #expect(alpha.candidate?.sourceId == "qu-archive" && alpha.candidate?.path == "alpha/Alpha (2001).iso" && alpha.candidate?.matches == "name_and_size")
            #expect(alpha.candidate?.fileIds?.count == 1 && alpha.candidates == 1)
            #expect(alpha.suggestionText.contains("qu-archive:alpha/Alpha (2001).iso") && alpha.missingSince != nil)
            #expect(per["Beta (2002).iso"]?.suggestion == "recompute" && per["Beta (2002).iso"]?.candidate?.matches == "name")
            #expect(per["Epsilon (2005).iso"]?.suggestion == "recompute" && per["Epsilon (2005).iso"]?.candidate?.path == "renamed.iso"
                    && per["Epsilon (2005).iso"]?.candidate?.matches == "size")
            let g = try #require(per["Gamma (2003).iso"])
            #expect(g.suggestion == "keep" && g.candidate == nil && g.candidates == 0 && g.title.first?.attached == ["watchlist"])
            #expect(per["Delta (2004).iso"]?.suggestion == "sidecar_orphan" && per["Delta (2004).iso"]?.reason == "disc_image_missing")
            let z = try #require(per["Zeta (2006).iso"])
            #expect(z.reason == "sidecar_orphaned" && z.suggestion == "sidecar_orphan" && z.title.allSatisfy { !$0.inCatalog } && z.missingSince == nil)
            #expect(b.discImageMissing == 5 && b.sidecarOrphaned == 1 && b.titlesInCatalog == 5 && b.withCandidate == 3, "\(b)")
            #expect(b.suggestions == ["move": 1, "recompute": 2, "keep": 1, "sidecar_orphan": 2])
            #expect(b.readAt == "2027-01-15T08:00:00Z")
            // Read-only: sidecars and catalog unchanged
            #expect(try String(contentsOfFile: m + "/Alpha (2001).iso" + WireProtocol.sidecarSuffix, encoding: .utf8) == before)
            #expect(!FileManager.default.fileExists(atPath: m + "/.orphaned"))
            #expect(try k.orphanedInfo(q).count == 6)
            // Empty source: no findings
            let empty = try k.findings(try #require(k.source("qu-archive")))
            #expect(empty.findings.isEmpty && empty.suggestions.isEmpty && empty.withCandidate == 0)
        }
    }

    @Test func http() async throws {
        try await H.withServer { u in
            let k = u.services.catalog
            let q = try #require(k.sources.first)
            let r = try await H.curl(u, "/api/v2/sources/\(q.id)/findings")
            #expect(r.status == 200)
            let b = try WireProtocol.decoder.decode(SourceFindings.self, from: Data(r.body))
            #expect(b.sourceId == q.id && b.findings.allSatisfy { SourceFinding.suggestionValues.contains($0.suggestion) })
            #expect(try await H.curl(u, "/api/v2/sources/qu-doesnotexist/findings").status == 404)
            // Requires the manage permission, not maintain; GET only
            let (_, maintain) = try u.services.access.create(name: "maintain", permissions: [.read, .maintain], now: Posix.now)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/findings", ["-H", "Authorization: Bearer \(maintain)"], register: false).status == 403)
            #expect(try await H.curl(u, "/api/v2/sources/\(q.id)/findings", ["-X", "POST"]).status == 405)
        }
    }
}
