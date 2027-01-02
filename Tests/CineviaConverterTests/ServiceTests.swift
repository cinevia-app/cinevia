import CineviaMCP
import CineviaProtocol
import Foundation
import SocketHTTP
import Testing
@testable import cinevia_converter

private let ffmpeg = Subprocess.search("ffmpeg")
private let ffprobe = Subprocess.search("ffprobe")
private let curl = Subprocess.search("curl")!

/// Mock server: one job, one file; records claims, reports and results.
final class Dummy: @unchecked Sendable {
    let lock = NSLock()
    let token = "mh1_attrappe"   // language-check: german-data (token shared with CompanionAudioTests)
    var job: Job?
    /// The job claimed last (thumbnail: response to the image).
    var assign: Job?
    var file: File
    var original: Data
    /// Root of the source "on the server" (for the reference; in the test the same folder as the mount).
    var sourceRoot: String?
    var claims: [[String: Any]] = []
    var messages: [JobMessage] = []
    var reference: String?
    var uploaded: Data?
    var streamFetches = 0
    /// From this report (running) on, 409: the server revokes the job.
    var revokeFrom: Int?
    var requests: [String] = []
    /// `GET /files/{id}/title-stream` (convert_video): content, requested ranges, callback per request.
    var titleStream = Data()
    /// Once after the response to `GET /files/{id}` (before the download): the test stops the server there.
    var afterFile: (@Sendable () -> Void)?
    var ranges: [String] = []
    var onTitleStream: (@Sendable (Int) -> Void)?
    /// Instead of the range, a different response for request n (503 during a move, 404 after deletion).
    var titleStreamDifferent: (@Sendable (Int) -> HTTPResponse?)?
    /// `GET /jobs/{id}` (work folder cleanup): status per job, missing = 404.
    var statuses: [String: JobStatus] = [:]
    /// `GET /jobs/{id}`: accepted result per job; `PUT .../progress`: 409 for these (another converter).
    var results: [String: String] = [:]
    /// `PUT .../result`: this response instead of accepting (server session 85: target not writable).
    var resultResponse: HTTPResponse?
    var foreign: Set<String> = []
    /// `recognize_subtitles`: schedule (`?format=images`), 503 this many times first (track is being read); images are `image-<number>`.
    var schedule: SubtitleImages?
    var schedule503 = 0
    var images: [String] = []

    init(job: Job, file: File, original: Data) {
        self.job = job; self.file = file; self.original = original
        statuses[job.id] = .waiting   // open: the work folder cleanup leaves it alone
    }

    func with<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    static func json<T: Encodable>(_ status: Int, _ w: T) -> HTTPResponse {
        HTTPResponse(status: status, header: [("Content-Type", "application/json")], content: .data(try! WireProtocol.encoder.encode(w)))
    }

    static func problem(_ status: Int, _ detail: String) -> HTTPResponse {
        json(status, Problem(status: status, code: "x", detail: detail))
    }

    func handle(_ a: HTTPRequest) async -> HTTPResponse {
        with { requests.append("\(a.method) \(a.path)") }
        guard a.header["authorization"] == "Bearer \(token)" else { return Self.problem(401, "Token missing") }
        switch (a.method, a.path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? a.path) {
        case ("POST", "/api/v2/jobs/claim"):
            return with {
                let o = (try? JSONSerialization.jsonObject(with: a.body)) as? [String: Any] ?? [:]
                claims.append(o)
                // like the server: assign nothing without kinds (converter without tools, server session 33)
                if ((o["supports"] as? [String: Any])?["kinds"] as? [Any])?.isEmpty == true { return HTTPResponse(status: 204) }
                guard let x = job else { return HTTPResponse(status: 204) }
                job = nil
                assign = x
                return Self.json(200, x)
            }
        case ("GET", "/api/v2/files/\(file.id)"):
            let afterwards: (@Sendable () -> Void)? = with { defer { afterFile = nil }; return afterFile }
            afterwards?()   // only closes the listener; this response still goes out
            return Self.json(200, file)
        case ("GET", let p) where p.hasPrefix("/api/v2/files/\(file.id)/subtitles/"):
            return with {
                if p.contains("/images/") {
                    images.append(a.path)
                    return HTTPResponse(status: 200, header: [("Content-Type", "image/png")], content: .data(Data("image-\(p.split(separator: "/").last ?? "")".utf8)))
                }
                if schedule503 > 0 { schedule503 -= 1; return Self.problem(503, "being read") }
                guard let schedule else { return Self.problem(404, "no track") }
                return Self.json(200, schedule)
            }
        case ("GET", "/api/v2/files/\(file.id)/stream"):
            return with { streamFetches += 1; return HTTPResponse(status: 200, content: .data(original)) }
        case ("GET", "/api/v2/files/\(file.id)/title-stream"):
            let (data, n, r): (Data, Int, (@Sendable (Int) -> Void)?) = with { ranges.append(a.header["range"] ?? ""); return (titleStream, ranges.count, onTitleStream) }
            r?(n)
            if let different = with({ titleStreamDifferent })?(n) { return different }
            guard let b = a.header["range"], b.hasPrefix("bytes="), case let t = b.dropFirst(6).split(separator: "-"), t.count == 2,
                  let from = Int(t[0]), let to = Int(t[1]), from <= to, to < data.count else { return HTTPResponse(status: 200, content: .data(data)) }
            return HTTPResponse(status: 206, header: [("Content-Range", "bytes \(from)-\(to)/\(data.count)")], content: .data(data.subdata(in: from..<(to + 1))))
        case ("GET", let p) where p.hasPrefix("/api/v2/jobs/job-"):
            let id = String(p.dropFirst("/api/v2/jobs/".count))
            guard let st = with({ statuses[id] }) else { return Self.problem(404, "\(id) does not exist") }
            var x = Job(id: id, kind: "x", status: st, createdAt: "2026-11-08T12:00:00Z")
            x.resultFileId = with { results[id] }
            return Self.json(200, x)
        case ("PUT", let p) where p.hasSuffix("/progress"):
            guard let m = try? WireProtocol.decoder.decode(JobMessage.self, from: a.body) else { return Self.problem(400, "Report unreadable") }
            if with({ foreign.contains(where: { p.contains("/" + $0 + "/") }) }) { return Self.problem(409, "assigned to another converter") }
            return with {
                messages.append(m)
                if let fromPoint = revokeFrom, messages.filter({ $0.status == .running }).count >= fromPoint { return Self.problem(409, "job-1 is canceled; claim again") }
                return Self.json(200, Job(id: "job-1", kind: "x", status: m.status, createdAt: "2026-11-08T12:00:00Z"))
            }
        case ("PUT", let p) where p.hasSuffix("/result"):
            if let different = with({ resultResponse }) { return different }
            let result = File(id: "dat-2", titleId: "tit-1", kind: .mkv, role: .conversion, locations: [], tech: Tech(container: .mkv))
            if a.header["content-type"]?.hasPrefix("application/json") == true {
                guard let o = try? JSONSerialization.jsonObject(with: a.body) as? [String: Any], let path = o["path"] as? String,
                      let w = sourceRoot else { return Self.problem(400, "Reference unreadable") }
                do { try FileManager.default.moveItem(atPath: w + "/" + path + ".part", toPath: w + "/" + path) } catch {
                    return Self.problem(400, "\(path).part is not in the source")
                }
                with { reference = path }
            } else if a.header["content-type"]?.hasPrefix("image/jpeg") == true {
                // thumbnail: the server completes the job and answers with it
                let done: Job? = with {
                    uploaded = a.body
                    assign?.status = .done
                    assign?.message = "Thumbnail"
                    return assign
                }
                guard let done else { return Self.problem(404, "no job") }
                return Self.json(201, done)
            } else if a.header["content-type"]?.hasPrefix("text/vtt") == true {
                // recognize_subtitles: like the thumbnail, the result completes the job
                let done: Job? = with {
                    uploaded = a.body
                    assign?.status = .done
                    assign?.message = "Subtitles recognized: Film (2020).de.ocr.vtt"
                    return assign
                }
                guard let done else { return Self.problem(404, "no job") }
                return Self.json(201, done)
            } else {
                with { uploaded = a.body }
            }
            return Self.json(201, result)
        default:
            return Self.problem(404, "\(a.method) \(a.path)")
        }
    }
}

