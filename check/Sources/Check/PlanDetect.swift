import CineviaProtocol
import Foundation

extension Check {
    /// S76 (server session 46, docs/converter.md 11): `recognize_subtitles` on the server, without a converter. Looks for an
    /// MKV file with a bitmap track (`--file` first), creates the job and checks `format` and
    /// `tesseract_language`, the rejections (text track, unknown track, disc image), the image with `rendering=ocr`
    /// (double size, opaque) and that a result is accepted only from the editor; cancels its own job
    /// again. Only with `--detect` and only locally. If the overview lists a converter with `recognize_subtitles`
    /// (server session 50, "with the real tool"), it gets up to 90 s to claim the job; then S76 waits at most three minutes for the end and checks the result: `done` with
    /// `subtitles_recognized`, the `.ocr.vtt` as a track from 10001 up in `/subtitles` with WebVTT, and `track_no_image` for it.
    func s76() async throws {
        guard settings.detect else { throw Skip(reason: "without --detect (creates a job; only against a local server)") }
        let t = try token()
        let me = try decode(Me.self, try await client.request("GET", "/me", token: t), "GET /me")
        guard me.permissions.contains(.maintain) else { throw Skip(reason: "token without maintain") }

        var candidates: [String] = settings.file.map { [$0] } ?? []
        var discImage: String?
        if let sources = try? decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items {
            for q in sources where q.reachable {
                for mediaKind in ["video", "disc_image"] {
                    let a = try await client.request("GET", "/sources/\(q.id)/content?media_kind=\(mediaKind)&limit=500", token: t)
                    guard a.status == 200, let l = try? WireProtocol.decoder.decode(SourceContent.self, from: a.data) else { continue }
                    let present = l.items.filter { $0.availableReason == nil }
                    if candidates.count < 60 { candidates += present.filter { $0.path.lowercased().hasSuffix(".mkv") }.compactMap { $0.fileIds?.first }.prefix(60 - candidates.count) }
                    discImage = discImage ?? present.first { x in [".iso", ".img"].contains { x.path.lowercased().hasSuffix($0) } }?.fileIds?.first
                }
            }
        }
        var found: (file: String, image: SubtitleTrack, text: SubtitleTrack?)?
        for id in candidates {
            let a = try await client.request("GET", "/files/\(id)/subtitles", token: t)
            guard a.status == 200, let tracks = try? WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: a.data).items else { continue }
            if let s = tracks.first(where: { ($0.format == .pgs || $0.format == .vobsub) && $0.offered?.contains(.images) == true }) {
                found = (id, s, tracks.first { $0.format == .srt || $0.format == .ass || $0.format == .webvtt })
                break
            }
        }
        guard let (id, track, textTrack) = found else { throw Skip(reason: "no MKV file with a bitmap track among \(candidates.count) files (--file names one)") }

