import CineviaProtocol
import Foundation

extension Check {
    /// S62 (server session 26): bitmap subtitles (PGS, VobSub) as a timeline and PNG. Looks for a file with
    /// a track that offers `images` (`--file` first, otherwise MKV files from `/sources/{id}/content`,
    /// then disc images and M2TS, at most 60 in total), reads `format=images` and up to three PNGs.
    /// Read-only. Since server session 27 also disc images and transport streams: there the first request
    /// may be `503 subtitle_being_read` with `Retry-After`; the check waits up to 180 s and then skips
    /// (the pass reads the whole title). Since server session 30 this also applies to the first request
    /// for an MKV bitmap track; the 503 must report `percent` in `detail_values`.
    func s62() async throws {
        guard k.info?.extensions.contains(.subtitleImages) == true else { throw Skip(reason: "server does not list subtitle_images") }
        let t = try token()
        var candidates: [String] = settings.file.map { [$0] } ?? []
        if let sources = try? decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items {
            var discImages: [String] = []
            for q in sources where q.reachable && candidates.count < 60 {
                for mediaKind in ["video", "disc_image"] {
                    let a = try await client.request("GET", "/sources/\(q.id)/content?media_kind=\(mediaKind)&limit=500", token: t)
                    guard a.status == 200, let l = try? WireProtocol.decoder.decode(SourceContent.self, from: a.data) else { continue }
                    let present = l.items.filter { $0.availableReason == nil }
                    candidates += present.filter { $0.path.lowercased().hasSuffix(".mkv") }.compactMap { $0.fileIds?.first }.prefix(60 - candidates.count)
                    discImages += present.filter { x in [".iso", ".img", ".m2ts", ".mts"].contains { x.path.lowercased().hasSuffix($0) } }
                        .compactMap { $0.fileIds?.first }
                }
            }
            candidates += discImages.prefix(max(0, 60 - candidates.count))
        }
        var found: (file: String, track: SubtitleTrack, text: SubtitleTrack?)?
        var watched = 0
        for id in candidates {
            let a = try await client.request("GET", "/files/\(id)/subtitles", token: t)
            guard a.status == 200, let tracks = try? WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: a.data).items else { continue }
            watched += 1
            for s in tracks where s.offered?.contains(.images) == true {
                check(s.format == .pgs || s.format == .vobsub, "\(id) track \(s.track): images with format \(s.format.rawValue)")
            }
            if let s = tracks.first(where: { $0.offered?.contains(.images) == true }) {
                found = (id, s, tracks.first { $0.offered == [.webvtt] })
                break
            }
        }
        guard let (id, track, text) = found else {
            throw Skip(reason: "no file with bitmap subtitles among \(watched) files (--file names one)")
        }
        let base = "/files/\(id)/subtitles/\(track.track)"
        let start = Date()
        var a = try await client.request("GET", base + "?format=images", token: t)
        var waited = 0
        while a.status == 503 {
            // disc image or transport stream: the pass is running (Retry-After, code subtitle_being_read)
            let after = Int(a.headerLine("retry-after") ?? "") ?? 0
            problem(a, 503, "subtitle_being_read", "GET \(base)?format=images during the pass")
            guard check(after > 0, "503 without Retry-After") else { return }
            check(a.text.contains("\"percent\""), "503 subtitle_being_read without percent")
            guard Date().timeIntervalSince(start) < 180 else {
                throw Skip(reason: "\(id) track \(track.track): pass not finished after 180 s (\(a.text.prefix(160)))")
            }
            try await Task.sleep(for: .seconds(min(after, 10)))
            waited += 1
            a = try await client.request("GET", base + "?format=images", token: t)
        }
        let msPlan = Int(Date().timeIntervalSince(start) * 1000)
        guard check(a.status == 200 && a.contentType == "application/json", "GET \(base)?format=images: \(a.status) \(a.contentType)") else { return }
        json(a, "GET \(base)?format=images")
        let plan = try decode(SubtitleImages.self, a, "SubtitleImages")
        check(plan.track == track.track && plan.resolution.width > 0 && plan.resolution.height > 0, "track \(plan.track), resolution \(plan.resolution.width)x\(plan.resolution.height)")
        let e = plan.items
        check(zip(e, e.dropFirst()).allSatisfy { $0.number < $1.number }, "number not ascending")
        check(e.allSatisfy { $0.start >= 0 && $0.start <= $0.end && $0.width > 0 && $0.height > 0 && $0.x >= 0 && $0.y >= 0 },
               "entry with negative time, end before start, or empty area")
        check(e.allSatisfy { $0.image == "/api/v2" + base + "/images/\($0.number)" }, "image not /api/v2\(base)/images/{number}")
        let lang = e.filter { $0.end - $0.start > 30 }.count
        let outside = e.filter { $0.x + $0.width > plan.resolution.width || $0.y + $0.height > plan.resolution.height }.count
        // Accept: application/json without format selects images when offered
        let j = try await client.request("GET", base, header: ["Accept": "application/json"], token: t)
        check(j.status == 200 && j.contentType == "application/json", "Accept application/json: \(j.status) \(j.contentType)")
        // Up to three images: first, middle, last
        var images: [String] = []
        for x in Set([e.first, e.dropFirst(e.count / 2).first, e.last].compactMap { $0 }.map(\.number)).sorted() {
            let item = e.first { $0.number == x }!
            let s = Date()
            let p = try await client.request("GET", base + "/images/\(x)", token: t)
            let ms = Int(Date().timeIntervalSince(s) * 1000)
            guard check(p.status == 200 && p.contentType == "image/png", "images/\(x): \(p.status) \(p.contentType)") else { continue }
            let d = [UInt8](p.data)
            check(d.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) && d.count > 33, "images/\(x): no PNG signature")
            if d.count > 33 {
                let b = Int(d[16]) << 24 | Int(d[17]) << 16 | Int(d[18]) << 8 | Int(d[19])
                let h = Int(d[20]) << 24 | Int(d[21]) << 16 | Int(d[22]) << 8 | Int(d[23])
                check(b == item.width && h == item.height, "images/\(x): PNG \(b)x\(h) instead of \(item.width)x\(item.height)")
            }
            images.append("\(x) \(d.count) B in \(ms) ms")
        }
        problem(try await client.request("GET", base + "/images/99999999", token: t), 404, "not_found", "images/99999999")
        if let text {
            let f = try await client.request("GET", "/files/\(id)/subtitles/\(text.track)/images/0", token: t)
            check(f.status == 406, "text track \(text.track) images/0: \(f.status) instead of 406")
        }
        k.hints.append("S62: \(id) track \(track.track) (\(track.format.rawValue)), \(e.count) images, timeline \(a.data.count) B in \(msPlan) ms"
            + (waited > 0 ? " (\(waited)x 503 subtitle_being_read waited out)" : "")
            + (outside > 0 ? ", \(outside) extend beyond resolution" : "") + (lang > 0 ? ", \(lang) longer than 30 s" : "") + "; PNG " + images.joined(separator: ", ")
            + "; \(watched) files looked at")
    }
}