/// Runner for smooth without VideoToolbox: writes a small file, reports progress and
/// waits until it is canceled (if `hang`).
struct Ticket: Runner {
    var hang = false
    /// Compute this long (seconds), with progress every 0.1 s (server restart in the meantime).
    var duration = 0.0
    /// Self-check finding after writing (like convert_video).
    var finding: Message?
    let finished = Memo()
    /// The first progress has been reported (for a report cadence driven by events instead of the clock).
    let advanced = Memo()
    var capabilities: Can { Can(kinds: [.smooth], video: [.hevc], audio: []) }
    func needsFile(_ kind: JobKind) -> Bool { true }
    func run(_ a: Work, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        guard case let .file(e) = a.input, FileManager.default.fileExists(atPath: e) else { throw ServiceError.job("Input missing") }
        try Data("smoothed".utf8).write(to: URL(fileURLWithPath: a.output))
        progress(0.5, "Frame 12 of 24")
        advanced.set()
        if let finding { throw ServiceError.check(finding) }
        var t = 0.0
        while t < duration { try await Task.sleep(nanoseconds: 100_000_000); t += 0.1; progress(0.5 + 0.4 * t / duration, "computing") }
        do {
            if hang { try await Task.sleep(nanoseconds: 60_000_000_000) }
        } catch {
            finished.set()
            throw error
        }
    }
}

final class Watchlist: @unchecked Sendable {
    private let s = NSLock()
    private var w: [String] = []
    func extra(_ x: String) { s.lock(); w.append(x); s.unlock() }
    var all: [String] { s.lock(); defer { s.unlock() }; return w }
}

final class Memo: @unchecked Sendable {
    private let s = NSLock()
    private var w = false
    func set() { s.lock(); w = true; s.unlock() }
    var value: Bool { s.lock(); defer { s.unlock() }; return w }
}

@Suite("Converter: serve against a mock server", .serialized, .timeLimit(.minutes(3)))
struct ServiceTests {
    static func withFolder<T>(_ work: (String) async throws -> T) async throws -> T {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("converter-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v + "/arbeit", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: v + "/source/Filme", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        return try await work(v)
    }

    static func withServer<T>(_ dummy: Dummy, _ work: (String) async throws -> T) async throws -> T {
        let s = SocketHTTPServer(port: 0) { await dummy.handle($0) }
        try s.start()
        defer { s.stop() }
        return try await work("http://127.0.0.1:\(s.port)")
    }

    /// 2 s H.264 with DTS 5.1 (deu) and AAC mono (eng), like a Blu-ray in miniature.
    static func movie(_ target: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24",
                       "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000",
                       "-t", "2", "-filter_complex", "[1:a]pan=5.1|c0=c0|c1=c0|c2=c0|c3=c0|c4=c0|c5=c0[s]",
                       "-map", "0:v", "-map", "[s]", "-map", "2:a", "-c:v", "libx264", "-c:a:0", "dca", "-strict", "-2",
                       "-c:a:1", "aac", "-metadata:s:a:0", "language=deu", "-metadata:s:a:1", "language=eng", target]
        try await p.runLet()
        #expect(p.terminationStatus == 0)
    }

