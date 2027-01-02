import CineviaProtocol
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Where the server's sources are mounted on this machine. A path without an ID applies to all
/// sources; `qu-...=/path` only to that one.
struct Mounts: Sendable, Equatable {
    var all: String?
    var per: [String: String] = [:]

    init(_ specs: [String]) throws {
        for a in specs {
            if let equal = a.firstIndex(of: "="), a.hasPrefix("qu-") {
                per[String(a[..<equal])] = Self.withoutSlash(String(a[a.index(after: equal)...]))
            } else {
                guard all == nil else { throw ServiceError.job("--source-mount without an ID only once; otherwise qu-...=<path>") }
                all = Self.withoutSlash(a)
            }
        }
    }

    static func withoutSlash(_ p: String) -> String {
        var p = p
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    var empty: Bool { all == nil && per.isEmpty }

    /// First location whose file is visible through a mount.
    func find(_ d: File) -> (root: String, place: Location)? {
        for o in d.locations {
            guard let w = per[o.sourceId] ?? all else { continue }
            if FileManager.default.fileExists(atPath: w + "/" + o.path) { return (w, o) }
        }
        return nil
    }
}

/// State of the running work, which the report loop sends to the server at regular intervals.
final class Status: @unchecked Sendable {
    private let lock = NSLock()
    private var f = 0.0
    private var m = "At the converter"
    private var method: [String] = []
    private var work: [String] = []
    private var rest: Int?
    /// Work folder that is kept only when the converter is stopped (for resuming).
    func rememberWork(_ path: String) { lock.lock(); work.append(path); lock.unlock() }
    func setRest(_ r: Int?) { lock.lock(); rest = r; lock.unlock() }
    var remainingTime: Int? { lock.lock(); defer { lock.unlock() }; return rest }
    /// Files deleted at the end (the output if it was not accepted; the downloaded original).
    func remember(_ path: String) { lock.lock(); method.append(path); lock.unlock() }
    /// Kept after all (a result with a self-check finding).
    func forget(_ path: String) { lock.lock(); method.removeAll { $0 == path }; lock.unlock() }
    func cleanup(workKeep: Bool = false) {
        lock.lock(); var w = method; method = []; if !workKeep { w += work }; work = []; lock.unlock()
        for p in w { try? FileManager.default.removeItem(atPath: p) }
    }
    func set(_ progress: Double? = nil, _ message: String) {
        lock.lock(); if let progress { f = progress }; m = message; lock.unlock()
    }
    var value: (Double, String) { lock.lock(); defer { lock.unlock() }; return (f, m) }
    /// Companion audio: summary of the self-check for the `done` report.
    private var check: [String: JSONValue]?
    var companionAudioCheck: [String: JSONValue]? {
        get { lock.lock(); defer { lock.unlock() }; return check }
        set { lock.lock(); check = newValue; lock.unlock() }
    }
}

/// `serve`: claim jobs, run them, report progress, deliver the result.
struct Service: Sendable {
    var server: ServerConnection
    var runner: any Runner
    var mounts: Mounts
    var deadline = 600
    /// Seconds between two reports (less than the deadline).
    var reportInterval = 5.0
    /// Waits before each report (counter from 0); if unset, `reportInterval` seconds. Tests tie the
    /// cadence to events instead of the clock (server session 30: under CI load the first report came before
    /// the work's first progress).
    var reportCadence: (@Sendable (Int) async throws -> Void)?
    /// Wait time after a connection error; doubles with each failed attempt up to `pauseAtMost`
    /// and resets after the first success (server session 20: long-running operation, server restart).
    var pause = 10.0
    var pauseAtMost = 300.0
    /// Below this much free space (bytes) in the work folder or on a mount, the converter claims
    /// nothing (message `space_low`) and checks again after `spacePause` seconds.
    var spaceAtLeast: Int64 = 20_000_000_000
    var spacePause = 300.0
    /// Free space of a folder in bytes (statvfs); tests set it to a fixed value.
    var freeSpace: @Sendable (String) -> Int64? = Service.freeSpace
    /// Interval between two runs of `workFolderCleanUp` (seconds).
    var cleanUpDistance = 3600.0
    /// Without a tool (ffmpeg missing, no smoothing): look for the tools again every `toolPause` seconds
    /// instead of exiting (server session 31: under systemd otherwise a restart every 10 s with the same
    /// message). nil: exit as before.
    var newDetermine: (@Sendable () -> any Runner)?
    /// Companion audio: finished audio files to adopt (`serve --audio-file`).
    var audioFiles: [String] = []
    var toolPause = 300.0
    var proto: @Sendable (String) -> Void = { print($0) }

