// URLSession with its own delegate (accept the certificate) exists like this only on Darwin.
#if canImport(Darwin)
import CineviaCore
import CineviaProtocol
import Foundation
import Testing
@testable import cinevia_server

/// Reader via HTTP Range on `/files/{id}/stream` of a running server (only for tests against the Pi;
/// accepts any certificate).
final class HTTPRangeReader: NSObject, RangeReader, URLSessionDelegate, @unchecked Sendable {
    let url: URL, token: String, size: UInt64
    private var session: URLSession!

    init(_ url: URL, token: String) async throws {
        self.url = url; self.token = token
        var a = URLRequest(url: url)
        a.httpMethod = "HEAD"
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let s = URLSession(configuration: .ephemeral, delegate: Uncertain(), delegateQueue: nil)
        let (_, r) = try await s.data(for: a)
        size = UInt64((r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0
        super.init()
        session = s
    }

    func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
        guard !range.isEmpty else { return [] }
        var a = URLRequest(url: url)
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        a.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let (d, _) = try await session.data(for: a)
        guard d.count == range.count else { throw ReadError.shortRead(expected: range.count, preserved: d.count) }
        return Array(d)
    }

    /// Whole response of a URL on the same server (200 expected).
    func fetch(_ address: String, expected: Int = 200) async throws -> Data {
        var a = URLRequest(url: URL(string: address)!)
        a.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        a.timeoutInterval = 120
        let (d, r) = try await session.data(for: a)
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard status == expected else { throw ReadError.shortRead(expected: expected, preserved: status) }
        return d
    }

    final class Uncertain: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard let t = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: t))
        }
    }
}

/// Blu-ray disc images from the Pi (`PI_URL` like `https://pi.local:48443`, `CHECK_TOKEN`, `PI_DISC_IMAGES`
/// with `dat-296:21`, comma separated): title stream and HLS index from the EP map, the first video
/// segments counted with ffprobe.
@Suite("Disc images from the Pi", .timeLimit(.minutes(10)))
struct PiDiscImageTests {
    static let environment = ProcessInfo.processInfo.environment
    static let cases: [String] = (environment["PI_DISC_IMAGES"] ?? "").split(separator: ",").map(String.init)

    @Test(.enabled(if: !cases.isEmpty && environment["PI_URL"] != nil && environment["CHECK_TOKEN"] != nil), arguments: cases)
    func discImageFromPi(_ caseItem: String) async throws {
        let parts = caseItem.split(separator: ":")
        let id = String(parts[0]), playlist = Int(parts[1])!
        let raw = try await HTTPRangeReader(URL(string: Self.environment["PI_URL"]! + "/api/v2/files/\(id)/stream")!, token: Self.environment["CHECK_TOKEN"]!)
        let l = Cache(raw, blockSize: 1 << 20, atMostBlocks: 96)
        let fs = try await DiscImage.openFile(l)
        let files = try await DiscImageFiles.openFile(fs)
        let disc = try await BlurayDisc.open(files)
        let p = try #require(disc.playlists.first { Int($0.name.prefix { $0 != "." }) == playlist })
        let t = try await TitleStream.bluray(files, disc, playlist: p)
        let duration = Double(p.duration) / 1e9
        print("\(id) \(p.name): \(p.items.count) PlayItems \(p.items.map(\.clip)), \(t.size) bytes, \(t.sections.count) sections, \(duration) s")
        #expect(t.parts.count == p.items.count && t.size > 0)
        // Title stream of the Pi: at every clip boundary 4 MiB before and after as locally, and ffprobe reads the piece
        if Self.environment["PI_TITLE_STREAM"] != nil {
            let ts = try await HTTPRangeReader(URL(string: Self.environment["PI_URL"]! + "/api/v2/files/\(id)/title-stream")!, token: Self.environment["CHECK_TOKEN"]!)
            #expect(ts.size == t.size, "title stream \(ts.size) instead of \(t.size)")
            let local = t.reader(l)
            for part in t.parts.dropFirst().prefix(4) {
                let b = part.from - min(part.from, 4 << 20)..<min(t.size, part.from + (4 << 20))
                let pi = try await ts.readInto(b)
                #expect(pi == (try await local.readInto(b)), "clip boundary at \(part.from)")
                let path = FileManager.default.temporaryDirectory.path + "/title-stream-\(id)-\(part.from).m2ts"
                try Data(pi).write(to: URL(fileURLWithPath: path))
                defer { try? FileManager.default.removeItem(atPath: path) }
                let n = try await Self.images(path)
                print("\(id) title stream at clip \(part.clip) (byte \(part.from)): \(n) frames in 8 MiB")
                #expect(n > 0)
            }
        }

        let i = try await HLS.discImageIndex(l, playlist: playlist)
        let sum = i.sections.map { Double($0.end - $0.start) / 1e9 }.reduce(0, +)
        print("\(id): \(i.sections.count) segments, \(sum) s, audio \(i.audio.map(\.codecs)), \(i.videoCodecs)")
        #expect(abs(sum - duration) < 0.05, "\(sum) instead of \(duration)")
        // Segments at every clip boundary and at the start: frames as EXTINF
        var check = [0]
        for k in 1..<max(1, i.parts?.count ?? 1) { if let n = i.sections.firstIndex(where: { $0.part == k }) { check += [n - 1, n] } }
        let o = try HLSTests.folder()
        // PI_KEEP: leave the segments for inspection
        defer { if Self.environment["PI_KEEP"] == nil { try? FileManager.default.removeItem(atPath: o) } else { print("segments in \(o)") } }
        let rate = i.video.frameDuration.map { 1e9 / Double($0) } ?? 24000.0 / 1001
        for n in check.prefix(6) {
            let b = try HLS.initSegment(i, "v") + (try await HLS.segment(i, "v", n, l))
            let path = o + "/v\(n).mp4"
            try Data(b).write(to: URL(fileURLWithPath: path))
            let expected = Double(i.sections[n].end - i.sections[n].start) / 1e9 * rate
            let actual = try await Self.images(path)
            print("\(id) segment \(n) (PlayItem \(i.sections[n].part)): \(actual) frames, EXTINF gives \(expected)")
            #expect(abs(Double(actual) - expected) <= 3, "segment \(n): \(actual) frames instead of \(expected)")
        }
        // Audio: segment 1 of every track, frames as EXTINF (AC-3 and AC-3 core from TrueHD: 1536 samples)
        let n = min(1, i.sections.count - 1)
        for t in i.audio {
            let b = try HLS.initSegment(i, "a\(t.track.number)") + (try await HLS.segment(i, "a\(t.track.number)", n, l))
            let path = o + "/a\(t.track.number).mp4"
            try Data(b).write(to: URL(fileURLWithPath: path))
            let actual = try await Self.images(path)
            let per = Double(t.samplesPerFrame) / (t.track.audio?.sampleRate ?? 48000)
            let expected = Double(i.sections[n].end - i.sections[n].start) / 1e9 / per
            print("\(id) audio \(t.track.number) (\(t.codecs)): \(actual) frames in segment \(n), EXTINF gives \(expected)")
            #expect(abs(Double(actual) - expected) <= 2, "track \(t.track.number): \(actual) instead of \(expected)")
        }
    }