    static func probe(_ path: String) async throws -> [[String: Any]] {
        let p = Process(), off = Pipe()
        p.executableURL = URL(fileURLWithPath: ffprobe!)
        p.arguments = ["-v", "error", "-show_streams", "-of", "json", path]
        p.standardOutput = off
        try p.run()
        let d = off.fileHandleForReading.readDataToEndOfFile()
        await p.finished()
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["streams"] as? [[String: Any]] ?? []
    }

    static let tech = Tech(duration: 2, container: .mkv, video: .init(codec: .h264, width: 320, height: 240, frameRate: 24),
                                 audio: [AudioTrack(track: 2, codec: .dts, channels: 6, language: "deu"),
                                         AudioTrack(track: 3, codec: .aac, channels: 1, language: "eng")])

    static func audioJob(_ target: AudioCodec = .eac3, tracks: [Int] = [2]) -> Job {
        Job(id: "job-1", kind: .convertAudio, status: .running, titleId: "tit-1", fileId: "dat-1",
                target: ConversionTarget(container: .mkv, audio: target), parameter: ["tracks": .list(tracks.map { .whole($0) })],
                createdAt: "2026-11-08T12:00:00Z")
    }

    static func file(_ path: String, size: Int64) -> File {
        File(id: "dat-1", titleId: "tit-1", kind: .mkv, size: size,
              locations: [Location(id: "ort-1", sourceId: "qu-filme", path: path, size: size, reachable: true)], tech: tech)
    }

    static func service(_ url: String, _ v: String, _ runner: any Runner, mounts: [String] = [], token: String = "mh1_attrappe") throws -> Service {   // language-check: german-data (token shared with CompanionAudioTests)
        Service(server: ServerConnection(base: url, token: token, curl: curl, workFolder: v + "/arbeit"),
               runner: runner, mounts: try Mounts(mounts), reportInterval: 0.3, pause: 0.1, proto: { _ in })
    }

    // MARK: Units

