import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests
private let gattaca = NSHomeDirectory() + "/Testdaten/gattaca.img" // language-check: german-data (test data folder on the build machines)

private func json(_ u: H.Environment, _ method: String, _ path: String, _ text: String) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", text])
}

/// Job `convert_video` (server session 15): DVD title to H.264, parameters from the IFO,
/// queue, night window, suggestion in negotiation.
@Suite("Job convert_video", .serialized, .timeLimit(.minutes(5)))
struct VideoJobTests {
    @Test func nightWindow() {
        let f = NightWindow("23:00-06:30")!
        #expect(f.contains(23 * 60) && f.contains(0) && f.contains(6 * 60 + 29) && !f.contains(6 * 60 + 30) && !f.contains(12 * 60))
        let t = NightWindow("01:00-05:00")!
        #expect(t.contains(60) && !t.contains(5 * 60) && !t.contains(0))
        #expect(NightWindow("1-5") == nil && NightWindow("01:00-01:00") == nil && NightWindow("25:00-01:00") == nil)
        #expect(Catalog.time(6 * 60 + 5) == "06:05")
    }

    @Test func colorTable() {
        #expect(Catalog.rgb(0x108080) == "000000")
        #expect(Catalog.rgb(0xEB8080) == "ffffff")
        #expect(Catalog.rgb(0x51F05A) == "fe0000")   // BT.601 red (Y 81, Cr 240, Cb 90)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func parameterFromTheIFO() async throws {
        let disc = try await DVDDisc.open(try await DiscImageFiles.openFile(try await DiscImage.openFile(try LocalFile(path: gattaca))))
        let main = try #require(disc.mainTitle?.name)
        let p = try await Catalog.dvdParameter(path: gattaca, titleName: main, tech: Tech(container: .img))
        #expect(p["dvd_title"]?.whole != nil && p["aspect_ratio"]?.text == "16:9")
        let audio = try #require(p["audio"]?.list)
        #expect(!audio.isEmpty && audio.allSatisfy { $0["stream"]?.whole.map { (0x80...0xC7).contains($0) } == true })
        #expect(audio.contains { $0["codec"]?.text == "ac3" && $0["language"]?.text != nil })
        let ut = try #require(p["subtitles"]?.list)
        #expect(ut.allSatisfy { $0["stream"]?.whole.map { (0x20...0x3F).contains($0) } == true })
        #expect(p["color_table"]?.list?.count == 16)
        let fromPoint = try #require(p["sections"]?.list)
        let size = try #require(p["size"]?.whole)
        // without gaps, at sector boundaries, ascending, about every 5 minutes
        #expect(fromPoint.first?["from"]?.whole == 0 && fromPoint.last?["to"]?.whole == size)
        for (a, b) in zip(fromPoint, fromPoint.dropFirst()) {
            #expect(a["to"]?.whole == b["from"]?.whole && (b["from"]?.whole ?? 1) % 2048 == 0)
            #expect((b["start"]?.number ?? 0) - (a["start"]?.number ?? 0) >= 299)
        }
        let duration = try #require(p["duration"]?.number)
        #expect(fromPoint.count >= Int(duration / 300) - 1)
        #expect((p["chapters"]?.list?.count ?? 0) > 1)
        // display size from the IFO: PAL 16:9 -> 1024x576
        let t = try await TechnicalReader.readInto(path: gattaca, size: UInt64(try FileManager.default.attributesOfItem(atPath: gattaca)[.size] as! Int)).tech
        #expect(t.video?.displayWidth == 1024 && t.video?.displayHeight == 576 && t.video?.aspectRatio == "16:9", "\(String(describing: t.video))")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func createWaitQueueClaim() async throws {
        try await H.withServer(source: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: clone; a link pointing out of the source no longer counts
        }, adjust: { d, _ in d.claimWait = 1 }) { u in
            let k = u.services.catalog
            let title = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?search=gattaca").body)).items
            let g = try #require(title.first)
            #expect(g.conversion == .possible)
            func with(_ snapshot: String) async throws -> [String] {
                try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?conversion=\(snapshot)").body)).items.map(\.id)
            }
            let before = (try await with("possible"), try await with("waiting"))
            #expect(before.0 == [g.id] && before.1.isEmpty)
            let a = try await json(u, "POST", "/api/v2/jobs", #"{"kind": "convert_video", "title_id": "\#(g.id)", "parameter": {"only_seconds": 120}}"#)
            #expect(a.status == 201, "\(String(decoding: a.body, as: UTF8.self))")
            let job = try WireProtocol.decoder.decode(Job.self, from: Data(a.body))
            #expect(job.target?.video == .h264 && job.target?.container == .mkv && job.parameter?["crf"]?.whole == 18)
            #expect(job.parameter?["only_seconds"]?.whole == 120 && job.parameter?["sections"]?.list?.isEmpty == false)
            #expect(job.space == 1)
            let afterwards = (try await with("possible"), try await with("waiting"), try await with("waiting&conversion=running"))
            #expect(afterwards.0.isEmpty && afterwards.1 == [g.id] && afterwards.2 == [g.id])
            // same job: 200 with the existing one
            #expect(try await json(u, "POST", "/api/v2/jobs", #"{"kind": "convert_video", "title_id": "\#(g.id)", "parameter": {"only_seconds": 120}}"#).status == 200)
            #expect(try await json(u, "POST", "/api/v2/jobs", #"{"kind": "convert_video", "title_id": "\#(g.id)", "parameter": {"crf": 40}}"#).status == 400)
            // Negotiation: a client without MPEG-2 gets the suggestion
            let h = try await json(u, "POST", "/api/v2/playback/negotiate",
                                   #"{"title_id": "\#(g.id)", "capabilities": {"container": ["mkv", "mp4", "hls", "m2ts", "mpeg_ps"], "video": ["h264", "hevc"], "audio": ["ac3", "aac"]}}"#)
            let response = try WireProtocol.decoder.decode(NegotiateResponse.self, from: Data(h.body))
            #expect(response.offers.isEmpty && response.suggestion?.job?.kind == .convertVideo, "\(String(decoding: h.body, as: UTF8.self))")
            // Night window: outside it the job waits (message), inside it the job is handed out
            let now = NightWindow.minute(Posix.now)
            k.conversionNightWindow = NightWindow("\(Catalog.time((now + 60) % 1440))-\(Catalog.time((now + 120) % 1440))")
            let list = try WireProtocol.decoder.decode(Listing<Job>.self, from: Data(try await H.curl(u, "/api/v2/jobs?status=waiting").body)).items
            #expect(list.first?.messageCode == "waiting_on_night_window" && list.first?.space == 1)
            let fetch = #"{"supports": {"video": ["h264"], "kinds": ["convert_video"]}, "deadline": 60}"#
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", fetch).status == 204)
            k.conversionNightWindow = NightWindow("\(Catalog.time(now))-\(Catalog.time((now + 60) % 1440))")
            let fetched = try await json(u, "POST", "/api/v2/jobs/claim", fetch)
            #expect(fetched.status == 200)
            #expect(try await with("running") == [g.id])
            // Progress with remaining time
            let m = try await json(u, "PUT", "/api/v2/jobs/\(job.id)/progress", #"{"status": "running", "progress": 0.25, "remaining_time": 90}"#)
            #expect(m.status == 200 && (try? WireProtocol.decoder.decode(Job.self, from: Data(m.body)))?.remainingTime == 90)
            // The converter is stopped: status waiting releases the job, it can be claimed again right away
            let freeSpace = try await json(u, "PUT", "/api/v2/jobs/\(job.id)/progress", #"{"status": "waiting"}"#)
            let freeA = try? WireProtocol.decoder.decode(Job.self, from: Data(freeSpace.body))
            #expect(freeSpace.status == 200 && freeA?.status == .waiting && freeA?.message == "Converter disconnected, waiting to resume", "\(String(decoding: freeSpace.body, as: UTF8.self))")
            #expect(try await json(u, "PUT", "/api/v2/jobs/\(job.id)/progress", #"{"status": "running"}"#).status == 409)
            #expect(try await json(u, "POST", "/api/v2/jobs/claim", fetch).status == 200)
            #expect(try await json(u, "PUT", "/api/v2/jobs/\(job.id)/progress", #"{"status": "canceled"}"#).status == 400)
            #expect(try await json(u, "DELETE", "/api/v2/jobs/\(job.id)", "").status == 200)
        }
    }

    /// `POST /jobs/batch`: list with a DVD and a file without a DVD; an existing job is not duplicated.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func batch() async throws {
        try await H.withServer(source: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: clone; a link pointing out of the source no longer counts
        }) { u in
            let all = try WireProtocol.decoder.decode(SearchResult.self, from: Data(try await H.curl(u, "/api/v2/titles?limit=50").body)).items
            let g = try #require(all.first { $0.title.contains("Gattaca") })
            let other = try #require(all.first { $0.id != g.id })
            let text = #"{"kind": "convert_video", "title_ids": ["\#(g.id)", "\#(other.id)", "\#(g.id)"], "parameter": {"only_seconds": 60}}"#
            let a = try await json(u, "POST", "/api/v2/jobs/batch", text)
            #expect(a.status == 201, "\(String(decoding: a.body, as: UTF8.self))")
            let r = try WireProtocol.decoder.decode(BatchResult.self, from: Data(a.body))
            #expect(r.new == 1 && r.items.count == 1 && r.items[0].titleId == g.id && r.items[0].space == 1)
            #expect(r.rejected.map(\.titleId) == [other.id] && r.rejected[0].reasonCode == "convert_video_only_dvd")
            // once more: nothing new, 200
            let b = try await json(u, "POST", "/api/v2/jobs/batch", text)
            let second = try WireProtocol.decoder.decode(BatchResult.self, from: Data(b.body))
            #expect(b.status == 200 && second.new == 0 && second.items.first?.id == r.items[0].id)
            #expect(try await json(u, "POST", "/api/v2/jobs/batch", #"{"kind": "convert_video", "series_id": "ser-doesnotexist"}"#).status == 404)
            #expect(try await json(u, "POST", "/api/v2/jobs/batch", #"{"kind": "convert_video"}"#).status == 400)
            #expect(try await json(u, "POST", "/api/v2/jobs/batch", #"{"kind": "convert_video", "title_ids": ["\#(g.id)"], "season": 1}"#).status == 400)
            #expect(try await json(u, "DELETE", "/api/v2/jobs/\(r.items[0].id)", "").status == 200)
        }
    }

    /// Episodes of a series stay together in the queue and in play order; a series with
    /// progress (even watched to the end) comes before movies without.
    @Test func orderEpisodes() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            for n in ["Show S01E02.mkv", "Movie (2020).mkv", "Show S01E01.mkv", "Show S02E01.mkv"] { try writeFile(q + "/" + n, [1]) }
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            func number(_ t: String) throws -> Int64 {
                let z = try #require(all.first { $0.title == t }, "\(t) in \(all.map(\.title))")
                return try #require(AccessGrant.number(z.id, prefix: "tit-"))
            }
            // jobs created in this order: S02E01, S01E02, movie, S01E01
            let title = ["Show S02E01", "Show S01E02", "Movie", "Show S01E01"]
            try k.db.withLock {
                for (i, t) in title.enumerated() {
                    let s = try k.db.instruction("INSERT INTO job (kind, status, title, variant, creation, created) VALUES ('convert_video', 'waiting', ?, 0, '{}', ?)")
                    s.bindTo(1, try number(t)); s.bindTo(2, Int64(i))
                    try s.done()
                }
            }
            // Movie (2020) before the series without a year; within the series season and episode ascending
            #expect(try k.db.withLock { try k.waitQueue() } == [3, 4, 2, 1])
            let p = try k.effectiveProfile(nil)
            _ = try k.progressSet(title: try number("Show S01E01"), profile: p.number, ProgressMessage(position: 990, duration: 1000, changedAt: TimeFormat.iso(5)),
                                        changed: 5, variant: nil, device: nil)
            #expect(try k.db.withLock { try k.waitQueue() } == [4, 2, 1, 3])
        }
    }

    /// Order: started titles first, then by year (newer first).
    @Test func order() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            for n in ["Old (1950).mkv", "New (2020).mkv", "Middle (1990).mkv"] { try writeFile(q + "/" + n, [1]) }
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 10, fromPoint: 0, reachable: [:]).items
            func number(_ t: String) throws -> Int64 {
                let z = try #require(all.first { $0.title == t })
                return try #require(AccessGrant.number(z.id, prefix: "tit-"))
            }
            // jobs straight into the table (without a DVD); Middle has progress
            try k.db.withLock {
                for (i, t) in ["Old", "New", "Middle"].enumerated() {
                    let s = try k.db.instruction("INSERT INTO job (kind, status, title, variant, creation, created) VALUES ('convert_video', 'waiting', ?, 0, '{}', ?)")
                    s.bindTo(1, try number(t)); s.bindTo(2, Int64(i))
                    try s.done()
                }
                let t = try k.db.instruction("INSERT INTO job (kind, status, title, variant, creation, created) VALUES ('convert_audio', 'waiting', ?, 0, '{}', 9)")
                t.bindTo(1, try number("Old"))
                try t.done()
            }
            let p = try k.effectiveProfile(nil)
            _ = try k.progressSet(title: try number("Middle"), profile: p.number, ProgressMessage(position: 100, duration: 1000, changedAt: TimeFormat.iso(5)),
                                        changed: 5, variant: nil, device: nil)
            #expect(try k.db.withLock { try k.waitQueue() } == [4, 3, 2, 1])
            k.conversionOrder = "created"
            #expect(try k.db.withLock { try k.waitQueue() } == [4, 1, 2, 3])
        }
    }

    /// `POST /jobs/enqueue` (server session 18): all DVDs with `conversion: possible`, preview, cap, repetition.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func enqueueOverREST() async throws {
        try await H.withServer(source: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: clone; a link pointing out of the source no longer counts
        }) { u in
            func enqueueing(_ a: H.Response) throws -> EnqueueResult { try WireProtocol.decoder.decode(EnqueueResult.self, from: Data(a.body)) }
            let p = try await json(u, "POST", "/api/v2/jobs/enqueue?probe=1", "")
            let preview = try enqueueing(p)
            #expect(p.status == 200 && preview.probe && preview.possible == 1 && preview.new == 1 && preview.remaining == 0 && preview.movies == 1)
            #expect(preview.title.first?.title.contains("Gattaca") == true && preview.title.first?.jobId == nil)
            #expect(preview.messageCode == "enqueue_dry_run" && preview.nightWindow == nil)
            // without a match no runtime from the metadata: the duration comes from the tech info (6130 s)
            #expect(abs((preview.title.first?.duration ?? 0) - 6130) < 2 && abs(preview.duration - 6130) < 2, "\(preview.duration)")
            // the preview creates nothing
            #expect(try WireProtocol.decoder.decode(Listing<Job>.self, from: Data(try await H.curl(u, "/api/v2/jobs?status=waiting").body)).items.isEmpty)
            #expect(try await json(u, "POST", "/api/v2/jobs/enqueue", #"{"cap": 0}"#).status == 400)
            #expect(try await json(u, "POST", "/api/v2/jobs/enqueue", #"{"cap": 501}"#).status == 400)
            u.services.catalog.conversionNightWindow = NightWindow("01:00-05:00")
            let a = try await json(u, "POST", "/api/v2/jobs/enqueue", #"{"cap": 10, "parameter": {"only_seconds": 60}}"#)
            let r = try enqueueing(a)
            #expect(a.status == 201 && !r.probe && r.new == 1 && r.remaining == 0 && r.messageCode == "enqueue_result", "\(String(decoding: a.body, as: UTF8.self))")
            #expect(r.title.first?.jobId != nil && r.title.first?.space == 1 && r.nightWindow == "01:00-05:00" && r.nightWindowOpen != nil)
            // once more: nothing possible any more, 200
            let b = try await json(u, "POST", "/api/v2/jobs/enqueue", "")
            let second = try enqueueing(b)
            #expect(b.status == 200 && second.possible == 0 && second.new == 0 && second.title.isEmpty)
            #expect(try await json(u, "DELETE", "/api/v2/jobs/\(try #require(r.title.first?.jobId))", "").status == 200)
        }
    }

    /// Enqueue order: started movies, movies by year, then series season by season; seasons are not split.
    @Test func enqueueOrder() async throws {
        try await withTempDirectory { v in
            let q = v + "/movies"
            for n in ["Old (1990).img", "New (2020).img", "Middle (2005).img", "Zed S01E01.img", "Abc S02E01.img", "Abc S01E02.img", "Abc S01E01.img"] {
                try writeFile(q + "/" + n, [1])
            }
            let k = try Catalog(path: v + "/k.sqlite")
            k.sidecarsOn = false
            try await k.ingest(Catalog.sources(off: [q]))
            // pass them off as DVD images with MPEG-2 (the files are not)
            try k.db.withLock {
                try k.db.run(#"UPDATE variant SET kind = 'img', role = 'original', tech = json_set(tech, '$.video', json('{"codec": "mpeg2", "width": 720, "height": 576, "hdr": []}'))"#)
                k.titleMemory = nil
            }
            let all = try k.titleSearch(search: nil, status: [], kind: nil, series: nil, limit: 20, fromPoint: 0, reachable: [:]).items
            func number(_ t: String) throws -> Int64 {
                let z = try #require(all.first { $0.title == t }, "\(t) in \(all.map(\.title))")
                return try #require(AccessGrant.number(z.id, prefix: "tit-"))
            }
            let p = try k.effectiveProfile(nil)
            _ = try k.progressSet(title: try number("Middle"), profile: p.number, ProgressMessage(position: 100, duration: 1000, changedAt: TimeFormat.iso(5)),
                                        changed: 5, variant: nil, device: nil)
            let plan = try k.enqueuePlan()
            #expect(plan.possible == 7)
            #expect(plan.movies.map(\.identity.title) == ["Middle", "New", "Old"])
            #expect(plan.seasons.map { $0.map { "\($0.identity.series!.title) \($0.identity.series!.season)/\($0.identity.series!.episode)" } }
                    == [["Abc 1/1", "Abc 1/2"], ["Abc 2/1"], ["Zed 1/1"]])
            // cap 4: three movies, season Abc 1 (two episodes) no longer fits completely
            #expect(plan.selection(4).count == 3 && plan.selection(5).count == 5 && plan.selection(1).count == 1)
            // a season that alone is larger than the cap is split after all (otherwise nothing would ever move on)
            #expect(Catalog.EnqueuePlan(movies: [], seasons: plan.seasons).selection(1).count == 1)
            let preview = try await k.enqueue(Enqueue(limit: 4, probe: true), now: Posix.now)
            #expect(preview.new == 3 && preview.remaining == 4 && preview.movies == 3 && preview.episodes == 0)
            // without a real DVD image creation is rejected; the titles stay possible

            let r = try await k.enqueue(Enqueue(limit: 4), now: Posix.now)
            #expect(r.new == 0 && r.rejected.count == 3 && r.title.isEmpty && r.remaining == 7)
        }
    }
}