    struct Claim: Encodable {
        struct Can: Encodable { var video: [VideoCodec]; var audio: [AudioCodec]; var kinds: [JobKind] }
        var supports: Can
        var deadline: Int
        /// Missing tools (server session 33): with empty `kinds` the server answers `204` right away and
        /// shows the converter in the overview and in `/health`.
        var missing: [String]?
        /// Name and version, for the overview on the server.
        var converter = Program(name: "converter", version: Version.number)
        /// Confirm receipt (server session 52): the first report comes right after claiming; if it does not arrive
        /// (the converter exited while the response was on its way), the server reassigns the job after 5 s instead
        /// of after the deadline. A server that does not know the field ignores it.
        var confirmReceipt = true

        enum CodingKeys: String, CodingKey { case supports, deadline, missing, converter, confirmReceipt = "confirm_receipt" }
    }

    /// Without a tool: tell the server that ffmpeg (and tesseract) is missing (short request, errors ignored).
    func withoutToolReport() async {
        let missing = runner.missing.isEmpty ? ["ffmpeg"] : runner.missing
        let body = (try? WireProtocol.encoder.encode(Claim(supports: .init(video: [], audio: [], kinds: []), deadline: deadline, missing: missing))) ?? Data()
        _ = try? await server.request("POST", "/jobs/claim", json: body, maxTime: 30)
    }

    /// `check`: companion audio, summary of the self-check (server from session 76 on; older ones ignore the field).
    struct Reference: Encodable { var path: String; var check: [String: JSONValue]? = nil }

    /// One long poll. nil: nothing available (204).
    func claim() async throws -> Job? {
        let f = runner.capabilities
        // with kinds, `missing` names the tools of individual kinds (tesseract for recognize_subtitles)
        let missing = runner.missing
        let body = try WireProtocol.encoder.encode(Claim(supports: .init(video: f.video, audio: f.audio, kinds: f.kinds), deadline: deadline,
                                                            missing: missing.isEmpty ? nil : missing))
        let a = try await server.request("POST", "/jobs/claim", json: body, maxTime: 120)
        switch a.status {
        case 204: return nil
        case 200:
            do { return try WireProtocol.decoder.decode(Job.self, from: a.data) } catch {
                throw ServiceError.server(status: 200, "Job unreadable: \(error)")
            }
        default: throw ServiceError.server(status: a.status, a.detail)
        }
    }

