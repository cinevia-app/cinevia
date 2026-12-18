import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests
private let testMedia = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../check/test-media").standardized.path
private let sdrMKV = testMedia + "/h264-1080p23976-sdr.mkv"
private let hdrMKV = testMedia + "/hevc10-2160p23976-hdr10.mkv"

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text])
}

/// Job `backdrop_image` and image kind `logo` (server session 73, brief 67): a still from our own version as the
/// backdrop fallback, the logo from TMDB, both in detail and list.
@Suite("Backdrop image and logo", .serialized, .timeLimit(.minutes(5)))
struct BackdropTests {
    static func tech(_ c: Container, width: Int, height: Int, hdr: [HDR] = [.sdr]) -> Tech {
        var t = Tech(duration: 6000, container: c)
        t.video = Tech.Video(codec: .h264, width: width, height: height, hdr: hdr)
        return t
    }

    @Test func rankAndHDR() {
        #expect(Catalog.backgroundRank(Self.tech(.mkv, width: 3840, height: 2160, hdr: [.hdr10])) == 3)
        #expect(Catalog.backgroundRank(Self.tech(.m2ts, width: 1920, height: 1080)) == 2)
        #expect(Catalog.backgroundRank(Self.tech(.iso, width: 720, height: 576)) == 1)
        #expect(Catalog.backgroundRank(Self.tech(.mp4, width: 1920, height: 1080)) == nil)
        // Dolby Vision 5 without an HDR10 base layer: colors would be wrong
        #expect(Catalog.backgroundRank(Self.tech(.mkv, width: 3840, height: 2160, hdr: [.dv5])) == nil)
        #expect(Catalog.backgroundRank(Self.tech(.mkv, width: 3840, height: 2160, hdr: [.dv8, .hdr10])) == 3)
        #expect(Catalog.backgroundHDR(Self.tech(.mkv, width: 3840, height: 2160, hdr: [.dv7, .hdr10])) == "pq")
        #expect(Catalog.backgroundHDR(Self.tech(.mkv, width: 3840, height: 2160, hdr: [.hlg])) == "hlg")
        #expect(Catalog.backgroundHDR(Self.tech(.mkv, width: 1920, height: 1080)) == nil)
        #expect(Catalog.backgroundBytes(height: 2160) > Catalog.backgroundBytes(height: 1080))
    }

    @Test func proportionalRanges() {
        let s = Catalog.proportional(size: 10_000_000_000, duration: 6000, bytes: 10 << 20)
        #expect(s.count == Catalog.backgroundFractions.count)
        for (x, a) in zip(s, Catalog.backgroundFractions) {
            let from = x["from"]?.whole ?? -1, to = x["to"]?.whole ?? -1
            #expect(from % 6144 == 0 && to - from == 10 << 20 && x["fraction"]?.number == a && x["second"]?.number == (6000 * a * 1000).rounded() / 1000)
        }
        // smaller than one range: a single one over the whole file
        let small = Catalog.proportional(size: 1000, duration: nil, bytes: 10 << 20)
        #expect(small.count == 1 && small[0]["to"]?.whole == 1000)
        #expect(Catalog.proportional(size: 0, duration: nil, bytes: 1).isEmpty)
    }

