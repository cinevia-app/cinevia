#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import CineviaCore
import CineviaProtocol

/// Job `convert_video` (server session 15, docs/converter.md 9): a DVD title to H.264.
/// The Apple TV has no MPEG-2 decoder; the DVD images only play there converted.
///
/// The server decodes nothing. When creating the job it reads the IFO via the core and puts everything the
/// converter needs into `parameter`: title number, aspect ratio, kind of frames, audio and
/// subtitle streams with language, color table of the subtitles, chapters and sections of the title stream
/// (byte ranges at VOBU boundaries). The converter fetches the sections via `GET /files/{id}/title-stream`
/// with Range and can thus continue at the next section after an abort.
extension Catalog {
    /// Length of a section (seconds): small enough that an abort costs little, large enough that
    /// the seams (one each in the finished movie) are rare.
    static let sectionSeconds = 300.0
    static let crfStandard = 18

    /// Before `jobCreate`: for `convert_video` read the DVD title of the variant and complete `parameter`
    /// (opening the disc image takes time, hence outside the lock). Other kinds unchanged, except that the
    /// `target.frame_rate` and `target.tracks` of the protocol move to `parameter`, where the server keeps them; a value
    /// already there (the older place) stays.
    func jobPrepare(_ requested: JobCreation) async throws -> JobCreation {
        var a = requested
        if let r = a.target?.frameRate, a.parameter?["frame_rate"] == nil { a.parameter = a.parameter ?? [:]; a.parameter?["frame_rate"] = .number(r) }
        if let t = a.target?.tracks, a.parameter?["tracks"] == nil { a.parameter = a.parameter ?? [:]; a.parameter?["tracks"] = .list(t.map { .whole($0) }) }
        if a.kind == .backdrop { return try await backgroundPrepare(a) }
        if Self.companionAudioRequested(a) { return try await companionAudioPrepare(a) }
        guard a.kind == .convertVideo || a.kind == .thumbnail else { return a }
        let (variant, place, tech) = try db.withLock { () throws -> (Int64, Place, Tech) in
            let (f, _, t) = try variantFor(a)
            guard let o = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", f).first else {
                throw JobError.invalid(field: "file_id", message: Message("original_gone"))
            }
            let missing = try db.instruction("SELECT 1 FROM file WHERE id = ? AND missing IS NOT NULL")
            missing.bindTo(1, o.id)
            if try missing.line() { throw JobError.invalid(field: "file_id", message: Message("file_missing", ["file_id": .text(Self.fileId(f))])) }
            return (f, o, t)
        }
        guard [.iso, .img].contains(tech.container), let playlist = tech.playlist, !playlist.name.lowercased().hasSuffix(".mpls") else {
            throw JobError.invalid(field: "file_id", message: Message(a.kind == .thumbnail ? "thumbnail_only_dvd" : "convert_video_only_dvd"))
        }
        if a.kind == .thumbnail {
            let dvd: [String: JSONValue]
            do { dvd = try await Self.dvdParameter(path: place.fullPath, titleName: playlist.name, tech: tech) } catch let f as JobError {
                throw f
            } catch {
                throw JobError.invalid(field: "file_id", message: Message("dvd_unreadable", ["reason": .text("\(error)")]))
            }
            guard let p = Self.previewParameter(dvd) else { throw JobError.invalid(field: "file_id", message: Message("thumbnail_only_dvd")) }
            var r = a
            r.fileId = Self.fileId(variant)
            r.parameter = p
            r.target = nil
            return r
        }
        if let v = tech.video?.codec, v != .mpeg2 {
            throw JobError.invalid(field: "file_id", message: Message("video_already", ["codec": .text(v.rawValue)]))
        }
        var p = a.parameter ?? [:]
        let crf = p["crf"]?.whole ?? Self.crfStandard
        guard (10...30).contains(crf) else { throw JobError.invalid(field: "parameter.crf", message: Message("range_between", ["from": .whole(10), "to": .whole(30)])) }
        p["crf"] = .whole(crf)
        if let n = p["only_seconds"] {
            guard let s = n.whole, s >= 10 else { throw JobError.invalid(field: "parameter.only_seconds", message: Message("range_between", ["from": .whole(10), "to": .whole(86400)])) }
            p["only_seconds"] = .whole(s)
        }
        if let pr = p["preset"] {
            let allowed = ["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow"]
            guard let t = pr.text, allowed.contains(t) else {
                throw JobError.invalid(field: "parameter.preset", message: Message("one_of", ["values": .list(allowed.map { .text($0) })]))
            }
        }
        let dvd: [String: JSONValue]
        do { dvd = try await Self.dvdParameter(path: place.fullPath, titleName: playlist.name, tech: tech) } catch let f as JobError {
            throw f
        } catch {
            throw JobError.invalid(field: "file_id", message: Message("dvd_unreadable", ["reason": .text("\(error)")]))
        }
        for (k, w) in dvd { p[k] = w }
        var r = a
        r.fileId = Self.fileId(variant)
        r.parameter = p
        r.target = ConversionTarget(container: .mkv, video: .h264)
        return r
    }

    /// What the converter needs for the DVD title (without crf, preset, only_seconds).
    static func dvdParameter(path: String, titleName: String, tech: Tech) async throws -> [String: JSONValue] {
        let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(try LocalFile(path: path)))
        let disc = try await DVDDisc.open(files)
        guard let title = disc.title.first(where: { $0.name == titleName }) else {
            throw JobError.invalid(field: "file_id", message: Message("dvd_title_missing", ["title": .text(titleName)]))
        }
        let stream: TitleStream
        do { stream = try await TitleStream.dvd(files, disc, title: title) } catch let f as TitleStream.Problem {
            throw JobError.invalid(field: "file_id", message: Message("dvd_title_stream", ["reason": .text(f.description)]))
        }
        let record = disc.titleRecords[title.titleRecord]
        let chain = title.chains.first.flatMap { record?.chains[$0] }
        var p: [String: JSONValue] = [
            "dvd_title": .whole(title.number),
            "aspect_ratio": .text(title.video.aspectRatio),
            "norm": .text(title.video.norm.rawValue),
            "duration": .number((title.duration * 1000).rounded() / 1000),
            "size": .whole(Int(stream.size)),
        ]
        // Frames: soft pulldown (stored at 23.976, repeated as fields) -> 24p; true
        // interlacing -> deinterlacing; otherwise unchanged.
        let v = tech.video
        let image = v?.movieFrameRate != nil ? "soft_pulldown" : v?.interlaced == true ? "interlaced" : "progressive"
        p["image"] = .text(image)
        p["frame_rate"] = .number(v?.movieFrameRate ?? title.video.frameRate)
        p["audio"] = .list(title.audio.map { a in
            var t: [String: JSONValue] = ["stream": .whole(a.identifier), "codec": .text(Self.dvdAudioCodec(a.format)), "channels": .whole(a.channels)]
            if let s = a.language.flatMap(LanguageCode.normalize) { t["language"] = .text(s) }
            if a.addition >= 3 { t["comment"] = .bool(true) }
            return .object(t)
        })
        p["subtitles"] = .list(title.subtitles.map { u in
            var t: [String: JSONValue] = ["stream": .whole(u.identifier)]
            if let s = u.language.flatMap(LanguageCode.normalize) { t["language"] = .text(s) }
            if u.addition == 9 { t["forced"] = .bool(true) }
            return .object(t)
        })
        if let f = chain?.colorTable, f.count == 16 { p["color_table"] = .list(f.map { .text(Self.rgb($0)) }) }
        p["chapters"] = .list(title.chapterStarts.map { .number(($0 * 1000).rounded() / 1000) })
        p["sections"] = .list(Self.sections(stream, chain: chain, timeMap: title.chains.first.flatMap { record?.timeMaps[$0] },
                                                 duration: title.duration).map { a in
            .object(["from": .whole(Int(a.from)), "to": .whole(Int(a.to)), "start": .number(a.start)])
        })
        return p
    }

    static func dvdAudioCodec(_ f: DVDAudio.Format) -> String {
        switch f {
        case .ac3: "ac3"
        case .dts: "dts"
        case .lpcm: "pcm"
        case .mpeg1, .mpeg2: "mp2"
        case .sdds, .unknown: "unknown"
        }
    }

    /// 0x00YYCrCb (BT.601, limited range) -> `rrggbb`.
    static func rgb(_ ycrcb: UInt32) -> String {
        let y = Double((ycrcb >> 16) & 0xFF), cr = Double((ycrcb >> 8) & 0xFF) - 128, cb = Double(ycrcb & 0xFF) - 128
        func k(_ x: Double) -> Int { Int(max(0, min(255, x.rounded()))) }
        let yy = 1.164 * (y - 16)
        let r = k(yy + 1.596 * cr), g = k(yy - 0.813 * cr - 0.391 * cb), b = k(yy + 2.018 * cb)
        return [r, g, b].map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
    }

    struct Segment: Equatable { var from: UInt64; var to: UInt64; var start: Double }

    /// Byte ranges in the title stream of about `sectionSeconds` each, at VOBU boundaries from the time map
    /// (entry i points to the VOBU at time (i+1) * unit); without a time map at cell boundaries.
    static func sections(_ t: TitleStream, chain: DVDProgramChain?, timeMap: DVDTimeMap?, duration: Double) -> [Segment] {
        /// Sector of the title set -> byte in the title stream (nil if it lies in no part).
        func situation(_ sector: UInt32) -> UInt64? {
            let b = UInt64(sector) * 2048
            return t.parts.lazy.compactMap { $0.situation(b) }.first
        }
        var limits: [(UInt64, Double)] = [(0, 0)]
        if let z = timeMap, z.unit > 0, !z.items.isEmpty {
            var next = sectionSeconds
            for (i, e) in z.items.enumerated() {
                let time = Double((i + 1) * z.unit)
                guard time >= next, time < duration - 30, let b = situation(e.sector), b > limits.last!.0 else { continue }
                limits.append((b, time))
                next = time + sectionSeconds
            }
        } else if let k = chain {
            var time = 0.0, next = sectionSeconds
            var cells = k.cells.filter { !$0.angleBlock || $0.block == .first }
            if !cells.isEmpty { cells.removeLast() }
            for z in cells {
                time += z.duration
                guard time >= next, let b = situation(z.lastSector + 1), b > limits.last!.0 else { continue }
                limits.append((b, time))
                next = time + sectionSeconds
            }
        }
        let end = t.size
        return limits.enumerated().map { i, g in
            Segment(from: g.0, to: i + 1 < limits.count ? limits[i + 1].0 : end, start: g.1)
        }
    }

    // MARK: Queue

    /// Numbers of the waiting jobs in the order of assignment. Without lock.
    /// Other kinds first (small, oldest first), then `convert_video` by `conversionOrder`:
    /// titles with progress (not watched, in any profile; most recently watched first), then by year
    /// (newer first, without year last), then oldest first.
    /// At most this many titles per `POST /jobs/batch` (a season rarely has more than 30 episodes).
    static let batchAtMost = 500

    /// One job per title in this order (duplicate titles once). For `convert_video`, titles with a
    /// `converted` variant drop out (`already_converted`); otherwise like `POST /jobs`.
    func batchCreate(_ s: JobBatch, title: [String], now: Int64) async throws -> BatchResult {
        var watched = Set<String>(), r = BatchResult(items: [], new: 0, rejected: [])
        let converted = try db.withLock { Set(try lines().filter(\.converted).map(\.id)) }
        func reject(_ id: String, _ m: Message) {
            r.rejected.append(.init(titleId: id, reason: m.text, reasonCode: m.code, reasonValues: m.valuesOrNil))
        }
        for id in title where watched.insert(id).inserted {
            if s.kind == .convertVideo, let n = AccessGrant.number(id, prefix: "tit-"), converted.contains(n) {
                reject(id, Message("already_converted", ["title_id": .text(id)])); continue
            }
            do {
                let v = try await jobPrepare(JobCreation(kind: s.kind, titleId: id, target: s.target, parameter: s.parameter))
                let (a, new) = try jobCreate(v, now: now)
                r.items.append(a)
                if new { r.new += 1 }
            } catch let JobError.invalid(_, m) {
                reject(id, m)
            }
        }
        // Positions after the last creation (the first entries did not know the later ones)
        let queue = try db.withLock { try waitQueue() }
        for i in r.items.indices where r.items[i].status == .waiting {
            if let n = Catalog.jobNumber(r.items[i].id), let p = queue.firstIndex(of: n) { r.items[i].space = p + 1 }
        }
        return r
    }

    func waitQueue() throws -> [Int64] {
        let s = try db.instruction("SELECT id, kind, title FROM job WHERE status = 'waiting' AND kind <> 'scan' ORDER BY id")
        var other: [Int64] = [], video: [(Int64, Int64)] = []
        while try s.line() {
            if s.text(1) == JobKind.convertVideo.rawValue { video.append((s.number(0), s.number(2))) } else { other.append(s.number(0)) }
        }
        guard conversionOrder == "continue_watching", video.count > 1 else { return other + video.map(\.0) }
        let lines = Dictionary(try lines().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func series(_ t: Int64) -> String? { lines[t]?.identity.series.map(Self.seriesId) }
        // Started: movies with open progress; episodes count as started if any episode
        // of the series has progress (whoever finished S01E02 wants S01E03)
        var watched: [Int64: Int64] = [:], seriesWatched: [String: Int64] = [:]
        // without the pending states (up to a minute old): that is enough for the order, and every request
        // of the converter would otherwise undo the batching of the playback states
        let f = try db.instruction("SELECT title, max(changed), min(watched) FROM progress GROUP BY title", withoutPrework: true)
        while try f.line() {
            if let k = series(f.number(0)) { seriesWatched[k] = max(seriesWatched[k] ?? 0, f.number(1)) }
            else if f.number(2) == 0 { watched[f.number(0)] = f.number(1) }
        }
        // A series stays together: key of the series (year of the earliest waiting episode, first
        // job), within it season and episode ascending. This keeps the order strict (no cycle).
        var seriesYear: [String: Int] = [:], seriesAnchor: [String: Int64] = [:]
        for (id, t) in video {
            guard let k = series(t) else { continue }
            if let j = lines[t]?.year { seriesYear[k] = min(seriesYear[k] ?? j, j) }
            seriesAnchor[k] = min(seriesAnchor[k] ?? id, id)
        }
        // Without progress, movies come before series (as when enqueuing all DVDs, server session 18)
        typealias LookupKey = (g: Int64?, movie: Bool, year: Int, anchor: Int64, season: Int, episode: Int, id: Int64)
        let key: [Int64: LookupKey] = Dictionary(uniqueKeysWithValues: video.map { id, t in
            if let k = series(t) {
                let s = lines[t]?.identity.series
                return (id, (seriesWatched[k], false, seriesYear[k] ?? Int.min, seriesAnchor[k] ?? id, s?.season ?? 0, s?.episode ?? 0, id))
            }
            return (id, (watched[t], true, lines[t]?.year ?? Int.min, id, 0, 0, id))
        })
        let sorted = video.map(\.0).sorted { x, y in
            let a = key[x]!, b = key[y]!
            if (a.g != nil) != (b.g != nil) { return a.g != nil }
            if let ga = a.g, let gb = b.g, ga != gb { return ga > gb }
            if a.movie != b.movie { return a.movie }
            if a.year != b.year { return a.year > b.year }
            return (a.anchor, a.season, a.episode, a.id) < (b.anchor, b.season, b.episode, b.id)
        }
        return other + sorted
    }
}