    /// The same via `/hls/` of the Pi: EXTINF and audio tracks as in the locally computed index, the
    /// segments at the clip boundaries identical byte for byte, frames as EXTINF.
    @Test(.enabled(if: !cases.isEmpty && environment["PI_URL"] != nil && environment["CHECK_TOKEN"] != nil), arguments: cases)
    func hlsFromPi(_ caseItem: String) async throws {
        let parts = caseItem.split(separator: ":")
        let id = String(parts[0]), playlist = Int(parts[1])!
        let base = Self.environment["PI_URL"]! + "/api/v2/files/\(id)", token = Self.environment["CHECK_TOKEN"]!
        let raw = try await HTTPRangeReader(URL(string: base + "/stream")!, token: token)
        let l = Cache(raw, blockSize: 1 << 20, atMostBlocks: 96)
        let i = try await HLS.discImageIndex(l, playlist: playlist)
        if i.audio.isEmpty {
            // only DTS-HD (Arbitrage): no HLS, 501 with a code for the audio
            let f = try JSONSerialization.jsonObject(with: try await raw.fetch(base + "/hls/master.m3u8", expected: 501)) as? [String: Any]
            print("\(id) /hls/: 501 \(f?["detail_code"] ?? "-"): \(f?["detail"] ?? "-")")
            #expect(f?["code"] as? String == "not_supported")
            return
        }
        let master = String(decoding: try await raw.fetch(base + "/hls/master.m3u8"), as: UTF8.self)
        for t in i.audio { #expect(master.contains("a\(t.track.number).m3u8"), "track \(t.track.number) missing in master") }
        let v = String(decoding: try await raw.fetch(base + "/hls/v.m3u8"), as: UTF8.self)
        let extinf = v.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.map { Double($0.dropFirst(8).dropLast())! }
        #expect(extinf.count == i.sections.count)
        let local = i.sections.map { Double($0.end - $0.start) / 1e9 }
        #expect(zip(extinf, local).allSatisfy { abs($0 - $1) < 0.002 }, "EXTINF differs")
        var check = [0]
        for k in 1..<max(1, i.parts?.count ?? 1) { if let n = i.sections.firstIndex(where: { $0.part == k }) { check += [n - 1, n] } }
        let o = try HLSTests.folder()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let initV = try await raw.fetch(base + "/hls/v-init.mp4")
        #expect(Array(initV) == (try HLS.initSegment(i, "v")))
        let rate = i.video.frameDuration.map { 1e9 / Double($0) } ?? 24000.0 / 1001
        for n in check.prefix(6) {
            let seg = try await raw.fetch(base + "/hls/v-\(n).m4s")
            #expect(Array(seg) == (try await HLS.segment(i, "v", n, l)), "segment \(n) differs from local")
            let path = o + "/pi-v\(n).mp4"
            try (initV + seg).write(to: URL(fileURLWithPath: path))
            let actual = try await Self.images(path), expected = extinf[n] * rate
            print("\(id) /hls/ segment \(n): \(seg.count) bytes, \(actual) frames, EXTINF \(extinf[n]) s")
            #expect(abs(Double(actual) - expected) <= 3)
        }
        for t in i.audio {
            let a = try await raw.fetch(base + "/hls/a\(t.track.number)-\(min(1, i.sections.count - 1)).m4s")
            #expect(Array(a) == (try await HLS.segment(i, "a\(t.track.number)", min(1, i.sections.count - 1), l)), "audio \(t.track.number) differs")
        }
    }

    static func images(_ path: String) async throws -> Int {
        let ff = testTool("ffprobe")!
        let pr = Process(), off = Pipe()
        pr.executableURL = URL(fileURLWithPath: ff)
        pr.arguments = ["-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", path]
        let failure = Pipe()
        pr.standardOutput = off
        pr.standardError = failure
        try pr.run()
        await pr.finished()
        let text = String(decoding: off.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(text.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) ?? "") else {
            print("ffprobe \(path): \(text) / \(String(decoding: failure.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).prefix(300))")
            return -1
        }
        return n
    }
}
#endif
