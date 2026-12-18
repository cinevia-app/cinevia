import CineviaProtocol
import Foundation

/// S41 (`disc_image_content`) and S42 (device after the last token), protocol/conformance.md 3.4.
extension Check {
    /// How many titles S41 searches for a disc image.
    static let discImageSearch = 100
    /// DVDs whose title stream S41 fetches during negotiation (server session 28: one before).
    static let dvdsInNegotiate = 3

    /// Profile without `iso`/`img`, with M2TS: a disc image can only come as an inner file.
    static let profileWithoutDiscImage = """
    {"container": ["mkv", "mp4", "m2ts", "mpeg_ps"], "video": ["h264", "hevc", "mpeg2", "vc1"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd", "truehd", "pcm", "flac"], "subtitles": ["pgs", "srt", "webvtt"],
     "max_bitrate": 200000000, "max_resolution": {"width": 3840, "height": 2160}}
    """

    /// How S41 recognizes the same disc image: source and path of the first location, or the variant itself if there is none.
    static func discImagePlace(_ d: File) -> String { d.locations.first.map { "\($0.sourceId)/\($0.path)" } ?? d.id }

    static func bluray(_ d: File) -> Bool { d.tech.playlist?.name.lowercased().hasSuffix(".mpls") == true }

    /// Path below the base URL for a `url` from an offer (`/api/v2/...`).
    func underBase(_ url: String) -> String {
        let p = client.base.path
        return !p.isEmpty && url.hasPrefix(p) ? String(url.dropFirst(p.count)) : url
    }

    func s41() async throws {
        let t = try token()
        guard k.info?.extensions.contains(.discImageContent) == true else {
            throw Skip(reason: "server does not list the extension disc_image_content")
        }
        // Look for disc image variants (Blu-ray first)
        var discImages: [(title: String, file: File)] = []
        for x in try await allTitle().prefix(Self.discImageSearch) {
            let a = try await client.request("GET", "/titles/\(x.id)", token: t)
            guard a.status == 200, let v = try? WireProtocol.decoder.decode(Title.self, from: a.data) else { continue }
            // each disc image once: the episodes of a disc are separate variants of the same file (on the Pi, 12
            // episodes from three disc images filled the sample, and S45 found no suitable one left; run 63)
            for d in v.variants where [.iso, .img].contains(d.tech.container) {
                let place = Self.discImagePlace(d)
                if !discImages.contains(where: { Self.discImagePlace($0.file) == place }) { discImages.append((v.id, d)) }
            }
            if discImages.filter({ Self.bluray($0.file) }).count >= 8, discImages.contains(where: { !Self.bluray($0.file) }) { break }
        }
        // Blu-rays first (inner M2TS or title stream), then DVDs (MPEG-PS title stream)
        discImages = discImages.filter { Self.bluray($0.file) } + discImages.filter { !Self.bluray($0.file) }
        k.discImages = discImages
        guard let first = discImages.first else {
            throw Skip(reason: "no .iso/.img among the first \(Self.discImageSearch) titles")
        }

        // Folder listing: root and one subfolder
        let id = first.file.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? first.file.id
        let w = try await client.request("GET", "/files/\(id)/content/", token: t)
        if check(w.status == 200, "GET /files/\(first.file.id)/content/: status \(w.status) instead of 200 (DiscImageFolder)") {
            json(w, "GET /files/{id}/content/")
            let o = try decode(DiscImageFolder.self, w, "DiscImageFolder (root)")
            check(o.path.isEmpty, "root: path \"\(o.path)\" instead of empty")
            let folder = o.items.first { $0.directory && ["BDMV", "VIDEO_TS"].contains($0.name.uppercased()) }
            if check(folder != nil, "root without BDMV or VIDEO_TS: \(o.items.map(\.name))"), let folder {
                let u = try await client.request("GET", "/files/\(id)/content/\(folder.name)%2F", token: t)
                if check(u.status == 200, "GET /content/\(folder.name)%2F: status \(u.status) instead of 200") {
                    let p = try decode(DiscImageFolder.self, u, "DiscImageFolder (\(folder.name))")
                    check(p.path == folder.name + "/", "path \"\(p.path)\" instead of \"\(folder.name)/\"")
                    check(p.items.allSatisfy { $0.directory == ($0.size == nil) }, "size exactly for files")
                    check(p.items.map(\.name) == p.items.map(\.name).sorted(), "entries not sorted by name")
                }
            }
        }

        // Negotiation without iso/img: every offer for a disc image is disc_image_content (inner M2TS or title stream)
        var found = 0, dvds = 0, streams = 0
        for (title, d) in discImages {
            let bd = Self.bluray(d)
            // Up to three DVDs: titles with angles or interleaved cells also deliver a title stream
            if !bd, dvds >= Self.dvdsInNegotiate { continue }
            let (_, response) = try await handle(title, Self.profileWithoutDiscImage)
            guard let response else { continue }
            for x in response.offers where x.fileId == d.id {
                let location = "offer \(x.rank) for \(d.id)"
                guard check(x.kind == .discImageContent, "\(location): kind \(x.kind.rawValue) instead of disc_image_content (client cannot play iso/img)") else { continue }
                let expected: Container = bd ? .m2ts : .mpegPs
                check(x.container == expected && x.proto == .range, "\(location): container \(x.container?.rawValue ?? "-") instead of \(expected.rawValue), protocol \(x.proto.rawValue)")
                let titleStream = x.url.contains("/title-stream")
                check(x.url.contains("/content/") || titleStream, "\(location): url \(x.url) points neither to /content/ nor to /title-stream")
                if titleStream { streams += 1 }
                let r = try await client.request("GET", underBase(x.url), header: ["Range": "bytes=0-1919"], token: t)
                if check(r.status == 206, "\(location): GET \(x.url) with Range: status \(r.status) instead of 206") {
                    let b = [UInt8](r.data)
                    if bd {
                        // M2TS: 192-byte packets, sync byte 0x47 after the 4-byte timestamp
                        check(b.count == 1920 && stride(from: 4, to: b.count, by: 192).allSatisfy { b[$0] == 0x47 },
                               "\(location): stream does not start with M2TS packets (0x47 every 192 bytes)")
                    } else {
                        // MPEG-PS: pack header 00 00 01 BA at the start
                        check(b.count == 1920 && b.prefix(4) == [0, 0, 1, 0xBA], "\(location): title stream does not start with an MPEG-PS pack (00 00 01 BA)")
                    }
                }
                found += 1
                if !bd { dvds += 1 }
            }
            if found >= 3 && dvds >= Self.dvdsInNegotiate { break }
        }
        if found == 0 {
            k.hints.append("S41: no disc_image_content offer for \(discImages.count) disc image(s).")
        } else {
            k.hints.append("S41: \(found) disc_image_content offer(s), \(streams) of them as title stream and \(dvds) for DVD.")
        }
    }

