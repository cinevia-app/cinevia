import CineviaProtocol
import Foundation

extension Check {
    /// S72 (server session 40): subtitle files next to the movie as tracks of their own for clients without HLS. A file
    /// with a subtitle file (`--file` or from the sources): `GET /files/{id}/subtitles` names them with `file` and numbers
    /// from 10001 in sequence (by name), outside the numbers of the embedded tracks, `offered` webvtt and raw; fetched as
    /// WebVTT and in the original with the media type of the format; `images` 406, the number after the last one 404;
    /// negotiation for direct playback with WebVTT names them with method `webvtt` and `file`; in HLS the same number of
    /// `s<n>.m3u8` with the same language. Read-only (negotiation creates nothing).
    func s72() async throws {
        let t = try token()
        // Candidates: --file, movies with a subtitle file according to the source content, otherwise the first variants of the title list
        var candidates: [String] = settings.file.map { [$0] } ?? []
        if let sources = try? decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items {
            for q in sources where q.reachable {
                let a = try await client.request("GET", "/sources/\(q.id)/content?limit=500", token: t)
                guard a.status == 200, let l = try? WireProtocol.decoder.decode(SourceContent.self, from: a.data) else { continue }
                let videos = l.items.filter { ($0.mediaKind == .video || $0.mediaKind == .discImage) && $0.availableReason == nil && $0.fileIds?.isEmpty == false }
                for u in l.items where u.mediaKind == .subtitles && [".srt", ".ass", ".ssa", ".vtt"].contains(where: { u.path.lowercased().hasSuffix($0) }) {
                    for v in videos {
                        let base = v.path.lastIndex(of: ".").map { String(v.path[..<$0]) } ?? v.path
                        if u.path.hasPrefix(base + "."), let id = v.fileIds?.first, !candidates.contains(id) { candidates.append(id) }
                    }
                }
            }
        }
        if candidates.isEmpty, let title = try? decode(Listing<TitleSummary>.self, try await client.request("GET", "/titles?limit=20", token: t), "GET /titles").items {
            for tk in title {
                guard let v = try? decode(Title.self, try await client.request("GET", "/titles/\(tk.id)", token: t), "GET /titles/{id}") else { continue }
                candidates += v.variants.map(\.id).filter { !candidates.contains($0) }
                if candidates.count >= 40 { break }
            }
        }
        var found: (id: String, tracks: [SubtitleTrack])?
        var watched = 0
        for id in candidates.prefix(40) {
            let a = try await client.request("GET", "/files/\(id)/subtitles", token: t)
            watched += 1
            guard a.status == 200, let s = try? WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: a.data).items else { continue }
            if s.contains(where: { $0.file != nil }) { found = (id, s); break }
        }
        guard let (id, tracks) = found else {
            throw Skip(reason: "no file with a subtitle file (\(watched) files looked at; --file names one)")
        }
        let path = "/files/\(id)/subtitles"
        let files = tracks.filter { $0.file != nil }, tech = tracks.filter { $0.file == nil }
        let first = SubtitleTrack.firstFileTrack
        check(files.map(\.track) == Array(first..<(first + files.count)), "\(id): file tracks \(files.map(\.track)) instead of in sequence from \(first)")
        check(tech.allSatisfy { $0.track < first }, "\(id): embedded track from \(first) on: \(tech.map(\.track))")
        let names = files.compactMap(\.file)
        check(names == names.sorted(), "\(id): files not by name: \(names)")
        for s in files {
            let location = "\(id) track \(s.track) (\(s.file ?? ""))"
            check([SubtitleFormat.srt, .ass, .webvtt].contains(s.format), "\(location): format \(s.format.rawValue)")
            check(Set(s.offered ?? []) == [.webvtt, .raw], "\(location): offered \((s.offered ?? []).map(\.rawValue))")
            if let l = s.language { check(l.count == 3 && l.allSatisfy(\.isLowercase), "\(location): language \(l) not ISO 639-2/B") }
            check(s.standard != true, "\(location): standard is set")
        }
        // Fetch: the first four files as WebVTT and in the original
        var cues = 0
        for s in files.prefix(4) {
            let location = "\(id) track \(s.track)"
            let v = try await client.request("GET", "\(path)/\(s.track)?format=webvtt", token: t)
            if check(v.status == 200, "\(location) webvtt: status \(v.status)") {
                check(v.contentType == "text/vtt", "\(location) webvtt as \(v.contentType)")
                check(v.text.hasPrefix("WEBVTT"), "\(location) webvtt does not start with WEBVTT")
                var before = -1.0
                for z in v.text.split(separator: "\n") where z.contains("-->") {
                    let parts = z.components(separatedBy: "-->")
                    guard let a = Self.vttSeconds(parts[0]), let b = Self.vttSeconds(String(parts[1].split(separator: " ").first ?? "")) else {
                        check(false, "\(location): line \(z) not readable"); continue
                    }
                    cues += 1
                    check(a >= before && b > a, "\(location): cue \(z) not ascending or empty")
                    before = a
                }
            }
            let r = try await client.request("GET", "\(path)/\(s.track)?format=raw", token: t)
            if check(r.status == 200, "\(location) raw: status \(r.status)") {
                let expected = s.format == .ass ? "text/x-ssa" : s.format == .webvtt ? "text/vtt" : "application/x-subrip"
                check(r.contentType == expected, "\(location) raw as \(r.contentType) instead of \(expected)")
                check(r.headerLine("content-type")?.lowercased().contains("utf-8") == true, "\(location) raw without charset=utf-8")
                check(r.text.utf8.elementsEqual(r.data), "\(location) raw not in UTF-8")
                check(r.headerLine("content-disposition") != nil, "\(location) raw without Content-Disposition")
                if s.format != .ass { check(r.text.contains("-->"), "\(location) raw without timestamps") }
            }
        }
        let b = try await client.request("GET", "\(path)/\(first)?format=images", token: t)
        problem(b, 406, "format_not_available", "subtitle file as images")
        let n = try await client.request("GET", "\(path)/\(first + files.count)", token: t)
        problem(n, 404, "not_found", "track after the last subtitle file")

