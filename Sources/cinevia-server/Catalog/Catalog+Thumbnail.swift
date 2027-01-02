import CineviaProtocol

/// Job `thumbnail` (server session 22, docs/umwandler.md 10): for DVD titles without a poster from // language-check: german-data
/// Wikidata/TMDB the converter grabs a frame at 10 % of the running time (ffmpeg, 600 px wide, JPEG; too dark:
/// 15, 20, 25 %, bars cropped, session 23). The
/// server decodes nothing: when creating the job it names the byte range of the title stream around this point, accepts
/// the JPEG (`PUT /jobs/{id}/result` with `Content-Type: image/jpeg`), checks header and dimensions and
/// stores it in the catalog. `GET /titles/{id}/images/poster` returns it if the lookup has no poster
/// or its source delivers none.
extension Catalog {
    /// Position of the frame in the running time; if the frame there is too dark (black leader, fade), the
    /// converter takes the next one (server session 23).
    static let previewFraction = 0.1
    static let previewFractions = [0.1, 0.15, 0.2, 0.25]
    /// This many bytes the converter loads from the position (at 4 to 9 Mbit/s 4 to 8 s of film, several GOPs).
    static let previewBytes = 4 << 20
    /// Largest accepted image and largest width.
    static let previewAtMost = 2 << 20
    static let previewWidthAtMost = 1920

    /// From the parameters of a DVD title (`dvdParameter`): per position (10, 15, 20, 25 %) the second and the
    /// byte range of the title stream there (proportional within the section, rounded down to 2048 bytes) in `positions`;
    /// `second`, `from`, `to` name the first position for converters before session 23.
    /// `fractions`, `bytes`, `width` differ for `backdrop_image` (server session 73).
    static func previewParameter(_ dvd: [String: JSONValue], fractions: [Double] = previewFractions, bytes previewBytes: Int = previewBytes,
                                  width: Int = 600) -> [String: JSONValue]? {
        guard let duration = dvd["duration"]?.number, duration > 0, let fromPoint = dvd["sections"]?.list, !fromPoint.isEmpty else { return nil }
        let parts = fromPoint.compactMap { x -> (from: Int, to: Int, start: Double)? in
            guard let v = x["from"]?.whole, let b = x["to"]?.whole else { return nil }
            return (v, b, x["start"]?.number ?? 0)
        }
        guard let end = parts.last?.to, end > 0 else { return nil }
        func range(_ second: Double) -> (from: Int, to: Int) {
            let i = parts.lastIndex { $0.start <= second } ?? 0
            let t = parts[i]
            let next = i + 1 < parts.count ? parts[i + 1].start : duration
            let fraction = next > t.start ? min(1, max(0, (second - t.start) / (next - t.start))) : 0
            var from = t.from + Int(saturating: Double(t.to - t.from) * fraction)
            from -= from % 2048
            let to = min(end, from + previewBytes)
            if to - from < previewBytes { from = max(0, to - previewBytes); from -= from % 2048 }
            return (from, to)
        }
        let positions = fractions.map { a -> [String: JSONValue] in
            let second = (duration * a * 1000).rounded() / 1000
            let b = range(second)
            return ["fraction": .number(a), "second": .number(second), "from": .whole(b.from), "to": .whole(b.to)]
        }
        var p = positions[0].filter { $0.key != "fraction" }
        p["positions"] = .list(positions.map { .object($0) })
        p["width"] = .whole(width)
        for k in ["dvd_title", "duration", "aspect_ratio", "norm"] { if let w = dvd[k] { p[k] = w } }
        return p
    }