    /// Profile with HLS only (like AVPlayer without disc images): Blu-ray variants with H.264/HEVC come as `remux`.
    static let profileOnlyHLS = """
    {"container": ["hls", "mp4"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3"], "subtitles": ["webvtt"],
     "max_bitrate": 200000000, "max_resolution": {"width": 3840, "height": 2160}}
    """

    /// Engine client with M2TS and HLS (like the app): with `hls_disc_image` the same Blu-ray comes as `disc_image_content` and `remux`.
    static let profileM2TSAndHLS = """
    {"container": ["mkv", "mp4", "m2ts", "hls"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg"],
     "audio": ["aac", "ac3", "eac3"], "subtitles": ["pgs", "webvtt"],
     "max_bitrate": 200000000, "max_resolution": {"width": 3840, "height": 2160}}
    """

    /// How many Blu-ray disc images S45 tries at most.
    static let hlsCandidates = 4

    /// Blu-ray with H.264/HEVC and audio an HLS client accepts (AC-3, E-AC-3, AAC or AC-3 core).
    static func hlsSuitable(_ d: File) -> Bool {
        bluray(d) && [.h264, .hevc].contains(d.tech.video?.codec ?? .vc1)
            && d.tech.audio.contains { [.ac3, .eac3, .aac].contains($0.codec) || $0.core == .ac3 }
    }