    @Test func argumentsForFFmpeg() throws {
        var t = Self.tech
        t.audio.append(AudioTrack(track: 5, codec: .truehd, channels: 8, language: "eng"))
        let a = try Tools.audioArguments(Self.audioJob(tracks: [2, 5]), tech: t, input: "pipe:0", output: "/x/F.eac3.mkv.part")
        let s = a.joined(separator: " ")
        #expect(s.contains("-i pipe:0 -map 0 -c copy -c:a:0 eac3 -b:a:0 640k -ar:a:0 48000 -c:a:2 eac3 -b:a:2 640k -ar:a:2 48000 -ac:a:2 6"))
        #expect(s.hasSuffix("-f matroska /x/F.eac3.mkv.part") && !s.contains("-ac:a:0"))
        var k = Self.audioJob(.flac, tracks: [5]); k.parameter?["channels"] = 2
        #expect(try Tools.audioArguments(k, tech: t, input: "e", output: "a").joined(separator: " ").contains("-c:a:2 flac -ac:a:2 2"))
        #expect(throws: ServiceError.self) { try Tools.audioArguments(Self.audioJob(tracks: [9]), tech: t, input: "e", output: "a") }
        #expect(throws: ServiceError.self) { try Tools.audioArguments(Self.audioJob(.opus), tech: t, input: "e", output: "a") }

        var g = Job(id: "job-7", kind: .smooth, status: .running, parameter: ["frame_rate": 59.94], createdAt: "x")
        #expect(Service.resultName("Filme/Dune (2021).mkv", Self.audioJob(), suffix: "mkv") { _ in false } == "Filme/Dune (2021).eac3.mkv")
        #expect(Service.resultName("Dune.mkv", g, suffix: "mp4") { _ in false } == "Dune.60p.mp4")
        #expect(Service.resultName("Dune.mkv", g, suffix: "mp4") { $0 == "Dune.60p.mp4" } == "Dune.60p.job-7.mp4")
        g.parameter = nil
        #expect(Tools.smoothArguments(Work(job: g, file: Self.file("a", size: 1), input: .file("/e.mkv"), output: "/a.60p.mp4.part"),
                                            input: "/e.mkv") == ["smooth", "/e.mkv", "/a.60p.mp4.part", "--frame-rate", "60.0", "--overwrite"])

        let m = try Mounts(["/Volumes/Filme/", "qu-zwei=/mnt/zwei"])
        #expect(m.all == "/Volumes/Filme" && m.per == ["qu-zwei": "/mnt/zwei"])
        #expect(throws: ServiceError.self) { try Mounts(["/a", "/b"]) }
        #expect(ServerConnection(base: "https://pi:48443/api/v2/", token: "t", curl: "c", workFolder: "/").url("/server") == "https://pi:48443/api/v2/server")
    }

    /// Canceling the task terminates the process; lines arrive split at \n and \r.
    @Test func subprocess() async throws {
        let beginning = Date()
        let t = Task { try await Subprocess("/bin/sleep", ["30"]).run() }
        try await Task.sleep(nanoseconds: 200_000_000)
        t.cancel()
        let e = try await t.value
        #expect(e.canceled && e.status != 0 && Date().timeIntervalSince(beginning) < 5)
        let lines = Watchlist()
        let z = try await Subprocess("/bin/sh", ["-c", "printf 'a\\rb\\nc'; printf 'x\\n' >&2; exit 3"]).run { k, s in lines.extra("\(k):\(s)") }
        #expect(z.status == 3 && z.errorText == "x" && Set(lines.all) == ["1:a", "1:b", "1:c", "2:x"])
    }

    /// Own spawn (Linux finding, server session 80): SIGTERM arrives even if the parent process blocks it;
    /// cancellation hits the whole process group; a grandchild that inherited stdout does not delay the end;
    /// the child does not inherit the parent process's open descriptors.
    @Test func subprocessClean() async throws {
        // SIGTERM takes effect immediately (previously on Linux only the SIGKILL after 2 or 5 s)
        var beginning = Date()
        let t = Task { try await Subprocess("/bin/sh", ["-c", "sleep 37 & sleep 37; wait"]).run() }
        try await Task.sleep(nanoseconds: 300_000_000)
        t.cancel()
        let e = try await t.value
        #expect(e.canceled && e.status == SIGTERM && Date().timeIntervalSince(beginning) < 1.5, "\(e.status) \(Date().timeIntervalSince(beginning))")
        // the grandchild from the group is gone too
        // (the signal is delivered; the grandchild's exit can take a moment)
        var remaining = "?"
        for _ in 0..<30 {
            let rest = try await Subprocess("/bin/sh", ["-c", "ps -A -o stat=,command= | grep -v '^Z' | grep -c ' sleep 37$' || true"]).run()
            remaining = String(decoding: rest.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if remaining == "0" { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(remaining == "0")

        // grandchild with inherited stdout: end after the child plus the tail, not after the grandchild
        beginning = Date()
        let z = try await Subprocess("/bin/sh", ["-c", "sleep 6 & echo done"]).run()
        #expect(z.status == 0 && String(decoding: z.stdout, as: UTF8.self) == "done\n")
        #expect(Date().timeIntervalSince(beginning) < Subprocess.tail + 2.5, "\(Date().timeIntervalSince(beginning))")

        // foreign descriptor (without FD_CLOEXEC) stays in the parent process
        let null = open("/dev/null", O_RDONLY)
        let foreign = fcntl(null, F_DUPFD, 60)
        close(null)
        defer { close(foreign) }
        let list = try await Subprocess("/bin/sh", ["-c", "ls /dev/fd/"]).run()
        let fds = String(decoding: list.stdout, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        #expect(foreign >= 60 && !fds.isEmpty && !fds.contains(foreign), "\(foreign) \(fds)")

        // input as data, program missing
        let k = try await Subprocess("/bin/cat", []).run(input: .data(Data("hello".utf8)))
        #expect(String(decoding: k.stdout, as: UTF8.self) == "hello")
        await #expect(throws: ServiceError.self) { try await Subprocess("/does/not/exist", []).run() }
    }

    /// Pi, job 541 (server session 83): an encoder started at the same time inherited both ends of the decoder's
    /// stdin pipe, and the decoder never saw EOF. Here as in companion audio: long-running "encoders" and curl->ffmpeg
    /// pairs over `PipePair`, all at the same time. No child holds a descriptor other than 0, 1, 2 (and those of `ls`),
    /// and every pair ends while the encoders are still running.
    @Test func noChildInheritsForeignPipes() async throws {
        func fds(_ e: Subprocess.Outcome) -> [Int32] {
            String(decoding: e.stderr, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        }
        // ls itself opens descriptors for the folder (Linux 3, macOS 3 and 4): baseline from a single child
        let list = "ls /dev/fd/ >&2"
        let reason = fds(try await Subprocess("/bin/sh", ["-c", list]).run())
        #expect(reason.count <= 5 && reason.starts(with: [0, 1, 2]), "\(reason)")
        let allowed = Set(reason)
        let beginning = Date()
        let encoder = (0..<4).map { _ in Task { try await Subprocess("/bin/sh", ["-c", "\(list); sleep 6"]).run() } }
        let pairs = try await withThrowingTaskGroup(of: (Subprocess.Outcome, Subprocess.Outcome, Double).self) { g in
            for _ in 0..<12 {
                g.addTask {
                    let r = try Subprocess.PipePair()
                    let writer = Subprocess("/bin/sh", ["-c", "\(list); head -c 300000 /dev/zero"])
                    let reader = Subprocess("/bin/sh", ["-c", "\(list); wc -c"])
                    async let s = writer.run(output: .pipeEnd(r))
                    async let l = reader.run(input: .pipeEnd(r))
                    let (a, b) = try await (s, l)
                    return (a, b, Date().timeIntervalSince(beginning))
                }
            }
            var r: [(Subprocess.Outcome, Subprocess.Outcome, Double)] = []
            for try await x in g { r.append(x) }
            return r
        }
        for (s, l, t) in pairs {
            #expect(Set(fds(s)).isSubset(of: allowed) && Set(fds(l)).isSubset(of: allowed), "writer \(fds(s)), reader \(fds(l))")
            #expect(String(decoding: l.stdout, as: UTF8.self).trimmingCharacters(in: .whitespaces).hasPrefix("300000"))
            #expect(t < 5, "pair ended only after \(t) s (an encoder holding an end?)")
        }
        for e in encoder {
            let x = try await e.value
            #expect(Set(fds(x)).isSubset(of: allowed), "Encoder \(fds(x))")
        }
    }

    // MARK: convert_audio with ffmpeg

    /// Mount: read the original, result as .part next to it, reference to the server, then done.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func audioOverMount() async throws {
        try await Self.withFolder { v in
            let original = v + "/source/Filme/Film (2020).mkv"
            try await Self.movie(original)
            let size = try FileManager.default.attributesOfItem(atPath: original)[.size] as! Int64
            let x = Dummy(job: Self.audioJob(), file: Self.file("Filme/Film (2020).mkv", size: size), original: Data())
            x.sourceRoot = v + "/source"
            try await Self.withServer(x) { url in
                let d = try Self.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"])
                try await d.run(once: true)
            }
            let k = try #require(x.claims.first?["supports"] as? [String: Any])
            #expect(k["kinds"] as? [String] == ["convert_audio", "thumbnail", "backdrop_image"] && k["video"] as? [String] == [] && (k["audio"] as? [String])?.contains("eac3") == true)
            #expect(x.claims.first?["deadline"] as? Int == 600)
            // confirm receipt (server session 52): field when claiming, first report right away with progress 0
            #expect(x.claims.first?["confirm_receipt"] as? Bool == true)
            #expect(x.messages.first == JobMessage(status: .running, progress: 0, message: "Accepted"))
            #expect(x.reference == "Filme/Film (2020).eac3.mkv" && x.streamFetches == 0 && x.uploaded == nil)
            #expect(x.messages.last == JobMessage(status: .done, message: "Done", resultFileId: "dat-2"))
            let result = v + "/source/Filme/Film (2020).eac3.mkv"
            let s = try await Self.probe(result)
            #expect(s.map { $0["codec_name"] as? String } == ["h264", "eac3", "aac"])
            #expect(s[1]["channels"] as? Int == 6 && s[1]["sample_rate"] as? String == "48000")
            #expect((s[1]["tags"] as? [String: Any])?["language"] as? String == "deu")
            #expect(!FileManager.default.fileExists(atPath: result + ".part"))
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Mount without write access (missing drop-in, read-only file system): read locally, upload the result.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil && getuid() != 0))
    func readOnlyMountUploads() async throws {
        try await Self.withFolder { v in
            let folder = v + "/source/Filme", original = folder + "/Film (2020).mkv"
            try await Self.movie(original)
            let size = try FileManager.default.attributesOfItem(atPath: original)[.size] as! Int64
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
            let x = Dummy(job: Self.audioJob(), file: Self.file("Filme/Film (2020).mkv", size: size), original: Data())
            try await Self.withServer(x) { url in
                try await Self.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"]).run(once: true)
            }
            #expect(x.streamFetches == 0 && x.reference == nil && x.uploaded != nil)
            #expect(x.messages.last?.status == .done, "\(x.messages.suffix(2))")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// The server (another user) must be able to read the result: permissions of the original are added, none removed.
    @Test func resultIsSharedLikeTheOriginal() async throws {
        try await Self.withFolder { v in
            let fm = FileManager.default
            func mode(_ p: String) -> Int? { ((try? fm.attributesOfItem(atPath: p))?[.posixPermissions] as? NSNumber)?.intValue }
            for (original, own, expected) in [(0o644, 0o640, 0o644), (0o600, 0o640, 0o640), (0o755, 0o600, 0o644), (0o664, 0o600, 0o664)] {
                for (n, m) in [("o", original), ("r", own)] {
                    try? fm.removeItem(atPath: v + "/" + n)
                    fm.createFile(atPath: v + "/" + n, contents: Data(), attributes: [.posixPermissions: m])
                    try fm.setAttributes([.posixPermissions: m], ofItemAtPath: v + "/" + n)
                }
                Service.shareLike(v + "/o", v + "/r")
                #expect(mode(v + "/r") == expected)
            }
            Service.shareLike(v + "/missing", v + "/r")
        }
    }

    /// Without mount: original as a stream (curl | ffmpeg), upload the result.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func audioOverHTTP() async throws {
        try await Self.withFolder { v in
            let original = v + "/film.mkv"
            try await Self.movie(original)
            let data = try Data(contentsOf: URL(fileURLWithPath: original))
            let x = Dummy(job: Self.audioJob(.flac), file: Self.file("Filme/Film (2020).mkv", size: Int64(data.count)), original: data)
            try await Self.withServer(x) { url in
                try await Self.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"]).run(once: true)
            }
            #expect(x.streamFetches == 1 && x.reference == nil)
            let up = try #require(x.uploaded)
            try up.write(to: URL(fileURLWithPath: v + "/up.mkv"))
            #expect(try await Self.probe(v + "/up.mkv").map { $0["codec_name"] as? String } == ["h264", "flac", "aac"])
            #expect(x.messages.last?.status == .done && x.messages.last?.resultFileId == "dat-2")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// ffmpeg fails (broken original): error to the server, nothing is left behind.
    @Test(.enabled(if: ffmpeg != nil))
    func errorIsReported() async throws {
        try await Self.withFolder { v in
            try Data("not Matroska".utf8).write(to: URL(fileURLWithPath: v + "/source/Filme/Film (2020).mkv"))
            let x = Dummy(job: Self.audioJob(), file: Self.file("Filme/Film (2020).mkv", size: 13), original: Data())
            x.sourceRoot = v + "/source"
            try await Self.withServer(x) { url in
                try await Self.service(url, v, Tools(ffmpeg: ffmpeg, itself: nil), mounts: [v + "/source"]).run(once: true)
            }
            #expect(x.messages.last?.status == .failure && x.messages.last?.message?.contains("ffmpeg") == true, "\(x.messages)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/source/Filme") == ["Film (2020).mkv"])
        }
    }

    // MARK: smooth (mock runner) and cancellation

    /// Without mount: download the original, upload the result, the downloaded file is gone again.
    @Test func smoothWithoutMount() async throws {
        try await Self.withFolder { v in
            var a = Self.audioJob(); a.kind = .smooth; a.target = ConversionTarget(container: .mp4, video: .hevc); a.parameter = ["frame_rate": 60]
            let x = Dummy(job: a, file: Self.file("Film.mkv", size: 5), original: Data("12345".utf8))
            try await Self.withServer(x) { url in try await Self.service(url, v, Ticket()).run(once: true) }
            #expect(x.streamFetches == 1 && x.uploaded == Data("smoothed".utf8))
            #expect(x.messages.last?.status == .done)
            #expect(x.claims.first?["supports"] as? [String: [String]] == ["kinds": ["smooth"], "video": ["hevc"], "audio": []])
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Self-check finding: `error` with `message_code` and details, the result stays as
    /// `.part` next to the original, no reference (so no sidecar).
    @Test func selfCheckFinding() async throws {
        try await Self.withFolder { v in
            var a = Self.audioJob(); a.kind = .smooth; a.parameter = ["frame_rate": 60]; a.target = ConversionTarget(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/source/Filme/Film.mkv"))
            let x = Dummy(job: a, file: Self.file("Filme/Film.mkv", size: 1), original: Data())
            x.sourceRoot = v + "/source"
            let b = SelfCheck.Finding(kind: "gap", text: "Seam 1 at 4.000 s: Video gap", seam: 1, track: "Video", time: 4, value: 0.28, expected: 0.04)
            try await Self.withServer(x) { url in
                try await Self.service(url, v, Ticket(finding: SelfCheck.message([b])), mounts: ["qu-filme=" + v + "/source"]).run(once: true)
            }
            let m = try #require(x.messages.last)
            #expect(m.status == .failure && m.messageCode == "result_inconsistent" && m.message?.contains("Seam 1") == true, "\(m)")
            #expect(m.messageValues?["details"]?.list?.first?["seam"] == .whole(1))
            #expect(x.reference == nil && x.uploaded == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/source/Filme").sorted() == ["Film.60p.mp4.part", "Film.mkv"])
        }
    }

    /// The server revokes the job (409 on report): cancel the work, delete .part, report nothing more.
    /// Deterministic (server session 30): the first report goes out only once the work has set its progress,
    /// and the cancellation shows in the hanging work having been canceled, not in
    /// the clock (under CI load report and progress came in the wrong order, the 10 s were not enough).
    @Test func cancelThroughTheServer() async throws {
        try await Self.withFolder { v in
            var a = Self.audioJob(); a.kind = .smooth; a.parameter = ["frame_rate": 60]; a.target = ConversionTarget(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/source/Filme/Film.mkv"))
            let x = Dummy(job: a, file: Self.file("Filme/Film.mkv", size: 1), original: Data())
            x.sourceRoot = v + "/source"
            // first report: receipt confirmed; second (first progress of the work): 409
            x.revokeFrom = 2
            let ticket = Ticket(hang: true)
            try await Self.withServer(x) { url in
                var d = try Self.service(url, v, ticket, mounts: ["qu-filme=" + v + "/source"])
                d.reportCadence = { n in
                    if n == 0 { while !ticket.advanced.value { try await Task.sleep(for: .milliseconds(10)) } }
                }
                try await d.run(once: true)
            }
            // the work hangs for 60 s; the run returns earlier only if the cancellation ended it
            #expect(ticket.finished.value)
            #expect(x.messages.map(\.status) == [.running, .running])
            #expect(x.messages[0].progress == 0 && x.messages[0].message == "Accepted")
            #expect(x.messages[1].progress == 0.49 && x.messages[1].message == "Frame 12 of 24")
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/source/Filme") == ["Film.mkv"])
        }
    }

    /// The receipt confirmation came too late (server session 52): the server has already reassigned the job and
    /// answers `409 job_reassigned`; the converter does not start, downloads nothing and reports nothing more.
    @Test func confirmationTooLate() async throws {
        try await Self.withFolder { v in
            var a = Self.audioJob(); a.kind = .smooth; a.parameter = ["frame_rate": 60]; a.target = ConversionTarget(container: .mp4, video: .hevc)
            try Data("x".utf8).write(to: URL(fileURLWithPath: v + "/source/Filme/Film.mkv"))
            let x = Dummy(job: a, file: Self.file("Filme/Film.mkv", size: 1), original: Data())
            x.sourceRoot = v + "/source"
            x.revokeFrom = 1
            let ticket = Ticket(hang: true)
            try await Self.withServer(x) { url in
                try await Self.service(url, v, ticket, mounts: ["qu-filme=" + v + "/source"]).run(once: true)
            }
            #expect(!ticket.advanced.value && !ticket.finished.value, "work started")
            #expect(x.messages.map(\.message) == ["Accepted"] && x.streamFetches == 0 && x.uploaded == nil && x.reference == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: v + "/source/Filme") == ["Film.mkv"])
        }
    }

    /// Wrong token: claiming fails with a message about the permissions; nothing available: 204, end.
    @Test func tokenAndEmptyPoll() async throws {
        try await Self.withFolder { v in
            let x = Dummy(job: Self.audioJob(), file: Self.file("a.mkv", size: 1), original: Data())
            try await Self.withServer(x) { url in
                await #expect(throws: ServiceError.self) { try await Self.service(url, v, Ticket(), token: "mh1_wrong").run(once: true) }
                x.job = nil
                try await Self.service(url, v, Ticket()).run(once: true)
            }
            #expect(x.claims.count == 1 && x.messages.isEmpty)
            await #expect(throws: ServiceError.self) {
                try await Service(server: ServerConnection(base: "http://127.0.0.1:9", token: "t", curl: curl, workFolder: v + "/arbeit"),
                                 runner: Tools(ffmpeg: nil, itself: nil), mounts: try Mounts([])).run(once: true)
            }
        }
    }
}


/// Long-running operation (job 14, step 3): server restart, backoff, space, work folder, log.
@Suite("Converter: long-running operation", .serialized, .timeLimit(.minutes(3)))
struct LongRunTests {
    typealias D = ServiceTests

    static func smoothJob() -> Job {
        Job(id: "job-1", kind: .smooth, status: .running, titleId: "tit-1", fileId: "dat-1",
                target: ConversionTarget(container: .mp4, video: .hevc), parameter: ["frame_rate": .number(60)], createdAt: "2026-11-08T12:00:00Z")
    }

    /// The server restarts during the work (connection gone, then back on the same port):
    /// the converter keeps computing, then resumes reporting and delivers.
    @Test func serverRestartDuringTheWork() async throws {
        try await D.withFolder { v in
            let original = Data("original".utf8)
            let x = Dummy(job: Self.smoothJob(), file: D.file("Filme/F.mkv", size: Int64(original.count)), original: original)
            let s1 = SocketHTTPServer(port: 0) { await x.handle($0) }
            try s1.start()
            let port = s1.port
            let log = Watchlist()
            var d = try D.service("http://127.0.0.1:\(port)", v, Ticket(duration: 3))
            d.reportInterval = 0.2
            d.proto = { log.extra($0) }
            let service = d
            let run = Task { try await service.run(once: true) }
            // wait until reports arrive, then the server is gone for a little over a second
            for _ in 0..<50 where x.with({ x.messages.isEmpty }) { try await Task.sleep(nanoseconds: 100_000_000) }
            s1.stop()
            try await Task.sleep(nanoseconds: 1_200_000_000)
            let s2 = SocketHTTPServer(port: port) { await x.handle($0) }
            try s2.start()
            defer { s2.stop() }
            try await run.value
            let m = x.with { x.messages }
            #expect(m.last?.status == .done, "\(m.map(\.status))")
            #expect(x.with { x.uploaded } == Data("smoothed".utf8))
            #expect(log.all.contains { $0.contains("Server unreachable") && $0.contains("still computing") }, "\(log.all)")
            #expect(log.all.contains { $0.contains("Server reachable again") }, "\(log.all)")
            #expect(!log.all.contains { $0.contains(": Error") }, "\(log.all)")
        }
    }

    /// The server restarts exactly between `GET /files/{id}` and the download (pipeline 29991: there the job
    /// ended with "Download ...: curl: (7) Failed to connect" as `error`): the converter downloads again as soon as
    /// the server is back, and delivers.
    @Test func serverRestartOnDownload() async throws {
        try await D.withFolder { v in
            let original = Data("original".utf8)
            let x = Dummy(job: Self.smoothJob(), file: D.file("Filme/F.mkv", size: Int64(original.count)), original: original)
            let s1 = SocketHTTPServer(port: 0) { await x.handle($0) }
            try s1.start()
            let port = s1.port
            let method = Watchlist()
            x.with { x.afterFile = { s1.stop(); method.extra("mode") } }
            let log = Watchlist()
            var d = try D.service("http://127.0.0.1:\(port)", v, Ticket())
            d.proto = { log.extra($0) }
            let service = d
            let run = Task { try await service.run(once: true) }
            // until the server is gone, then until the first attempt has failed, then back again
            for _ in 0..<100 where method.all.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
            for _ in 0..<100 where !log.all.contains(where: { $0.contains("downloading") }) { try await Task.sleep(nanoseconds: 50_000_000) }
            let s2 = SocketHTTPServer(port: port) { await x.handle($0) }
            try s2.start()
            defer { s2.stop() }
            try await run.value
            let m = x.with { x.messages }
            #expect(!method.all.isEmpty)
            #expect(log.all.contains { $0.contains("downloading /files/dat-1/stream") && $0.contains("retrying") }, "\(log.all)")
            #expect(x.with { x.streamFetches } == 1, "only the second attempt reaches the server")
            #expect(m.last?.status == .done, "\(m.map(\.status))")
            #expect(!m.contains { $0.status == .failure }, "\(m.map(\.status))")
            #expect(x.with { x.uploaded } == Data("smoothed".utf8))
            #expect(!log.all.contains { $0.contains(": Error") }, "\(log.all)")
        }
    }

    /// The server is not there at startup: the converter keeps trying with a growing pause and claims
    /// as soon as it is there.
    @Test func claimOnceTheServerIsPresent() async throws {
        try await D.withFolder { v in
            let original = Data("original".utf8)
            let x = Dummy(job: Self.smoothJob(), file: D.file("Filme/F.mkv", size: Int64(original.count)), original: original)
            let s0 = SocketHTTPServer(port: 0) { _ in HTTPResponse(status: 204) }
            try s0.start()
            let port = s0.port
            s0.stop()
            let log = Watchlist()
            var d = try D.service("http://127.0.0.1:\(port)", v, Ticket())
            d.pause = 0.1
            d.pauseAtMost = 0.4
            d.proto = { log.extra($0) }
            let service = d
            let run = Task { try await service.run() }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let s = SocketHTTPServer(port: port) { await x.handle($0) }
            try s.start()
            defer { s.stop() }
            // `contains`, not `last`: a progress report whose curl was canceled on completion
            // can reach the mock after `done` (the server answers it with 409)
            for _ in 0..<150 where !x.with({ x.messages.contains { $0.status == .done } }) { try await Task.sleep(nanoseconds: 100_000_000) }
            run.cancel()
            _ = try? await run.value
            #expect(x.with { x.messages.contains { $0.status == .done } })
            let attempts = log.all.filter { $0.hasPrefix("Claim:") }
            #expect(attempts.count >= 3 && attempts.count <= 8, "\(attempts)")
            #expect(log.all.contains("Server reachable again"), "\(log.all)")
        }
    }

    /// Below the space limit the converter claims nothing.
    @Test func spaceLow() async throws {
        try await D.withFolder { v in
            let x = Dummy(job: Self.smoothJob(), file: D.file("Filme/F.mkv", size: 8), original: Data("original".utf8))
            try await D.withServer(x) { url in
                let log = Watchlist()
                var d = try D.service(url, v, Ticket())
                d.freeSpace = { _ in 5_000_000_000 }
                d.proto = { log.extra($0) }
                await #expect(throws: ServiceError.self) { try await d.run(once: true) }
                #expect(x.with { x.claims.isEmpty })
                #expect(log.all.contains { $0.hasPrefix("Low on space in \(v)/arbeit: 5 GB free, at least 20 GB needed") }, "\(log.all)")
                d.freeSpace = { _ in 50_000_000_000 }
                try await d.run(once: true)
                #expect(x.with { x.messages.last?.status } == .done)
            }
        }
    }

    /// Without ffmpeg the service does not exit (under systemd otherwise a restart every 10 s) but reports it
    /// clearly and uses the tool as soon as it is there.
    @Test func waitWithoutTool() async throws {
        try await D.withFolder { v in
            let x = Dummy(job: Self.smoothJob(), file: D.file("Filme/F.mkv", size: 8), original: Data("original".utf8))
            try await D.withServer(x) { url in
                let log = Watchlist(), search = Watchlist()
                var d = try D.service(url, v, Tools(ffmpeg: nil, itself: nil))
                d.proto = { log.extra($0) }
                d.toolPause = 0.05
                d.newDetermine = {
                    search.extra("x")
                    return search.all.count < 3 ? Tools(ffmpeg: nil, itself: nil) : Ticket()
                }
                try await d.run(once: true)
                #expect(search.all.count == 3)
                #expect(log.all.first?.contains("ffmpeg is missing (Raspberry Pi and Debian: sudo apt update && sudo apt install -y ffmpeg") == true, "\(log.all)")
                #expect(log.all.filter { $0.contains("ffmpeg is missing") }.count == 1)
                #expect(x.with { x.messages.last?.status } == .done)
                // while waiting, one message per round to the server that ffmpeg is missing (server session 33), and tesseract
                let fromPoint = x.with { x.claims }
                let without = fromPoint.filter { ($0["missing"] as? [String]) == ["ffmpeg", "tesseract"] }
                #expect(without.count == 3 && fromPoint.count == 4, "\(fromPoint)")
                #expect(without.allSatisfy { (($0["supports"] as? [String: Any])?["kinds"] as? [Any])?.isEmpty == true && ($0["converter"] as? [String: Any])?["version"] != nil })
                #expect(fromPoint.last?["missing"] == nil)
            }
        }
    }

    /// Leftovers of finished jobs disappear, open and foreign ones stay.
    @Test func workFolderCleanUp() async throws {
        try await D.withFolder { v in
            let a = v + "/arbeit"
            for o in ["job-1.video", "job-3.video", "old-job-2"] { try FileManager.default.createDirectory(atPath: a + "/" + o, withIntermediateDirectories: true) }
            try Data(count: 1000).write(to: URL(fileURLWithPath: a + "/job-1.video/part-0.mkv"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/job-2.source.iso"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/job-4.mkv.part"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: a + "/note.txt"))
            let x = Dummy(job: Self.smoothJob(), file: D.file("F.mkv", size: 1), original: Data())
            x.statuses = ["job-1": .done, "job-3": .running, "job-4": .failure]
            try await D.withServer(x) { url in
                let log = Watchlist()
                var d = try D.service(url, v, Ticket())
                d.proto = { log.extra($0) }
                let method = await d.workFolderCleanUp()
                #expect(method.sorted() == ["job-1.video", "job-2.source.iso", "job-4.mkv.part"], "\(method)")
                let remains = try FileManager.default.contentsOfDirectory(atPath: a).sorted()
                #expect(remains == ["job-3.video", "note.txt", "old-job-2"], "\(remains)")
                #expect(log.all.contains { $0.contains("job-1.video deleted (job-1 is done, 1 KB)") }, "\(log.all)")
            }
        }
    }

    /// Crash in the middle of a job (server session 41): `running.json` tells the next start what was left behind.
    @Test func restartAfterCrash() async throws {
        try await D.withFolder { v in
            let a = v + "/arbeit", q = v + "/mount/Filme"
            try FileManager.default.createDirectory(atPath: a, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            for n in [1, 3, 5, 6] { try Data("half".utf8).write(to: URL(fileURLWithPath: q + "/F.job-\(n).eac3.mkv.part")) }
            let remarks = [1, 2, 3, 4, 5, 6].map { n in RunningRemark(job: "job-\(n)", part: [1, 3, 5, 6].contains(n) ? q + "/F.job-\(n).eac3.mkv.part" : nil) }
            try JSONEncoder().encode(remarks).write(to: URL(fileURLWithPath: a + "/running.json"))
            let x = Dummy(job: Self.smoothJob(), file: D.file("F.mkv", size: 1), original: Data())
            x.statuses = ["job-1": .running, "job-2": .running, "job-3": .done, "job-5": .waiting, "job-6": .running]
            x.results = ["job-2": "dat-9"]
            x.foreign = ["job-6"]
            try await D.withServer(x) { url in
                let log = Watchlist()
                var d = try D.service(url, v, Ticket())
                d.proto = { log.extra($0) }
                let r = try #require(await d.remarksClarify())
                #expect(r == ["job-1": "approved", "job-2": "done reported", "job-3": "done", "job-4": "unknown", "job-6": "foreign"], "\(r)")
                // own .part gone (released, done); with waiting and foreign it stays (the next one rewrites it)
                let remains = try FileManager.default.contentsOfDirectory(atPath: q).sorted()
                #expect(remains == ["F.job-5.eac3.mkv.part", "F.job-6.eac3.mkv.part"], "\(remains)")
                #expect(d.remarks() == [remarks[4]])
                let puts = x.with { x.requests.filter { $0.hasPrefix("PUT") } }
                #expect(puts == ["job-1", "job-1", "job-2", "job-6"].map { "PUT /api/v2/jobs/\($0)/progress" }, "\(puts)")
                let m = x.with { x.messages }
                #expect(m.map(\.status) == [.running, .waiting, .done] && m[2].resultFileId == "dat-9", "\(m)")
            }
            // server gone: nothing resolved, everything stays
            let d = try D.service("https://127.0.0.1:9", v, Ticket())
            #expect(await d.remarksClarify() == nil && d.remarks() == [remarks[4]])
        }
    }

    @Test func logIsRotated() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: d); try? FileManager.default.removeItem(atPath: d + ".1") }
        let l = try LogWriter(file: d, atMost: 200, timestamp: true)
        for i in 0..<10 { l.writeFile("Line \(i) with some text") }
        let now = try String(contentsOfFile: d, encoding: .utf8), old = try String(contentsOfFile: d + ".1", encoding: .utf8)
        #expect(now.utf8.count <= 200 && old.utf8.count <= 200)
        #expect(now.hasSuffix("Line 9 with some text\n") && now.hasPrefix("20"), "\(now)")
        #expect(old.contains("Line"))
    }
}
