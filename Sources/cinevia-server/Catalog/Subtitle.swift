import CineviaCore
import CineviaProtocol
import Foundation
import NIOConcurrencyHelpers

/// Subtitles of a file for `GET /files/{id}/subtitles/{track}` (protocol/reconciliation.md R3).
///
/// Matroska: text tracks (SRT, ASS/SSA, WebVTT) as WebVTT, image tracks as images or raw stream (PGS as
/// `.sup`, VobSub as `.sub` with `.idx`). Since server session 27 also image tracks from DVD and
/// Blu-ray images, M2TS and MPEG-PS: there they are scattered across the whole stream, a background pass
/// extracts them (Catalog/StreamSubtitle.swift). MP4 yields nothing.
enum Subtitle {
    struct Entry: Sendable, Equatable {
        /// Nanoseconds from the start of the file
        var start: Int64
        var end: Int64
        var data: [UInt8]
    }

    struct MediaTrack: Sendable {
        var codecID: String
        var codecPrivate: [UInt8]?
        var language: String?
        var items: [Entry]

        /// Estimated memory: payload plus, per entry, times and array header.
        var bytes: Int {
            items.reduce(MemoryLayout<Self>.size + (codecPrivate?.count ?? 0)) { $0 + $1.data.count + MemoryLayout<Entry>.stride + 32 }
        }
    }

    enum Problem: Error, Equatable { case unknownTrack, tooLarge(Int) }

    /// PGS or VobSub (images instead of text).
    static func isImage(_ codecID: String) -> Bool { codecID == "S_HDMV/PGS" || codecID == "S_VOBSUB" }

    /// Maximum size of one track in memory (unpacked, server session 28); the cache holds that much too.
    static let atMostTrack = 96 << 20
    /// Maximum size of responses from one track (`.sup`, `.sub`, WebVTT): `.sub` puts every packet into 2048-byte packs,
    /// so a track of tiny blocks would otherwise become a multiple of its size.
    static let atMostResponse = 192 << 20

    /// What `/subtitles/{track}` delivers for this track.
    static func offered(_ format: SubtitleFormat, container: Container) -> [SubtitleOutput] {
        switch (format, container) {
        case (.srt, .mkv), (.ass, .mkv), (.webvtt, .mkv): [.webvtt]
        case (.vobsub, .mkv), (.pgs, .mkv): [.images, .raw]
        case (.vobsub, .iso), (.vobsub, .img), (.vobsub, .mpegPs): [.images, .raw]
        case (.pgs, .iso), (.pgs, .img), (.pgs, .m2ts): [.images, .raw]
        default: []
        }
    }

    /// Image tracks of a stream container (not Matroska) are read by the pass in `StreamSubtitle`.
    static func fromStream(_ c: Container) -> Bool { [.iso, .img, .m2ts, .mpegPs].contains(c) }