    /// S45: HLS from a Blu-ray disc image (master, video playlist, init and first segment).
    func s45() async throws {
        let t = try token()
        guard k.info?.extensions.contains(.hlsRemux) == true else { throw Skip(reason: "server does not list hls_remux") }
        var candidates = k.discImages.filter { Self.hlsSuitable($0.file) }
        // None among the disc images from S41 (first 100 titles): search the sample (since server session 72; on the Pi
        // in run 64 the first titles were only disc images with VC-1 or without AC-3 audio)
        var searched = 0
        if candidates.isEmpty {
            let already = Set(k.discImages.map(\.title))
            for x in try await sample() where !already.contains(x.id) {
                if candidates.count >= Self.hlsCandidates { break }
                searched += 1
                let a = try await client.request("GET", "/titles/\(x.id)", token: t)
                guard a.status == 200, let v = try? WireProtocol.decoder.decode(Title.self, from: a.data) else { continue }
                for d in v.variants where [.iso, .img].contains(d.tech.container) && Self.hlsSuitable(d) {
                    if !candidates.contains(where: { Self.discImagePlace($0.file) == Self.discImagePlace(d) }) { candidates.append((v.id, d)) }
                }
            }
            if !candidates.isEmpty { k.hints.append("S45: candidates from the sample (\(searched) titles read), not from S41.") }
        }
        guard !candidates.isEmpty else {
            throw Skip(reason: "no Blu-ray disc image with H.264/HEVC and AC-3/E-AC-3/AAC (S41 and \(searched) titles of the sample)")
        }
        var checked = 0
        for (title, d) in candidates.prefix(Self.hlsCandidates) where checked < 2 {
            let (_, response) = try await handle(title, Self.profileOnlyHLS)
            guard let x = response?.offers.first(where: { $0.fileId == d.id }) else { continue }
            let location = "offer for \(d.id)"
            guard check(x.kind == .remux && x.proto == .hls, "\(location): kind \(x.kind.rawValue), protocol \(x.proto.rawValue) instead of remux/hls") else { continue }
            let m = try await client.request("GET", underBase(x.url), token: t)
            guard check(m.status == 200, "\(location): GET \(x.url): status \(m.status) instead of 200") else { continue }
            let master = String(decoding: m.data, as: UTF8.self)
            check(master.hasPrefix("#EXTM3U") && master.contains("#EXT-X-STREAM-INF"), "\(location): master.m3u8 without #EXT-X-STREAM-INF")
            let base = underBase(x.url).split(separator: "?").first.map { String($0.dropLast("master.m3u8".count)) } ?? ""
            let v = try await client.request("GET", base + "v.m3u8", token: t)
            guard check(v.status == 200, "\(location): v.m3u8: status \(v.status)") else { continue }
            let list = String(decoding: v.data, as: UTF8.self)
            let durations = list.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.compactMap { Double($0.dropFirst(8).split(separator: ",").first ?? "") }
            let sum = durations.reduce(0, +)
            if let expected = d.tech.duration {
                check(abs(sum - expected) < 1, "\(location): sum of EXTINF \(sum) s instead of the duration \(expected) s")
            }
            let i = try await client.request("GET", base + "v-init.mp4", token: t)
            check(i.status == 200 && [UInt8](i.data.prefix(8)).suffix(4) == Array("ftyp".utf8), "\(location): v-init.mp4 without ftyp")
            let s = try await client.request("GET", base + "v-1.m4s", token: t)
            check(s.status == 200 && [UInt8](s.data).count > 1000 && [UInt8](s.data.prefix(8)).suffix(4) == Array("moof".utf8),
                   "\(location): v-1.m4s: status \(s.status), does not start with moof")
            checked += 1
            k.hints.append("S45: \(d.id) as HLS, \(durations.count) segments, \(Int(sum)) s.")
            // hls_disc_image (server session 75, job 69): with M2TS and HLS both offers (order by suitability)
            if k.info?.extensions.contains(.hlsDiscImage) == true, let both = try await handle(title, Self.profileM2TSAndHLS).1 {
                let kinds = both.offers.filter { $0.fileId == d.id }.map(\.kind)
                check(kinds.count == 2 && Set(kinds) == [.discImageContent, .remux], "\(location) with m2ts and hls (hls_disc_image): offers \(kinds.map(\.rawValue)) instead of disc_image_content and remux")
            }
        }
        if checked == 0 { k.hints.append("S45: no remux offer for \(candidates.count) Blu-ray disc image(s).") }
    }

    /// After the last token is revoked the device remains `unpaired`; `DELETE /devices/{id}`
    /// removes it. Runs last: afterwards the device from the pairing has no token left.
    func s42() async throws {
        let e = try devicesToken()
        guard observerDisconnected, let t = k.token else {
            throw Skip(reason: "without a separate --token the device cannot be read after revocation")
        }
        let w = try await client.request("DELETE", "/tokens/\(e.tokenId)", token: e.token)
        guard check(w.status == 204 || w.status == 200, "DELETE /tokens/\(e.tokenId) with its own token: status \(w.status) instead of 204") else { return }
        k.pairingRevoke = true
        let a = try await client.request("GET", "/devices/\(e.deviceId)", token: t)
        guard check(a.status == 200, "GET /devices/\(e.deviceId) after revocation: status \(a.status) instead of 200 (device remains)") else { return }
        let g = try decode(Device.self, a, "GET /devices/{id}")
        check(g.status == .unpaired, "status \(g.status?.rawValue ?? "missing") instead of unpaired")
        check(g.controllable != true, "unpaired device is controllable")
        let l = try await client.request("GET", "/devices", token: t)
        if l.status == 200, let list = try? WireProtocol.decoder.decode(Listing<Device>.self, from: l.data) {
            check(list.items.contains { $0.id == e.deviceId && $0.status == .unpaired }, "GET /devices without the unpaired device")
        }
        let d = try await client.request("DELETE", "/devices/\(e.deviceId)", token: t)
        if d.status == 403 {
            k.hints.append("S42: device \(e.deviceId) remains unpaired; --token may not remove it (manage permission missing), please remove it on the server.")
            return
        }
        guard check(d.status == 204 || d.status == 200, "DELETE /devices/\(e.deviceId): status \(d.status) instead of 204") else { return }
        k.pairingRemoved = true
        k.hints.append("S42: device \(e.deviceId) from this check's pairing unpaired and removed.")
        let n = try await client.request("GET", "/devices/\(e.deviceId)", token: t)
        check(n.status == 404, "GET /devices/\(e.deviceId) after DELETE: status \(n.status) instead of 404")
    }
}