    /// Loop until canceled; `once`: return after the first job (or the first empty poll).
    func run(once: Bool = false) async throws {
        let f = runner.capabilities
        guard !f.kinds.isEmpty else {
            let m = "This machine cannot convert anything: ffmpeg is missing (Raspberry Pi and Debian: sudo apt update && sudo apt install -y ffmpeg; "
                + "otherwise --ffmpeg with the path). Smoothing needs macOS 15.4."
            guard let newDetermine else { throw ServiceError.job(m) }
            proto(m + " The converter waits and looks for ffmpeg every \(Int(toolPause)) s; meanwhile everything that needs "
                      + "no conversion can be played.")
            while !Task.isCancelled {
                await withoutToolReport()
                try? await Task.sleep(nanoseconds: UInt64(toolPause * 1e9))
                let new = newDetermine()
                guard !new.capabilities.kinds.isEmpty else { continue }
                var d = self
                d.runner = new
                return try await d.run(once: once)
            }
            return
        }
        if let t = runner.tesseractMessage { proto(t) }
        proto("Converter at \(server.base): \(f.kinds.map(\.rawValue).joined(separator: ", "))"
                  + (mounts.empty ? ", without mount (download and upload over HTTP)" : ", Mount \(mounts.all ?? mounts.per.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))"))
        var waitFor = pause
        var tight = false
        var cleanedUp = Date.distantPast
        var resolved = false
        while !Task.isCancelled {
            // What a crashed predecessor left behind (running.json): at startup until the server answers,
            // after that together with the cleanup
            if !resolved || Date().timeIntervalSince(cleanedUp) >= cleanUpDistance, await remarksClarify() != nil { resolved = true }
            if Date().timeIntervalSince(cleanedUp) >= cleanUpDistance {
                await workFolderCleanUp()
                cleanedUp = Date()
            }
            if let (folder, freeSpace) = spaceLow() {
                let m = Message("space_low", ["folder": .text(folder), "free_gb": .number((Double(freeSpace) / 1e8).rounded() / 10),
                                                "at_least_gb": .number(Double(spaceAtLeast) / 1e9)])
                if !tight { proto(m.text + "; claiming nothing, checking again every \(Int(spacePause)) s") }
                tight = true
                if once { throw ServiceError.job(m.text) }
                try? await Task.sleep(nanoseconds: UInt64(spacePause * 1e9))
                continue
            } else if tight {
                proto("Enough space again, claiming jobs")
                tight = false
            }
            let job: Job?
            do {
                job = try await claim()
                if waitFor > pause { proto("Server reachable again") }
                waitFor = pause
            } catch let ServiceError.server(status, m) where [401, 403].contains(status) {
                throw ServiceError.server(status: status, m + " (the token needs the permissions read, play, convert)")
            } catch is CancellationError {
                return
            } catch {
                proto("Claim: \(error); retrying in \(Int(waitFor)) s")
                if once { throw error }
                try? await Task.sleep(nanoseconds: UInt64(waitFor * 1e9))
                waitFor = min(waitFor * 2, pauseAtMost)
                continue
            }
            if let job { await process(job) }
            if once { return }
        }
    }

    /// Temporary: no connection, server overloaded or restarting (5xx, 429). Then keep trying
    /// instead of giving up the job.
    static func temporary(_ f: Error) -> Bool {
        switch f as? ServiceError {
        case .connection?: true
        case let .server(status, _)?: status >= 500 || status == 429
        default: false
        }
    }

    /// Repeat `work` as long as the error is temporary, at most `deadline` seconds
    /// (after that the server reassigns the job anyway), with a growing pause.
    func withRetry<T: Sendable>(_ was: String, _ work: @Sendable () async throws -> T) async throws -> T {
        try await ServerConnection.retried(retry, was, work)
    }

    var retry: ServerConnection.Retry {
        .init(pause: pause, atMost: pauseAtMost, deadline: Double(deadline), proto: proto)
    }

    /// The connection for a job: downloads and range requests with the same retry as reporting and
    /// uploading (server session 47). A stream into ffmpeg (`convert_audio` without mount) cannot be retried.
    var jobServer: ServerConnection {
        var s = server
        s.retry = retry
        return s
    }

    /// Folder with too little space (work folder, mounts), otherwise nil.
    func spaceLow() -> (String, Int64)? {
        for o in [server.workFolder] + [mounts.all].compactMap({ $0 }) + mounts.per.values.sorted() {
            if let f = freeSpace(o), f < spaceAtLeast { return (o, f) }
        }
        return nil
    }

    static func freeSpace(_ path: String) -> Int64? {
        var s = statvfs()
        guard statvfs(path, &s) == 0 else { return nil }
        return Int64(s.f_bavail) * Int64(s.f_frsize)
    }

