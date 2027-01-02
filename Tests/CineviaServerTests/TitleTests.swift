import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

private typealias H = HTTPTests

private let home = FileManager.default.homeDirectoryForCurrentUser.path
private let movieFile = TestMedia.loose + "/h264_aac.mkv"
private let hdrFile = TestMedia.loose + "/hevc10_hdr10_ac3_aac_eac3.mkv"
private let ffmpeg = testTool("ffmpeg")

/// Send JSON (PUT/POST) with a custom token.
private func sendMessage(_ u: H.Environment, _ method: String, _ path: String, _ json: String, token: String? = nil,
                    header: [String] = []) async throws -> H.Response {
    try await H.curl(u, path, ["-X", method, "-H", "content-type: application/json", "--data-binary", json,
                         "-H", "Authorization: Bearer \(token ?? u.token)"] + header.flatMap { ["-H", $0] }, register: false)
}

private func readInto<T: Decodable>(_ t: T.Type, _ a: H.Response) throws -> T { try WireProtocol.decoder.decode(t, from: Data(a.body)) }

@Suite("Titles: search, file name, tech", .timeLimit(.minutes(3)))
struct TitleUnitTests {
    @Test func wordsAndSearch() {
        #expect(Search.words("Amélie (2001)") == ["amelie", "2001"])
        #expect(Search.words("Die Brücke am Fluss") == ["die", "bruecke", "am", "fluss"])   // language-check: german-data
        #expect(Search.sort("The Divide") == "divide")
    }