/// Time window in local time, "HH:MM-HH:MM"; across midnight if the end is before the start.
struct NightWindow: Equatable, Sendable {
    var from: Int
    var to: Int

    init?(_ text: String) {
        guard let (a, b) = ServerSettings.nightWindowMinutes(text) else { return nil }
        from = a; to = b
    }

    /// Minute of the day (0 ... 1439).
    func contains(_ minute: Int) -> Bool { from < to ? (minute >= from && minute < to) : (minute >= from || minute < to) }

    /// Start of the "day" for `conversionsPerDay`: the last start of the window (per night), without a
    /// window the last midnight (local time), in each case <= `time`.
    static func startOfDay(_ time: Int64, _ f: NightWindow?) -> Int64 {
        let fromPoint = Int64((minute(time) - (f?.from ?? 0) + 1440) % 1440)
        return time - time % 60 - fromPoint * 60
    }

    /// Earliest point in time >= `time` at which the window is open.
    func nextOpen(_ time: Int64) -> Int64 {
        let m = Self.minute(time)
        if contains(m) { return time }
        return time - time % 60 + Int64((from - m + 1440) % 1440) * 60
    }

    var text: String { Catalog.time(from) + "-" + Catalog.time(to) }

    /// Minute of the day in local time.
    static func minute(_ time: Int64) -> Int {
        var t = time_t(time)
        var z = tm()
        localtime_r(&t, &z)
        return Int(z.tm_hour) * 60 + Int(z.tm_min)
    }
}
