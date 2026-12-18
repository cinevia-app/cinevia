import CineviaCore
import CineviaProtocol

/// Job `backdrop_image` (server session 73, job 67 item 1, docs/converter.md 12): if a title has no backdrop from the
/// lookup (TMDB, Wikidata), the converter pulls a still from the title's own variant. The server decodes
/// nothing (ffmpeg stays a tool of the converter): it picks the variant with the best picture (4K before Blu-ray before DVD),
/// names a byte range per candidate between 15 and 75 % of the runtime when creating the job, for Matroska also the header up
/// to the first cluster (the ranges start at clusters from the cues, header and range together are a readable file), and
/// accepts the JPEG (`PUT /jobs/{id}/result`, `image/jpeg`, landscape, at most 1920 wide). The converter discards
/// candidates that are too dark or blurry, determines the letterbox across all of them and tone-maps HDR sources.
///
/// At night the server creates them itself (`backgroundPlan`, in the subtitle window, at most
/// `backgroundPerNight`), never twice for the same title (a failed one does not come back by itself either).
extension Catalog {
    /// Positions in the runtime (job 67: between 15 and 75 %).
    static let backgroundFractions = [0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75]
    /// After a discarded still (job 68): denser, so that enough other positions remain.
    static let backgroundFractionsDense = stride(from: 15, through: 75, by: 5).map { Double($0) / 100 }
    /// The new job takes no position this close (seconds) to a discarded one.
    static let backgroundDistance = 30.0
    /// Bytes per position by picture height: enough for more than one GOP (4K HEVC at about 60 Mbit/s roughly 2 s, Blu-ray H.264 4 s).
    static func backgroundBytes(height: Int) -> Int { height > 1100 ? 16 << 20 : height > 600 ? 10 << 20 : 4 << 20 }
    /// The header of a Matroska file up to the first cluster must not be larger (attachments at the front: fonts, cover).
    static let backgroundHeaderAtMost = 32 << 20
    static let backgroundWidth = 1920
    /// The server creates this many by itself per night (like `subtitle_per_day`, without a setting).
    static let backgroundPerNight = 30
    /// At most this many self-created ones wait at the same time (limits the backlog).
    static let backgroundWaitingAtMost = 10

    /// Rank of a variant for the still: 4K before Blu-ray (HD) before DVD; nil if the converter cannot pull a picture
    /// from it (MP4 without the header at the start, HLS, Dolby Vision 5 without an HDR10 base, no video).
    static func backgroundRank(_ t: Tech) -> Int? {
        guard let v = t.video, v.width > 0, v.height > 0 else { return nil }
        guard [.mkv, .m2ts, .mpegPs, .iso, .img].contains(t.container) else { return nil }
        if v.hdr.contains(.dv5), !v.hdr.contains(.hdr10), !v.hdr.contains(.hlg) { return nil }
        return v.height > 1100 ? 3 : v.height > 600 ? 2 : 1
    }

    /// How the source is encoded, for the converter: `pq` (HDR10, HDR10+, Dolby Vision 7/8 with an HDR10 base), `hlg`, nil for SDR.
    static func backgroundHDR(_ t: Tech) -> String? {
        guard let h = t.video?.hdr else { return nil }
        if h.contains(.hlg) { return "hlg" }
        if h.contains(where: { [.hdr10, .hdr10plus, .dv7, .dv8].contains($0) }) { return "pq" }
        return nil
    }

    /// Without lock. The present variant of the title with the best picture (rank, then width, then ID).
    func backgroundVariant(_ title: Int64) throws -> (variant: Int64, place: Place, tech: Tech)? {
        let s = try db.instruction("""
            SELECT f.id, f.tech FROM variant f JOIN file d ON d.id = f.place
            WHERE f.title = ? AND d.missing IS NULL AND d.double_from IS NULL ORDER BY f.id
            """)
        s.bindTo(1, title)
        var best: (Int64, Tech, Int)?
        while try s.line() {
            guard let t = try? Self.fromJSON(Tech.self, s.text(1)), let r = Self.backgroundRank(t) else { continue }
            if let b = best, (b.2, b.1.video?.width ?? 0) >= (r, t.video?.width ?? 0) { continue }
            best = (s.number(0), t, r)
        }
        guard let (f, t, _) = best,
              let o = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", f).first
        else { return nil }
        return (f, o, t)
    }