    /// Matroska: the header ends at the first cluster, every position starts at a cluster (ID 1F 43 B6 75) from the Cues.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: sdrMKV)))
    func matroskaDigits() async throws {
        let l = try LocalFile(path: sdrMKV)
        let p = try await Catalog.backgroundParameter(path: sdrMKV, file: "dat-7", tech: Self.tech(.mkv, width: 1920, height: 1080))
        #expect(p["format"]?.text == "mkv" && p["source"]?.text == "/files/dat-7/stream" && p["hdr"] == nil && p["width"]?.whole == 1920)
        let headerTo = try #require(p["header"]?["to"]?.whole)
        #expect(p["header"]?["from"]?.whole == 0)
        #expect(try await l.readInto(UInt64(headerTo)..<UInt64(headerTo + 4)) == [0x1F, 0x43, 0xB6, 0x75])
        let positions = try #require(p["positions"]?.list)
        #expect(!positions.isEmpty)
        for s in positions {
            let from = try #require(s["from"]?.whole), to = try #require(s["to"]?.whole)
            #expect(to > from && UInt64(to) <= l.size)
            #expect(try await l.readInto(UInt64(from)..<UInt64(from + 4)) == [0x1F, 0x43, 0xB6, 0x75])
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrMKV)))
    func hdrParameter() async throws {
        let p = try await Catalog.backgroundParameter(path: hdrMKV, file: "dat-9", tech: Self.tech(.mkv, width: 3840, height: 2160, hdr: [.hdr10]))
        #expect(p["hdr"]?.text == "pq" && p["source_height"]?.whole == 2160)
    }

    @Test func logoChoice() {
        typealias B = Lookup.TMDBImages
        func image(_ path: String, _ language: String?, _ value: Double = 5, _ width: Int = 500) -> B.Frame {
            B.Frame(file_path: path, iso_639_1: language, vote_average: value, width: width)
        }
        // de before en before no language; within that the best rating; SVG as a PNG rendition
        let b = B(logos: [image("/en.png", "en", 9), image("/de1.svg", "de", 5), image("/de2.png", "de", 3), image("/x.png", nil, 10)])
        #expect(Lookup.logoChoice(b)?.address == "https://image.tmdb.org/t/p/w500/de1.png" && Lookup.logoChoice(b)?.language == "de")
        #expect(Lookup.logoChoice(B(logos: [image("/fr.png", "fr"), image("/en.png", "en")]))?.address == "https://image.tmdb.org/t/p/w500/en.png")
        #expect(Lookup.logoChoice(B(logos: [image("/fr.png", "fr"), image("/none.png", "")]))?.language == nil)
        #expect(Lookup.logoChoice(B(logos: [image("/fr.png", "fr")])) == nil)
        #expect(Lookup.logoChoice(B(logos: nil)) == nil)
        // no foreign extensions or paths
        #expect(Lookup.logoChoice(B(logos: [image("/a.jpg", "de"), image("http://x/a.png", "de")])) == nil)
    }

    /// Director and cast from the TMDB credits (brief 67 item 3): only if Wikidata has none.
    @Test func tmdbCredits() throws {
        let text = #"{"overview": "x", "credits": {"cast": [{"name": "B", "order": 1}, {"name": "A", "order": 0}, {"name": "A", "order": 5}],"#
            + #" "crew": [{"name": "R", "job": "Director"}, {"name": "K", "job": "Writer"}]}}"#
        let d = try JSONDecoder().decode(Lookup.TMDBDetails.self, from: Data(text.utf8))
        let p = Lookup.tmdbPeople(d)
        #expect(p.director == ["R"] && p.cast == ["A", "B"])
        let episode = try JSONDecoder().decode(Lookup.TMDBDetails.self, from: Data(#"{"guest_stars": [{"name": "G"}], "crew": [{"name": "S", "job": "Director"}]}"#.utf8))
        #expect(Lookup.tmdbPeople(episode).director == ["S"] && Lookup.tmdbPeople(episode).cast == ["G"])
        var w = MetadataRecord(), t = MetadataRecord()
        w.director = ["Wiki"]; t.director = ["Tmdb"]; t.cast = ["Tmdb-Actor"]
        let m = try #require(Lookup.combine(w, t))
        #expect(m.director == ["Wiki"] && m.cast == ["Tmdb-Actor"])
    }

    /// Over HTTP with the SDR test medium: creation names the positions, claiming only with `kinds: [backdrop_image]`, a
    /// portrait JPEG is rejected, the landscape one completes the job; afterwards `images/backdrop` returns the
    /// still, detail and list name `backdrop_origin: still`. The planner does not pick the title again.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: sdrMKV)))
    func overHTTP() async throws {
        try await H.withServer(source: { q in
            try FileManager.default.copyItem(atPath: sdrMKV, toPath: q + "/Probe (2001).mkv")
        }, adjust: { d, _ in d.claimWait = 1 }) { u in
            let title = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=probe").body)).items
            let g = try #require(title.first)
            let n = try #require(Int64(g.id.dropFirst(4)))
            #expect(g.backdrop == nil)
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/backdrop").status == 404)
            #expect(try u.services.catalog.db.withLock { try u.services.catalog.backgroundCandidates(atMost: 10) }.contains(n))

            let a = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "backdrop_image", "title_id": "\#(g.id)", "parameter": {"automatic": true}}"#)
            #expect(a.status == 201, "\(String(decoding: a.body, as: UTF8.self))")
            let job = try WireProtocol.decoder.decode(Job.self, from: Data(a.body))
            #expect(job.parameter?["format"]?.text == "mkv" && (job.parameter?["positions"]?.list?.count ?? 0) > 0)
            // created by hand: never `automatic` (otherwise only handed out in the night window)
            #expect(job.parameter?["automatic"] == nil)
            // already a job: no longer a candidate
            #expect(try !u.services.catalog.db.withLock { try u.services.catalog.backgroundCandidates(atMost: 10) }.contains(n))

            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {}, "deadline": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["thumbnail"]}, "deadline": 60}"#).status == 204)
            let fetched = try await json(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"kinds": ["backdrop_image"]}, "deadline": 60}"#)
            #expect(fetched.status == 200 && (try? WireProtocol.decoder.decode(Job.self, from: Data(fetched.body)))?.id == job.id)

            let tmp = NSTemporaryDirectory() + "still-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            func image(_ b: [UInt8]) async throws -> H.Response {
                let file = tmp + "/image-\(b.count)"
                try Data(b).write(to: URL(fileURLWithPath: file))
                return try await H.curl(u, "/api/v2/jobs/\(job.id)/result?second=10", ["-X", "PUT", "-H", "content-type: image/jpeg", "--data-binary", "@" + file])
            }
            let high = try await image(jpegHeader(width: 800, height: 1200))
            #expect(high.status == 400 && (try? JSONDecoder().decode(Problem.self, from: Data(high.body)))?.detailValues?["message_code"] == .text("image_not_landscape"),
                    "\(String(decoding: high.body, as: UTF8.self))")
            #expect(try await image(jpegHeader(width: 2560, height: 1080)).status == 400)
            let jpeg = jpegHeader(width: 1920, height: 800, fillLevel: 70_000)
            let ok = try await image(jpeg)
            #expect(ok.status == 201, "\(String(decoding: ok.body, as: UTF8.self))")
            #expect((try? WireProtocol.decoder.decode(Job.self, from: Data(ok.body)))?.message == "Still 1920x800")

            // Brief 68: unchecked stills are shown nowhere, only in /stills (manage), until approval
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/backdrop").status == 404)
            let before = try WireProtocol.decoder.decode(Title.self, from: Data(try await H.curl(u, "/api/v2/titles/\(g.id)").body))
            #expect(before.images?.backdrop == nil)
            let lv = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=probe").body)).items
            #expect(lv.first?.backdrop == nil)
            let open = try WireProtocol.decoder.decode(StillList.self, from: Data(try await H.curl(u, "/api/v2/stills").body))
            #expect(open.approvalNeeded && open.items.map(\.titleId) == [g.id], "\(open)")
            #expect(open.items.first?.image == "/api/v2/stills/\(g.id)/image" && open.items.first?.second == 10
                    && open.items.first?.width == 1920 && open.items.first?.approval == "unchecked" && open.items.first?.jobId == job.id)
            let raw = try await H.curl(u, "/api/v2/stills/\(g.id)/image")
            #expect(raw.status == 200 && raw.body == jpeg)
            #expect(try await H.curl(u, "/api/v2/stills/tit-999999/image").status == 404)
            #expect(try await H.curl(u, "/api/v2/stills?approval=bogus").status == 400)
            let freeSpace = try await H.curl(u, "/api/v2/stills/\(g.id)/approve", ["-X", "POST"])
            #expect(freeSpace.status == 200 && (try? WireProtocol.decoder.decode(Still.self, from: Data(freeSpace.body)))?.approval == "approved",
                    "\(String(decoding: freeSpace.body, as: UTF8.self))")
            #expect(try await H.curl(u, "/api/v2/stills/\(g.id)/approve", ["-X", "POST"]).status == 200)   // idempotent
            #expect(try WireProtocol.decoder.decode(StillList.self, from: Data(try await H.curl(u, "/api/v2/stills").body)).items.isEmpty)
            #expect(try WireProtocol.decoder.decode(StillList.self, from: Data(try await H.curl(u, "/api/v2/stills?approval=all").body)).items.count == 1)

            let h = try await H.curl(u, "/api/v2/titles/\(g.id)/images/backdrop")
            #expect(h.status == 200 && h.body == jpeg)
            // the poster stays untouched
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/poster").status == 404)
            let detail = try WireProtocol.decoder.decode(Title.self, from: Data(try await H.curl(u, "/api/v2/titles/\(g.id)").body))
            #expect(detail.images?.backdrop == "/api/v2/titles/\(g.id)/images/backdrop" && detail.images?.backdropOrigin == "still")
            #expect(detail.images?.backdropAttribution?.source == "converter" && detail.images?.poster == nil)
            let list = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?sort=added").body)).items
            let z = try #require(list.first { $0.id == g.id })
            #expect(z.backdrop == "/api/v2/titles/\(g.id)/images/backdrop" && z.backdropOrigin == "still" && z.logo == nil)
            #expect(try !u.services.catalog.db.withLock { try u.services.catalog.backgroundCandidates(atMost: 10) }.contains(n))

            // Logo: without a match 404 no_image; with a known entry in detail and list (movie by TMDB ID)
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/logo").status == 404)
            let k = u.services.catalog
            try k.db.withLock {
                guard var (i, _, _) = try k.titleRaw(n) else { return }
                i.tmdbId = 335984
                let s = try k.db.instruction("UPDATE title SET identity = ? WHERE id = ?")
                s.bindTo(1, try Catalog.json(i)); s.bindTo(2, n)
                try s.done()
                k.titleMemory = nil
            }
            try k.logoRemember("movie", 335984, address: "https://image.tmdb.org/t/p/w500/logo.png", language: "de", now: Posix.now)
            k.db.withLock { k.titleMemory = nil }
            let d2 = try WireProtocol.decoder.decode(Title.self, from: Data(try await H.curl(u, "/api/v2/titles/\(g.id)").body))
            #expect(d2.images?.logo == "/api/v2/titles/\(g.id)/images/logo" && d2.images?.logoAttribution?.source == "tmdb")
            let l2 = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=probe").body)).items
            #expect(l2.first?.logo == "/api/v2/titles/\(g.id)/images/logo")

            // Discard: image gone, position remembered; the file is 10 s long, so no other position is left (reason)
            let method = try await H.curl(u, "/api/v2/stills/\(g.id)/discard", ["-X", "POST"])
            let v = try WireProtocol.decoder.decode(StillDiscarded.self, from: Data(method.body))
            #expect(method.status == 200 && v.discardedSeconds == [10] && v.job == nil && v.reason?.contains("discarded") == true, "\(v)")
            #expect(try await H.curl(u, "/api/v2/titles/\(g.id)/images/backdrop").status == 404)
            #expect(try await H.curl(u, "/api/v2/stills/\(g.id)/discard", ["-X", "POST"]).status == 404)
            #expect(try k.db.withLock { try k.discardedSeconds(n) } == [10])

            // Setting off: stills visible immediately
            k.stillSet(approval: false)
            #expect(try k.db.withLock { try k.stillVisible("unchecked") })
            k.stillSet(approval: true)
        }
    }

    /// After a discarded still: denser positions without those near the discarded one (long M2TS, sparsely filled).
    @Test func avoidsDiscardedDigits() async throws {
        try await withTempDirectory { v in
            let path = v + "/long.m2ts"

            FileManager.default.createFile(atPath: path, contents: nil)
            let f = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try f.truncate(atOffset: 400 << 20)
            try f.close()
            let t = Tech(duration: 6000, container: .m2ts, video: Tech.Video(codec: .h264, width: 1920, height: 1080, hdr: []))
            let normal = try await Catalog.backgroundParameter(path: path, file: "dat-1", tech: t)
            #expect(normal["positions"]?.list?.count == 7)
            let p = try await Catalog.backgroundParameter(path: path, file: "dat-1", tech: t, avoid: [900, 2100])
            let sec = (p["positions"]?.list ?? []).compactMap { $0["second"]?.number }
            #expect(sec.count == 11 && !sec.contains { abs($0 - 900) < 30 || abs($0 - 2100) < 30 }, "\(sec)")
            await #expect(throws: (any Error).self) {
                _ = try await Catalog.backgroundParameter(path: path, file: "dat-1", tech: t,
                                                           avoid: Catalog.backgroundFractionsDense.map { $0 * 6000 })
            }
        }
    }
}
