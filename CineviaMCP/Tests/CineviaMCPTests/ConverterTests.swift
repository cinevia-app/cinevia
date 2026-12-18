@testable import ExampleCatalog
import CineviaMCP
import CineviaProtocol
import Foundation
import Testing

/// Smoothing and audio conversion (docs/umwandler.md in the server repo): create a job, claim it, report,  // language-check: german-data (file name)
/// result as a new file, event job.done, choice of the smoothed variant during negotiation.
@Suite("Converter")
struct ConverterTests {
    static func code(_ f: () async throws -> Void) async -> String? {
        do { try await f(); return nil } catch let e as ToolError { return e.data?["code"]?.text ?? "without code" } catch { return "\(error)" }
    }

    let mac = JobClaim(supports: .init(kinds: [.smooth], video: [.hevc], frameRateMax: 60,
                                          resolutionMax: Resolution(width: 3840, height: 2160)),
                              converter: Program(name: "cinevia-converter", version: "0.1.0"), deadline: 600)
    let pi = JobClaim(supports: .init(kinds: [.convertAudio], audio: [.eac3, .aac]),
                             converter: Program(name: "pi-converter", version: "ffmpeg 7.1"))

    @Test func smoothPresentIs409() async throws {
        let k = Catalog()
        let target = ConversionTarget(frameRate: 59.94)
        let c = await Self.code { _ = try await k.createJobOn(.init(kind: .smooth, titleId: "tit-0001", target: target)) }
        #expect(c == "variant_present")
        // renew computes anyway
        let a = try await k.createJobOn(.init(kind: .smooth, titleId: "tit-0001", target: target, parameter: ["renew": true]))
        #expect(a.fileId == "dat-0001")
        #expect(a.target?.container == .mp4 && a.target?.video == .hevc)
    }