    /// Delete leftovers of finished jobs in the work folder: `<job-id>.video/` (segments),
    /// `<job-id>.source.*`, `<job-id>.*.part`. Only if the server knows the job as done, error or
    /// canceled, or not at all (404); what is `waiting` or `running` stays for resuming.
    /// Other entries (such as ones kept by hand) are left alone. Returns the deleted names.
    @discardableResult
    func workFolderCleanUp() async -> [String] {
        let folder = server.workFolder
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        var per: [String: [String]] = [:]
        for n in names where n.hasPrefix("job-") || n.hasPrefix(LegacyV1.jobPrefix) {
            let id = String(n.prefix { $0 != "." })
            guard id.count > 4, id.dropFirst(4).allSatisfy(\.isNumber) else { continue }
            per[id, default: []].append(n)
        }
        var method: [String] = []
        for (id, items) in per.sorted(by: { $0.key < $1.key }) {
            let status: JobStatus?
            do {
                let a = try await server.request("GET", "/jobs/\(id)", maxTime: 30)
                if a.status == 404 { status = .canceled } else if a.status == 200, let x = try? WireProtocol.decoder.decode(Job.self, from: a.data) {
                    status = x.status
                } else { status = nil }
            } catch { return method }   // server unreachable: next time
            guard let status, [.done, .failure, .canceled].contains(status) else { continue }
            for n in items.sorted() {
                let p = folder + "/" + n
                // companion audio with a failed check: the audio file stays for 14 days, a new job for the same plan
                // adopts it and only checks it again (server session 84)
                if status == .failure, n.hasSuffix(".mka.part") || n.hasSuffix(".mka.part.check.json") || n.hasSuffix(".mka.part.plan.json"),
                   let t = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date,
                   Date().timeIntervalSince(t) < Self.audioFileKeep { continue }
                let size = Self.size(p)
                do {
                    try FileManager.default.removeItem(atPath: p)
                    method.append(n)
                    proto("Work folder: \(n) deleted (\(id) is \(status.rawValue), \(Tools.bytes(size)))")
                } catch { proto("Work folder: \(n) not deleted: \(error)") }
            }
        }
        return method
    }

    static func revoked(_ e: Error) -> Bool {
        if case ServiceError.revoked = e { return true }
        return false
    }

    /// How long the audio file of a companion audio job with a failed check stays in the work folder (for adoption).
    static let audioFileKeep: TimeInterval = 14 * 86_400