        func create(_ file: String, _ parameter: String) async throws -> Response {
            try await client.request("POST", "/jobs", json: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(file)", "parameter": \#(parameter)}"#.utf8), token: t)
        }
        let a = try await create(id, #"{"track": \#(track.track)}"#)
        if a.status == 400, a.text.contains("\"kind\"") { throw Skip(reason: "server does not know recognize_subtitles (\(a.text.prefix(160)))") }
        guard check([200, 201].contains(a.status), "POST /jobs recognize_subtitles \(id) track \(track.track): status \(a.status) (\(a.text.prefix(300)))") else { return }
        let job = try decode(Job.self, a, "POST /jobs recognize_subtitles")
        let own = a.status == 201
        do { try await s76Check(t, id: id, track: track, textTrack: textTrack, discImage: discImage, job: job, own: own, create: create) } catch {
            if own { _ = try? await client.request("DELETE", "/jobs/\(job.id)", token: t) }
            throw error
        }
        guard own else { return }
        var now = try decode(Job.self, try await client.request("GET", "/jobs/\(job.id)", token: t), "GET /jobs/\(job.id)")
        // a converter with recognize_subtitles that reported in the last two minutes: give it time to claim the job
        let ue = try? WireProtocol.decoder.decode(JobOverview.self, from: try await client.request("GET", "/jobs/overview", token: t).data)
        let detector = (ue?.converter ?? []).contains { w in
            w.kinds.contains(.recognizeSubtitles) && (try? Date(w.last, strategy: .iso8601)).map { Date().timeIntervalSince($0) < 120 } == true
        }
        let waitStart = Date()
        while detector, now.status == .waiting, Date().timeIntervalSince(waitStart) < 90 {
            try await Task.sleep(for: .seconds(2))
            now = try decode(Job.self, try await client.request("GET", "/jobs/\(job.id)", token: t), "GET /jobs/\(job.id)")
        }
        if now.status != .waiting {
            try await s76Result(t, id: id, job: now)
            return
        }
        let d = try await client.request("DELETE", "/jobs/\(job.id)", token: t)
        if check(d.status == 200, "DELETE /jobs/\(job.id): status \(d.status) instead of 200") {
            let g = try decode(Job.self, try await client.request("GET", "/jobs/\(job.id)", token: t), "GET /jobs/\(job.id)")
            check(g.status == .canceled, "\(job.id) after DELETE: status \(g.status.rawValue) instead of canceled")
            k.hints.append("S76: \(job.id) cancelled again" + (detector ? " (no converter claimed it within 90 s)" : ""))
        }
    }

    /// A converter has the job: wait for the end, then check the result and the new track.
    private func s76Result(_ t: String, id: String, job: Job) async throws {
        var a = job
        let beginning = Date()
        while [.waiting, .running].contains(a.status), Date().timeIntervalSince(beginning) < 180 {
            try await Task.sleep(for: .seconds(2))
            a = try decode(Job.self, try await client.request("GET", "/jobs/\(job.id)", token: t), "GET /jobs/\(job.id)")
        }
        guard check(a.status == .done, "\(a.id) at a converter: status \(a.status.rawValue) instead of done (\(a.message ?? "-"))") else { return }
        let file = a.messageValues?["file"]?.text ?? ""
        check(a.messageCode == "subtitles_recognized" && file.contains(".ocr") && file.hasSuffix(".vtt"), "\(a.id): message_code \(a.messageCode ?? "-"), file \(file)")
        let l = try await client.request("GET", "/files/\(id)/subtitles", token: t)
        let tracks = (try? WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: l.data).items) ?? []
        guard let new = tracks.first(where: { $0.file == file }),
              check(new.track >= SubtitleTrack.firstFileTrack && new.format == .webvtt, "\(file): track \(new.track), \(new.format.rawValue)") else {
            check(false, "\(file) missing from GET /files/\(id)/subtitles")
            return
        }
        let vtt = try await client.request("GET", "/files/\(id)/subtitles/\(new.track)?format=webvtt", token: t)
        let cues = vtt.text.components(separatedBy: " --> ").count - 1
        check(vtt.status == 200 && vtt.text.hasPrefix("WEBVTT") && cues > 0, "\(file) as WebVTT: status \(vtt.status), \(cues) Cues")
        let b = try await client.request("POST", "/jobs", json: Data(#"{"kind": "recognize_subtitles", "file_id": "\#(id)", "parameter": {"track": \#(new.track)}}"#.utf8), token: t)
        if check(b.status == 400, "recognize_subtitles for \(file) (track \(new.track)): status \(b.status) instead of 400") {
            check(b.text.contains("\"track_no_image\""), "recognize_subtitles for \(file): track_no_image missing in \(b.text.prefix(300))")
        }
        k.hints.append("S76: \(a.id) recognized by a converter in \(Int(Date().timeIntervalSince(beginning))) s: \(file) as track \(new.track), \(cues) Cues")
    }

    private func s76Check(_ t: String, id: String, track: SubtitleTrack, textTrack: SubtitleTrack?, discImage: String?, job: Job,
                            own: Bool, create: (String, String) async throws -> Response) async throws {
        func rejected(_ a: Response, _ code: String, _ was: String) {
            if check(a.status == 400, "\(was): status \(a.status) instead of 400 (\(a.text.prefix(200)))") {
                check(a.text.contains("\"\(code)\""), "\(was): \(code) missing in \(a.text.prefix(300))")
            }
        }
        let p = job.parameter ?? [:]
        check(job.kind == .recognizeSubtitles && job.fileId == id, "\(job.id): kind \(job.kind.rawValue), file_id \(job.fileId ?? "-")")
        check(p["format"]?.text == track.format.rawValue, "\(job.id): parameter.format \(p["format"]?.text ?? "-") instead of \(track.format.rawValue)")
        check(p["track"]?.whole == track.track, "\(job.id): parameter.track \(p["track"]?.whole ?? -1) instead of \(track.track)")
        check(!(p["tesseract_language"]?.text ?? "").isEmpty, "\(job.id): parameter.tesseract_language missing")
        if track.language == "ger" { check(p["tesseract_language"]?.text == "deu", "\(job.id): tesseract_language \(p["tesseract_language"]?.text ?? "-") instead of deu for ger") }
        // the same once more: the same job
        let b = try await create(id, #"{"track": \#(track.track)}"#)
        if check(b.status == 200, "second POST /jobs for the same track: status \(b.status) instead of 200") {
            check((try? WireProtocol.decoder.decode(Job.self, from: b.data))?.id == job.id, "second POST /jobs: different job than \(job.id)")
        }

        rejected(try await create(id, #"{"track": 9999}"#), "track_unknown", "recognize_subtitles with track 9999")
        rejected(try await create(id, #"{}"#), "integer_from", "recognize_subtitles without track")
        if let textTrack { rejected(try await create(id, #"{"track": \#(textTrack.track)}"#), "track_no_image", "recognize_subtitles with text track \(textTrack.track)") }
        if let discImage { rejected(try await create(discImage, #"{"track": 1}"#), "recognize_subtitles_only_file", "recognize_subtitles for disc image \(discImage)") }

        // the server accepts a result only from the editor: the waiting job has none
        if job.status == .waiting {
            let e = try await client.request("PUT", "/jobs/\(job.id)/result", header: ["Content-Type": "text/vtt"],
                                             json: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nx\n".utf8), token: t)
            check(e.status == 409 || e.status == 403, "PUT /jobs/\(job.id)/result text/vtt without assignment: status \(e.status) instead of 409")
        }

        // Images: as displayed and for text recognition
        let base = "/files/\(id)/subtitles/\(track.track)"
        let start = Date()
        var z = try await client.request("GET", base + "?format=images", token: t)
        while z.status == 503, Date().timeIntervalSince(start) < 180 {
            try await Task.sleep(for: .seconds(min(10, max(1, Int(z.headerLine("retry-after") ?? "") ?? 5))))
            z = try await client.request("GET", base + "?format=images", token: t)
        }
        guard check(z.status == 200, "GET \(base)?format=images: status \(z.status)") else { return }
        let plan = try decode(SubtitleImages.self, z, "GET \(base)?format=images")
        guard let e = plan.items.first else { k.hints.append("S76: \(id) track \(track.track) without images"); return }
        let path = e.image.hasPrefix("/api/v2") ? String(e.image.dropFirst(7)) : e.image
        let normal = try await client.request("GET", path, token: t)
        let ocr = try await client.request("GET", path + (path.contains("?") ? "&" : "?") + "rendering=ocr", token: t)
        func ihdr(_ d: Data) -> (Int, Int)? {
            let b = [UInt8](d.prefix(24))
            guard b.count == 24, b[0] == 0x89, b[1] == 0x50 else { return nil }
            return (b[16...19].reduce(0) { $0 << 8 | Int($1) }, b[20...23].reduce(0) { $0 << 8 | Int($1) })
        }
        if check(normal.status == 200 && ocr.status == 200, "image \(e.number): status \(normal.status), with rendering=ocr \(ocr.status)"),
           let n = ihdr(normal.data), let o = ihdr(ocr.data) {
            check(o.0 == 2 * n.0 && o.1 == 2 * n.1, "image \(e.number) with rendering=ocr: \(o.0) x \(o.1) instead of \(2 * n.0) x \(2 * n.1)")
            check(ocr.contentType == "image/png", "image with rendering=ocr: Content-Type \(ocr.contentType)")
            // `border` (server session 51): white border per side, only with rendering=ocr
            let withBorder = try await client.request("GET", path + (path.contains("?") ? "&" : "?") + "rendering=ocr&border=16", token: t)
            if check(withBorder.status == 200, "image with rendering=ocr&border=16: status \(withBorder.status)"), let r = ihdr(withBorder.data) {
                check(r.0 == o.0 + 32 && r.1 == o.1 + 32, "image with border=16: \(r.0) x \(r.1) instead of \(o.0 + 32) x \(o.1 + 32)")
            }
            problem(try await client.request("GET", path + (path.contains("?") ? "&" : "?") + "border=16", token: t), 400, "invalid_request", "image with border without rendering=ocr")
        } else {
            messages.append("image \(e.number): no PNG header")
        }
        problem(try await client.request("GET", path + (path.contains("?") ? "&" : "?") + "rendering=large", token: t), 400, "invalid_request", "image with rendering=large")
        k.hints.append("S76: \(job.id) for \(id) track \(track.track) (\(track.format.rawValue), \(track.language ?? "und") -> \(p["tesseract_language"]?.text ?? "-")), \(plan.items.count) images"   // language-check: german-data (ISO 639 "und")
                          + (own ? "" : ", already existed (not cancelled)"))
    }
}