    @Test func titleFromFilename() {
        let d = Catalog.identity(fromFilename: "Dune (2021).mkv")
        #expect(d.title == "Dune" && d.year == 2021 && d.status == .open && d.origin == .filename)
        #expect(d.evidence.map(\.field) == [.title, .year] && d.evidence.allSatisfy { $0.source == .filename && $0.matches == nil })
        #expect(Catalog.identity(fromFilename: "Blade Runner 2049 (2017).mkv").title == "Blade Runner 2049")
        let l = Catalog.identity(fromFilename: "the-loved-ones.img")
        #expect(l.title == "the-loved-ones" && l.year == nil)
        #expect(Catalog.identity(fromFilename: "Film [1999].mkv").year == 1999)
        #expect(Catalog.identity(fromFilename: "1917.mkv").title == "1917")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrFile)))
    func techFromMatroska() async throws {
        let e = try await TechnicalReader.readInto(path: hdrFile, size: StreamTechTests.size(hdrFile))
        let t = e.tech
        #expect(e.kind == .mkv && t.container == .mkv && t.chapterCount == 3 && abs((t.duration ?? 0) - 30.03) < 0.01)
        #expect(t.video == Tech.Video(codec: .hevc, profile: "main10", width: 1920, height: 1080, frameRate: 23.976, interlaced: false, hdr: [.hdr10],
                                         displayWidth: 1920, displayHeight: 1080, aspectRatio: "16:9"), "\(String(describing: t.video))")
        #expect(t.audio.map(\.codec) == [.ac3, .aac, .eac3] && t.audio.map(\.channels) == [6, 2, 2])
        #expect(t.audio.map(\.language) == ["ger", "eng", "fre"])
        #expect(t.subtitles.map(\.format) == [.srt] && t.subtitles[0].language == "ger")
        #expect(t.bitrate.map { $0 > 6_000_000 && $0 < 7_500_000 } == true)
    }

    /// The same file as MP4 (remuxed with ffmpeg): same tech as from Matroska, without subtitles.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrFile) && ffmpeg != nil))
    func techFromMP4() async throws {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("mp4-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        let target = v + "/Film.mp4"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-i", hdrFile, "-map", "0:v", "-map", "0:a", "-c", "copy", "-tag:v", "hvc1", "-movflags", "+faststart", target]
        try await p.runLet()
        #expect(p.terminationStatus == 0)
        let size = try FileManager.default.attributesOfItem(atPath: target)[.size] as! UInt64
        let e = try await TechnicalReader.readInto(path: target, size: size)
        let t = e.tech
        #expect(e.kind == .mp4 && t.container == .mp4 && abs((t.duration ?? 0) - 30.03) < 0.05)
        #expect(t.video == Tech.Video(codec: .hevc, profile: "main10", width: 1920, height: 1080, frameRate: 23.976, hdr: [.hdr10],
                                         displayWidth: 1920, displayHeight: 1080, aspectRatio: "16:9"), "\(String(describing: t.video))")
        #expect(t.audio.map(\.codec) == [.ac3, .aac, .eac3] && t.audio.map(\.language) == ["ger", "eng", "fre"])
        #expect(t.audio.map(\.track) == [2, 3, 4] && t.subtitles.isEmpty)
        #expect(TechnicalReader.mp4AudioCodec("mlpa", nil) == .truehd && TechnicalReader.mp4VideoCodec("dvh1") == .hevc)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: home + "/Testdaten/the-loved-ones.img")))   // language-check: german-data
    func techFromBlurayDiscImage() async throws {
        let p = home + "/Testdaten/the-loved-ones.img"   // language-check: german-data
        let size = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
        let e = try await TechnicalReader.readInto(path: p, size: size)
        let t = e.tech
        #expect(e.kind == .img && e.playlist == "00002.mpls" && t.container == .img)
        #expect(t.playlist?.name == "00002.mpls" && t.playlist?.number == 2 && t.chapterCount == 17)
        #expect(abs((t.duration ?? 0) - 5045.874) < 0.01)
        #expect(t.video?.width == 1920 && t.video?.height == 1080 && t.video?.hdr == [.sdr])
        #expect(!t.audio.isEmpty && t.audio.allSatisfy { $0.language?.count == 3 })
        print("the-loved-ones:", String(decoding: try WireProtocol.encoder.encode(t), as: UTF8.self))
    }

    /// Transport streams (server session 17): H.264 from the pixel aspect ratio in the VUI
    /// (720x576 at 16:9 carries 64:45), MPEG-2 from aspect_ratio_information (4:3).
    @Test(.enabled(if: ffmpeg != nil))
    func displayFromTransportStream() async throws {
        for (codec, aspect, width, name) in [("libx264", "16:9", 1024, "16:9"), ("mpeg2video", "4:3", 768, "4:3")] {
            let path = NSTemporaryDirectory() + "display-\(UUID().uuidString).ts"
            defer { try? FileManager.default.removeItem(atPath: path) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-t", "1", "-c:v", codec,
                           "-aspect", aspect, "-f", "mpegts", path]
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0, codec == "libx264" { continue }   // ffmpeg without libx264
            let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! UInt64
            let v = try await TechnicalReader.readInto(path: path, size: size).tech.video
            #expect(v?.width == 720 && v?.displayWidth == width && v?.displayHeight == 576 && v?.aspectRatio == name,
                    "\(codec): \(String(describing: v))")
        }
    }

    /// DVD size at 16:9 (like a result of convert_video): stored 720x576, displayed 1024x576.
    @Test(.enabled(if: ffmpeg != nil))
    func displayFromMatroska() async throws {
        let path = NSTemporaryDirectory() + "display-\(UUID().uuidString).mkv"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-t", "1", "-c:v", "mpeg2video",
                       "-aspect", "16:9", "-f", "matroska", path]
        try p.run()
        p.waitUntilExit()
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! UInt64
        let v = try await TechnicalReader.readInto(path: path, size: size).tech.video
        #expect(v?.width == 720 && v?.height == 576 && v?.displayWidth == 1024 && v?.displayHeight == 576 && v?.aspectRatio == "16:9",
                "\(String(describing: v))")
        var w = Tech.Video(codec: .h264, width: 1920, height: 800)
        w.display(width: 1920, height: 800)
        #expect(w.aspectRatio == "2.40:1")
        w.display(width: 1000, height: 700)
        #expect(w.aspectRatio == "1.43:1")
    }

    /// Real movies from ~/Testdaten/movies, as soon as kopie.log reports them as finished; without any the test is skipped.   // language-check: german-data
    static let realMovies: [String] = {
        let folder = home + "/Testdaten/movies"   // language-check: german-data
        let log = (try? String(contentsOfFile: folder + "/kopie.log", encoding: .utf8)) ?? ""   // language-check: german-data
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".mkv") && log.contains("fertig: \($0)") }   // language-check: german-data
            .sorted().map { folder + "/" + $0 }
    }()

    @Test(.enabled(if: !realMovies.isEmpty, "no finished real movies in ~/Testdaten/movies"))   // language-check: german-data
    func techRealMovies() async throws {
        for p in Self.realMovies {
            let n = (p as NSString).lastPathComponent
            let size = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
            let t = try await TechnicalReader.readInto(path: p, size: size).tech
            #expect(t.video != nil && !t.audio.isEmpty && (t.duration ?? 0) > 3600, "\(n)")
            print("\(n):", String(decoding: try WireProtocol.encoder.encode(t), as: UTF8.self))
        }
    }
}