    /// Before `jobCreate`: pick the variant (without `file_id` the title's best one) and determine the positions.
    func backgroundPrepare(_ a: JobCreation) async throws -> JobCreation {
        let (variant, place, tech, avoid) = try db.withLock { () throws -> (Int64, Place, Tech, [Double]) in
            if a.fileId == nil, let t = a.titleId, let n = AccessGrant.number(t, prefix: "tit-"), let b = try backgroundVariant(n) {
                return (b.variant, b.place, b.tech, try discardedSeconds(n))
            }
            let (f, title, t) = try variantFor(a)
            guard let o = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", f).first else {
                throw JobError.invalid(field: "file_id", message: Message("original_gone"))
            }
            return (f, o, t, try discardedSeconds(title))
        }
        let p: [String: JSONValue]
        do {
            p = try await Self.backgroundParameter(path: place.fullPath, file: Self.fileId(variant), tech: tech, avoid: avoid)
        } catch let f as JobError {
            throw f
        } catch {
            throw JobError.invalid(field: "file_id", message: Message("backdrop_not_possible", ["reason": .text("\(error)")]))
        }
        var r = a
        r.fileId = Self.fileId(variant)
        r.parameter = p.merging(a.parameter?.filter { $0.key == "automatic" } ?? [:]) { x, _ in x }
        r.target = nil
        return r
    }

    struct BackgroundError: Error, CustomStringConvertible {
        var description: String
    }

    /// Job parameters: `source` (path for range requests), `format`, for Matroska `header`, per position `fraction`,
    /// `second`, `from`, `to`, plus `width`, `duration`, `hdr` (`pq`, `hlg`) and the picture size of the source.
    /// `avoid`: seconds of discarded stills (job 68); then denser positions without those near them.
    static func backgroundParameter(path: String, file: String, tech: Tech, avoid: [Double] = []) async throws -> [String: JSONValue] {
        var p = try await backgroundParameter(path: path, file: file, tech: tech,
                                               fractions: avoid.isEmpty ? backgroundFractions : backgroundFractionsDense)
        guard !avoid.isEmpty else { return p }
        let duration = p["duration"]?.number
        let remain = (p["positions"]?.list ?? []).filter { s in
            guard let sec = s["second"]?.number ?? s["fraction"]?.number.flatMap({ a in duration.map { a * $0 } }) else { return true }
            return !avoid.contains { abs($0 - sec) < backgroundDistance }
        }
        guard !remain.isEmpty else { throw BackgroundError(description: "no position left except the discarded ones") }
        p["positions"] = .list(remain)
        return p
    }

    static func backgroundParameter(path: String, file: String, tech: Tech, fractions: [Double]) async throws -> [String: JSONValue] {
        guard backgroundRank(tech) != nil, let v = tech.video else {
            throw JobError.invalid(field: "file_id", message: Message("backdrop_not_possible",
                                                                              ["reason": .text("container \(tech.container.rawValue) or video unsuitable")]))
        }
        let bytes = backgroundBytes(height: v.height)
        var p: [String: JSONValue] = ["width": .whole(backgroundWidth), "source_width": .whole(v.width), "source_height": .whole(v.height)]
        if let h = backgroundHDR(tech) { p["hdr"] = .text(h) }
        if let s = v.aspectRatio { p["aspect_ratio"] = .text(s) }
        switch tech.container {
        case .mkv:
            let l = try LocalFile(path: path)
            let header = try await Matroska.header(l)
            guard let track = header.tracks.first(where: { $0.kind == .video }) else { throw BackgroundError(description: "no video track") }
            let markers = try await Matroska.markers(l, track: track.number)
            let seg = try await Matroska.segment(l)
            guard let first = markers.first, first.cluster > 0, first.cluster <= UInt64(backgroundHeaderAtMost) else {
                throw BackgroundError(description: markers.isEmpty ? "no cues" : "header too large")
            }
            let tick = Double(header.timestampScale) / 1e9
            let duration = header.duration.map { Double($0) / 1e9 } ?? tech.duration ?? Double(markers.last!.time) * tick
            guard duration > 0 else { throw BackgroundError(description: "runtime unknown") }
            var positions: [JSONValue] = [], watched = Set<UInt64>()
            for a in fractions {
                let target = duration * a
                guard let m = markers.last(where: { Double($0.time) * tick <= target }) ?? markers.first, watched.insert(m.cluster).inserted else { continue }
                let to = min(seg.end, m.cluster + UInt64(bytes))
                guard to > m.cluster else { continue }
                positions.append(.object(["fraction": .number(a), "second": .number((Double(m.time) * tick * 1000).rounded() / 1000),
                                        "from": .whole(Int(m.cluster)), "to": .whole(Int(to))]))
            }
            p["format"] = .text("mkv")
            p["source"] = .text("/files/\(file)/stream")
            p["header"] = .object(["from": .whole(0), "to": .whole(Int(first.cluster))])
            p["duration"] = .number((duration * 1000).rounded() / 1000)
            p["positions"] = .list(positions)
        case .m2ts, .mpegPs:
            let size = (try LocalFile(path: path)).size
            p["format"] = .text(tech.container == .m2ts ? "m2ts" : "mpeg_ps")
            p["source"] = .text("/files/\(file)/stream")
            p["positions"] = .list(proportional(size: size, duration: tech.duration, bytes: bytes, fractions: fractions))
            if let d = tech.duration { p["duration"] = .number(d) }
        case .iso, .img:
            guard let playlist = tech.playlist else { throw BackgroundError(description: "disc image without playlist") }
            p["source"] = .text("/files/\(file)/title-stream")
            if playlist.name.lowercased().hasSuffix(".mpls") {
                let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(try LocalFile(path: path)))
                let disc = try await BlurayDisc.open(files)
                guard let pl = disc.playlists.first(where: { $0.name.lowercased() == playlist.name.lowercased() }) else {
                    throw BackgroundError(description: "playlist \(playlist.name) missing")
                }
                let stream = try await TitleStream.bluray(files, disc, playlist: pl, angle: 1)
                p["format"] = .text("m2ts")
                p["positions"] = .list(proportional(size: stream.size, duration: tech.duration, bytes: bytes, fractions: fractions))
                if let d = tech.duration { p["duration"] = .number(d) }
            } else {
                let dvd = try await dvdParameter(path: path, titleName: playlist.name, tech: tech)
                guard let s = previewParameter(dvd, fractions: fractions, bytes: bytes, width: backgroundWidth)?["positions"] else {
                    throw BackgroundError(description: "DVD title without sections")
                }
                p["format"] = .text("mpeg_ps")
                p["positions"] = s
                for k in ["duration", "dvd_title", "norm"] { if let w = dvd[k] { p[k] = w } }
                if let s = dvd["aspect_ratio"] { p["aspect_ratio"] = s }
            }
        default:
            throw BackgroundError(description: "Container \(tech.container.rawValue)")
        }
        guard p["positions"]?.list?.isEmpty == false else { throw BackgroundError(description: "no position") }
        return p
    }

    /// Byte ranges proportional to the size (transport stream: the converter syncs to the packets), rounded down to
    /// 6144 bytes (32 M2TS packets); the second is only estimated.
    static func proportional(size: UInt64, duration: Double?, bytes: Int, fractions: [Double] = backgroundFractions) -> [JSONValue] {
        guard size > UInt64(bytes) else { return size > 0 ? [.object(["fraction": .number(0.5), "from": .whole(0), "to": .whole(Int(size))])] : [] }
        return fractions.map { a in
            var from = Int(Double(size) * a)
            from -= from % 6144
            from = min(from, Int(size) - bytes)
            var s: [String: JSONValue] = ["fraction": .number(a), "from": .whole(from), "to": .whole(from + bytes)]
            if let d = duration { s["second"] = .number((d * a * 1000).rounded() / 1000) }
            return .object(s)
        }
    }

    /// `PUT /jobs/{id}/result` with a JPEG for a running `backdrop_image` (called from `thumbnailAccept`
    /// inside the transaction): landscape, at most 1920 wide; replaces an earlier still of the title.
    func backdropStore(_ n: Int64, title: Int64, variant: Int64?, image: [UInt8], second: Double?, now: Int64) throws -> String {
        guard image.count <= Self.backgroundAtMost, let m = Self.jpegDimensions(image), m.width <= Self.backgroundWidth else {
            throw JobError.invalid(field: "result", message: Message("image_invalid", ["bytes": .whole(Self.backgroundAtMost),
                                                                                                 "width": .whole(Self.backgroundWidth)]))
        }
        guard m.width > m.height else {
            throw JobError.invalid(field: "result", message: Message("image_not_landscape", ["width": .whole(m.width), "height": .whole(m.height)]))
        }
        let e = try db.instruction("INSERT OR REPLACE INTO backdrop_image (title, image, width, height, second, job, variant, created) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        e.bindTo(1, title); e.bindTo(2, bytes: image); e.bindTo(3, Int64(m.width)); e.bindTo(4, Int64(m.height))
        e.bindTo(5, second); e.bindTo(6, n); e.bindTo(7, variant); e.bindTo(8, now)
        try e.done()
        return "Still \(m.width)x\(m.height)"
    }

    /// Largest accepted still (1920 wide, JPEG quality around 90: rarely over 1 MiB).
    static let backgroundAtMost = 4 << 20

    /// Without lock. Is there a still for the title that the server may show (approved, or approval turned off)?
    func hasBackdrop(_ title: Int64) throws -> Bool {
        let s = try db.instruction("SELECT approval FROM backdrop_image WHERE title = ?")
        s.bindTo(1, title)
        return try s.line() && stillVisible(s.text(0))
    }

    /// The still and an ETag (changes with a new picture); nil as long as it is not approved (job 68).
    func backdrop(_ title: Int64, alsoUnchecked: Bool = false) throws -> (image: [UInt8], etag: String)? {
        try db.withLock {
            let s = try db.instruction("SELECT image, job, created, approval FROM backdrop_image WHERE title = ?")
            s.bindTo(1, title)
            guard try s.line(), alsoUnchecked || stillVisible(s.text(3)) else { return nil }
            return (s.bytes(0), "\"still-\(title)-\(s.numberOrNil(1) ?? 0)-\(s.number(2))\"")
        }
    }

    /// Without lock. Titles without a backdrop from the lookup (not even the series' one), without a still and without ever a
    /// `backdrop_image` job, with a variant the converter can pull a picture from; in the order used for
    /// subtitles (watch history, watchlist, rest).
    func backgroundCandidates(atMost: Int, without: Set<Int64> = []) throws -> [Int64] {
        guard atMost > 0 else { return [] }
        var already = without.union(try db.instruction("SELECT title FROM job WHERE kind = 'backdrop_image' AND title IS NOT NULL").allNumbers())
        already.formUnion(try db.instruction("SELECT title FROM backdrop_image").allNumbers())
        already.formUnion(try db.instruction("SELECT title FROM lookup WHERE backdrop IS NOT NULL").allNumbers())
        let series = try seriesBackgrounds()
        var suitable = Set<Int64>()
        let f = try db.instruction("SELECT f.title, f.tech FROM variant f JOIN file d ON d.id = f.place WHERE d.missing IS NULL AND d.double_from IS NULL")
        while try f.line() {
            guard !already.contains(f.number(0)), !suitable.contains(f.number(0)) else { continue }
            if let t = try? Self.fromJSON(Tech.self, f.text(1)), Self.backgroundRank(t) != nil { suitable.insert(f.number(0)) }
        }
        guard !suitable.isEmpty else { return [] }
        let afterId = Dictionary((try lines()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var r: [Int64] = []
        for t in try subtitleOrder() where suitable.contains(t) {
            if let s = afterId[t]?.identity.series, series.contains(Self.seriesId(s)) { continue }
            r.append(t)
            if r.count >= atMost { break }
        }
        return r
    }

    /// Self-created `backdrop_image` jobs since `since` and how many of them are still waiting. Without lock.
    func backgroundAutomatic(since: Int64) throws -> (created: Int, waiting: Int) {
        let s = try db.instruction("""
            SELECT count(*), coalesce(sum(status = 'waiting'), 0) FROM job WHERE kind = 'backdrop_image' AND created >= ?
            AND json_extract(creation, '$.parameter.automatic') = 1
            """)
        s.bindTo(1, since)
        _ = try s.line()
        let w = try db.instruction("SELECT count(*) FROM job WHERE kind = 'backdrop_image' AND status = 'waiting' AND json_extract(creation, '$.parameter.automatic') = 1")
        _ = try w.line()
        return (Int(s.number(0)), Int(w.number(0)))
    }

    /// One step of the planner (together with the subtitles, every few minutes): within the window, with a converter that
    /// can do `backdrop_image`, up to the nightly limit and at most `backgroundWaitingAtMost` waiting. `without`:
    /// titles whose variant already failed once (the caller remembers them until restart, otherwise they would come back
    /// in every step); `failure` holds the reason per title.
    func backgroundPlan(now: Int64, without: Set<Int64> = []) async throws -> (new: [Job], failure: [(title: Int64, reason: String)]) {
        let window = db.withLock { subtitleWindow }
        guard window.contains(NightWindow.minute(now)) else { return ([], []) }
        guard converterMessages.current(now: now).contains(where: { $0.kinds.contains(.backdrop) }) else { return ([], []) }
        let candidates = try db.withLock { () throws -> [Int64] in
            let (created, waiting) = try backgroundAutomatic(since: NightWindow.startOfDay(now, window))
            let rest = min(Self.backgroundPerNight - created, Self.backgroundWaitingAtMost - waiting)
            return try backgroundCandidates(atMost: rest, without: without)
        }
        var new: [Job] = [], failure: [(title: Int64, reason: String)] = []
        for t in candidates {
            do {
                let a = try await backgroundPrepare(JobCreation(kind: .backdrop, titleId: Self.titleId(t), parameter: ["automatic": .bool(true)]))
                let (x, isNew) = try jobCreate(a, now: now, automatic: true)
                if isNew { new.append(x) }
            } catch {
                // A title whose variant fails does not hold up the others; it comes back in the next step
                failure.append((t, "\(error)"))
            }
        }
        return (new, failure)
    }
}