        // Negotiation: direct playback of the variant with WebVTT
        var hintNegotiate = "negotiation without an offer for \(id)"
        let d = try decode(File.self, try await client.request("GET", "/files/\(id)", token: t), "GET /files/{id}")
        var f: [String: Any] = ["container": [d.tech.container.rawValue], "audio": Array(Set(d.tech.audio.map(\.codec.rawValue))),
                                "subtitles": ["webvtt"]]
        if let v = d.tech.video { f["video"] = [v.codec.rawValue]; f["hdr"] = Array(Set(v.hdr.map(\.rawValue) + ["sdr"])) } else { f["video"] = [] as [String] }
        let fk = String(decoding: try JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]), as: UTF8.self)
        let (_, response) = try await handle(d.titleId, fk)
        if let a = response?.offers.first(where: { $0.fileId == id && $0.proto == .range }) {
            let inside = (a.subtitles ?? []).filter { $0.track >= first }
            check(inside.map(\.track) == files.map(\.track), "\(id): offer names file tracks \(inside.map(\.track)) instead of \(files.map(\.track))")
            check(inside.allSatisfy { $0.method == .webvtt }, "\(id): file tracks in the offer not as webvtt: \(inside.map(\.method.rawValue))")
            check(inside.map { $0.file ?? "" } == names, "\(id): file in the offer \(inside.map { $0.file ?? "-" }) instead of \(names)")
            hintNegotiate = "offer \(a.rank) (\(a.kind.rawValue)) with \(inside.count) file tracks"
        }
        // HLS: the same files as s<n> with the same language
        var hintHLS = "no HLS"
        let m = try await client.request("GET", "/files/\(id)/hls/master.m3u8", token: t)
        if m.status == 200 {
            let media = m.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("#EXT-X-MEDIA:") }.map(Self.attribute)
            let s = media.filter { $0["TYPE"] == "SUBTITLES" && ($0["URI"] ?? "").hasPrefix("s") }
            check(s.count == files.count, "\(id): \(s.count) s<n>.m3u8 in HLS instead of \(files.count)")
            for (i, x) in s.enumerated() where i < files.count {
                check((x["URI"] ?? "").hasPrefix("s\(i + 1).m3u8"), "\(id): \(x["URI"] ?? "?") at position \(i + 1)")
                check(LanguageCode.equal(x["LANGUAGE"], files[i].language) || (x["LANGUAGE"] == nil && files[i].language == nil),
                       "\(id): s\(i + 1) language \(x["LANGUAGE"] ?? "-") instead of \(files[i].language ?? "-")")
                check((x["FORCED"] == "YES") == (files[i].forced == true), "\(id): s\(i + 1) FORCED does not match forced")
            }
            hintHLS = "HLS \(s.count) s<n>"
        }
        k.hints.append("S72: \(id), \(files.count) subtitle files (\(files.map { "\($0.track) \($0.language ?? "?")\($0.forced == true ? " forced" : "")\($0.sdh == true ? " sdh" : "")" }.joined(separator: ", "))), "
            + "\(tech.count) embedded tracks, \(cues) cues read; \(hintNegotiate); \(hintHLS)")
    }
}