@Suite("Titles and jobs end to end", .serialized, .timeLimit(.minutes(3)))
struct TitleHTTPTests {
    static func movie(_ q: String) throws {
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: movieFile, toPath: q + "/Film (2020).mkv")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: movieFile)))
    func titleIdentityAndSidecar() async throws {
        try await H.withServer(source: Self.movie) { u in
            let list = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?search=flim"))   // typo
            #expect(list.total == 1 && list.items.first?.title == "Film" && list.items.first?.year == 2020)
            #expect(list.items.first?.relevance != nil && list.items.first?.available == true)
            #expect(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?search=nothing")).total == 0)
            #expect(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?status=confirmed")).total == 0)
            #expect(try await H.curl(u, "/api/v2/titles?limit=0").status == 400)
            let tid = try #require(list.items.first?.id)

            let g = try await H.curl(u, "/api/v2/titles/\(tid)")
            let t = try readInto(Title.self, g)
            let etag = try #require(g.header["etag"])
            #expect(t.identity.status == .open && t.identity.origin == .filename && t.variants.count == 1)
            let f = t.variants[0]
            #expect(f.role == .original && f.kind == .mkv && f.tech.video?.codec == .h264 && f.tech.video?.frameRate == 25)
            #expect(f.tech.audio.map(\.codec) == [.aac] && f.locations[0].path == "Film (2020).mkv" && f.locations[0].reachable)
            #expect(try await H.curl(u, "/api/v2/titles/\(tid)", ["-H", "If-None-Match: \(etag)"]).status == 304)
            #expect(try readInto(File.self, try await H.curl(u, "/api/v2/files/\(f.id)")) == f)
            #expect(try await H.curl(u, "/api/v2/titles/tit-999").status == 404)
            #expect(try await H.curl(u, "/api/v2/files/dat-999").status == 404)

            // Missing the manage permission
            let (_, reader) = try u.services.access.create(name: "Reader", permissions: [.read], now: Posix.now)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"tmdb_id": 1}"#, token: reader).status == 403)

            // Setting tmdb_id: suggestion. With an old ETag: 412.
            let v = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"tmdb_id": 38541, "original_title": "Film O"}"#,
                               header: ["If-Match: \(etag)"])
            #expect(try v.status == 200 && (try readInto(Identity.self, v).status) == .suggestion && v.header["etag"] != etag)
            let old = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"year": 2021}"#, header: ["If-Match: \(etag)"])
            #expect(try old.status == 412 && (try readInto(Problem.self, old).code) == .etagStale)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"year": 3000}"#).status == 400)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"wikidata_id": "X1"}"#).status == 400)

            // Confirming locks; afterwards only with locked=false
            let b = try readInto(Identity.self, try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"status": "confirmed", "note": "checked"}"#))
            #expect(b.status == .confirmed && b.locked && b.lockedBy == "Test" && b.lockedAt != nil && b.origin == .user)
            #expect(b.evidence.contains { $0.source == .user && $0.value == "checked" })
            let too = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"title": "Other"}"#)
            #expect(try too.status == 409 && (try readInto(Problem.self, too).code) == .titleLocked)
            let k = try readInto(Identity.self, try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity",
                                                          #"{"locked": false, "title": "The Movie", "status": "confirmed", "original_title": null}"#))
            // locked=false and confirmed: stays unlocked ("unless explicitly locked: false")
            #expect(k.title == "The Movie" && !k.locked && k.status == .confirmed && k.originalTitle == nil && k.tmdbId == 38541, "\(k)")
            let againToo = try readInto(Identity.self, try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/identity", #"{"status": "confirmed"}"#))
            #expect(againToo.locked)
            #expect(try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles?status=confirmed")).items.map(\.title) == ["The Movie"])

            // Sidecar next to the file, in the form with the list `title`
            let sc = try #require(try SidecarPerFile.readFile(for: u.base + "/source/Film (2020).mkv"))
            #expect(sc.title.count == 1 && sc.title[0].titleId == tid && sc.title[0].identity == againToo && sc.file.paths == ["Film (2020).mkv"])
            #expect(sc.file.kind == .mkv && sc.title[0].duration.map { abs($0 - 30.021) < 0.01 } == true)
            #expect(sc.file.tech?.video != nil && sc.file.tech?.duration == sc.title[0].duration)

            // Catalog lost: the title comes back from the sidecar, confirmed and locked
            let new = try Catalog(path: u.base + "/new.sqlite")
            let e = try await new.ingest(Catalog.sources(off: [u.base + "/source"]))
            #expect(e.titleNew == 4, "\(e)")   // Film and the three files from withServer
            let again = try new.titleSearch(search: nil, status: [.confirmed], kind: nil, series: nil, limit: 10, fromPoint: 0,
                                             reachable: new.reachability()).items
            #expect(again.map(\.title) == ["The Movie"])
        }
    }

    /// Smoothing from start to end: create, claim, report, upload the result (wrong, then right),
    /// done; plus the events in the stream.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: movieFile) && ffmpeg != nil))
    func smoothAndConvertAudio() async throws {
        try await H.withServer(source: Self.movie) { u in
            let dat = try #require(u.ids["Film (2020).mkv"])
            let title = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles")).items[0].id

            // Event stream in the background
            let stream = u.base + "/stream.txt"
            let sse = Process()
            sse.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            sse.arguments = ["-s", "-N", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", "120",
                             "-H", "Authorization: Bearer \(u.token)", "-o", stream, u.url("/api/v2/events?types=job.,title.")]
            try sse.run()
            // act only once the stream is open (first line from the server); under full load this took
            // longer than the former fixed 0.5 s, and 12 s of capture ended before the events
            func streamContains(_ t: String, seconds: Double) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end && sse.isRunning {
                    if (try? String(contentsOfFile: stream, encoding: .utf8))?.contains(t) == true { return true }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return (try? String(contentsOfFile: stream, encoding: .utf8))?.contains(t) == true
            }
            #expect(await streamContains(" events", seconds: 30))

            // Create
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "conversion", "file_id": "\#(dat)"}"#).status == 400)
            let noAudio = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "file_id": "\#(dat)", "target": {"audio": "flac"}}"#)
            #expect(try noAudio.status == 400 && (try readInto(Problem.self, noAudio).detail?.contains("DTS") == true))
            let audio = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "convert_audio", "title_id": "\#(title)", "target": {"audio": "flac"}, "parameter": {"tracks": [2]}}"#)
            #expect(audio.status == 201)
            let a = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)"}"#)
            #expect(a.status == 201 && a.header["location"]?.hasPrefix("/api/v2/jobs/job-") == true)
            let job = try readInto(Job.self, a)
            #expect(job.status == .waiting && job.parameter?["frame_rate"] == 60 && job.target?.video == .hevc && job.target?.container == .mp4 && job.titleId == title)
            let duplicate = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)"}"#)
            #expect(try duplicate.status == 200 && (try readInto(Job.self, duplicate).id) == job.id)
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "parameter": {"frame_rate": 25}}"#).status == 400)
            let all = try readInto(Listing<Job>.self, try await H.curl(u, "/api/v2/jobs?status=waiting"))
            let audioID = try readInto(Job.self, audio).id
            #expect(all.items.map(\.id) == [job.id, audioID])   // newest first

            // Claim: only with the convert permission; without a matching codec 204 after the wait; with supports.kinds only those kinds
            let (_, converter) = try u.services.access.create(name: "Converter Mac", permissions: [.read, .play, .convert], now: Posix.now)
            let (_, other) = try u.services.access.create(name: "Second", permissions: [.convert], now: Posix.now)
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264"]}}"#, token: try u.services.access.create(name: "x", permissions: [.read], now: Posix.now).1).status == 403)
            let nothing = try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["av1"]}}"#, token: converter)
            #expect(nothing.status == 204)
            #expect(try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264"], "kinds": ["convert_audio"]}}"#, token: converter).status == 204)
            let audioFetched = try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264"], "audio": ["flac"], "kinds": ["convert_audio"]}}"#, token: other)
            #expect(try audioFetched.status == 200 && (try readInto(Job.self, audioFetched).id) == (try readInto(Job.self, audio).id))
            let fetched = try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["h264", "hevc"]}, "deadline": 600}"#, token: converter)
            #expect(fetched.status == 200)
            let g = try readInto(Job.self, fetched)
            #expect(g.id == job.id && g.status == .running && g.editor == "Converter Mac" && g.startedAt != nil)

            // Report
            let path = "/api/v2/jobs/\(g.id)"
            #expect(try await sendMessage(u, "PUT", path + "/progress", #"{"status": "running", "progress": 0.5}"#, token: other).status == 409)
            let half = try readInto(Job.self, try await sendMessage(u, "PUT", path + "/progress", #"{"status": "running", "progress": 0.5, "message": "60 fps"}"#, token: converter))
            #expect(half.progress == 0.5 && half.message == "60 fps")
            #expect(try await sendMessage(u, "PUT", path + "/progress", #"{"status": "done"}"#, token: converter).status == 400)

            // Result: first with the wrong frame rate (rejected), then right, with a 64 MiB appendix for the backpressure
            func generate(_ rate: Int, _ target: String) async throws {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: ffmpeg!)
                p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=\(rate)", "-t", "1",
                               "-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "mp4", target]
                try await p.runLet()
                #expect(p.terminationStatus == 0)
            }
            let wrong = u.base + "/wrong.mp4", correct = u.base + "/correct.mp4"
            try await generate(25, wrong); try await generate(60, correct)
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: correct))
            h.seekToEndOfFile(); h.write(Data(count: 64 << 20)); try h.close()
            func high(_ file: String, _ token: String) async throws -> H.Response {
                try await H.curl(u, path + "/result", ["-T", file, "-H", "Authorization: Bearer \(token)"], register: false)
            }
            let rejected = try await high(wrong, converter)
            #expect(try rejected.status == 400 && (try readInto(Problem.self, rejected).detail?.contains("25") == true))
            #expect(try await high(wrong, other).status == 409)
            #expect(try await high(wrong, emptyToken(u)).status == 401)
            let part = u.base + "/source/.conversions"
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: part)) ?? []).isEmpty)   // rejected: nothing left behind

            let on = try await high(correct, converter)
            #expect(on.status == 201)
            let result = try readInto(File.self, on)
            #expect(result.role == .conversion && result.derivedFrom == dat && result.titleId == title && result.label == "60 fps")
            #expect(result.tech.video?.frameRate == 60 && result.locations[0].path == ".conversions/Film (2020) [60 fps].mp4")
            let size = try FileManager.default.attributesOfItem(atPath: correct)[.size] as! UInt64
            #expect(result.size == Int64(size))
            #expect(try await high(correct, converter).status == 400)   // already there

            let done = try readInto(Job.self, try await sendMessage(u, "PUT", path + "/progress", #"{"status": "done", "result_file_id": "\#(result.id)"}"#, token: converter))
            #expect(done.status == .done && done.resultFileId == result.id && done.progress == 1 && done.endedAt != nil)
            #expect(try await sendMessage(u, "PUT", path + "/progress", #"{"status": "running"}"#, token: converter).status == 409)

            let variants = try readInto(Listing<File>.self, try await H.curl(u, "/api/v2/titles/\(title)/variants")).items
            #expect(variants.map(\.role) == [.original, .conversion])
            // The result is in the sidecar, a new scan changes nothing, the stream delivers it
            let sc = try #require(try SidecarPerFile.readFile(for: u.base + "/source/.conversions/Film (2020) [60 fps].mp4"))
            #expect(sc.title.first?.titleId == title && sc.file.origin == .converter && result.origin == .converter)
            #expect(sc.file.conversion?.kind == .smooth && sc.file.conversion?.source == "Film (2020).mkv")
            #expect(sc.file.conversion?.parameter?["frame_rate"]?.number == 60 && sc.file.conversion?.converter != nil)
            #expect(sc.file.conversion?.generatedAt != nil)
            // The tech of the result is in the sidecar too (finding on the Pi: it was missing there)
            #expect(sc.file.tech?.video?.codec == .h264 && sc.file.tech?.video?.displayWidth != nil, "\(String(describing: sc.file.tech))")
            // The original stays without origin (= original)
            #expect(try SidecarPerFile.readFile(for: u.base + "/source/Film (2020).mkv")?.file.origin == nil)
            let e = try await u.services.catalog.ingest(Catalog.sources(off: [u.base + "/source"]))
            #expect(e.titleNew == 0 && e.titleRemoved == 0)
            #expect(try await H.curl(u, "/api/v2/files/\(result.id)/stream", ["-r", "4-7"]).body == Array("ftyp".utf8))

            // Audio: result as a reference to a file the converter wrote next to the original
            let audioPath = "/api/v2/jobs/\(try readInto(Job.self, audio).id)"
            func reference(_ path: String, _ token: String) async throws -> H.Response {
                try await sendMessage(u, "PUT", audioPath + "/result", #"{"path": "\#(path)"}"#, token: token)
            }
            let beside = u.base + "/source/Film (2020).flac.mkv"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-i", u.base + "/source/Film (2020).mkv", "-map", "0", "-c", "copy", "-c:a:0", "flac", "-f", "matroska", beside + ".part"]
            try await p.runLet()
            #expect(p.terminationStatus == 0)
            for (wrongPath, part) in [("../Film (2020).flac.mkv", "."), ("/Film (2020).flac.mkv", "relative"), ("Sub/Film (2020).flac.mkv", "folder"),
                                         ("Film (2020).flac.mp4", ".mkv"), ("Film (2020).mkv", "already"), ("Film (2020).other.mkv", "is not in")] {
                let r = try await reference(wrongPath, other)
                #expect(try r.status == 400 && (try readInto(Problem.self, r).detail?.contains(part) == true), "\(wrongPath): \(String(decoding: r.body, as: UTF8.self))")
            }
            #expect(try await reference("Film (2020).flac.mkv", converter).status == 409)   // belongs to the other one
            let audioOn = try await reference("Film (2020).flac.mkv", other)
            #expect(audioOn.status == 201, "\(String(decoding: audioOn.body, as: UTF8.self))")
            let audioResult = try readInto(File.self, audioOn)
            #expect(audioResult.role == .conversion && audioResult.label == "Audio FLAC" && audioResult.locations[0].path == "Film (2020).flac.mkv")
            #expect(audioResult.tech.audio.map(\.codec) == [.flac])
            #expect(FileManager.default.fileExists(atPath: beside) && !FileManager.default.fileExists(atPath: beside + ".part"))
            #expect(try await sendMessage(u, "PUT", audioPath + "/progress", #"{"status": "done"}"#, token: other).status == 200)
            let afterScan = try await u.services.catalog.ingest(Catalog.sources(off: [u.base + "/source"]))
            #expect(afterScan.titleNew == 0 && afterScan.titleRemoved == 0)
            #expect(try readInto(Listing<File>.self, try await H.curl(u, "/api/v2/titles/\(title)/variants")).items.map(\.role) == [.original, .conversion, .conversion])
            #expect(try await sendMessage(u, "PUT", audioPath + "/progress", #"{"status": "done", "result_path": "x.mkv"}"#, token: other).status == 409)   // already done

            // Smoothing to 50: done with result_path (protocol 3, optional route) instead of an upload
            let fifty = try readInto(Job.self, try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "parameter": {"frame_rate": 50}}"#))
            #expect(fifty.target?.container == .mp4)
            #expect(try readInto(Job.self, try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["hevc"], "kinds": ["smooth"]}}"#, token: converter)).id == fifty.id)
            try await generate(50, u.base + "/source/Film (2020).50p.mp4.part")
            let report = "/api/v2/jobs/\(fifty.id)/progress"
            #expect(try await sendMessage(u, "PUT", report, #"{"status": "running", "result_path": "Film (2020).50p.mp4"}"#, token: converter).status == 400)
            let besideResult = try await sendMessage(u, "PUT", report, #"{"status": "done", "result_path": "../Film (2020).50p.mp4"}"#, token: converter)
            #expect(try besideResult.status == 400 && (try readInto(Problem.self, besideResult).detail?.contains("result_path") == true))
            let withPath = try await sendMessage(u, "PUT", report, #"{"status": "done", "result_path": "Film (2020).50p.mp4", "message": "Done"}"#, token: converter)
            #expect(withPath.status == 200, "\(String(decoding: withPath.body, as: UTF8.self))")
            let a50 = try readInto(Job.self, withPath)
            #expect(a50.status == .done && a50.resultFileId != nil)
            let d50 = try readInto(File.self, try await H.curl(u, "/api/v2/files/\(a50.resultFileId ?? "")"))
            #expect(d50.label == "50 fps" && d50.tech.video?.frameRate == 50 && d50.locations[0].path == "Film (2020).50p.mp4")

            // Finding of the self-check: error with message_code and message_values, both in the job
            let gp = try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "parameter": {"frame_rate": 30}}"#)
            let checked = try readInto(Job.self, gp)
            #expect(try readInto(Job.self, try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["hevc"], "kinds": ["smooth"]}}"#, token: converter)).id == checked.id)
            let finding = #"{"status": "error", "message": "Self-check of the result: 1 finding: seam 1", "message_code": "result_inconsistent", "message_values": {"count": 1, "details": [{"kind": "gap", "seam": 1}]}}"#
            let fa = try await sendMessage(u, "PUT", "/api/v2/jobs/\(checked.id)/progress", finding, token: converter)
            let failure = try readInto(Job.self, fa)
            #expect(failure.status == .failure && failure.messageCode == "result_inconsistent" && failure.messageValues?["details"]?.list?.first?["seam"] == 1)
            let w = try await H.curl(u, "/api/v2/jobs/\(checked.id)")
            let again = try readInto(Job.self, w)
            #expect(again.messageCode == "result_inconsistent" && again.messageValues?["count"] == 1 && again.message?.hasPrefix("Self-check") == true)
            // an invalid code is dropped, the text stays
            let odd = try readInto(Job.self, try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "parameter": {"frame_rate": 40}}"#))
            _ = try await sendMessage(u, "POST", "/api/v2/jobs/claim", #"{"supports": {"video": ["hevc"], "kinds": ["smooth"]}}"#, token: converter)
            let k = try readInto(Job.self, try await sendMessage(u, "PUT", "/api/v2/jobs/\(odd.id)/progress", #"{"status": "error", "message": "x", "message_code": "Not Valid"}"#, token: converter))
            #expect(k.message == "x" && k.messageCode == nil)

            // Cancel
            let new = try readInto(Job.self, try await sendMessage(u, "POST", "/api/v2/jobs", #"{"kind": "smooth", "file_id": "\#(dat)", "target": {"frame_rate": 48}}"#))
            #expect(new.parameter?["frame_rate"] == 48)   // target.frame_rate as in protocol 3
            #expect(try readInto(Job.self, try await H.curl(u, "/api/v2/jobs/\(new.id)", ["-X", "DELETE"])).status == .canceled)
            #expect(try await H.curl(u, "/api/v2/jobs/\(new.id)", ["-X", "DELETE"]).status == 409)

            _ = await streamContains(": alive", seconds: 60)   // wait for the heartbeat, then stop
            await sse.stop()
            let text = try String(contentsOfFile: stream, encoding: .utf8)
            #expect(text.contains("event: job.changed") && text.contains("\"status\":\"done\""))
            #expect(text.contains("event: title.changed") && text.contains(": alive"))
            #expect(!text.contains("match."))   // filtered
            // Catching up with Last-Event-ID: everything after the first event; too old yields stream.gap
            let ids = text.components(separatedBy: "\n").filter { $0.hasPrefix("id: ") }.map { String($0.dropFirst(4)) }
            #expect(ids.count >= 5 && ids == ids.sorted { UInt64($0)! < UInt64($1)! })
            // Stream in the background and wait for the event instead of `curl --max-time 2` (too short under load,
            // like DeviceTests). The catch-up arrives in one block right after the header.
            let after = try MediaStream(u, token: u.token, path: "/api/v2/events?types=job.", header: ["Last-Event-ID: \(ids[0])"], seconds: 60)
            #expect(await after.waitFor({ after.text.contains("event: job.changed") }, seconds: 30))
            let afterText = after.text
            #expect(afterText.contains("id: \(ids[1])") || afterText.contains("event: job.changed"))
            #expect(!afterText.contains("id: \(ids[0])\n"))
            await after.closeHandle()
            let gap = try MediaStream(u, token: u.token, header: ["Last-Event-ID: 5"], seconds: 60)
            #expect(await gap.waitFor({ gap.text.contains("event: stream.gap") }, seconds: 30))
            await gap.closeHandle()
        }
    }

    private func emptyToken(_ u: H.Environment) -> String { "mh1_wrong" }
}

@Suite("Check reports over HTTP", .serialized, .timeLimit(.minutes(3)))
struct CheckReportHTTPTests {
    static let report = """
        {"file_id":"FILE","checked_at":"2026-11-08T19:42:00Z","check_plan":"1",
         "device":{"model":"Apple TV 4K (3. Generation)","kind":"tv"},
         "software":{"name":"Cinevia","version":"1.2.0 (412)","system":"tvOS 26.1","engine":"AVPlayer"},
         "levels":["inner"],"result":"RESULT","deviations":DEVIATIONS,"menus":"MENUS"}
        """

    static func text(_ file: String, result: String = "passed", deviations: String = "[]", menus: String = "not_checked",
                     at: String = "2026-11-08T19:42:00Z") -> String {
        report.replacing("FILE", with: file).replacing("RESULT", with: result).replacing("DEVIATIONS", with: deviations)
            .replacing("MENUS", with: menus).replacing("2026-11-08T19:42:00Z", with: at)
    }

    @Test func reportReplaceRead() async throws {
        try await H.withServer(source: { q in try writeFile(q + "/Film (2020).mkv", [1, 2, 3]) }) { u in
            let list = try readInto(SearchResult.self, try await H.curl(u, "/api/v2/titles"))
            let tid = try #require(list.items.first?.id)
            let t = try readInto(Title.self, try await H.curl(u, "/api/v2/titles/\(tid)"))
            let did = try #require(t.variants.first?.id)
            #expect(t.lastCheck == nil)
            #expect(try readInto([String: [CheckReport]].self, try await H.curl(u, "/api/v2/titles/\(tid)/check-reports"))["items"] == [])

            let a = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports", Self.text(did))
            #expect(a.status == 201 && a.header["location"] == "/api/v2/titles/\(tid)/check-reports")
            let b = try readInto(CheckReport.self, a)
            #expect(b.id?.hasPrefix("pb-") == true && b.titleId == tid)
            // same key: replaced, same ID
            let c = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports",
                               Self.text(did, result: "deviations", deviations: #"[{"feature":"frame_rate","nominal":23.976,"actual":59.94}]"#,
                                         at: "2026-11-09T08:00:00Z"))
            let cb = try readInto(CheckReport.self, c)
            #expect(c.status == 200 && cb.id == b.id)
            // other model: second report
            let d = try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports",
                               Self.text(did, at: "2026-11-07T10:00:00Z").replacing("(3. Generation)", with: "(2. Generation)"))
            #expect(d.status == 201)
            let all = try readInto([String: [CheckReport]].self, try await H.curl(u, "/api/v2/titles/\(tid)/check-reports"))["items"] ?? []
            #expect(all.count == 2 && all[0].result == .deviations && all[1].device.model == "Apple TV 4K (2. Generation)")
            let filtered = try readInto([String: [CheckReport]].self,
                                     try await H.curl(u, "/api/v2/titles/\(tid)/check-reports?model=Apple%20TV%204K%20(2.%20Generation)"))["items"]
            #expect(filtered?.count == 1)
            let new = try readInto(Title.self, try await H.curl(u, "/api/v2/titles/\(tid)"))
            #expect(new.lastCheck == CheckSummary(reportId: b.id!, fileId: did, checkedAt: "2026-11-09T08:00:00Z",
                                                       model: "Apple TV 4K (3. Generation)", result: .deviations))

            // rules: 400
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports", Self.text(did, menus: "passed")).status == 400)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports", Self.text(did, result: "deviations")).status == 400)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports",
                               Self.text(did, deviations: #"[{"feature":"x","nominal":1,"actual":2}]"#)).status == 400)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/\(tid)/check-reports", Self.text("dat-999")).status == 400)
            #expect(try await sendMessage(u, "PUT", "/api/v2/titles/tit-999/check-reports", Self.text(did)).status == 404)
        }
    }
}
