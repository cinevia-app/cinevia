import CineviaProtocol
import Foundation

extension Check {
    /// S71 (server session 39): text subtitles in the HLS remux, as Apple devices expect them. A file with
    /// text subtitles (`--file`, an MKV with a text track, or a movie with a subtitle file next to it): every
    /// `EXT-X-MEDIA:TYPE=SUBTITLES` with `GROUP-ID`, unique `NAME`, `URI`, `AUTOSELECT=YES`, `LANGUAGE` as BCP 47;
    /// every `EXT-X-STREAM-INF` names the group; every subtitle playlist without `EXT-X-MAP`, with the same `EXTINF`
    /// as the video and `.vtt` segments; segments (start, middle, end) as `text/vtt` with `WEBVTT`,
    /// `X-TIMESTAMP-MAP=MPEGTS:...`, cues ascending and each within the segment's time range. Read-only.
    func s71() async throws {
        // alone (`--only S71`) without S01: read the server info itself
        var info = k.info
        if info == nil { info = try decode(ServerDetails.self, try await client.request("GET", "/server"), "GET /server") }
        guard info?.extensions.contains(.hlsRemux) == true else { throw Skip(reason: "server does not list hls_remux") }
        let t = try token()
        var candidates: [String] = settings.file.map { [$0] } ?? []
        var withFile: Set<String> = []
        var mkv: [String] = []
        if let sources = try? decode(Listing<Source>.self, try await client.request("GET", "/sources", token: t), "GET /sources").items {
            for q in sources where q.reachable {
                // Subtitle files and the movies next to them (same folder, movie name in front)
                let a = try await client.request("GET", "/sources/\(q.id)/content?limit=500", token: t)
                guard a.status == 200, let l = try? WireProtocol.decoder.decode(SourceContent.self, from: a.data) else { continue }
                let videos = l.items.filter { ($0.mediaKind == .video || $0.mediaKind == .discImage) && $0.availableReason == nil && $0.fileIds?.isEmpty == false }
                for u in l.items where u.mediaKind == .subtitles && [".srt", ".ass", ".ssa", ".vtt"].contains(where: { u.path.lowercased().hasSuffix($0) }) {
                    for v in videos {
                        let base = v.path.lastIndex(of: ".").map { String(v.path[..<$0]) } ?? v.path
                        if u.path.hasPrefix(base + "."), let id = v.fileIds?.first { withFile.insert(id) }
                    }
                }
                mkv += videos.filter { $0.path.lowercased().hasSuffix(".mkv") }.compactMap { $0.fileIds?.first }
            }
        }
        candidates += withFile.sorted()
        // MKV with a text track: look first (at most 40), then take it
        var watched = 0
        for id in mkv.prefix(40) where !candidates.contains(id) {
            let a = try await client.request("GET", "/files/\(id)/subtitles", token: t)
            watched += 1
            guard a.status == 200, let tracks = try? WireProtocol.decoder.decode(Listing<SubtitleTrack>.self, from: a.data).items else { continue }
            if tracks.contains(where: { $0.offered == [.webvtt] }) { candidates.append(id); break }
        }
        var found: (id: String, base: String, master: String)?
        for id in candidates.prefix(20) {
            let base = "/files/\(id)/hls/"
            let a = try await client.request("GET", base + "master.m3u8", token: t)
            guard a.status == 200, a.text.contains("TYPE=SUBTITLES") else { continue }
            found = (id, base, a.text)
            break
        }
        guard let (id, base, master) = found else {
            throw Skip(reason: "no file with text subtitles in HLS (\(withFile.count) with a subtitle file, \(watched) MKV looked at; --file names one)")
        }
        let lines = master.split(separator: "\n").map(String.init)
        let media = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") }.map(Self.attribute).filter { $0["TYPE"] == "SUBTITLES" }
        let groups = Set(media.compactMap { $0["GROUP-ID"] })
        check(!media.isEmpty && media.allSatisfy { $0["GROUP-ID"] != nil && $0["NAME"] != nil && $0["URI"] != nil }, "\(id): SUBTITLES without GROUP-ID, NAME or URI")
        for g in groups {
            let names = media.filter { $0["GROUP-ID"] == g }.compactMap { $0["NAME"] }
            check(Set(names).count == names.count, "\(id): NAME duplicated in group \(g): \(names)")
        }
        for m in media {
            check(m["AUTOSELECT"] == "YES", "\(id): \(m["NAME"] ?? "?") without AUTOSELECT=YES")
            if let l = m["LANGUAGE"] { check(Self.isBCP47(l), "\(id): LANGUAGE \(l) is not a BCP 47 tag") }
            if let f = m["FORCED"] { check(f == "YES" || f == "NO", "\(id): FORCED=\(f)") }
            if m["DEFAULT"] == "YES" { check(m["AUTOSELECT"] == "YES", "\(id): DEFAULT=YES without AUTOSELECT=YES") }
        }
        let variants = lines.filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }.map(Self.attribute)
        check(!variants.isEmpty && variants.allSatisfy { $0["SUBTITLES"].map(groups.contains) == true }, "\(id): not every EXT-X-STREAM-INF names the subtitle group")
        // Video playlist: its segment durations are the reference
        guard let vUri = lines.first(where: { !$0.hasPrefix("#") && !$0.isEmpty }) else { throw Cancel(reason: "\(id): no variant") }
        let v = try await client.request("GET", Self.resolve(base, vUri), token: t)
        guard check(v.status == 200, "\(id): \(vUri) status \(v.status)") else { return }
        let vDurations = v.text.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }
        var segments = 0, cues = 0
        for m in media {
            guard let uri = m["URI"] else { continue }
            let p = try await client.request("GET", Self.resolve(base, uri), token: t)
            guard check(p.status == 200, "\(id): \(uri) status \(p.status)") else { continue }
            check(p.contentType == "application/vnd.apple.mpegurl", "\(id): \(uri) as \(p.contentType)")
            let pz = p.text.split(separator: "\n").map(String.init)
            check(!pz.contains { $0.hasPrefix("#EXT-X-MAP") }, "\(id): \(uri) with EXT-X-MAP (WebVTT has no init segment)")
            let durations = pz.filter { $0.hasPrefix("#EXTINF:") }
            check(durations == vDurations.map(String.init), "\(id): \(uri) with segment durations different from the video (\(durations.count) instead of \(vDurations.count))")
            check(pz.contains("#EXT-X-ENDLIST"), "\(id): \(uri) without EXT-X-ENDLIST")
            let segs = pz.filter { !$0.hasPrefix("#") && !$0.isEmpty }
            check(segs.allSatisfy { $0.split(separator: "?").first?.hasSuffix(".vtt") == true }, "\(id): \(uri) with segments other than .vtt")
            let values = durations.compactMap { Double($0.dropFirst(8).split(separator: ",").first ?? "") }
            guard values.count == segs.count, !segs.isEmpty else { continue }
            var start = [0.0]
            for w in values { start.append(start.last! + w) }
            for n in Array(Set([0, 1, 2, segs.count / 2, segs.count - 1])).sorted() where n < segs.count {
                let s = try await client.request("GET", Self.resolve(Self.resolve(base, uri), segs[n]), token: t)
                segments += 1
                guard check(s.status == 200, "\(id): \(segs[n]) status \(s.status)") else { continue }
                check(s.contentType == "text/vtt", "\(id): \(segs[n]) as \(s.contentType)")
                let text = s.text
                check(text.hasPrefix("WEBVTT"), "\(id): \(segs[n]) does not start with WEBVTT")
                check(text.contains("X-TIMESTAMP-MAP=MPEGTS:"), "\(id): \(segs[n]) without X-TIMESTAMP-MAP (Apple needs it to align with the video)")
                var before = -1.0
                for z in text.split(separator: "\n") where z.contains("-->") {
                    let parts = z.components(separatedBy: "-->")
                    guard let a = Self.vttSeconds(parts[0]), let b = Self.vttSeconds(String(parts[1].split(separator: " ").first ?? "")) else {
                        check(false, "\(id): \(segs[n]) line \(z) not readable"); continue
                    }
                    cues += 1
                    check(a >= before, "\(id): \(segs[n]) cues not ascending (\(a) after \(before))")
                    check(b > a, "\(id): \(segs[n]) cue ends before its start (\(z))")
                    // a cue belongs in every segment it reaches into; EXTINF may be estimated to within a GOP
                    check(b > start[n] - 10 && a < start[n + 1] + 10, "\(id): \(segs[n]) (\(start[n]) to \(start[n + 1]) s) with cue \(a) to \(b) s")
                    before = a
                }
            }
        }
        k.hints.append("S71: \(id), \(media.count) subtitles (\(media.compactMap { $0["LANGUAGE"] }.joined(separator: ","))), "
            + "\(media.filter { $0["FORCED"] == "YES" }.count) forced, \(segments) segments with \(cues) cues read")
    }

    /// Attributes of a tag line (`#EXT-X-MEDIA:A=B,C="D,E"`), values without quotes.
    public static func attribute(_ line: String) -> [String: String] {
        guard let d = line.firstIndex(of: ":") else { return [:] }
        var r: [String: String] = [:]
        var key = "", value = "", inValue = false, inQuote = false
        for c in line[line.index(after: d)...] {
            if inQuote { if c == "\"" { inQuote = false } else { value.append(c) }; continue }
            switch c {
            case "=" where !inValue: inValue = true
            case "\"" where inValue: inQuote = true
            case ",":
                r[key] = value; key = ""; value = ""; inValue = false
            default: if inValue { value.append(c) } else { key.append(c) }
            }
        }
        if !key.isEmpty { r[key] = value }
        return r
    }

    /// BCP 47 language tags such as `de`, `en-US`, `pt-BR`, `zh-Hant`, `und` // language-check: german-data
    public static func isBCP47(_ s: String) -> Bool {
        let t = s.split(separator: "-", omittingEmptySubsequences: false)
        guard let e = t.first, (2...3).contains(e.count), e.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
        return t.dropFirst().allSatisfy { (1...8).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }

    /// `hh:mm:ss.mmm` or `mm:ss.mmm` in seconds.
    public static func vttSeconds(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(t.count), let sec = Double(t.last!) else { return nil }
        let h = t.count == 3 ? Double(t[0]) : 0, m = Double(t[t.count - 2])
        guard let h, let m else { return nil }
        return h * 3600 + m * 60 + sec
    }

    /// Relative URI of a playlist resolved against its location (`/files/x/hls/` + `u3.m3u8?access=...`).
    public static func resolve(_ base: String, _ uri: String) -> String {
        if uri.hasPrefix("/") { return uri.hasPrefix("/api/v2") ? String(uri.dropFirst(7)) : uri }
        let folder = base.hasSuffix("/") ? base : String(base[...(base.lastIndex(of: "/") ?? base.startIndex)])
        return folder + uri
    }
}
