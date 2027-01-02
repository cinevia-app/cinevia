import CineviaProtocol

/// Kinds the server accepts for the converter (docs/server.md, jobs section). `smooth` and
/// `convert_audio` come from CineviaProtocol (in the specification since protocol 3).
extension JobKind {
    static let forConverter: [JobKind] = [.smooth, .convertAudio, .convertVideo, .thumbnail, .recognizeSubtitles, .backdrop]
}

enum JobError: Error, Equatable {
    case notFound
    case invalid(field: String, message: Message)
    /// Job is not (or no longer) running at this converter.
    case notAssigned(Message)
    case alreadyFinished(Job)
    /// Retry only after `error` or `canceled`.
    case notRetryable(Job)
}

/// Where an uploaded result goes.
struct ResultTarget: Sendable {
    var job: Int64
    var title: Int64
    var original: Int64
    /// Root of the source, path relative to it, full path and the partial file during the upload.
    var sourcePath: String
    var path: String
    var full: String { sourcePath + "/" + path }
    var part: String { full + ".part" }
    var label: String
    var creation: JobCreation
    /// Companion audio: summary of the converter's self-check (from the reference).
    var check: [String: JSONValue]? = nil
    var companionAudio: Bool { creation.kind == .convertAudio && creation.parameter?["companion_audio"]?.bool == true }
}

extension Catalog {
    static let jobPrefix = "job-"
    static func jobId(_ n: Int64) -> String { jobPrefix + String(n) }
    /// `job-12` -> 12; IDs from before 2.0 (`LegacyV1.jobPrefix`) are read as well.
    static func jobNumber(_ id: String) -> Int64? { AccessGrant.number(id, prefix: jobPrefix) ?? LegacyV1.jobNumber(id) }
    static let deadlineStandard = 300
    static let audioSources: [AudioCodec] = [.dts, .dtshd, .truehd]

    static let columns = "id, kind, status, creation, progress, message, created, started, finished, editor, result, title, variant, editor_token, deadline, remaining_time, message_code, message_values, result_info"

    func jobFrom(_ s: Instruction) throws -> Job {
        let a = try Self.fromJSON(JobCreation.self, s.text(3))
        var r = Job(id: Self.jobId(s.number(0)), kind: JobKind(rawValue: s.text(1)), status: JobStatus(rawValue: s.text(2)),
                       titleId: a.titleId, fileId: a.fileId, sourceId: a.sourceId, target: a.target, parameter: a.parameter,
                       progress: s.decimalOrNil(4), message: s.textOrNil(5), createdAt: TimeFormat.iso(s.number(6)),
                       startedAt: s.numberOrNil(7).map(TimeFormat.iso), endedAt: s.numberOrNil(8).map(TimeFormat.iso),
                       editor: s.textOrNil(9), resultFileId: s.numberOrNil(10).map(Self.fileId))
        if r.status == .running { r.remainingTime = s.numberOrNil(15).map { Int($0) } }
        // The server's own messages have a code; the converter's are free text unless it names a
        // code (self-check: `result_inconsistent`)
        if r.message == Self.waitMessage.text { r.messageCode = Self.waitMessage.code }
        if let c = s.textOrNil(16) {
            r.messageCode = c
            r.messageValues = s.textOrNil(17).flatMap { try? Self.fromJSON([String: JSONValue].self, $0) }
        }
        r.result = s.textOrNil(18).flatMap { try? Self.fromJSON(Job.Outcome.self, $0) }
        return r
    }

    static let waitMessage = Message("waiting_on_converter")

    /// `recognize_subtitles` (server session 46, docs/converter.md): an image track (PGS, VobSub) of a file that
    /// is itself the variant (not in a disc image: the subtitle file lies next to it and applies to it alone).
    /// `parameter`: `track`, `language` (from the track if not given; ISO 639-2/B), `format` and `tesseract_language`.
    /// `fileTracks`: the subtitle files next to the file (tracks from 10001, text): `track_no_image` like an
    /// embedded text track, not `track_unknown` (server session 50, S76 after a recognition).
    static func detectParameter(_ a: JobCreation, _ tech: Tech, fileTracks: [SubtitleTrack] = []) throws -> [String: JSONValue] {
        guard ![.iso, .img].contains(tech.container) else {
            throw JobError.invalid(field: "file_id", message: Message("recognize_subtitles_only_file"))
        }
        guard let n = a.parameter?["track"]?.whole else {
            throw JobError.invalid(field: "parameter.track", message: Message("integer_from", ["from": .whole(0)]))
        }
        guard let track = (tech.subtitles + fileTracks).first(where: { $0.track == n }) else {
            throw JobError.invalid(field: "parameter.track", message: Message("track_unknown", ["track": .whole(n)]))
        }
        guard [.pgs, .vobsub].contains(track.format) else {
            throw JobError.invalid(field: "parameter.track", message: Message("track_no_image", ["track": .whole(n), "format": .text(track.format.rawValue)]))
        }
        var language = track.language ?? "und"   // language-check: german-data
        if let s = a.parameter?["language"] {
            guard let t = s.text, let norm = SubtitleFiles.languageCode(t.lowercased()) else {
                throw JobError.invalid(field: "parameter.language", message: Message("language_code"))
            }
            language = norm
        }
        return ["track": .whole(n), "language": .text(language), "format": .text(track.format.rawValue),
                "tesseract_language": .text(tesseractLanguage(language))]
    }

    /// ISO 639-2/B (as everywhere in the protocol) to the name of tesseract's language data (mostly 639-2/T); without
    /// a language, English (tesseract needs one).
    static func tesseractLanguage(_ b: String) -> String {
        let t: [String: String] = ["ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "per": "fas",
                                   "rum": "ron", "slo": "slk", "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat",
                                   "ice": "isl", "mac": "mkd", "may": "msa", "tib": "bod", "wel": "cym", "und": "eng", "mul": "eng", "zxx": "eng"]   // language-check: german-data
        return t[b] ?? b
    }