    /// Width and height from the SOF segment of a JPEG; nil if it is not one.
    static func jpegDimensions(_ b: [UInt8]) -> (width: Int, height: Int)? {
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            // SOF0 to SOF15 without DHT (C4), JPG (C8) and DAC (CC)
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                let h = Int(b[i + 5]) << 8 | Int(b[i + 6]), w = Int(b[i + 7]) << 8 | Int(b[i + 8])
                return w > 0 && h > 0 ? (w, h) : nil
            }
            if marker == 0xDA || length < 2 { return nil }
            i += 2 + length
        }
        return nil
    }

    /// `PUT /jobs/{id}/result` with a JPEG: only for running `thumbnail` and `backdrop_image` jobs (server session
    /// 73, `backdropStore`) of this converter.
    /// Stores the image for the title (an earlier one is replaced) and finishes the job.
    func thumbnailAccept(_ n: Int64, image: [UInt8], token: Int64, now: Int64, second reported: Double? = nil) throws -> Job {
        try db.withLock { () throws -> Void in
            try db.transaction {
                let s = try db.instruction("SELECT kind, status, editor_token, title, creation, variant FROM job WHERE id = ?")
                s.bindTo(1, n)
                guard try s.line() else { throw JobError.notFound }
                let id = Self.jobId(n)
                guard s.text(1) == JobStatus.running.rawValue, s.numberOrNil(2) == token else {
                    throw notAssigned(n, id: id, status: s.text(1), token: token)
                }
                let kind = JobKind(rawValue: s.text(0))
                guard kind == .thumbnail || kind == .backdrop else {
                    throw JobError.invalid(field: "result", message: Message("image_only_thumbnail", ["job_id": .text(id)]))
                }
                let title = s.number(3), variant = s.numberOrNil(5)
                let parameter = (try? Self.fromJSON(JobCreation.self, s.text(4)))?.parameter
                // the position the converter took (session 23), otherwise the first
                var second = parameter?["second"]?.number
                if let g = reported {
                    guard g >= 0, g <= (parameter?["duration"]?.number ?? .infinity) else {
                        throw JobError.invalid(field: "second", message: Message("range_seconds", ["from": .number(0), "to": .number(parameter?["duration"]?.number ?? 0)]))
                    }
                    second = g
                }
                let message: String
                if kind == .backdrop {
                    message = try backdropStore(n, title: title, variant: variant, image: image, second: second, now: now)
                } else {
                guard image.count <= Self.previewAtMost, let m = Self.jpegDimensions(image), m.width <= Self.previewWidthAtMost,
                      m.height <= Self.previewWidthAtMost else {
                    throw JobError.invalid(field: "result", message: Message("image_invalid", ["bytes": .whole(Self.previewAtMost),
                                                                                                         "width": .whole(Self.previewWidthAtMost)]))
                }
                let e = try db.instruction("INSERT OR REPLACE INTO thumbnail (title, image, width, height, second, job, created) VALUES (?, ?, ?, ?, ?, ?, ?)")
                e.bindTo(1, title); e.bindTo(2, bytes: image); e.bindTo(3, Int64(m.width)); e.bindTo(4, Int64(m.height))
                e.bindTo(5, second); e.bindTo(6, n); e.bindTo(7, now)
                try e.done()
                message = "Thumbnail \(m.width)x\(m.height)"
                }
                let u = try db.instruction("""
                    UPDATE job SET status = 'done', progress = 1, message = ?, finished = ?, deadline_to = NULL, remaining_time = NULL,
                        message_code = NULL, message_values = NULL WHERE id = ?
                    """)
                u.bindTo(1, message); u.bindTo(2, now); u.bindTo(3, n)
                try u.done()
                try linesRenew([title])
            }
        }
        guard let a = try job(n, now: now) else { throw JobError.notFound }
        events?.sendMessage(.jobChanged, ["job_id": .text(a.id), "status": .text(a.status.rawValue), "progress": .number(1)])
        return a
    }

    /// Without the lock. Is there a thumbnail for the title?
    func hasThumbnail(_ title: Int64) throws -> Bool {
        let s = try db.instruction("SELECT 1 FROM thumbnail WHERE title = ?")
        s.bindTo(1, title)
        return try s.line()
    }

    /// The image and an ETag (job and time, changes with a new image).
    func thumbnail(_ title: Int64) throws -> (image: [UInt8], etag: String)? {
        try db.withLock {
            let s = try db.instruction("SELECT image, job, created FROM thumbnail WHERE title = ?")
            s.bindTo(1, title)
            guard try s.line() else { return nil }
            return (s.bytes(0), "\"thumbnail-\(title)-\(s.numberOrNil(1) ?? 0)-\(s.number(2))\"")
        }
    }

    /// DVD titles without a poster from the lookup, without a thumbnail and without an open `thumbnail` job, whose
    /// disc image is present; ascending by ID. Takes the lock.
    func thumbnailCandidates() throws -> [Int64] {
        try db.withLock {
            let open = Set(try db.instruction("SELECT title FROM job WHERE kind = 'thumbnail' AND status IN ('waiting', 'running')").allNumbers())
            let have = Set(try db.instruction("SELECT title FROM thumbnail").allNumbers())
            var r: [Int64] = []
            for z in try lines().sorted(by: { $0.id < $1.id }) where z.dvd && !z.discImageMissing {
                guard !open.contains(z.id), !have.contains(z.id), try posterSource(z.id) == nil else { continue }
                r.append(z.id)
            }
            return r
        }
    }
}

extension Instruction {
    /// First column of all rows as a number.
    func allNumbers() throws -> [Int64] {
        var r: [Int64] = []
        while try line() { r.append(number(0)) }
        return r
    }
}