    @Test func smoothChecksSource() async throws {
        let k = Catalog()
        // Blu-ray disc image does not work
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0003", target: .init(frameRate: 59.94))) } == "invalid_request")
        // without target frame rate
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0007")) } == "invalid_request")
        // source already has 59.94
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0008", target: .init(frameRate: 50))) } == "invalid_request")
        // audio: target codec required, the track must exist
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .convertAudio, fileId: "dat-0007")) } == "invalid_request")
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .convertAudio, fileId: "dat-0007", target: .init(audio: .eac3, tracks: [9]))) } == "invalid_request")
    }

    @Test func flowToDone() async throws {
        let k = Catalog()
        let start = await k.lastEventID
        let a = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0007", target: .init(frameRate: 59.94),
                                                parameter: ["mode": "highQuality"]))
        // the Pi can only do audio, gets nothing; the Mac gets the job
        #expect(await k.fetchJob(pi, editor: "tok-pi") == nil)
        let x = try #require(await k.fetchJob(mac, editor: "tok-mac"))
        #expect(x.id == a.id && x.status == .running && x.editor == "cinevia-converter 0.1.0")
        // assigned: a second claim does not get it
        #expect(await k.fetchJob(mac, editor: "tok-mac2") == nil)
        // a foreign converter must not report
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .running, progress: 0.5), editor: "tok-pi") } == "job_not_assigned")
        _ = try await k.reportJob(a.id, .init(status: .running, progress: 0.5, message: "Frame 84000 of 168000"), editor: "tok-mac")
        // .part is not done
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .done, resultPath: "Filme/UHD_0012/UHD_0012.60p.mp4.part"), editor: "tok-mac") } == "invalid_request")
        let done = try await k.reportJob(a.id, .init(status: .done, resultPath: "Filme/UHD_0012/UHD_0012.60p.mp4"), editor: "tok-mac")
        #expect(done.status == .done && done.progress == 1)

        let id = try #require(done.resultFileId)
        let d = try #require(await k.files[id])
        #expect(d.origin == .converter && d.role == .conversion && d.derivedFrom == "dat-0007" && d.kind == .mp4)
        #expect(d.tech.video?.frameRate == 59.94)
        #expect(d.tech.video?.hdr == [.hdr10], "Dolby Vision gets lost")
        #expect(d.tech.audio.map(\.codec) == [.eac3], "DTS-HD is not copied")
        #expect(await k.existing["tit-0006"]?.variants.contains(id) == true)

        // sidecar names origin and source
        let s = try #require(await k.sidecar(file: id))
        #expect(s.file.origin == .converter)
        #expect(s.file.conversion?.kind == .smooth)
        #expect(s.file.conversion?.source == "Filme/UHD_0012/UHD_0012.mkv")
        #expect(s.file.conversion?.target?["frame_rate"]?.number == 59.94)
        #expect(s.file.conversion?.converter == "cinevia-converter 0.1.0")

        // events: changed (create, claim, progress, done), title.changed, job.done
        let e = try #require(await k.events(after: start))
        let fe = try #require(e.first { $0.type == .jobDone })
        #expect(fe.data["job_id"]?.text == a.id)
        #expect(fe.data["kind"]?.text == "smooth")
        #expect(fe.data["title_id"]?.text == "tit-0006")
        #expect(fe.data["file_id"]?.text == "dat-0007")
        #expect(fe.data["result_file_id"]?.text == id)
        #expect(e.filter { $0.type == .jobChanged }.count == 4)

        // afterwards smooth exists for this source
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0007", target: .init(frameRate: 59.94))) } == "variant_present")
    }

    @Test func convertAudioAndClaimAfterKinds() async throws {
        let k = Catalog()
        let a = try await k.createJobOn(.init(kind: .convertAudio, fileId: "dat-0007", target: .init(audio: .eac3, tracks: [1])))
        // without supports.kinds no smooth/convert_audio
        #expect(await k.fetchJob(JobClaim(supports: .init()), editor: "tok-alt") == nil)
        let x = try #require(await k.fetchJob(pi, editor: "tok-pi"))
        #expect(x.id == a.id)
        let f = try await k.reportJob(a.id, .init(status: .done, resultPath: "Filme/UHD_0012/UHD_0012.en.eac3.mka"), editor: "tok-pi")
        let d = try #require(await k.files[f.resultFileId ?? ""])
        #expect(d.kind == .mka && d.tech.video == nil)
        #expect(d.tech.audio.map(\.codec) == [.eac3] && d.tech.audio.first?.language == "eng")
    }

    /// Confirm receipt (server session 52): without a first report within the deadline back to `waiting`, the old converter gets
    /// `job_reassigned`; with a report and without the field the job stays with the converter.
    @Test func confirmReceipt() async throws {
        let k = Catalog()
        await k.receiptDeadlineSet(0.2)
        let a = try await k.createJobOn(.init(kind: .convertAudio, fileId: "dat-0007", target: .init(audio: .eac3, tracks: [1])))
        var with = pi
        with.confirmReceipt = true
        #expect(try #require(await k.fetchJob(with, editor: "tok-dead")).id == a.id)
        try await Task.sleep(for: .milliseconds(300))
        // next claim: the job is free again and goes to the next one
        let new = try #require(await k.fetchJob(with, editor: "tok-pi"))
        #expect(new.id == a.id && new.status == .running)
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .running, progress: 0), editor: "tok-dead") } == "job_reassigned")
        _ = try await k.reportJob(a.id, .init(status: .running, progress: 0, message: "Accepted"), editor: "tok-pi")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await k.fetchJob(with, editor: "tok-x") == nil)
        #expect(await k.job(a.id)?.status == .running)
        // without a first report, but also without the field (older converter): stays until the deadline
        _ = try await k.reportJob(a.id, .init(status: .waiting), editor: "tok-pi")
        #expect(try #require(await k.fetchJob(pi, editor: "tok-alt")).id == a.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await k.fetchJob(with, editor: "tok-x") == nil)
        _ = try await k.reportJob(a.id, .init(status: .running, progress: 0.1), editor: "tok-alt")
    }

    /// `convert_video` for the DVD dat-0005: parameters as from the real server, claim only with h264.
    @Test func convertVideoForDVD() async throws {
        let k = Catalog()
        let a = try await k.createJobOn(.init(kind: .convertVideo, fileId: "dat-0005", parameter: ["only_seconds": .whole(120)]))
        #expect(a.target == ConversionTarget(container: .mkv, video: .h264) && a.parameter?["crf"]?.whole == 18)
        let p = try #require(a.parameter)
        let fromPoint = try #require(p["sections"]?.list)
        #expect(fromPoint.count == 19 && fromPoint.first?["from"]?.whole == 0 && fromPoint.last?["to"]?.whole == 7_412_350_976)
        #expect(zip(fromPoint, fromPoint.dropFirst()).allSatisfy { $0["to"] == $1["from"] && ($1["from"]?.whole ?? 1) % 2048 == 0 })
        #expect(p["audio"]?.list?.first?["stream"]?.whole == 0x80 && p["subtitles"]?.list?.first?["stream"]?.whole == 0x20)
        #expect(p["color_table"]?.list?.count == 16 && p["chapters"]?.list?.count == 12 && p["image"]?.text == "interlaced")
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .convertVideo, fileId: "dat-0007")) } == "invalid_request")
        #expect(await Self.code { _ = try await k.createJobOn(.init(kind: .convertVideo, fileId: "dat-0005", parameter: ["crf": .whole(40)])) } == "invalid_request")
        #expect(await k.fetchJob(JobClaim(supports: .init(kinds: [.convertVideo], video: [.hevc])), editor: "tok-x") == nil)
        #expect(await k.fetchJob(JobClaim(supports: .init(video: [.h264])), editor: "tok-x") == nil)   // not without supports.kinds
        #expect(await k.fetchJob(JobClaim(supports: .init(kinds: [.convertVideo], video: [.h264])), editor: "tok-x")?.id == a.id)
    }

    /// REST as on the server (list 18 item 4): `POST /jobs/batch` (201 with a new job, 200 without),
    /// `POST /jobs`, `GET /jobs` with `space`, `GET` and `DELETE /jobs/{job_id}`; permissions.
    @Test func jobsOverREST() async throws {
        let r = ExampleRest(catalog: Catalog(), token: "secret")
        func call(_ m: String, _ p: String, _ json: String? = nil, token: String = "secret") async -> HTTPResponse {
            await r.process(HTTPRequest(method: m, path: p, header: ["Authorization": "Bearer \(token)", "Content-Type": "application/json"],
                                          body: Data((json ?? "").utf8)))
        }
        func readInto<T: Decodable>(_ t: T.Type, _ a: HTTPResponse) throws -> T { try JSONValue.readInto(a.body ?? Data()).asValue(t) }
        let st = await call("POST", "/api/v2/jobs/batch", #"{"kind": "convert_video", "title_ids": ["tit-0004", "tit-0001"]}"#)
        #expect(st.status == 201)
        let e = try readInto(BatchResult.self, st)
        #expect(e.new == 1 && e.items.map(\.titleId) == ["tit-0004"] && e.rejected.map(\.reasonCode) == ["convert_video_only_dvd"])
        let two = await call("POST", "/api/v2/jobs/batch", #"{"kind": "convert_video", "title_ids": ["tit-0004"]}"#)
        #expect(try two.status == 200 && readInto(BatchResult.self, two).new == 0)
        #expect(await call("POST", "/api/v2/jobs/batch", #"{"kind": "convert_video"}"#).status == 400)
        #expect(await call("POST", "/api/v2/jobs/batch", "broken").status == 400)
        #expect(await call("GET", "/api/v2/jobs/batch").status == 405)
        // create a single one: waits at space 2 behind the first
        let x = await call("POST", "/api/v2/jobs", #"{"kind": "smooth", "title_id": "tit-0001", "target": {"frame_rate": 59.94}, "parameter": {"renew": true}}"#)
        #expect(x.status == 201)
        let single = try readInto(Job.self, x)
        #expect(single.status == .waiting && single.space == 2 && e.items.first?.space == nil)
        let l = try readInto(Listing<Job>.self, await call("GET", "/api/v2/jobs?status=waiting"))
        #expect(l.items.map(\.space) == [2, 1] && l.items.last?.id == e.items.first?.id)
        let kindList = try readInto(Listing<Job>.self, await call("GET", "/api/v2/jobs?kind=smooth")).items
        #expect(kindList.first?.id == single.id && kindList.allSatisfy { $0.kind == .smooth })
        #expect(try readInto(Job.self, await call("GET", "/api/v2/jobs/\(single.id)")).space == 2)
        #expect(try readInto(Job.self, await call("DELETE", "/api/v2/jobs/\(single.id)")).status == .canceled)
        #expect(await call("DELETE", "/api/v2/jobs/\(single.id)").status == 409)
        #expect(await call("GET", "/api/v2/jobs/job-9999").status == 404)
        #expect(await call("GET", "/api/v2/jobs", token: "wrong").status == 401)
    }

    /// `enqueue_dvds` / `POST /jobs/enqueue`: a probe only counts, then all DVD titles; a second call creates
    /// nothing more; a limit outside 1...500 is an error.
    @Test func enqueue() async throws {
        let k = Catalog()
        let probe = try await k.enqueue(Enqueue(probe: true))
        #expect(probe.probe && probe.possible >= 1 && probe.new == probe.possible && probe.remaining == 0 && probe.title.allSatisfy { $0.jobId == nil })
        #expect(probe.messageCode == "enqueue_dry_run" && probe.movies + probe.episodes == probe.title.count)
        #expect(await k.jobList().items.filter { $0.kind == .convertVideo }.isEmpty)
        let r = ExampleRest(catalog: k, token: "secret")
        let a = await r.process(HTTPRequest(method: "POST", path: "/api/v2/jobs/enqueue?probe=1", header: ["Authorization": "Bearer secret"]))
        #expect(a.status == 200)
        let b = await r.process(HTTPRequest(method: "POST", path: "/api/v2/jobs/enqueue", header: ["Authorization": "Bearer secret", "Content-Type": "application/json"],
                                              body: Data(#"{"cap": 1, "parameter": {"crf": 20}}"#.utf8)))
        #expect(b.status == 201)
        let e = try JSONValue.readInto(b.body ?? Data()).asValue(EnqueueResult.self)
        #expect(e.new == 1 && e.title.count == 1 && e.title[0].jobId != nil && e.remaining == probe.possible - 1 && e.messageCode == "enqueue_result")
        #expect(await k.job(e.title[0].jobId!)?.parameter?["crf"] == 20)
        let rest = try await k.enqueue(Enqueue())
        #expect(rest.new == probe.possible - 1 && rest.remaining == 0)
        #expect(try await k.enqueue(Enqueue()).new == 0)
        #expect(await Self.code { _ = try await k.enqueue(Enqueue(limit: 501)) } == "invalid_request")
    }

    /// `create_jobs` as on the server: a DVD title gets a job, a title without a DVD is listed with
    /// a reason in `rejected`, a second batch creates nothing twice; wrong inputs are errors.
    @Test func batchLikeAtServer() async throws {
        let k = Catalog()
        let r = try await k.batchCreate(.init(kind: .convertVideo, titleIds: ["tit-0004", "tit-0001", "tit-0004", "tit-9999"]))
        #expect(r.new == 1 && r.items.map(\.titleId) == ["tit-0004"])
        #expect(r.rejected.map(\.titleId) == ["tit-0001", "tit-9999"])
        #expect(r.rejected.map(\.reasonCode) == ["convert_video_only_dvd", "title_unknown"])
        let two = try await k.batchCreate(.init(kind: .convertVideo, titleIds: ["tit-0004"]))
        #expect(two.new == 0 && two.items.first?.id == r.items.first?.id)
        #expect(await k.jobList().items.filter { $0.kind == .convertVideo }.count == 1)
        #expect(await Self.code { _ = try await k.batchCreate(.init(kind: .convertVideo)) } == "invalid_request")
        #expect(await Self.code { _ = try await k.batchCreate(.init(kind: .convertVideo, titleIds: ["tit-0004"], seriesId: "ser-1")) } == "invalid_request")
        #expect(await Self.code { _ = try await k.batchCreate(.init(kind: .scan, titleIds: ["tit-0004"])) } == "invalid_request")
        #expect(await Self.code { _ = try await k.batchCreate(.init(kind: .convertVideo, seriesId: "ser-doesnotexist")) } == "not_found")
        // series without DVD episodes: every episode rejected, in playing order
        let series = try #require(await k.series().first)
        let s = try await k.batchCreate(.init(kind: .convertVideo, seriesId: series.id))
        #expect(s.new == 0 && s.rejected.count == series.episodes)
    }

    @Test func cancelAndDeadline() async throws {
        let k = Catalog()
        let a = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0007", target: .init(frameRate: 50)))
        // frame_rate_max 30 is not enough
        let weak = JobClaim(supports: .init(kinds: [.smooth], frameRateMax: 30))
        #expect(await k.fetchJob(weak, editor: "tok-a") == nil)
        // an HD converter gets no UHD job
        let hd = JobClaim(supports: .init(kinds: [.smooth], resolutionMax: Resolution(width: 1920, height: 1080)))
        #expect(await k.fetchJob(hd, editor: "tok-b") == nil)
        let b = try await k.breakFrom(a.id)
        #expect(b.status == .canceled)
        #expect(await Self.code { _ = try await k.breakFrom(a.id) } == "job_finished")
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .running), editor: "tok-a") } == "job_finished")
    }

    @Test func resultUpload() async throws {
        let k = Catalog()
        let a = try await k.createJobOn(.init(kind: .smooth, fileId: "dat-0007", target: .init(frameRate: 59.94)))
        _ = try #require(await k.fetchJob(mac, editor: "tok-mac"))
        // done without result, foreign converter, empty file
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .done), editor: "tok-mac") } == "invalid_request")
        #expect(await Self.code { _ = try await k.takeResult(a.id, size: 10, editor: "tok-pi") } == "job_not_assigned")
        #expect(await Self.code { _ = try await k.takeResult(a.id, size: 0, editor: "tok-mac") } == "invalid_request")
        // upload twice: the second replaces the first
        let first = try await k.takeResult(a.id, size: 1000, editor: "tok-mac")
        let d = try await k.takeResult(a.id, size: 1000, editor: "tok-mac")
        #expect(await k.files[first.id] == nil && first.id != d.id)
        #expect(d.origin == .converter && d.derivedFrom == "dat-0007")
        #expect(d.locations.first?.path == "Filme/UHD_0012/.umwandlungen/UHD_0012 [60 fps].mp4")  // language-check: german-data (example data and conversions folder)
        #expect(await k.job(a.id)?.status == .running, "running until reported done")
        #expect(await Self.code { _ = try await k.reportJob(a.id, .init(status: .done, resultFileId: first.id), editor: "tok-mac") } == "invalid_request")
        let f = try await k.reportJob(a.id, .init(status: .done, resultFileId: d.id), editor: "tok-mac")
        #expect(f.status == .done && f.resultFileId == d.id)
        #expect(await k.existing["tit-0006"]?.variants.contains(d.id) == true)
        #expect(await Self.code { _ = try await k.takeResult(a.id, size: 10, editor: "tok-mac") } == "job_finished")
    }

    // MARK: Negotiation

    @Test func upfrontChoosesSmoothedVariant() async throws {
        let k = Catalog()
        let r = try await k.handleFrom(titleID: "tit-0001", deviceID: "ger-living-room")
        #expect(r.offers.map(\.fileId) == ["dat-0008", "dat-0001", "dat-0002"])
        #expect(r.offers.first?.frameRate == 59.94)
        // English audio is missing from the 60p variant and comes from the audio file
        let en = try #require(r.offers.first?.audio?.first { $0.language == "eng" })
        #expect(en.fileId == "dat-0009" && en.url?.contains("/files/dat-0009/stream") == true)
        // the audio file itself is not an offer
        #expect(!r.offers.contains { $0.fileId == "dat-0009" })
    }

    /// Language codes in any form yield the same offer, the response names ISO 639-2/B.
    @Test func languageCodesEveryForm() async throws {
        let k = Catalog()
        var results: [[String]] = []
        for form in [["en"], ["eng"], ["EN-us"], ["en_GB"]] {
            let r = try await k.handleFrom(titleID: "tit-0006", capabilities: ExampleData.appleTV, languages: form)
            results.append(r.offers.flatMap { $0.limitations?.map(\.code.rawValue) ?? [] })
            let all = r.offers.flatMap { ($0.audio ?? []).compactMap(\.language) + ($0.subtitles ?? []).compactMap(\.language) }
            #expect(all.allSatisfy { $0.count == 3 }, "\(form): \(all)")
        }
        #expect(Set(results).count == 1)
        #expect(results.first?.contains("language") == true)   // English only as DTS-HD, which Apple TV cannot do
        let de = try await k.handleFrom(titleID: "tit-0006", capabilities: ExampleData.appleTV, languages: ["deu"])
        #expect(!de.offers.contains { $0.limitations?.contains { $0.code == .language } == true })
    }

    @Test func preferredRateAndWithoutSmoothing() async throws {
        let k = Catalog()
        // preferred 24p: the original stays in front
        let w = try await k.handleFrom(titleID: "tit-0001", capabilities: ExampleData.appleTV, languages: ["de"], frameRate: 23.976)
        #expect(w.offers.first?.fileId == "dat-0001")
        // live (device smooths itself): no preference
        var live = ExampleData.appleTV
        live.frameRateSmoothing = .live
        #expect(try await k.handleFrom(titleID: "tit-0001", capabilities: live, languages: ["de"]).offers.first?.fileId == "dat-0001")
        // frame_rate_max 30: 60p variant rejected with reason frame_rate
        var old = ExampleData.appleTV
        old.frameRateMax = 30
        let r = try await k.handleFrom(titleID: "tit-0001", capabilities: old, languages: ["de"])
        let fromPoint = try #require(r.rejected.first { $0.fileId == "dat-0008" })
        #expect(fromPoint.reasons.map(\.code) == [.frameRate])
    }

    @Test func upfrontWithoutVariantSuggestsSmoothBefore() async throws {
        let k = Catalog()
        // UHD MKV has no smoothed variant yet
        let r = try await k.handleFrom(titleID: "tit-0006", capabilities: ExampleData.appleTV, languages: ["de", "en"])
        #expect(r.suggestion?.action == .requestSmoothing)
        #expect(r.suggestion?.job?.kind == .smooth)
        #expect(r.suggestion?.job?.target?.frameRate == 59.94)
    }

    // MARK: Events

    @Test func eventGap() async throws {
        let k = Catalog()
        let a = await k.lastEventID
        #expect(await k.events(after: a) == [])
        _ = await k.reportFromOutside(.titleChanged, ["title_id": "tit-0001"])
        #expect(await k.events(after: a)?.count == 1)
        #expect(await k.events(after: "1") == nil, "too old: gap")
        #expect(await k.events(after: "abc") == nil)
    }

    // MARK: MCP

    @Test func toolJobCreateSmooth() async throws {
        let k = Catalog()
        let w = try #require(Tools.all(k).first { $0.name == "create_job" })
        let kind = w.inputSchema["properties"]?["kind"]?["enum"]?.list?.compactMap { $0.text } ?? []
        #expect(kind.contains("smooth") && kind.contains("convert_audio"))
        #expect(w.inputSchema["properties"]?["target"]?["properties"]?["frame_rate"] != nil)
        #expect(w.inputSchema["properties"]?["target"]?["properties"]?["tracks"] != nil)
    }
}