    /// Bytes of a file, or of a folder including its contents.
    static func size(_ p: String) -> Int64 {
        let fm = FileManager.default
        var folder: ObjCBool = false
        guard fm.fileExists(atPath: p, isDirectory: &folder) else { return 0 }
        guard folder.boolValue else { return (try? fm.attributesOfItem(atPath: p))?[.size] as? Int64 ?? 0 }
        return (fm.subpaths(atPath: p) ?? []).reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: p + "/" + $1))?[.size] as? Int64 ?? 0) }
    }

    /// One job from start to finish. Errors go to the server as `status: error`.
    func process(_ a: Job) async {
        proto("\(a.id): \(a.kind.rawValue) for \(a.fileId ?? "?")")
        let snapshot = Status()
        var keep = false
        // Remark for a crash in the middle of the job; kept only if the release on shutdown did not get through
        var remarkKeep = false
        remarks(a.id, RunningRemark(job: a.id))
        defer {
            snapshot.cleanup(workKeep: keep)
            if !remarkKeep { remarks(a.id, nil) }
        }
        // Confirm receipt before the work starts (server session 52). 404 or 409: the server has already
        // reassigned the job (the confirmation came too late), so do not start. If the server is currently
        // unreachable, the work starts anyway; the next report shows whether the job is still ours.
        if let r = try? await server.request("PUT", "/jobs/\(a.id)/progress",
                                             json: try WireProtocol.encoder.encode(JobMessage(status: .running, progress: 0, message: "Accepted")), maxTime: 10),
           [404, 409].contains(r.status) {
            proto("\(a.id): no longer assigned on the server (\(r.detail)), not started")
            return
        }
        do {
            if a.kind == .thumbnail || a.kind == .backdrop {
                // The image completes the job on the server (no separate `done`)
                let done = try await withMessages(a, snapshot) { try await thumbnail(a, snapshot) }
                proto("\(a.id): done, \(done.message ?? "Thumbnail") for \(done.titleId ?? "?")")
                return
            }
            if a.kind == .recognizeSubtitles {
                // The WebVTT completes the job on the server, like the thumbnail
                let done = try await withMessages(a, snapshot) { try await recognizeSubtitles(a, snapshot) }
                proto("\(a.id): done, \(done.message ?? "Subtitles recognized")")
                return
            }
            let result = try await withMessages(a, snapshot) {
                try await run(a, snapshot)
            }
            var m = JobMessage(status: .done, message: "Done", resultFileId: result.id)
            if let p = snapshot.companionAudioCheck {
                m.message = "Companion audio done, self-check passed"
                m.messageCode = "companion_audio_checked"
                m.messageValues = ["check": .object(p)]
            }
            let messageDone = m
            let server = self.server
            _ = try await withRetry("\(a.id): Report done") { try await server.json(Job.self, "PUT", "/jobs/\(a.id)/progress", messageDone) }
            proto("\(a.id): done, \(result.id) \(result.locations.first?.path ?? "")")
        } catch let ServiceError.revoked(m) {
            proto("\(a.id): ended on the server (\(m)), work canceled")
        } catch is CancellationError {
            // The converter is shutting down: release the job on the server (status waiting) so that it is
            // reassigned right away instead of after the deadline. A separate task the cancellation does not reach.
            // Finished segments of convert_video stay for resuming.
            keep = true
            let server = self.server
            let freeSpace = await Task.detached { () -> Bool in
                let m = JobMessage(status: .waiting, message: "Converter disconnected, waiting to resume")
                guard let r = try? await server.request("PUT", "/jobs/\(a.id)/progress", json: try WireProtocol.encoder.encode(m), maxTime: 10) else { return false }
                return (200..<300).contains(r.status)
            }.value
            remarkKeep = !freeSpace
            proto(freeSpace ? "\(a.id): canceled and released on the server; it is waiting to resume"
                           : "\(a.id): canceled; release on the server failed, it goes back to waiting after the deadline")
        } catch {
            proto("\(a.id): Error: \(error)")
            var m = JobMessage(status: .failure, message: String(String(describing: error).prefix(500)))
            if case let ServiceError.check(finding) = error { m.messageCode = finding.code; m.messageValues = finding.valuesOrNil }
            if case let ServiceError.sourceMissing(finding) = error { m.message = finding.text; m.messageCode = finding.code; m.messageValues = finding.valuesOrNil }
            let server = self.server, message = m
            do { _ = try await withRetry("\(a.id): Report error") { try await server.json(Job.self, "PUT", "/jobs/\(a.id)/progress", message) } } catch {
                proto("\(a.id): Error not reported: \(error)")
            }
        }
    }

    /// Work and report loop side by side. If the server revokes the job (409, 404), the work
    /// is canceled.
    private func withMessages<T: Sendable>(_ a: Job, _ snapshot: Status, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { g in
            g.addTask { try await work() }
            g.addTask {
                // If the server is gone (restart, network), the converter keeps computing and reports as soon as
                // it answers again; the server decides about the deadline (then 409).
                var method: Date?
                var tick = 0
                while true {
                    if let reportCadence { try await reportCadence(tick) } else { try await Task.sleep(nanoseconds: UInt64(reportInterval * 1e9)) }
                    tick += 1
                    let (f, m) = snapshot.value
                    do {
                        let r = try await server.request("PUT", "/jobs/\(a.id)/progress",
                                                         json: try WireProtocol.encoder.encode(JobMessage(status: .running, progress: f, message: m, remainingTime: snapshot.remainingTime)))
                        if [404, 409].contains(r.status) { throw ServiceError.revoked(r.detail) }
                        if r.status >= 500 { throw ServiceError.server(status: r.status, r.detail) }
                        if let w = method { proto("\(a.id): Server reachable again after \(Tools.time(Date().timeIntervalSince(w))), resuming reports"); method = nil }
                        if !(200..<300).contains(r.status) { proto("\(a.id): Report \(r.status): \(r.detail)") }
                    } catch where Self.temporary(error) {
                        if method == nil { method = Date(); proto("\(a.id): Server unreachable (\(error)), still computing") }
                    }
                }
            }
            defer { g.cancelAll() }
            while let r = try await g.next() {
                if let r { return r }
            }
            throw CancellationError()
        }
    }

    /// `thumbnail`: compute the image in the work folder, deliver it as `image/jpeg`; the server answers with
    /// the completed job.
    private func thumbnail(_ a: Job, _ snapshot: Status) async throws -> Job {
        guard let fileId = a.fileId else { throw ServiceError.job("Job without file_id") }
        let server = jobServer
        let file = try await withRetry("\(a.id): Read file") { try await server.json(File.self, "GET", "/files/\(fileId)") }
        let output = server.workFolder + "/\(a.id).jpg"
        snapshot.remember(output)
        try? FileManager.default.removeItem(atPath: output)
        let selected = Store<Thumbnail.Choice>()
        let still = Store<Backdrop.Choice>()
        var work = Work(job: a, file: file, input: .stream(server, path: "/files/\(fileId)/title-stream"), output: output,
                            server: server, hint: { [proto] in proto("\(a.id): \($0)") })
        work.previewSelected = { selected.set($0) }
        work.backgroundSelected = { still.set($0) }
        try await runner.run(work) { f, m in snapshot.set(f * 0.9, m) }
        guard FileManager.default.fileExists(atPath: output) else { throw ServiceError.program("no image produced") }
        snapshot.set(0.95, "Delivering image")
        let choice = selected.value
        if let w = choice, !w.description.isEmpty { proto("\(a.id): \(w.description)") }
        if let w = still.value { proto("\(a.id): \(w.description)") }
        // the chosen position, so the server stores it with the image (server from session 23 on; older ones ignore it)
        let query = (choice?.spot.second ?? still.value?.spot.second).map { "?second=" + String(format: "%.3f", $0) } ?? ""
        let r = try await withRetry("\(a.id): Deliver image") {
            let r = try await server.upload("/jobs/\(a.id)/result" + query, file: output, type: "image/jpeg")
            if r.status >= 500 { throw ServiceError.server(status: r.status, r.detail) }
            return r
        }
        guard r.status == 201 else { throw ServiceError.server(status: r.status, "Image rejected: \(r.detail)") }
        return try WireProtocol.decoder.decode(Job.self, from: r.data)
    }

    /// Determine the target, obtain the input, run, deliver.
    private func run(_ a: Job, _ snapshot: Status) async throws -> File {
        guard let fileId = a.fileId else { throw ServiceError.job("Job without file_id") }
        let server = jobServer
        let file = try await withRetry("\(a.id): Read file") { try await server.json(File.self, "GET", "/files/\(fileId)") }
        let companionAudio = Work.isCompanionAudio(a)
        // Companion audio from a disc image: the title stream always comes from the server (the converter does not read UDF)
        let companionAudioDiscImage = companionAudio && [.iso, .img].contains(file.tech.container)
        let suffix = companionAudio ? "mka" : (a.target?.container ?? (a.kind == .smooth ? .mp4 : .mkv)) == .mp4 ? "mp4" : "mkv"
        let workFolder = server.workFolder
        // convert_video: segments in a separate folder per job (resuming)
        let videoFolder = a.kind == .convertVideo ? workFolder + "/\(a.id).video" : nil
        if let videoFolder {
            snapshot.rememberWork(videoFolder)
            if FileManager.default.fileExists(atPath: videoFolder) { proto("\(a.id): resuming (\(videoFolder))") }
        }
        // Companion audio: pipes and raw tracks per job (always starts over; a disc image is read once in full)
        let companionAudioFolder = companionAudio ? workFolder + "/\(a.id).companion-audio" : nil
        if let companionAudioFolder { snapshot.remember(companionAudioFolder) }

        let input: Work.Input
        var reference: String?          // relative to the source, if the result is written through the mount
        let output: String
        let mounted = mounts.find(file)
        if let (root, place) = mounted, !Self.writable(folderOf: root + "/" + place.path) {
            // Mount only for reading (no write permission, systemd sandbox, read-only file system): read locally, but
            // hand in the result by upload like without a mount, instead of failing after hours of work
            proto("\(a.id): no write access next to \(root)/\(place.path); the result is uploaded to the server")
            input = .file(root + "/" + place.path)
            output = workFolder + "/\(a.id).\(suffix).part"
        } else if let (root, place) = mounted {
            input = .file(root + "/" + place.path)
            let name = companionAudio ? Self.companionAudioName(place.path, file, a) { FileManager.default.fileExists(atPath: root + "/" + $0) }
                : Self.resultName(place.path, a, suffix: suffix) { FileManager.default.fileExists(atPath: root + "/" + $0) }
            reference = name
            output = root + "/" + name + ".part"
            remarks(a.id, RunningRemark(job: a.id, part: output))
        } else {
            let stream = a.kind == .convertVideo || companionAudioDiscImage ? "/files/\(fileId)/title-stream" : "/files/\(fileId)/stream"
            // Companion audio from a file without mount: download first (the self-check reads positions in the middle of the file)
            if runner.needsFile(a.kind) || (companionAudio && !companionAudioDiscImage) {
                let place = file.locations.first?.path ?? "source.mkv"
                let local = workFolder + "/\(a.id).source." + ((place as NSString).pathExtension.isEmpty ? "mkv" : (place as NSString).pathExtension)
                snapshot.remember(local)
                snapshot.set(0, "Downloading the original")
                try await server.download(stream, after: local, size: file.size)
                input = .file(local)
            } else {
                input = .stream(server, path: stream)
            }
            output = workFolder + "/\(a.id).\(suffix).part"
        }
        snapshot.remember(output)
        // Companion audio: do not delete a leftover audio file with the same name but move it aside; if it matches
        // the plan, the job adopts it (server session 84)
        if companionAudio, output.hasSuffix(".mka.part"), FileManager.default.fileExists(atPath: output) {
            let aside = String(output.dropLast(".mka.part".count)) + ".before.mka.part"
            try? FileManager.default.removeItem(atPath: aside)
            for x in ["", ".check.json", ".plan.json"] {
                try? FileManager.default.removeItem(atPath: aside + x)
                try? FileManager.default.moveItem(atPath: output + x, toPath: aside + x)
            }
        }
        try? FileManager.default.removeItem(atPath: output)

        let beginning = Date()
        var work = Work(job: a, file: file, input: input, output: output, server: server, workFolder: videoFolder ?? companionAudioFolder,
                            remainingTime: { snapshot.setRest($0) }, hint: { [proto] in proto("\(a.id): \($0)") })
        let checked = Store<[String: JSONValue]>()
        work.companionAudioChecked = { checked.set($0); snapshot.companionAudioCheck = $0 }
        work.audioFiles = audioFiles
        do {
            try await runner.run(work) { f, m in
                snapshot.set(f * 0.98, m)
            }
        } catch let ServiceError.check(m) {
            // Self-check finding: the result stays as .part for inspection, no sidecar
            snapshot.forget(output)
            proto("\(a.id): result kept: \(output)")
            throw ServiceError.check(m)
        }
        guard FileManager.default.fileExists(atPath: output) else { throw ServiceError.program("no output produced") }
        let duration = Date().timeIntervalSince(beginning)
        proto("\(a.id): computed in \(Tools.time(duration))")

        // Companion audio: if delivery fails (server 5xx, target not writable, connection), the checked audio file
        // stays with its plan remark and is adopted by a new job (server session 85: on the Pi it was gone
        // after a 500). Not on cancellation or a revoked job.
        do {
            let response: ServerConnection.Response
            if let reference {
                if case let .file(original) = input { for x in ["", ".check.json"] { Self.shareLike(original, output + x) } }
                snapshot.set(0.99, "Result is in the source")
                let body = try WireProtocol.encoder.encode(Reference(path: reference, check: checked.value))
                response = try await withRetry("\(a.id): Report result") {
                    let r = try await server.request("PUT", "/jobs/\(a.id)/result", json: body, maxTime: 600)
                    if r.status >= 500 { throw ServiceError.server(status: r.status, r.detail) }
                    return r
                }
            } else {
                snapshot.set(0.98, "Uploading the result")
                response = try await withRetry("\(a.id): Upload result") {
                    let r = try await server.upload("/jobs/\(a.id)/result", file: output)
                    if r.status >= 500 { throw ServiceError.server(status: r.status, r.detail) }
                    return r
                }
            }
            guard response.status == 201 else { throw ServiceError.server(status: response.status, "Result rejected: \(response.detail)") }
            if companionAudio { try? FileManager.default.removeItem(atPath: output + ".plan.json") }
            return try WireProtocol.decoder.decode(File.self, from: response.data)
        } catch where companionAudio && !(error is CancellationError) && !Task.isCancelled && !Self.revoked(error) {
            snapshot.forget(output)
            proto("\(a.id): result not delivered (\(error)); the audio file is kept and will be adopted by a new job: \(output)")
            throw error
        }
    }

    /// Can this process create files next to `path`?
    static func writable(folderOf path: String) -> Bool {
        FileManager.default.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
    }

    /// Whoever may read the original may read the result: server and converter usually run as different users, and the
    /// converter's umask (0027) otherwise hides the result from the server. Permissions are only added; taking over the
    /// group works if the converter is a member and is otherwise skipped.
    static func shareLike(_ original: String, _ result: String) {
        let fm = FileManager.default
        guard let a = try? fm.attributesOfItem(atPath: original), let b = try? fm.attributesOfItem(atPath: result) else { return }
        if let g = a[.groupOwnerAccountID] as? NSNumber, g != b[.groupOwnerAccountID] as? NSNumber {
            try? fm.setAttributes([.groupOwnerAccountID: g], ofItemAtPath: result)
        }
        if let m = (a[.posixPermissions] as? NSNumber)?.intValue, let own = (b[.posixPermissions] as? NSNumber)?.intValue, own | (m & 0o666) != own {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: own | (m & 0o666))], ofItemAtPath: result)
        }
    }

    /// Companion audio: `Movie (2020).iso` with playlist 800 -> `Movie (2020).p800.eac3.mka`, `Movie (2020).mkv` ->
    /// `Movie (2020).eac3.mka`; if the name already exists (an old audio file whose original has changed), with the
    /// job ID.
    static func companionAudioName(_ original: String, _ d: File, _ a: Job, returnsIt: (String) -> Bool) -> String {
        let ns = original as NSString
        var stem = ns.pathExtension.isEmpty ? original : ns.deletingPathExtension
        if [.iso, .img].contains(d.tech.container), let p = d.tech.playlist { stem += ".p\(p.number)" }
        let name = "\(stem).eac3.mka"
        return returnsIt(name) ? "\(stem).eac3.\(a.id).mka" : name
    }

    /// `Movie (2020).mkv` -> `Movie (2020).eac3.mkv` (convert_audio) or `Movie (2020).60p.mp4` (smooth),
    /// in the original's folder; if the name already exists, with the job ID.
    static func resultName(_ original: String, _ a: Job, suffix: String, returnsIt: (String) -> Bool) -> String {
        let ns = original as NSString
        let stem = ns.pathExtension.isEmpty ? original : ns.deletingPathExtension
        let addition: String = switch a.kind {
        case .smooth: "\(Int((a.parameter?["frame_rate"]?.number ?? 60).rounded()))p"
        case .convertAudio: a.target?.audio?.rawValue ?? "audio"
        case .convertVideo: "title-\(a.parameter?["dvd_title"]?.whole ?? 1).h264"   // file name shared with the server (Catalog+Jobs.swift)
        default: a.kind.rawValue
        }
        let name = "\(stem).\(addition).\(suffix)"
        return returnsIt(name) ? "\(stem).\(addition).\(a.id).\(suffix)" : name
    }
}