    /// What the pass should read for this file: the title stream (Blu-ray playlist, DVD title) or the
    /// whole file, the sections with their time base and all image tracks of the tech info.
    static func job(path: String, tech t: Tech, angle: Int = 1) async throws -> StreamSubtitle.Job {
        let file = try LocalFile(path: path)
        let pgs = t.subtitles.filter { $0.format == .pgs }.map {
            StreamSubtitle.TrackInfo(identifier: $0.track, codecID: "S_HDMV/PGS", language: $0.language)
        }
        let width = t.video?.width ?? 720, height = t.video?.height ?? 576
        func vobsub(_ palette: [UInt32]?) -> [StreamSubtitle.TrackInfo] {
            var header = "size: \(width)x\(height)\n"
            if let palette, palette.count == 16 {
                header += "palette: " + palette.map { c -> String in
                    let f = PGS.rgb(y: UInt8(c >> 16 & 0xFF), cr: UInt8(c >> 8 & 0xFF), cb: UInt8(c & 0xFF), a: 255, hd: false)
                    return [f.r, f.g, f.b].map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
                }.joined(separator: ", ") + "\n"
            }
            return t.subtitles.filter { $0.format == .vobsub }.map {
                StreamSubtitle.TrackInfo(identifier: $0.track, codecID: "S_VOBSUB", codecPrivate: Array(header.utf8), language: $0.language)
            }
        }
        switch t.container {
        case .iso, .img:
            let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(file))
            if let disc = try? await BlurayDisc.open(files) {
                let name = t.playlist?.name.lowercased()
                guard let p = name.flatMap({ n in disc.playlists.first { $0.name.lowercased() == n } }) ?? disc.mainPlaylist else {
                    throw TitleStream.Problem.unknown("Playlist \(t.playlist?.name ?? "")")
                }
                let stream = try await TitleStream.bluray(files, disc, playlist: p, angle: angle)
                var start: Int64 = 0
                let sections = stream.parts.map { part -> StreamSubtitle.Segment in
                    defer { start += Int64(part.outTime - part.inTime) * 200_000 / 9 }   // 45 kHz -> ns
                    let one = Int64(part.inTime) * 2, off = Int64(part.outTime) * 2
                    return .init(from: part.from, to: part.from + part.length, startNs: start, origin: one, one: one, off: off)
                }
                return .init(reader: stream.reader(file), kind: .ts(packet: 192, start: 0), sections: sections, tracks: pgs)
            }
            let dvd = try await DVDDisc.open(files)
            guard let title = t.playlist.flatMap({ p in dvd.title.first { $0.name == p.name } }) ?? dvd.mainTitle else {
                throw TitleStream.Problem.unknown(t.playlist?.name ?? "DVD title")
            }
            let stream = try await TitleStream.dvd(files, dvd, title: title, angle: angle)
            let chain = title.chains.first.flatMap { dvd.titleRecords[title.titleRecord]?.chains[$0] }
            // The same cells as in the title stream (from angle blocks those of the angle), start as for the chapters
            let cells = TitleStream.cells(chain?.cells ?? [], angle: angle).filter { $0.lastSector >= $0.firstSector }
            var start: Int64 = 0
            let sections = stream.parts.enumerated().map { i, part -> StreamSubtitle.Segment in
                defer { if i < cells.count { start += Int64(saturating: (cells[i].duration * 1e9).rounded()) } }
                return .init(from: part.from, to: part.from + part.length, startNs: start)
            }
            return .init(reader: stream.reader(file), kind: .ps, sections: sections, tracks: vobsub(chain?.colorTable))
        case .m2ts:
            let start = try await file.readInto(0..<min(file.size, 4096))
            guard let (packet, start) = TSDemux.packetPosition(start) else { throw TitleStream.Problem.unknown("transport stream") }
            return .init(reader: file, kind: .ts(packet: packet, start: start), sections: [.init(from: 0, to: file.size, startNs: 0)], tracks: pgs)
        default:
            return .init(reader: file, kind: .ps, sections: [.init(from: 0, to: file.size, startNs: 0)], tracks: vobsub(nil))
        }
    }

    /// Without a given duration a text stays this long, at most until the next one.
    static let standardDuration: Int64 = 4_000_000_000

    static func readInto(_ l: any RangeReader, track: Int) async throws -> MediaTrack {
        let header = try await Matroska.header(l)
        guard let s = header.tracks.first(where: { $0.number == UInt64(track) && $0.kind == .subtitles }) else { throw Problem.unknownTrack }
        let tick = Int64(clamping: header.timestampScale)
        let blocks = try await Matroska.trackBlocks(l, track: s.number)
        var r: [Entry] = []
        var sum = 0
        for (i, b) in blocks.enumerated() {
            let start = b.time &* tick
            let next = i + 1 < blocks.count ? blocks[i + 1].time &* tick : Int64.max
            let end = b.duration.map { start &+ $0 &* tick } ?? min(next, start &+ standardDuration)
            let data = try b.images.flatMap { try unpacked($0, s.compression) }
            // zlib bombs: at most 1 MB per block, the whole track at most `atMostTrack`
            sum += data.count
            guard sum <= atMostTrack else { throw Problem.tooLarge(sum) }
            r.append(Entry(start: start, end: max(start, end), data: data))
        }
        return MediaTrack(codecID: s.codecID, codecPrivate: s.codecPrivate, language: s.languageBCP47 ?? s.language, items: r)
    }

    /// While reading, reports the highest position reached as progress: via the cues the server reads the
    /// clusters of a track in file order, so the position is a usable measure.
    struct ProgressReader: RangeReader {
        let inner: any RangeReader
        let snapshot: StreamSubtitle.Status
        private let highest = NIOLockedValueBox<UInt64>(0)
        init(_ inner: any RangeReader, _ snapshot: StreamSubtitle.Status) {
            self.inner = inner
            self.snapshot = snapshot
            snapshot.set(0, inner.size)
        }
        var size: UInt64 { inner.size }
        func readInto(_ range: Range<UInt64>) async throws -> [UInt8] {
            let r = try await inner.readInto(range)
            let h = highest.withLockedValue { $0 = max($0, range.upperBound); return $0 }
            snapshot.set(h, inner.size)
            return r
        }
    }

    /// Block content without ContentEncoding: inflate zlib, put a stripped header back in front. Other
    /// methods (bzip2, lzo, encrypted) stay as they are; the images then come out empty.
    static func unpacked(_ b: [UInt8], _ k: MatroskaTrack.Compression?) throws -> [UInt8] {
        switch k {
        case .zlib: (try? Inflate.zlib(b, limit: 1 << 20)) ?? []
        case .header(let front): front + b
        case .other, nil: b
        }
    }

    /// Recently read tracks (per path, size, modification time and track). If several ask for the same
    /// track at once (timeline and first images), the server reads it only once. Image tracks from
    /// stream containers come from the store on disk (`stream`, StreamSubtitle+Store.swift).
    actor Store: Clipboard {
        /// At most this many tracks and bytes (a PGS track of a Blu-ray has 20 to 40 MB); the most recently
        /// read one always stays. Image tracks are also in the store on disk, so an evicted one is
        /// quickly back (server session 29: 96 MB before, the largest item in the soak test).
        static let atMostTracks = 8, atMostBytes = 48 << 20
        private var items: [(key: String, track: MediaTrack, bytes: Int)] = []
        private var running: [String: Task<MediaTrack, any Error>] = [:]
        private var last = RequestLimit.clock()
        /// Reads track `number` from the file at `path`; reports progress to the status if there is one.
        typealias Read = @Sendable (String, Int, StreamSubtitle.Status?) async throws -> MediaTrack
        private let readFile: Read
        nonisolated let stream: StreamSubtitle.Store

        /// `waitFor`: how long a request waits for an image track to be read before it gets
        /// `subtitle_being_read` (disc images, transport streams and, since server session 30, MKV).
        init(folder: String? = nil, waitFor: Duration = .seconds(2), readFile: @escaping Read = { path, number, snapshot in
            let file = try LocalFile(path: path)
            return try await Subtitle.readInto(snapshot.map { ProgressReader(file, $0) } ?? file, track: number)
        }) {
            self.readFile = readFile
            stream = StreamSubtitle.Store(folder: folder ?? (NSTemporaryDirectory() + "cinevia-subtitles-\(getpid())"), waitFor: waitFor)
        }

        /// `angle` (from 1): for disc images with angles, the stream of this angle (times and position of its displays).
        func track(_ path: String, size: UInt64, changed: Int64, number: Int, tech: Tech? = nil, angle: Int = 1) async throws -> MediaTrack {
            let fromStream = tech.map { Subtitle.fromStream($0.container) } ?? false
            // Image track from MKV according to the tech info: read in the background like a pass (server session 30, finding 8)
            let videoTrack = !fromStream && tech?.subtitles.first { $0.track == number }.map { $0.format == .pgs || $0.format == .vobsub } == true
            let title = "\(path)|\(size)|\(changed)|\(fromStream ? tech?.playlist?.name ?? "" : "")" + (fromStream && angle != 1 ? "|w\(angle)" : "")
            let s = title + "|\(number)"
            last = RequestLimit.clock()
            if let i = items.firstIndex(where: { $0.key == s }) {
                let e = items.remove(at: i)
                items.append(e)
                return e.track
            }
            if let t = running[s] { return try await t.value }
            let readFile = self.readFile, stream = self.stream
            let t = Task {
                guard fromStream, let tech else {
                    // Image tracks from MKV: read once via the cues, then from the store
                    if let a = stream.stored(s, identifier: number) { return a }
                    if videoTrack { return try await stream.track(s, identifier: number) { snapshot in try await readFile(path, number, snapshot) } }
                    let new = try await readFile(path, number, nil)
                    if Subtitle.isImage(new.codecID) { await stream.store(s, identifier: number, new) }
                    return new
                }
                return try await stream.track(title, identifier: number) { try await Subtitle.job(path: path, tech: tech, angle: angle) }
            }
            running[s] = t
            defer { running[s] = nil }
            let new = try await t.value
            if !items.contains(where: { $0.key == s }) {
                items.append((s, new, new.bytes))
                func bytes() -> Int { items.reduce(0) { $0 + $1.bytes } }
                while items.count > Self.atMostTracks || (items.count > 1 && bytes() > Self.atMostBytes) { items.removeFirst() }
            }
            last = RequestLimit.clock()
            return new
        }

        func savedStates(now: Double) -> [SavedState] {
            [SavedState(name: "subtitle_tracks", items: items.count, bytes: items.reduce(0) { $0 + $1.bytes },
                           limitItems: Self.atMostTracks, limitBytes: Self.atMostBytes,
                           idle: items.isEmpty ? nil : now - last)]
        }

        func empty(afterIdle seconds: Double, now: Double) -> Int {
            guard !items.isEmpty, now - last >= seconds else { return 0 }
            let r = items.reduce(0) { $0 + $1.bytes }
            items = []
            return r
        }
    }

    // MARK: WebVTT

    /// Whole track or only the texts that reach into `from..<to` (ns); `header` are lines after `WEBVTT`.
    static func webvtt(_ s: MediaTrack, from: Int64 = .min, to: Int64 = .max, header: [String] = []) -> String {
        var out = (["WEBVTT"] + header).joined(separator: "\n") + "\n\n"
        for e in s.items where e.end > from && e.start < to {
            // Escaping turns one character into up to five; beyond the limit the track is cut off
            guard out.utf8.count <= atMostResponse else { break }
            let raw = String(decoding: e.data, as: UTF8.self)
            let text: String = switch s.codecID {
            case "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA": vttText(assText(raw))
            case "S_TEXT/WEBVTT": raw
            default: vttText(srtText(raw))
            }
            // `vttText` escapes `>`, so a `-->` cannot appear in the text
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            guard !lines.isEmpty, e.end > e.start else { continue }
            out += "\(time(e.start)) --> \(time(e.end))\n" + lines.joined(separator: "\n") + "\n\n"
        }
        return out
    }

    /// hh:mm:ss.mmm
    static func time(_ ns: Int64) -> String {
        let ms = max(0, ns) / 1_000_000
        func z(_ v: Int64, _ n: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, n - s.count)) + s }
        return "\(z(ms / 3_600_000, 2)):\(z(ms / 60_000 % 60, 2)):\(z(ms / 1000 % 60, 2)).\(z(ms % 1000, 3))"
    }

    /// SRT text: normalize line endings, drop `<font ...>` (WebVTT knows only i, b, u).
    static func srtText(_ s: String) -> String {
        var t = s.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        while let a = t.firstRange(of: "<font"), let b = t[a.upperBound...].firstIndex(of: ">") { t.removeSubrange(a.lowerBound...b) }
        return t.replacing("</font>", with: "")
    }

    /// ASS event in Matroska: `ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`.
    /// Override tags in `{...}` are dropped, `\N` becomes a line break, `\h` a space.
    static func assText(_ s: String) -> String {
        var rest = Substring(s)
        for _ in 0..<8 {
            guard let k = rest.firstIndex(of: ",") else { break }
            rest = rest[rest.index(after: k)...]
        }
        var t = ""
        var inDay = false
        for c in rest {
            if c == "{" { inDay = true; continue }
            if c == "}" { inDay = false; continue }
            if !inDay { t.append(c) }
        }
        return t.replacing("\\N", with: "\n").replacing("\\n", with: "\n").replacing("\\h", with: " ")
    }

    /// For WebVTT: escape `&` and `<`, except in the allowed tags i, b, u.
    static func vttText(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        let allowed = ["<i>", "</i>", "<b>", "</b>", "<u>", "</u>"]
        while i < s.endIndex {
            // lowercase only the next four characters (before: the whole rest per character, quadratic)
            let rest = s[i...].prefix(4).lowercased()
            if let day = allowed.first(where: { rest.hasPrefix($0) }) {
                out += day
                i = s.index(i, offsetBy: day.count)
                continue
            }
            switch s[i] {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(s[i])
            }
            i = s.index(after: i)
        }
        return out
    }

    // MARK: PGS (.sup)

    /// `.sup`: every segment of a block, preceded by `PG`, PTS and DTS (90 kHz, DTS 0).
    static func sup(_ s: MediaTrack) throws -> [UInt8] {
        var out: [UInt8] = []
        for e in s.items {
            guard out.count <= atMostResponse else { throw Problem.tooLarge(out.count) }
            let pts = UInt32(truncatingIfNeeded: e.start / 100_000 * 9)   // ns -> 90 kHz
            var i = 0
            let d = e.data
            while i + 3 <= d.count {
                let length = Int(d[i + 1]) << 8 | Int(d[i + 2])
                let end = min(d.count, i + 3 + length)
                out += [0x50, 0x47] + be32(pts) + [0, 0, 0, 0] + d[i..<end]
                i = end
            }
        }
        return out
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    // MARK: VobSub (.sub and .idx)

    /// `.sub`: every SPU packet in 2048-byte packs (MPEG-2 PS, private stream 1, substream 0x20), the
    /// first with PTS. `.idx`: header from CodecPrivate (size, palette), then time and position per packet.
    static func vobsub(_ s: MediaTrack) throws -> (sub: [UInt8], idx: String) {
        var sub: [UInt8] = []
        var idx = String(decoding: s.codecPrivate ?? [], as: UTF8.self).replacing("\r\n", with: "\n")
        if !idx.isEmpty && !idx.hasSuffix("\n") { idx += "\n" }
        let id = s.language.flatMap { LanguageCode.twoLetters($0) ?? ($0.count == 2 ? $0 : nil) } ?? "en"
        idx += "\nid: \(id), index: 0\n"
        for e in s.items where !e.data.isEmpty {
            guard sub.count <= atMostResponse else { throw Problem.tooLarge(sub.count) }
            let pts = UInt64(max(0, e.start)) / 100_000 * 9
            idx += "timestamp: \(idxTime(e.start)), filepos: \(hex9(sub.count))\n"
            var rest = e.data[...]
            var first = true
            while !rest.isEmpty {
                var pack = packHeader(scr: pts)
                let headerLength = first ? 5 : 0
                let space = 2048 - pack.count - 6 - 3 - headerLength - 1
                let piece = rest.prefix(space)
                rest = rest.dropFirst(piece.count)
                let fillLevel = space - piece.count < 6 ? space - piece.count : 0   // small gap: stuffing bytes in the PES header
                let pesLength = 3 + headerLength + fillLevel + 1 + piece.count
                pack += [0, 0, 1, 0xBD, UInt8(pesLength >> 8), UInt8(pesLength & 0xFF), 0x81, first ? 0x80 : 0x00, UInt8(headerLength + fillLevel)]
                if first { pack += ptsField(pts) }
                pack += [UInt8](repeating: 0xFF, count: fillLevel) + [0x20] + piece
                let freeSpace = 2048 - pack.count
                if freeSpace >= 6 { pack += [0, 0, 1, 0xBE, UInt8((freeSpace - 6) >> 8), UInt8((freeSpace - 6) & 0xFF)] + [UInt8](repeating: 0xFF, count: freeSpace - 6) }
                sub += pack
                first = false
            }
        }
        return (sub, idx)
    }

    /// MPEG-2 pack header (14 bytes) with SCR, mux rate 10.08 Mbit/s.
    static func packHeader(scr: UInt64) -> [UInt8] {
        let s = scr & 0x1_FFFF_FFFF
        return [0, 0, 1, 0xBA,
                UInt8(0x44 | (s >> 27 & 0x38) | 0x04 | (s >> 28 & 0x03)),
                UInt8(s >> 20 & 0xFF),
                UInt8((s >> 12 & 0xF8) | 0x04 | (s >> 13 & 0x03)),
                UInt8(s >> 5 & 0xFF),
                UInt8((s << 3 & 0xF8) | 0x04),
                0x01,                    // SCR extension 0, marker
                0x01, 0x89, 0xC3,        // mux rate 25200 (x 50 bytes/s), two markers
                0xF8]                    // reserved, no stuffing bytes
    }

    static func ptsField(_ p: UInt64) -> [UInt8] {
        [UInt8(0x21 | (p >> 29 & 0x0E)), UInt8(p >> 22 & 0xFF), UInt8((p >> 14 & 0xFE) | 1), UInt8(p >> 7 & 0xFF), UInt8((p << 1 & 0xFE) | 1)]
    }

    static func idxTime(_ ns: Int64) -> String {
        let t = time(ns)   // hh:mm:ss.mmm
        return t.replacing(".", with: ":")
    }

    static func hex9(_ v: Int) -> String {
        let s = String(v, radix: 16)
        return String(repeating: "0", count: max(0, 9 - s.count)) + s
    }
}