    /// The converter's `message_code`: lowercase letters, digits and `_`, at most 64 characters.
    static func messageCodeValid(_ c: String) -> String? {
        c.count <= 64 && !c.isEmpty && c.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 } ? c : nil
    }

    func jobRaw(_ n: Int64) throws -> (Job, title: Int64, variant: Int64, token: Int64?, deadline: Int)? {
        let s = try db.instruction("SELECT \(Self.columns) FROM job WHERE id = ?")
        s.bindTo(1, n)
        guard try s.line() else { return nil }
        return (try jobFrom(s), s.number(11), s.number(12), s.numberOrNil(13), Int(s.numberOrNil(14) ?? Int64(Self.deadlineStandard)))
    }

    func report(_ a: Job) {
        var d: [String: JSONValue] = ["job_id": .text(a.id), "status": .text(a.status.rawValue)]
        if let f = a.progress { d["progress"] = .number(f) }
        if let r = a.remainingTime { d["remaining_time"] = .whole(r) }
        events?.sendMessage(.jobChanged, d)
    }

    // MARK: Create

    /// `POST /jobs`. Returns the job and whether it is new (an identical open job is not
    /// created twice).
    /// `automatic`: created by the server itself (subtitles at night, Catalog+SubtitlePlan.swift), carries
    /// `parameter.automatic: true` and is only assigned within the window.
    func jobCreate(_ a: JobCreation, now: Int64, automatic: Bool = false) throws -> (Job, new: Bool) {
        guard JobKind.forConverter.contains(a.kind) else {
            throw JobError.invalid(field: "kind", message: Message("job_kind_server", ["kinds": .list(JobKind.forConverter.map { .text($0.rawValue) })]))
        }
        // Subtitle files next to the file (file system, outside the lock): only for a track from 10001
        var fileTracks: [SubtitleTrack] = []
        if a.kind == .recognizeSubtitles, let n = a.parameter?["track"]?.whole, n >= SubtitleTrack.firstFileTrack,
           let d = a.fileId, let f = AccessGrant.number(d, prefix: "dat-"), let o = try? place(variant: f) {
            fileTracks = SubtitleFiles.tracks(SubtitleFiles.find(video: o.fullPath))
        }
        // The result goes into the source: check write permission first, not only after the computation (server session 85: on the Pi
        // 500 on delivery after 20 min, the conversions folder in an archive root with 755 of another user)
        if [.smooth, .convertAudio, .convertVideo].contains(a.kind), let d = a.fileId, let f = AccessGrant.number(d, prefix: "dat-"),
           !Self.isCompanionAudio(f), let o = try? place(variant: f) {
            let companionAudio = a.kind == .convertAudio && a.parameter?["companion_audio"]?.bool == true
            if let p = Self.targetNotWritable(sourcePath: o.sourcePath, original: o.path, companionAudio: companionAudio) {
                throw JobError.invalid(field: "file_id", message: Message("target_not_writable", ["path": .text(p)]))
            }
        }
        let r = try db.withLock { () throws -> (Job, Bool) in
            try db.transaction {
                let (variant, title, tech) = try variantFor(a)
                var creation = JobCreation(kind: a.kind, titleId: Self.titleId(title), fileId: Self.fileId(variant))
                switch a.kind {
                case .smooth:
                    guard let v = tech.video else { throw JobError.invalid(field: "file_id", message: Message("no_video")) }
                    let target = a.parameter?["frame_rate"]?.number ?? 60
                    guard (24...120).contains(target) else { throw JobError.invalid(field: "parameter.frame_rate", message: Message("range_between", ["from": .whole(24), "to": .whole(120)])) }
                    if let actual = v.frameRate, actual >= target - 0.01 {
                        throw JobError.invalid(field: "parameter.frame_rate", message: Message("frame_rate_already", ["frame_rate": .number(actual)]))
                    }
                    // The converter encodes HEVC (Main10 or Main), regardless of the source codec.
                    let codec = a.target?.video ?? .hevc
                    // MP4: that is what the converter writes (AVAssetWriter), and the server reads the frame rate from it.
                    creation.target = ConversionTarget(container: a.target?.container ?? .mp4, video: codec)
                    creation.parameter = ["frame_rate": target.rounded() == target ? .whole(Int(saturating: target)) : .number(target)]
                case .convertAudio where a.parameter?["companion_audio"]?.bool == true:
                    // `companionAudioPrepare` has read tracks, parts and snapshot (server task 70)
                    guard let p = a.parameter, p["track_info"]?.list?.isEmpty == false, p["duration"]?.number != nil, p["source"] != nil else {
                        throw JobError.invalid(field: "parameter", message: Message("companion_audio_not_possible", ["reason": .text("not prepared")]))
                    }
                    if let b = try companionAudioValid(variant), Catalog.CompanionAudioSource(p["source"]).map(b.snapshot.matches) == true {
                        throw JobError.invalid(field: "file_id", message: Message("companion_audio_already_present", ["file_id": .text(b.identifier)]))
                    }
                    creation.target = ConversionTarget(container: .mka, audio: .eac3)
                    creation.parameter = p.filter { ["companion_audio", "tracks", "track_info", "duration", "source", "parts", "automatic"].contains($0.key) }
                    if automatic { creation.parameter?["automatic"] = .bool(true) } else { creation.parameter?["automatic"] = nil }
                case .convertAudio:
                    guard let codec = a.target?.audio else { throw JobError.invalid(field: "target.audio", message: Message("target_codec_missing")) }
                    guard codec.isKnown, !Self.audioSources.contains(codec) else {
                        throw JobError.invalid(field: "target.audio", message: Message("no_target", ["codec": .text(codec.rawValue)]))
                    }
                    var tracks: [Int]
                    if let requested = a.parameter?["tracks"] {
                        guard let l = requested.list?.compactMap(\.whole), l.count == requested.list?.count, !l.isEmpty else {
                            throw JobError.invalid(field: "parameter.tracks", message: Message("track_list"))
                        }
                        for n in l where !tech.audio.contains(where: { $0.track == n }) {
                            throw JobError.invalid(field: "parameter.tracks", message: Message("track_unknown", ["track": .whole(n)]))
                        }
                        tracks = l
                    } else {
                        tracks = tech.audio.filter { Self.audioSources.contains($0.codec) }.map(\.track)
                    }
                    tracks = tracks.filter { n in tech.audio.first { $0.track == n }?.codec != codec }
                    guard !tracks.isEmpty else {
                        throw JobError.invalid(field: "parameter.tracks", message: Message("no_track_convert"))
                    }
                    creation.target = ConversionTarget(container: a.target?.container ?? .mkv, audio: codec)
                    var p: [String: JSONValue] = ["tracks": .list(tracks.map { .whole($0) })]
                    if let k = a.parameter?["channels"]?.whole {
                        guard (1...8).contains(k) else { throw JobError.invalid(field: "parameter.channels", message: Message("range_between", ["from": .whole(1), "to": .whole(8)])) }
                        p["channels"] = .whole(k)
                    }
                    creation.parameter = p
                case .convertVideo:
                    // `jobPrepare` has read the DVD title
                    guard a.parameter?["dvd_title"]?.whole != nil, a.parameter?["sections"]?.list?.isEmpty == false else {
                        throw JobError.invalid(field: "file_id", message: Message("convert_video_only_dvd"))
                    }
                    creation.target = ConversionTarget(container: .mkv, video: .h264)
                    creation.parameter = a.parameter
                case .thumbnail:
                    // `jobPrepare` has determined the byte range around 10 % of the duration
                    guard a.parameter?["from"]?.whole != nil, a.parameter?["to"]?.whole != nil else {
                        throw JobError.invalid(field: "file_id", message: Message("thumbnail_only_dvd"))
                    }
                    creation.parameter = a.parameter
                case .recognizeSubtitles:
                    creation.parameter = try Self.detectParameter(a, tech, fileTracks: fileTracks)
                    if automatic { creation.parameter?["automatic"] = .bool(true) }
                case .backdrop:
                    // `jobPrepare` has determined the variant and positions (server session 73)
                    guard a.parameter?["positions"]?.list?.isEmpty == false, a.parameter?["source"]?.text != nil else {
                        throw JobError.invalid(field: "file_id", message: Message("backdrop_not_possible", ["reason": .text("no positions")]))
                    }
                    creation.parameter = a.parameter
                    if automatic { creation.parameter?["automatic"] = .bool(true) } else { creation.parameter?["automatic"] = nil }
                default: break
                }
                let json = try Self.json(creation)
                // Identical open job: return that one
                let equal = try db.instruction("SELECT \(Self.columns) FROM job WHERE creation = ? AND status IN ('waiting', 'running') LIMIT 1")
                equal.bindTo(1, json)
                if try equal.line() { return (try jobFrom(equal), false) }
                let s = try db.instruction("INSERT INTO job (kind, status, title, variant, creation, progress, message, created) VALUES (?, 'waiting', ?, ?, ?, 0, ?, ?)")
                s.bindTo(1, a.kind.rawValue); s.bindTo(2, title); s.bindTo(3, variant); s.bindTo(4, json)
                s.bindTo(5, Self.waitMessage.text); s.bindTo(6, now)
                try s.done()
                return (try jobRaw(db.lastLine)!.0, true)
            }
        }
        var a = r.0
        try db.withLock { supplement(&a, try waitQueue(), reason: try videoWaitReason(now: now), now: now) }
        if r.1 { report(a) }
        return (a, r.1)
    }

    /// Variant from `file_id` or, with only `title_id`, the first original variant of the title.
    func variantFor(_ a: JobCreation) throws -> (Int64, Int64, Tech) {
        let s: Instruction
        if let d = a.fileId {
            guard let n = AccessGrant.number(d, prefix: "dat-") else { throw JobError.invalid(field: "file_id", message: Message("does_not_exist", ["id": .text(d)])) }
            s = try db.instruction("SELECT id, title, tech FROM variant WHERE id = ?")
            s.bindTo(1, n)
        } else if let t = a.titleId {
            guard let n = AccessGrant.number(t, prefix: "tit-") else { throw JobError.invalid(field: "title_id", message: Message("does_not_exist", ["id": .text(t)])) }
            s = try db.instruction("SELECT id, title, tech FROM variant WHERE title = ? ORDER BY role <> 'original', id LIMIT 1")
            s.bindTo(1, n)
        } else {
            throw JobError.invalid(field: "file_id", message: Message("file_or_title"))
        }
        guard try s.line() else {
            throw JobError.invalid(field: a.fileId != nil ? "file_id" : "title_id", message: Message("does_not_exist", ["id": .text(a.fileId ?? a.titleId ?? "")]))
        }
        if let t = a.titleId, a.fileId != nil, Self.titleId(s.number(1)) != t {
            throw JobError.invalid(field: "title_id", message: Message("file_not_from_title", ["file_id": .text(a.fileId!), "title_id": .text(t)]))
        }
        return (s.number(0), s.number(1), try Self.fromJSON(Tech.self, s.text(2)))
    }

    /// Without lock. Titles with an open `convert_video` and its state (`running` before `waiting`), for
    /// `TitleSummary.conversion`. The table is small; the server queries it again for each list.
    func openVideoJobs() throws -> [Int64: JobStatus] {
        let s = try db.instruction("SELECT title, status FROM job WHERE kind = 'convert_video' AND status IN ('waiting', 'running')")
        var r: [Int64: JobStatus] = [:]
        while try s.line() {
            let st = JobStatus(rawValue: s.text(1))
            if r[s.number(0)] != .running { r[s.number(0)] = st }
        }
        return r
    }

    // MARK: Read, cancel

    /// Newest first. `fromPoint` is the position from the cursor. `profile`: without the jobs of titles its age rating locks.
    func jobs(status: [JobStatus], kind: JobKind?, limit: Int, fromPoint: Int, now: Int64, profile: ProfileLine? = nil) throws -> Listing<Job> {
        try deadlinesCheck(now: now)
        return try db.withLock {
            var conditions: [String] = []
            if !status.isEmpty { conditions.append("status IN (\(status.map { "'\($0.rawValue.filter(\.isLetter))'" }.joined(separator: ",")))") }
            if kind != nil { conditions.append("kind = ?") }
            let location = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            let limited = profile.flatMap { $0.seesEverything ? nil : $0 }
            let s = try db.instruction("SELECT \(Self.columns) FROM job \(location) ORDER BY id DESC" + (limited == nil ? " LIMIT ? OFFSET ?" : ""))
            var i: Int32 = 1
            if let kind { s.bindTo(i, kind.rawValue); i += 1 }
            var r: [Job] = []
            if let limited {
                // The cursor counts what the profile sees
                var skip = fromPoint
                while r.count <= limit, try s.line() {
                    guard let a = try Self.shown(jobFrom(s), visible: s.numberOrNil(11).map { try seesKnownWithoutLock(limited, title: $0) }) else { continue }
                    if skip > 0 { skip -= 1 } else { r.append(a) }
                }
            } else {
                s.bindTo(i, Int64(limit + 1)); s.bindTo(i + 1, Int64(fromPoint))
                while try s.line() { r.append(try jobFrom(s)) }
            }
            let queue = try waitQueue(), reason = try videoWaitReason(now: now)
            for i in r.indices { supplement(&r[i], queue, reason: reason, now: now) }
            let more = r.count > limit
            return Listing(Array(r.prefix(limit)), next: more ? "s\(fromPoint + limit)" : nil)
        }
    }

    /// What a profile with an age rating gets of a job. `visible`: whether it sees the title; nil for a job without one (scan):
    /// there the folder and the text of an error stay out, they may name any film.
    private static func shown(_ a: Job, visible: Bool?) -> Job? {
        if let visible { return visible ? a : nil }
        var a = a
        a.parameter?["path"] = nil
        if a.parameter?.isEmpty == true { a.parameter = nil }
        guard let code = a.messageCode else { a.message = nil; return a }
        guard var values = a.messageValues else { return a }
        if values["subfolder"] != nil { values["subfolder"] = .text("") }
        if values["error"] != nil { values["error"] = .text("-") }
        let m = Message(code, values)
        a.message = m.text; a.messageValues = m.valuesOrNil
        return a
    }

    /// Does the profile see the title of the job? Jobs without a title and unknown jobs: true.
    func sees(_ p: ProfileLine, job n: Int64) throws -> Bool {
        guard !p.seesEverything else { return true }
        return try db.withLock {
            let s = try db.instruction("SELECT title FROM job WHERE id = ?")
            s.bindTo(1, n)
            guard try s.line(), let title = s.numberOrNil(0) else { return true }
            return try seesKnownWithoutLock(p, title: title)
        }
    }

    /// `profile`: nil also if its age rating locks the title.
    func job(_ n: Int64, now: Int64 = Posix.now, profile: ProfileLine? = nil) throws -> Job? {
        try db.withLock {
            guard let (raw, title, _, _, _) = try jobRaw(n) else { return nil }
            var a = raw
            if let p = profile, !p.seesEverything {
                guard let x = try Self.shown(raw, visible: title == 0 ? nil : seesKnownWithoutLock(p, title: title)) else { return nil }
                a = x
            }
            supplement(&a, try waitQueue(), reason: try videoWaitReason(now: now), now: now)
            return a
        }
    }

    /// Position in the queue and why a `convert_video` is waiting (night window, limits); likewise a self-created
    /// `recognize_subtitles` outside its window.
    private func supplement(_ a: inout Job, _ queue: [Int64], reason: Message?, now: Int64) {
        guard a.status == .waiting, let n = Catalog.jobNumber(a.id), let i = queue.firstIndex(of: n) else { return }
        a.space = i + 1
        if a.kind == .convertVideo, let m = reason, !(m.code == "waiting_on_day_limit" && a.startedAt != nil) {
            a.message = m.text; a.messageCode = m.code; a.messageValues = m.values
        }
        if a.kind == .recognizeSubtitles || a.kind == .backdrop, Self.automatic(a.parameter), a.messageCode == Self.waitMessage.code {
            let f = subtitleWindow
            if !f.contains(NightWindow.minute(now)) {
                let m = Message("waiting_on_night_window", ["from": .text(Self.time(f.from)), "to": .text(Self.time(f.to))])
                a.message = m.text; a.messageCode = m.code; a.messageValues = m.values
            }
        }
    }

    /// Why no `convert_video` is assigned now: night window closed, already `conversionConcurrent`
    /// running, or `conversionsPerDay` already started today; nil = one may start. Without lock.
    func videoWaitReason(now: Int64) throws -> Message? {
        if let f = conversionNightWindow, !f.contains(NightWindow.minute(now)) {
            return Message("waiting_on_night_window", ["from": .text(Self.time(f.from)), "to": .text(Self.time(f.to))])
        }
        if let g = conversionConcurrent, try videoRunning() >= g {
            return Message("waiting_on_concurrent", ["concurrent": .whole(g)])
        }
        if let t = conversionsPerDay, try videoStarted(since: NightWindow.startOfDay(now, conversionNightWindow)) >= t {
            return Message("waiting_on_day_limit", ["per_day": .whole(t)])
        }
        return nil
    }

    func videoRunning() throws -> Int {
        let s = try db.instruction("SELECT count(*) FROM job WHERE kind = 'convert_video' AND status = 'running'")
        _ = try s.line()
        return Int(s.number(0))
    }

    /// `convert_video` jobs first assigned since `since` (whatever their outcome).
    func videoStarted(since: Int64) throws -> Int {
        let s = try db.instruction("SELECT count(*) FROM job WHERE kind = 'convert_video' AND started >= ?")
        s.bindTo(1, since)
        _ = try s.line()
        return Int(s.number(0))
    }

    /// `GET/PATCH /settings` (SettingsStore) sets the values at runtime.
    func conversionSet(nightWindow: NightWindow?, order: String, concurrent: Int?, perDay: Int?) {
        db.withLock {
            conversionNightWindow = nightWindow
            conversionOrder = order
            conversionConcurrent = concurrent
            conversionsPerDay = perDay
        }
    }

    static func time(_ minute: Int) -> String {
        let h = minute / 60 % 24, m = minute % 60
        return (h < 10 ? "0" : "") + "\(h):" + (m < 10 ? "0" : "") + "\(m)"
    }

    func jobCancel(_ n: Int64, now: Int64) throws -> Job {
        let a = try db.withLock { () throws -> Job in
            guard let (a, _, _, _, _) = try jobRaw(n) else { throw JobError.notFound }
            guard [.waiting, .running].contains(a.status) else { throw JobError.alreadyFinished(a) }
            let s = try db.instruction("UPDATE job SET status = 'canceled', finished = ?, message = 'Canceled', message_code = NULL, message_values = NULL, deadline_to = NULL WHERE id = ?")
            s.bindTo(1, now); s.bindTo(2, n)
            try s.done()
            return try jobRaw(n)!.0
        }
        report(a)
        return a
    }

    /// `POST /jobs/{id}/retry`: the job whose creation is created again; only after
    /// `error` or `canceled` (a done job has its result, an open one is still running).
    func jobToRetry(_ n: Int64) throws -> Job {
        try db.withLock { () throws -> Job in
            guard let (a, _, _, _, _) = try jobRaw(n) else { throw JobError.notFound }
            guard [.failure, .canceled].contains(a.status) else { throw JobError.notRetryable(a) }
            return a
        }
    }

    /// Release running jobs whose converter has stopped reporting.
    func deadlinesCheck(now: Int64) throws {
        // Sweep: confirmations whose time is up that the timer has not checked yet
        for (n, token) in receipt.allDue(now: Double(now) - 1) {
            try receiptNotConfirmed(n, token: token)
        }
        let freeSpace = try db.withLock { () throws -> [Job] in
            let s = try db.instruction("SELECT id FROM job WHERE status = 'running' AND deadline_to < ?")
            s.bindTo(1, now)
            var ids: [Int64] = []
            while try s.line() { ids.append(s.number(0)) }
            guard !ids.isEmpty else { return [] }
            // Result already accepted, only `done` never came (converter or server failed afterwards): done,
            // do not compute again (server session 41)
            let withResult = try db.instruction("""
                UPDATE job SET status = 'done', progress = 1, finished = ?, deadline_to = NULL, remaining_time = NULL,
                    message = 'Result accepted, converter did not report afterwards', message_code = NULL, message_values = NULL
                WHERE id = ? AND result IS NOT NULL
                """)
            let u = try db.instruction("UPDATE job SET status = 'waiting', editor = NULL, editor_token = NULL, deadline_to = NULL, progress = 0, remaining_time = NULL, message = 'Converter did not report, waiting again', message_code = NULL, message_values = NULL WHERE id = ?")
            var r: [Job] = []
            for id in ids {
                withResult.reset(); withResult.bindTo(1, now); withResult.bindTo(2, id)
                try withResult.done()
                if db.changedLines == 0 {
                    u.reset(); u.bindTo(1, id)
                    try u.done()
                }
                r.append(try jobRaw(id)!.0)
            }
            return r
        }
        for a in freeSpace { report(a) }
    }

    /// A just-assigned job whose claimer is no longer connected (long polling, the converter has closed the
    /// connection in the meantime): `waiting` again at once instead of hanging as `running` until the deadline
    /// (server session 51). Only if it is still assigned to exactly this token; otherwise nil.
    @discardableResult
    func jobReturn(_ n: Int64, token: Int64, message: String = "Converter was no longer connected, waiting again") throws -> Job? {
        let a = try db.withLock { () throws -> Job? in
            let u = try db.instruction("""
                UPDATE job SET status = 'waiting', editor = NULL, editor_token = NULL, deadline_to = NULL, progress = 0, remaining_time = NULL,
                    message = ?, message_code = NULL, message_values = NULL
                WHERE id = ? AND status = 'running' AND editor_token = ? AND result IS NULL
                """)
            u.bindTo(1, message); u.bindTo(2, n); u.bindTo(3, token)
            try u.done()
            guard db.changedLines > 0 else { return nil }
            return try jobRaw(n)?.0
        }
        if let a { report(a) }
        return a
    }

    /// The receipt confirmation did not arrive (server session 52): `waiting` again at once and taken from the token, so
    /// it gets `409 job_reassigned` afterwards. Only if the job is still assigned to exactly this token and has no
    /// result; otherwise nil.
    @discardableResult
    func receiptNotConfirmed(_ n: Int64, token: Int64) throws -> Job? {
        guard let a = try jobReturn(n, token: token, message: "Converter did not confirm receipt, waiting again") else { return nil }
        receipt.revoked(n, token: token)
        receipt.reassigned(.notConfirmed)
        return a
    }

    /// `409` for a converter that does not (or no longer) own the job: `job_reassigned` if it lost it for lack of
    /// confirmation, otherwise `job_not_assigned`.
    func notAssigned(_ n: Int64, id: String, status: String, token: Int64) -> JobError {
        if receipt.wasRevoked(n, token: token) {
            return .notAssigned(Message("job_reassigned", ["job_id": .text(id), "status": .text(status)]))
        }
        return .notAssigned(Message("job_not_assigned", ["job_id": .text(id), "status": .text(status)]))
    }

    // MARK: Converter

    /// `POST /jobs/claim`: oldest waiting job the converter can do.
    func jobClaim(supports: JobClaim.Can, kinds: [JobKind]? = nil, deadline: Int, editor: String, token: Int64, now: Int64) throws -> Job? {
        try deadlinesCheck(now: now)
        let a = try db.withLock { () throws -> Job? in
            try db.transaction {
                let videoFree = try videoWaitReason(now: now)
                var selected: Int64?
                for n in try waitQueue() {
                    guard let (a, _, _, _, _) = try jobRaw(n) else { continue }
                    if let kinds, !kinds.contains(a.kind) { continue }
                    let matches = switch a.kind {
                    case .smooth: a.target?.video.map { supports.video?.contains($0) == true } ?? false
                    // Companion audio from the queue (server task 70): does not start while a stream is playing
                    case .convertAudio: (a.target?.audio.map { supports.audio?.contains($0) == true } ?? false)
                        && !(Self.automatic(a.parameter) && playbackRunning?() == true)
                    // An already started (interrupted) job does not count against the daily limit again
                    case .convertVideo: (videoFree == nil || (videoFree?.code == "waiting_on_day_limit" && a.startedAt != nil))
                        && (a.target?.video.map { supports.video?.contains($0) == true } ?? false)
                    // A few seconds of work: without night window and limits, ahead of the video jobs in the queue
                    case .thumbnail: supports.kinds?.contains(.thumbnail) == true
                    // Minutes per track, needs tesseract at the converter: only one that explicitly supports it; manually created ones
                    // without night window, self-created ones (server session 59) only within their window
                    case .recognizeSubtitles: supports.kinds?.contains(.recognizeSubtitles) == true
                        && (!Self.automatic(a.parameter) || subtitleWindow.contains(NightWindow.minute(now)))
                    // Still image (server session 73): seconds up to a minute; self-created ones only within the subtitle window
                    case .backdrop: supports.kinds?.contains(.backdrop) == true
                        && (!Self.automatic(a.parameter) || subtitleWindow.contains(NightWindow.minute(now)))
                    default: false
                    }
                    guard matches else { continue }
                    // Source missing, moved or unreachable (server session 41): do not assign, otherwise the
                    // converter starts, fails while loading and the job ends as `error`. It waits until the
                    // scan finds the file again (move: same ID), and then starts.
                    if let m = try jobSourceMissing(n) {
                        if a.messageCode != m.code {
                            let w = try db.instruction("UPDATE job SET message = ?, message_code = ?, message_values = ? WHERE id = ? AND status = 'waiting'")
                            w.bindTo(1, m.text); w.bindTo(2, m.code); w.bindTo(3, m.valuesOrNil.flatMap { try? Self.json($0) }); w.bindTo(4, n)
                            try w.done()
                        }
                        continue
                    }
                    selected = n
                    break
                }
                guard let n = selected else { return nil }
                let u = try db.instruction("""
                    UPDATE job SET status = 'running', started = coalesce(started, ?), editor = ?, editor_token = ?,
                        deadline = ?, deadline_to = ?, progress = 0, remaining_time = NULL, message = 'At the converter', message_code = NULL, message_values = NULL WHERE id = ?
                    """)
                u.bindTo(1, now); u.bindTo(2, editor); u.bindTo(3, token); u.bindTo(4, Int64(deadline))
                u.bindTo(5, now + Int64(deadline)); u.bindTo(6, n)
                try u.done()
                receipt.againAssign(n, token: token)
                return try jobRaw(n)!.0
            }
        }
        if let a { report(a) }
        return a
    }

    /// Under the lock: message `waiting_on_file` if the job's file is missing (column `missing`), is not at
    /// its path (moved, the scan is pending) or its source is unreachable; otherwise nil.
    func jobSourceMissing(_ job: Int64) throws -> Message? {
        let s = try db.instruction("""
            SELECT d.source, d.path, d.missing, f.id FROM job a JOIN variant f ON f.id = a.variant JOIN file d ON d.id = f.place
            WHERE a.id = ?
            """)
        s.bindTo(1, job)
        guard try s.line() else { return nil }
        guard s.numberOrNil(2) != nil || Posix.info(s.text(0) + "/" + s.text(1)) == nil else { return nil }
        return Message("waiting_on_file", ["file_id": .text(Self.fileId(s.number(3)))])
    }

    /// `PUT /jobs/{id}/progress`.
    func jobReport(_ n: Int64, _ m: JobMessage, token: Int64, now: Int64) throws -> Job {
        let a = try db.withLock { () throws -> Job in
            guard let (a, _, _, owner, deadline) = try jobRaw(n) else { throw JobError.notFound }
            guard a.status == .running, owner == token else { throw notAssigned(n, id: a.id, status: a.status.rawValue, token: token) }
            let message = m.message.map { String($0.prefix(500)) }
            // Code only with text; a new text without code clears the old code
            let code = message == nil ? nil : m.messageCode.flatMap(Self.messageCodeValid)
            let values = code == nil ? nil : m.messageValues.flatMap { w -> String? in
                guard let t = try? Self.json(w), t.utf8.count <= 16_384 else { return nil }
                return t
            }
            func codeSet() throws {
                guard message != nil else { return }
                let s = try db.instruction("UPDATE job SET message_code = ?, message_values = ? WHERE id = ?")
                s.bindTo(1, code); s.bindTo(2, values); s.bindTo(3, n)
                try s.done()
            }
            switch m.status {
            case .running:
                let f = m.progress.map { min(1, max(0, $0)) }
                let s = try db.instruction("UPDATE job SET progress = coalesce(?, progress), message = coalesce(?, message), deadline_to = ?, remaining_time = ? WHERE id = ?")
                s.bindTo(1, f); s.bindTo(2, message); s.bindTo(3, now + Int64(deadline)); s.bindTo(4, m.remainingTime.map { Int64(max(0, $0)) }); s.bindTo(5, n)
                try s.done()
            case .done:
                guard let e = a.resultFileId else {
                    throw JobError.invalid(field: "status", message: Message("result_missing", ["job_id": .text(a.id)]))
                }
                if let reported = m.resultFileId, reported != e {
                    throw JobError.invalid(field: "result_file_id", message: Message("result_is", ["result": .text("\(e)")]))
                }
                let s = try db.instruction("UPDATE job SET status = 'done', progress = 1, message = coalesce(?, 'Done'), finished = ?, deadline_to = NULL WHERE id = ?")
                s.bindTo(1, message); s.bindTo(2, now); s.bindTo(3, n)
                try s.done()
            case .failure:
                let s = try db.instruction("UPDATE job SET status = 'error', message = coalesce(?, 'Error at the converter'), finished = ?, deadline_to = NULL WHERE id = ?")
                s.bindTo(1, message); s.bindTo(2, now); s.bindTo(3, n)
                try s.done()
            case .waiting where a.resultFileId != nil:
                // Result already accepted: do not assign again (otherwise a converter computes everything once more)
                let s = try db.instruction("UPDATE job SET status = 'done', progress = 1, message = 'Result accepted', finished = ?, deadline_to = NULL WHERE id = ?")
                s.bindTo(1, now); s.bindTo(2, n)
                try s.done()
            case .waiting:
                // Converter is shutting down (SIGINT/SIGTERM): assignable again at once instead of after the deadline;
                // the work folder at the converter stays for resuming
                let s = try db.instruction("UPDATE job SET status = 'waiting', editor = NULL, editor_token = NULL, deadline_to = NULL, remaining_time = NULL, message = coalesce(?, 'Converter disconnected, waiting to resume') WHERE id = ?")
                s.bindTo(1, message); s.bindTo(2, n)
                try s.done()
            default:
                throw JobError.invalid(field: "status", message: Message("one_of", ["values": .list([.text("running"), .text("waiting"), .text("done"), .text("error")])]))
            }
            try codeSet()
            return try jobRaw(n)!.0
        }
        report(a)
        return a
    }

    // MARK: Result

    /// Before the upload: is this converter allowed, and where does the file go.
    /// `path`: the converter wrote the file itself as `<path>.part` into the source
    /// (relative to the source, in the folder of the original or in `.conversions/`).
    func resultTarget(_ n: Int64, token: Int64, path preset: String? = nil) throws -> ResultTarget {
        try db.withLock {
            guard let (a, title, variant, owner, _) = try jobRaw(n) else { throw JobError.notFound }
            guard a.status == .running, owner == token else { throw notAssigned(n, id: a.id, status: a.status.rawValue, token: token) }
            guard a.resultFileId == nil else { throw JobError.invalid(field: "result", message: Message("result_already_present", ["file_id": .text(a.resultFileId!)])) }
            guard let place = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", variant).first else {
                throw JobError.invalid(field: "file_id", message: Message("original_gone"))
            }
            // Part of the file name: no `/` (the audio kind comes from the creation, unchecked on import)
            let label = Self.fileNamePart(Self.label(a))
            var stem = place.name
            if let p = stem.lastIndex(of: "."), p != stem.startIndex { stem = String(stem[..<p]) }
            let companionAudio = a.kind == .convertAudio && a.parameter?["companion_audio"]?.bool == true
            let suffix = companionAudio ? "mka" : a.target?.container == .mp4 ? "mp4" : "mkv"
            if let v = preset {
                try Self.refCheck(v, original: place.path, suffix: suffix, sourcePath: place.sourcePath)
                return ResultTarget(job: n, title: title, original: variant, sourcePath: place.sourcePath, path: v,
                                    label: label, creation: a.creation)
            }
            if companionAudio {
                // Audio file next to the original, not in `.conversions/`
                let playlist = try db.texts("SELECT playlist FROM variant WHERE id = ?", String(variant)).first ?? ""
                var path = Self.companionAudioPath(original: place.path, playlist: playlist)
                if Posix.info(place.sourcePath + "/" + path) != nil { path = String(path.dropLast(4)) + ".\(a.id).mka" }
                return ResultTarget(job: n, title: title, original: variant, sourcePath: place.sourcePath, path: path,
                                    label: "Companion audio", creation: a.creation)
            }
            if a.kind == .convertVideo, let t = a.parameter?["dvd_title"]?.whole { stem += " title-\(t)" }
            var path = "\(Posix.conversionFolder)/\(stem) [\(label)].\(suffix)"
            if Posix.info(place.sourcePath + "/" + path) != nil { path = "\(Posix.conversionFolder)/\(stem) [\(label)] \(a.id).\(suffix)" }
            return ResultTarget(job: n, title: title, original: variant, sourcePath: place.sourcePath, path: path,
                                label: label, creation: a.creation)
        }
    }

    /// Folder the result goes into, if the server may not write there; nil if it may. Companion audio: the
    /// folder of the original; otherwise `.conversions/` of the source (if it does not exist yet, the root where it will be created).
    static func targetNotWritable(sourcePath: String, original: String, companionAudio: Bool) -> String? {
        let folder: String
        if companionAudio {
            let o = original.split(separator: "/").dropLast().joined(separator: "/")
            folder = o.isEmpty ? sourcePath : sourcePath + "/" + o
        } else {
            let u = sourcePath + "/" + Posix.conversionFolder
            folder = Posix.info(u)?.isDirectory == true ? u : sourcePath
        }
        return Posix.writeProbe(folder) == nil ? nil : folder
    }

    static func folderFrom(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "." }
        return i == path.startIndex ? "/" : String(path[..<i])
    }

    /// The reference may only point to a new file next to the original or in `.conversions/`.
    static func refCheck(_ v: String, original: String, suffix: String, sourcePath: String) throws {
        func no(_ m: Message) -> JobError { .invalid(field: "path", message: m) }
        let parts = v.split(separator: "/", omittingEmptySubsequences: false)
        guard !v.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !v.contains("\0") else {
            throw no(Message("path_relative"))
        }
        let folder = original.split(separator: "/").dropLast().joined(separator: "/")
        let target = parts.dropLast().joined(separator: "/")
        guard target == folder || Posix.conversionFolders.contains(target) else {
            throw no(Message("path_folder", ["folder": .text(folder.isEmpty ? "/" : folder), "conversions": .text(Posix.conversionFolder)]))
        }
        guard v.lowercased().hasSuffix("." + suffix) else { throw no(Message("path_suffix", ["suffix": .text(suffix)])) }
        guard v != original, Posix.info(sourcePath + "/" + v) == nil else { throw no(Message("path_present", ["path": .text(v)])) }
    }

    /// Part of a file name: `/` and NUL become `_`.
    static func fileNamePart(_ s: String) -> String { String(s.map { $0 == "/" || $0 == "\0" ? "_" : $0 }) }

    static func label(_ a: Job) -> String {
        switch a.kind {
        case .smooth:
            let b = a.parameter?["frame_rate"]?.number ?? 60
            return "\(b.rounded() == b ? String(Int(saturating: b)) : String(b)) fps"
        case .convertAudio:
            let names: [AudioCodec: String] = [.eac3: "E-AC-3", .ac3: "AC-3", .flac: "FLAC", .pcm: "PCM", .aac: "AAC", .opus: "Opus", .alac: "ALAC"]
            return "Audio " + (a.target?.audio.map { names[$0] ?? $0.rawValue } ?? "?")
        case .convertVideo: return "converted"
        default: return a.kind.rawValue
        }
    }

    /// Checks the uploaded file against the job. nil = matches, otherwise the reason.
    static func resultCheck(_ t: Tech, _ creation: JobCreation) -> Message? {
        switch creation.kind {
        case .smooth:
            let expected = creation.parameter?["frame_rate"]?.number ?? 60
            guard let actual = t.video?.frameRate else { return Message("result_without_frame_rate") }
            return abs(actual - expected) < 0.1 ? nil : Message("result_frame_rate", ["actual": .number(actual), "should": .number(expected)])
        case .convertAudio where creation.parameter?["companion_audio"]?.bool == true:
            return companionAudioCheck(t, creation)
        case .convertAudio:
            guard let expected = creation.target?.audio else { return nil }
            return t.audio.contains { $0.codec == expected } ? nil : Message("result_without_codec", ["codec": .text(expected.rawValue)])
        case .convertVideo:
            return t.video?.codec == .h264 ? nil : Message("result_without_codec", ["codec": .text("h264")])
        default: return nil
        }
    }

    /// Record the fully uploaded file (already in place) as a new variant of the title.
    func resultAccept(_ z: ResultTarget, _ e: TechnicalReader.Outcome, info: Posix.FileInfo, now: Int64) throws -> File {
        if z.companionAudio { return try companionAudioAccept(z, e, info: info, now: now) }
        let variant = try db.withLock { () throws -> Int64 in
            try db.transaction {
                let d = try db.instruction("""
                    INSERT INTO file (source, path, size, changed, watched, tech_status, first_time) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?5)
                    ON CONFLICT (source, path) DO UPDATE SET size = excluded.size, changed = excluded.changed,
                        tech_status = excluded.tech_status
                    """)
                d.bindTo(1, z.sourcePath); d.bindTo(2, z.path); d.bindTo(3, Int64(info.size)); d.bindTo(4, info.changed)
                d.bindTo(5, max(now, lastRun)); d.bindTo(6, "\(info.size)-\(info.changed)")
                try d.done()
                let o = try db.instruction("SELECT id FROM file WHERE source = ? AND path = ?")
                o.bindTo(1, z.sourcePath); o.bindTo(2, z.path)
                _ = try o.line()
                let place = o.number(0)
                try db.run("DELETE FROM variant WHERE place = \(place)")
                let f = try variantCreate(title: z.title, place: place, playlist: "", role: .conversion, derivedFrom: z.original,
                                           label: z.label, kind: e.kind, tech: e.tech)
                let u = try db.instruction("UPDATE job SET result = ?, result_target = NULL, message = 'Result accepted', message_code = NULL, message_values = NULL WHERE id = ?")
                u.bindTo(1, f); u.bindTo(2, z.job)
                try u.done()
                return f
            }
        }
        forget(title: [z.title])
        sidecarsWrite(title: z.title, now: now)
        events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(z.title))])
        if let a = try job(z.job) { report(a) }
        return try file(variant, reachable: reachability())!
    }
}
