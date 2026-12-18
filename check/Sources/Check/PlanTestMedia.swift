import CineviaProtocol
import Foundation

/// S40: The server describes the synthetic test media (`check/test-media.sh`) the way their expected
/// values say, and delivers their bytes unchanged. Precondition: the server has scanned the folder as a
/// source (for the example server `--test-media`), and the check knows it (`--test-media`).
extension Check {
    /// What S40 needs from `<name>.expected.json`.
    struct Expected: Decodable {
        struct Video: Decodable {
            var codec: String, width: Int, height: Int, frameRateValue: Double, scan: String, hdr: String
            enum CodingKeys: String, CodingKey {
                case codec, width, height, frameRateValue = "frame_rate_value", scan, hdr
            }
        }
        struct Audio: Decodable { var codec: String, language: String, channels: Int }
        struct Subtitle: Decodable { var forced: Bool? }
        struct Chap: Decodable { var start: Double }
        var name: String, file: String, container: String, duration: Double
        var video: Video
        var audio: [Audio]
        var subtitles: [Subtitle]
        var chapters: [Chap]
    }

    static func loadExpected(_ folder: String) throws -> [(Expected, String)] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".expected.json") }.sorted()
        return try names.compactMap { n in
            let s = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(n)))
            let path = (folder as NSString).appendingPathComponent(s.file)
            return FileManager.default.fileExists(atPath: path) ? (s, path) : nil
        }
    }

    /// The file for a test medium: the location with the medium's file name. Searched by name.
    func variant(_ s: Expected, _ t: String) async throws -> File? {
        for search in [s.name, "test medium \(s.name)"] {
            let q = search.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? search
            let a = try await client.request("GET", "/titles?search=\(q)&limit=20", token: t)
            guard a.status == 200, let r = try? WireProtocol.decoder.decode(SearchResult.self, from: a.data) else { continue }
            for short in r.items {
                guard let v = try await titleFull(short.id, t) else { continue }
                if let d = v.variants.first(where: { $0.locations.contains { ($0.path as NSString).lastPathComponent == s.file } }) {
                    return d
                }
            }
        }
        return nil
    }

    /// Deviations of the technical data from the expected values.
    static func compare(_ s: Expected, _ d: File) -> [String] {
        var f: [String] = []
        let tk = d.tech
        if let duration = tk.duration { if abs(duration - s.duration) > 0.1 { f.append("duration \(duration) instead of \(s.duration)") } } else { f.append("duration missing") }
        if let v = tk.video {
            let codec = s.video.codec == "mpeg2video" ? "mpeg2" : s.video.codec
            if v.codec.rawValue != codec { f.append("video.codec \(v.codec.rawValue) instead of \(codec)") }
            if (v.width, v.height) != (s.video.width, s.video.height) { f.append("resolution \(v.width)x\(v.height) instead of \(s.video.width)x\(s.video.height)") }
            if let r = v.frameRate, abs(r - s.video.frameRateValue) > 0.01 { f.append("frame rate \(r) instead of \(s.video.frameRateValue)") }
            if let z = v.interlaced, z != (s.video.scan == "interlaced") { f.append("interlaced \(z)") }
            if !v.hdr.map(\.rawValue).contains(s.video.hdr) { f.append("hdr \(v.hdr.map(\.rawValue)) without \(s.video.hdr)") }
        } else { f.append("video missing") }
        if tk.audio.count != s.audio.count {
            f.append("\(tk.audio.count) audio tracks instead of \(s.audio.count)")
        } else {
            for (i, (actual, expected)) in zip(tk.audio, s.audio).enumerated() {
                if actual.codec.rawValue != expected.codec { f.append("audio \(i + 1): codec \(actual.codec.rawValue) instead of \(expected.codec)") }
                if let k = actual.channels, k != expected.channels { f.append("audio \(i + 1): \(k) channels instead of \(expected.channels)") }
                if actual.language != expected.language { f.append("audio \(i + 1): language \(actual.language ?? "-") instead of \(expected.language)") }
            }
        }
        if tk.subtitles.count != s.subtitles.count {
            f.append("\(tk.subtitles.count) subtitle tracks instead of \(s.subtitles.count)")
        } else if tk.subtitles.map({ $0.forced ?? false }) != s.subtitles.map({ $0.forced ?? false }) {
            f.append("forced \(tk.subtitles.map { $0.forced ?? false }) instead of \(s.subtitles.map { $0.forced ?? false })")
        }
        if !s.chapters.isEmpty, tk.chapterCount != s.chapters.count { f.append("chapter_count \(tk.chapterCount.map(String.init) ?? "-") instead of \(s.chapters.count)") }
        return f
    }

    /// Bytes from offset `from` in the local file.
    static func local(_ path: String, _ from: Int64, _ n: Int) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(from))
        return h.readData(ofLength: n)
    }

    /// First file in the disc folder for the byte comparison via `/content`.
    static func innerFile(_ s: Expected) -> String? {
        switch s.container {
        case "bdmv": "BDMV/PLAYLIST/00000.mpls"
        case "video_ts": "VIDEO_TS/VTS_01_0.IFO"
        default: nil
        }
    }

    func s40() async throws {
        guard let folder = settings.testMedia else { throw Skip(reason: "without --test-media") }
        let t = try token()
        let media = try Self.loadExpected(folder)
        guard !media.isEmpty else { throw Skip(reason: "no test media in \(folder) (check/test-media.sh)") }
        var found: [String] = [], missing: [String] = []
        for (s, path) in media {
            guard let d = try await variant(s, t) else { missing.append(s.name); continue }
            found.append("\(s.name)=\(d.id)")
            var f = Self.compare(s, d)
            let id = d.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? d.id
            // Chapters
            if !s.chapters.isEmpty {
                let a = try await client.request("GET", "/files/\(id)/chapters", token: t)
                if a.status == 200, let w = try? JSONValue.readInto(a.data), let e = w["items"]?.list {
                    let actual = e.compactMap { $0["start"]?.number }
                    let expected = s.chapters.map(\.start)
                    if actual.count != expected.count || zip(actual, expected).contains(where: { abs($0 - $1) > 0.01 }) {
                        f.append("chapters \(actual) instead of \(expected)")
                    }
                } else {
                    f.append("GET /files/{id}/chapters: status \(a.status)")
                }
            }
            // Bytes: start and middle of the file, for disc folders an inner file
            let (method, file): (String, String) = if let inner = Self.innerFile(s) {
                ("/files/\(id)/content/\(inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? inner)",
                 (path as NSString).appendingPathComponent(inner))
            } else { ("/files/\(id)/stream", path) }
            let size = ((try? FileManager.default.attributesOfItem(atPath: file)[.size]) as? Int64) ?? 0
            for from in Set([0, size / 2 / 188 * 188]) where size > 0 {
                let n = Int(min(65_536, size - from))
                let a = try await client.request("GET", method, header: ["Range": "bytes=\(from)-\(from + Int64(n) - 1)"], token: t, atMost: n + 1024)
                if a.status != 206 && !(a.status == 200 && from == 0 && Int64(n) == size) {
                    f.append("\(method) from \(from): status \(a.status)")
                } else if a.data != Self.local(file, from, n) {
                    f.append("\(method) from \(from): bytes differ from the file")
                }
            }
            check(f.isEmpty, "\(s.name) (\(d.id)): \(f.joined(separator: ", "))")
        }
        guard !found.isEmpty else {
            throw Skip(reason: "the server knows none of the \(media.count) test media; have it scan the folder as a source")
        }
        k.hints.append("S40: \(found.count) of \(media.count) test media found (\(found.joined(separator: ", ")))"
                          + (missing.isEmpty ? "." : "; not found: \(missing.joined(separator: ", "))."))
    }
}
