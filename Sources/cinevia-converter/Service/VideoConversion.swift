import CineviaProtocol
import Foundation

/// Job `convert_video` (docs/converter.md section 9): one DVD title as H.264 in MKV.
///
/// The server puts everything from the IFO into `parameter` (audio, subtitles, color table, chapters, sections of
/// the title stream). Per section (about 5 minutes, at VOBU boundaries):
/// 1. download the byte range from `GET /files/{id}/title-stream` into the work folder,
/// 2. extract the subtitle sectors (private stream 1, 0x20+n) ourselves (ffmpeg does not see subtitles
///    that start late while probing, and copies them without the color table),
/// 3. encode video with libx264 (High, CRF) and the audio (AC-3, DTS, MPEG copied; LPCM as FLAC) with ffmpeg
///    into `part-k.mkv`.
/// Seams (server session 16, finding on the Pi): each section is downloaded with `overlap` bytes before and
/// after it and cut at the timestamp, not at the byte: the boundary is the first video PTS from
/// byte `from` on (for a VOBU the I-frame), and both neighbors use the same value. Video ends with
/// the last frame before the boundary, audio (copied) with the last whole frame before it; the next
/// section starts exactly there (`-copyts`, `-ss`/`-to` on the output), concat takes the length from
/// the boundaries instead of from the file. Previously the audio ended with a partial frame after the last picture,
/// the file was 0.24 s longer, and every seam had a time gap and duplicate audio timestamps.
/// Finished sections stay in the work folder; if the converter stops (Ctrl-C, restart),
/// it continues the same job with the next section. At the end: sections joined
/// (concat, without re-encoding), subtitles as VobSub (`.idx`/`.sub` with the color table), chapters
/// and languages added.
enum VideoConversion {
    /// Bytes downloaded before and after a section as well (in the program stream, audio lies up to about
    /// one second away from the video; open GOPs need the frame before).
    static let overlap = 4 << 20
    struct Segment: Sendable, Equatable { var from: Int; var to: Int; var start: Double }
    struct MediaTrack: Sendable, Equatable { var stream: Int; var codec: String; var language: String?; var forced = false }

    struct Plan: Sendable {
        var sections: [Segment]
        var duration: Double
        /// Encode up to here (`only_seconds`, otherwise `duration`).
        var target: Double
        var audio: [MediaTrack]
        var subtitles: [MediaTrack]
        var colorTable: [String]
        var chapters: [Double]
        var aspectRatio: String
        var image: String
        var crf: Int
        var preset: String
        var width = 720, height = 576

        init(_ a: Job) throws {
            guard let p = a.parameter, let fromPoint = p["sections"]?.list, !fromPoint.isEmpty else {
                throw ServiceError.job("parameter.sections missing (server too old?)")
            }
            sections = fromPoint.compactMap { x in
                guard let v = x["from"]?.whole, let b = x["to"]?.whole else { return nil }
                return Segment(from: v, to: b, start: x["start"]?.number ?? 0)
            }
            let d = p["duration"]?.number ?? 0
            duration = d
            target = p["only_seconds"]?.number.map { min($0, d > 0 ? d : $0) } ?? d
            func tracks(_ l: [JSONValue]?) -> [MediaTrack] {
                (l ?? []).compactMap { x in
                    x["stream"]?.whole.map { MediaTrack(stream: $0, codec: x["codec"]?.text ?? "", language: x["language"]?.text, forced: x["forced"] == .bool(true) || x[LegacyV1.forcedKey] == .bool(true)) }
                }
            }
            audio = tracks(p["audio"]?.list)
            subtitles = tracks(p["subtitles"]?.list)
            colorTable = p["color_table"]?.list?.compactMap(\.text) ?? []
            chapters = p["chapters"]?.list?.compactMap(\.number) ?? []
            aspectRatio = p["aspect_ratio"]?.text ?? "4:3"
            image = p["image"]?.text ?? "progressive"
            crf = p["crf"]?.whole ?? 18
            #if os(macOS)
            preset = p["preset"]?.text ?? "medium"
            #else
            preset = p["preset"]?.text ?? "veryfast"   // Pi and other small machines
            #endif
            if p["norm"]?.text == "ntsc" { height = 480 }
            guard !sections.isEmpty, target > 0 else { throw ServiceError.job("parameter: no sections or duration") }
        }

        /// Sections encoded up to `target`; the last one with a length (for `-t`).
        var tooCompute: [(number: Int, section: Segment, length: Double?)] {
            sections.enumerated().filter { $0.element.start < target }.map { i, a in
                let next = i + 1 < sections.count ? sections[i + 1].start : duration
                return (i, a, next > target || i + 1 >= sections.count && target < duration ? target - a.start : nil)
            }
        }
    }

    // MARK: Subtitles from the program stream

    /// Sectors of a subtitle stream and the points in time at which a subtitle starts.
    struct SubtitlePart: Codable, Equatable {
        /// Byte in this section's `.sub` -> PTS (90 kHz).
        var items: [[Int64]] = []
    }

    struct Parsing: Codable, Equatable {
        /// Smallest PTS of the section (video, audio, subtitles): zero point, as ffmpeg sets it.
        var zeroPoint: Int64?
        var streams: [Int: SubtitlePart] = [:]
        /// First video PTS from the start of the section on: the section starts here (90 kHz).
        var limit: Int64?
        /// First video PTS from the end of the section on (in the overlap): the next one starts here.
        var next: Int64?
        /// Length in seconds with which concat appends the section.
        var length: Double?
        /// `telecine` if the section was encoded with `fieldmatch,decimate` (for the self-check
        /// after a resumption that no longer encodes any section).
        var image: String?
    }

    /// Reads the 2048-byte packs of a DVD program stream file; packs with subtitles (0x20+n) go
    /// unchanged to `<folder>/sub-<stream>.sub`.
    static func parse(_ path: String, folder: String, range: Range<Int>? = nil) throws -> Parsing {
        guard let h = FileHandle(forReadingAtPath: path) else { throw ServiceError.program("\(path) not readable") }
        defer { try? h.close() }
        var z = Parsing()
        var outputs: [Int: FileHandle] = [:]
        var situation: [Int: Int64] = [:]
        defer { for a in outputs.values { try? a.close() } }
        var spot = 0   // byte offset of the pack in the file
        while true {
            let block = try h.read(upToCount: 1 << 20) ?? Data()
            if block.isEmpty { break }
            let b = [UInt8](block)
            var i = 0
            while i + 2048 <= b.count {
                let pack = Array(b[i..<(i + 2048)])
                defer { i += 2048; spot += 2048 }
                if let r = range {
                    if z.limit == nil, spot >= r.lowerBound, let v = videoPTS(pack) { z.limit = v }
                    if z.next == nil, spot >= r.upperBound, let v = videoPTS(pack) { z.next = v }
                    guard r.contains(spot) else { continue }
                }
                if let (pts, sub) = packRead(pack) {
                    if let pts { z.zeroPoint = min(z.zeroPoint ?? pts, pts) }
                    if let sub {
                        if outputs[sub] == nil {
                            let p = folder + "/sub-\(sub).sub"
                            FileManager.default.createFile(atPath: p, contents: nil)
                            outputs[sub] = FileHandle(forWritingAtPath: p)
                            situation[sub] = 0
                        }
                        if let pts { z.streams[sub, default: SubtitlePart()].items.append([situation[sub]!, pts]) }
                        try outputs[sub]!.write(contentsOf: Data(pack))
                        situation[sub]! += 2048
                    }
                }
            }
        }
        return z
    }

    // MARK: Timeline across cells

    /// A jump in the timeline: from pack `pack` (index in the downloaded range) on, `offset` applies (90 kHz).
    struct Jump: Equatable { var pack: Int; var offset: Int64 }

    /// Cells with their own time zero point (server session 17): if the PTS jumps between two packs
    /// (video or audio more than 2.5 s behind or 3 s ahead of the highest video PTS so far), the timeline
    /// keeps counting: all PTS, DTS and SCR from the jump on are shifted so that the first frame
    /// of the new cell (smallest video PTS of its first 30 frames) lies one frame duration after the last one of the
    /// old cell. After that, cutting at the timestamp also works across such cells. Returns the jumps.
    @discardableResult
    static func timelineSmooth(_ path: String) throws -> [Jump] {
        guard let h = FileHandle(forUpdatingAtPath: path) else { throw ServiceError.program("\(path) not readable") }
        defer { try? h.close() }
        let data = [UInt8](try h.readToEnd() ?? Data())
        let n = data.count / 2048
        // per pack: video PTS and audio PTS (raw)
        var video = [Int64?](repeating: nil, count: n), audio = [Int64?](repeating: nil, count: n)
        for k in 0..<n {
            for (id, pts, _) in pesTimes(data, k * 2048) {
                if id == 0xE0 { if video[k] == nil { video[k] = pts } }
                else if id != 0xBF, audio[k] == nil { audio[k] = pts }
            }
        }
        // frame duration: smallest distance between video PTS values (PAL 3600, NTSC 3003)
        let sorted = Array(Set(video.compactMap { $0 }.prefix(200))).sorted()
        let distances = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }
        let image = distances.min().map { max(1500, min($0, 3754)) } ?? 3600
        var jumps: [Jump] = []
        var offset: Int64 = 0
        var highest: Int64?
        var k = 0
        while k < n {
            let raw = video[k] ?? audio[k]
            if let r = raw, let m = highest {
                let q = r + offset
                if q < m - 225_000 || q > m + 270_000 {
                    // first frames of the new cell (raw), close to the first one after the jump
                    let newOnes = video[k...].lazy.compactMap { $0 }.prefix(30)
                    if let first = newOnes.first {
                        let start = newOnes.filter { abs($0 - first) < 180_000 }.min() ?? first
                        offset = m + image - start
                        jumps.append(Jump(pack: k, offset: offset))
                    }
                }
            }
            if let v = video[k] { highest = max(highest ?? (v + offset), v + offset) }
            k += 1
        }
        guard !jumps.isEmpty else { return [] }
        // write: from each jump on, its offset up to the next one
        var new = data
        for (i, sp) in jumps.enumerated() {
            let to = i + 1 < jumps.count ? jumps[i + 1].pack : n
            for k in sp.pack..<to { move(&new, k * 2048, sp.offset) }
        }
        try h.seek(toOffset: 0)
        try h.write(contentsOf: Data(new))
        return jumps
    }

    /// PES in the pack at `o` with PTS: (stream ID, PTS, position of the PTS field).
    static func pesTimes(_ p: [UInt8], _ o: Int) -> [(UInt8, Int64, Int)] {
        guard o + 14 <= p.count, p[o] == 0, p[o + 1] == 0, p[o + 2] == 1, p[o + 3] == 0xBA, (p[o + 4] & 0xC0) == 0x40 else { return [] }
        let end = min(p.count, o + 2048)
        var i = o + 14 + Int(p[o + 13] & 7)
        var r: [(UInt8, Int64, Int)] = []
        while i + 6 <= end, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let length = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let pesEnd = min(end, i + 6 + length)
            if id == 0xE0 || id == 0xBD || (0xC0...0xDF).contains(id), i + 14 <= pesEnd, p[i + 7] & 0x80 != 0 {
                r.append((id, time(p, i + 9), i + 9))
            }
            if id == 0xBA || length == 0 { break }
            i = pesEnd
        }
        return r
    }

    static func time(_ p: [UInt8], _ q: Int) -> Int64 {
        (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14) | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
    }

    /// Write a 33-bit time at `q`; the prefix (upper four bits) is kept.
    static func setTime(_ p: inout [UInt8], _ q: Int, _ value: Int64) {
        let v = value & ((1 << 33) - 1)
        p[q] = (p[q] & 0xF0) | UInt8((v >> 29) & 0x0E) | 1
        p[q + 1] = UInt8((v >> 22) & 0xFF)
        p[q + 2] = UInt8((v >> 14) & 0xFE) | 1
        p[q + 3] = UInt8((v >> 7) & 0xFF)
        p[q + 4] = UInt8((v << 1) & 0xFE) | 1
    }

    /// Shift PTS, DTS and SCR of the pack at `o` by `offset` (MPEG-2 packs).
    static func move(_ p: inout [UInt8], _ o: Int, _ offset: Int64) {
        guard o + 14 <= p.count, p[o] == 0, p[o + 1] == 0, p[o + 2] == 1, p[o + 3] == 0xBA, (p[o + 4] & 0xC0) == 0x40 else { return }
        // SCR base: 3 + 15 + 15 bits in bytes 4 through 8, with markers in between
        let b = (4...8).map { Int64(p[o + $0]) }
        var scr = ((b[0] & 0x38) << 27) | ((b[0] & 0x03) << 28) | (b[1] << 20) | ((b[2] & 0xF8) << 12) | ((b[2] & 0x03) << 13) | (b[3] << 5) | (b[4] >> 3)
        scr = (scr + offset) & ((1 << 33) - 1)
        p[o + 4] = (p[o + 4] & 0xC4) | UInt8((scr >> 27) & 0x38) | UInt8((scr >> 28) & 0x03)
        p[o + 5] = UInt8((scr >> 20) & 0xFF)
        p[o + 6] = (p[o + 6] & 0x04) | UInt8((scr >> 12) & 0xF8) | UInt8((scr >> 13) & 0x03)
        p[o + 7] = UInt8((scr >> 5) & 0xFF)
        p[o + 8] = (p[o + 8] & 0x07) | UInt8((scr << 3) & 0xF8)
        for (_, pts, q) in pesTimes(p, o) {
            setTime(&p, q, pts + offset)
            // DTS follows if both flags are set (PTS_DTS_flags = 11)
            if p[q - 2] & 0xC0 == 0xC0, q + 10 <= p.count { setTime(&p, q + 5, time(p, q + 5) + offset) }
        }
    }

    /// PTS of the first video PES (0xE0) in the pack, if it carries one.
    static func videoPTS(_ p: [UInt8]) -> Int64? {
        guard p.count >= 14, p[0] == 0, p[1] == 0, p[2] == 1, p[3] == 0xBA else { return nil }
        var i = (p[4] & 0xC0) == 0x40 ? 14 + Int(p[13] & 7) : 12
        while i + 6 <= p.count, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let length = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let end = min(p.count, i + 6 + length)
            if id == 0xE0, i + 14 <= end, p[i + 7] & 0x80 != 0 {
                let q = i + 9
                return (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14)
                    | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
            }
            if id == 0xBA || length == 0 { break }
            i = end
        }
        return nil
    }

    /// PTS of the first PES in the pack (video 0xE0, private stream 1, MPEG audio 0xC0-0xDF) and the
    /// subtitle number (0x20+n) if the pack carries a subtitle.
    static func packRead(_ p: [UInt8]) -> (pts: Int64?, subtitles: Int?)? {
        guard p.count >= 14, p[0] == 0, p[1] == 0, p[2] == 1, p[3] == 0xBA else { return nil }
        var i = (p[4] & 0xC0) == 0x40 ? 14 + Int(p[13] & 7) : 12   // MPEG-2 or MPEG-1
        var pts: Int64?, sub: Int?
        while i + 6 <= p.count, p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
            let id = p[i + 3]
            let length = Int(p[i + 4]) << 8 | Int(p[i + 5])
            let end = min(p.count, i + 6 + length)
            if id == 0xE0 || id == 0xBD || (0xC0...0xDF).contains(id), i + 9 <= end {
                let header = Int(p[i + 8])
                if p[i + 7] & 0x80 != 0, i + 14 <= end {
                    let q = i + 9
                    let value = (Int64(p[q] & 0x0E) << 29) | (Int64(p[q + 1]) << 22) | (Int64(p[q + 2] & 0xFE) << 14)
                        | (Int64(p[q + 3]) << 7) | (Int64(p[q + 4]) >> 1)
                    if pts == nil { pts = value }
                }
                let use = i + 9 + header
                if id == 0xBD, use < end, (0x20...0x3F).contains(p[use]) { sub = Int(p[use]) }
            }
            if id == 0xBA || length == 0 { break }
            i = end
        }
        return (pts, sub)
    }

    // MARK: ffmpeg

    /// Arguments for one section: video to H.264, audio copied (LPCM as FLAC), no subtitles.
    /// `cut`: boundaries in seconds of the source (PTS / 90000); with `-copyts` the timestamps stay those of the
    /// source, `-ss`/`-to` on the output cut video frame-exactly and audio at whole frames. Without: `length` (`-t`).
    static func sectionArguments(_ plan: Plan, input: String, output: String, length: Double?, image: VideoFilter,
                                   cut: (from: Double, to: Double?)? = nil, audioTimes: Bool = true) -> [String] {
        var a = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-progress", "pipe:1", "-nostats"]
        if cut != nil { a += ["-copyts"] }
        a += ["-probesize", "50M", "-analyzeduration", "60M", "-fflags", "+genpts", "-i", input, "-map", "0:v:0"]
        for t in plan.audio { a += ["-map", "0:i:0x" + String(t.stream, radix: 16)] }
        a += ["-c:v", "libx264", "-profile:v", "high", "-preset", plan.preset, "-crf", String(plan.crf), "-pix_fmt", "yuv420p",
              "-aspect", plan.aspectRatio]
        // setfield=prog: the result is progressive, even if the DVD flags fields
        if plan.image == "soft_pulldown" { a += ["-vf", "fps=24000/1001,setfield=prog"] }
        else { a += ["-vf", image.filter] }
        for (k, t) in plan.audio.enumerated() {
            a += ["-c:a:\(k)", t.codec == "pcm" ? "flac" : "copy"]
            // ffmpeg reads DVD audio with one packet per ~21 frames on the PTS of its successor (jump of
            // 64 ms, then 0); that produces duplicate timestamps. Move such packets one frame duration earlier.
            if audioTimes, t.codec != "pcm" { a += ["-bsf:a:\(k)", "setts=ts=if(eq(PTS\\,NEXT_PTS)\\,PTS-DURATION\\,PTS)"] }
        }
        if let cut {
            a += ["-ss", String(format: "%.6f", cut.from), "-copypriorss", "0"]
            if let to = cut.to { a += ["-to", String(format: "%.6f", to)] }
        } else if let length { a += ["-t", String(format: "%.3f", length)] }
        a += ["-dn", "-sn", "-f", "matroska", output]
        return a
    }

    /// What happens to frames that are flagged as interlaced.
    enum VideoFilter: Equatable, Sendable {
        /// progressive despite the flag (many PAL movies)
        case none
        /// real interlacing: `bwdif` on flagged frames
        case deinterlace
        /// hard telecine (NTSC film with baked-in 3:2 fields): reassemble fields into film frames,
        /// remaining combing with `bwdif`, drop every fifth (duplicate) frame, 23.976 frames/s
        case telecine

        var filter: String {
            switch self {
            case .none: "setfield=prog"
            case .deinterlace: "bwdif=mode=send_frame:deint=interlaced,setfield=prog"
            case .telecine: "fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate,setfield=prog"
            }
        }
    }

    /// From this fraction of frames with a repeated field on, a sample counts as hard telecine (3:2
    /// gives 2 of 5 = 40 %; real interlacing and progressive frames almost 0, still images excepted).
    static let telecineFraction = 0.2

    /// Video filter from the output of ffmpeg `idet` (last lines "Repeated Fields" and "Multi frame
    /// detection"); plus a text for progress and log.
    static func videoFilter(idet text: String) -> (VideoFilter, String) {
        let lines = text.split(separator: "\n")
        func values(_ header: String) -> [String: Int]? {
            guard let z = lines.last(where: { $0.contains(header) }), let r = z.range(of: header) else { return nil }
            var w: [String: Int] = [:]
            let parts = z[r.upperBound...].split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            // "TFF", "  12 BFF", "  0 Progressive", ... : number at the start of the following part
            for (name, following) in zip(parts, parts.dropFirst()) {
                let n = name.split(separator: " ").last.map(String.init) ?? name
                w[n] = Int(following.prefix { $0.isNumber })
            }
            return w
        }
        guard let multi = values("Multi frame detection:") else { return (.deinterlace, "idet without result") }
        let half = (multi["TFF"] ?? 0) + (multi["BFF"] ?? 0), full = multi["Progressive"] ?? 0
        if let w = values("Repeated Fields:") {
            let retried = (w["Top"] ?? 0) + (w["Bottom"] ?? 0), all = retried + (w["Neither"] ?? 0)
            if all > 0, Double(retried) / Double(all) >= telecineFraction {
                return (.telecine, "idet: \(retried) of \(all) frames with a repeated field")
            }
        }
        return (half > full ? .deinterlace : .none, "idet: \(half) interlaced, \(full) progressive frames")
    }

    /// Interlaced, hard telecine or progressive? ffmpeg `idet` over 1500 frames of a sample (many
    /// PAL DVDs of movies carry the interlace flag but are progressive; NTSC movies with
    /// baked-in fields repeat a field in 2 of 5 frames).
    static func videoFilter(_ ffmpeg: String, probe: String) async throws -> (VideoFilter, String) {
        let e = try await Subprocess(ffmpeg, ["-nostdin", "-hide_banner", "-nostats", "-i", probe, "-map", "0:v:0", "-frames:v", "1500",
                                                "-vf", "idet", "-f", "null", "-"]).run()
        return videoFilter(idet: e.errorText)
    }

    /// From this relative deviation of the IFO duration from the stream on, the stream applies (work order 13,
    /// docs/offen.md 63 (3)): still images with cell time or a wrong PGC playback time should not hold up the job;
    /// gaps at seams (so far at most 0.1 %) the self-check keeps measuring against the IFO.
    static let ifoDeviation = 0.01

    /// Duration the self-check checks against, and a hint for the log if it is not the IFO.
    /// `ifo`: `plan.target` (IFO duration or `only_seconds`), `stream`: sum of the sections.
    static func expectedDuration(ifo: Double, stream: Double) -> (Double, String?) {
        guard stream > 0 else { return (ifo, nil) }
        guard ifo > 0 else { return (stream, "IFO duration unknown; self-check against the stream (\(SelfCheck.seconds(stream)))") }
        let deviation = abs(stream - ifo) / ifo
        guard deviation > ifoDeviation else { return (ifo, nil) }
        let percent = String(format: "%.1f", deviation * 100)
        return (stream, "IFO duration \(SelfCheck.seconds(ifo)) deviates by \(percent) % from the stream (\(SelfCheck.seconds(stream))); "
                + "self-check against the stream")
    }

    /// Duration of a file according to ffmpeg ("Duration: 00:05:00.04").
    static func duration(_ ffmpeg: String, _ path: String) async throws -> Double {
        let e = try await Subprocess(ffmpeg, ["-nostdin", "-hide_banner", "-i", path]).run()
        guard let r = e.errorText.range(of: "Duration: ") else { throw ServiceError.program("duration of \(path) unknown") }
        let t = e.errorText[r.upperBound...].prefix { $0 != "," }.split(separator: ":")
        guard t.count == 3, let h = Double(t[0]), let m = Double(t[1]), let s = Double(t[2]) else { throw ServiceError.program("duration of \(path) unreadable") }
        return h * 3600 + m * 60 + s
    }

    static func timestamp(_ s: Double) -> String {
        let ms = Int((s * 1000).rounded())
        return String(format: "%02d:%02d:%02d:%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// VobSub index for a stream (size, color table, language, points in time with position in the `.sub`).
    /// `index` is the number of the substream (0x20 + n): ffmpeg's vobsub reader takes only packs
    /// of this substream from the `.sub`.
    static func idx(_ plan: Plan, stream: Int, language: String?, items: [(Int64, Double)]) -> String {
        var z = ["# VobSub index file, v7 (do not modify this line!)", "size: \(plan.width)x\(plan.height)"]
        if plan.colorTable.count == 16 { z.append("palette: " + plan.colorTable.joined(separator: ", ")) }
        z.append("id: \(language.flatMap(LanguageCode.twoLetters) ?? "xx"), index: \(stream & 0x1F)")
        for (situation, time) in items {
            z.append("timestamp: \(timestamp(time)), filepos: \(String(format: "%09llx", situation))")
        }
        return z.joined(separator: "\n") + "\n"
    }

    static func chapterFile(_ chapters: [Double], to: Double) -> String {
        var z = [";FFMETADATA1"]
        let k = chapters.filter { $0 < to }
        for (i, s) in k.enumerated() {
            let end = i + 1 < k.count ? k[i + 1] : to
            z += ["[CHAPTER]", "TIMEBASE=1/1000", "START=\(Int((s * 1000).rounded()))", "END=\(Int((end * 1000).rounded()))", "title=Chapter \(i + 1)"]
        }
        return z.joined(separator: "\n") + "\n"
    }

    // MARK: Flow

    struct Feedback: Sendable {
        var progress: @Sendable (Double, String) -> Void
        var remainingTime: @Sendable (Int?) -> Void
        var hint: @Sendable (String) -> Void = { _ in }
        /// Progress and log (one-time events).
        func both(_ f: Double, _ text: String) { progress(f, text); hint(text) }
    }

    /// State of a job's sections, even when several encode at the same time (`--parallel`): movie seconds
    /// per running section, the measured times of the finished ones, and from these progress and remaining time.
    final class SectionStatus: @unchecked Sendable {
        private let lock = NSLock()
        let target: Double, count: Int, parallel: Int, beginning: Date
        /// Movie seconds from earlier runs (resumption) and from finished sections of this run.
        private var doneMovie: Double
        /// Measured in this run: total compute time (download to done) and total movie time of the finished sections.
        private var measuredTime = 0.0, measuredMovie = 0.0
        private var running: [Int: (movie: Double, computed: Double)] = [:]
        private var openMovie: Double

        init(target: Double, count: Int, parallel: Int, alreadyDone: Double, open: Double, beginning: Date = Date()) {
            self.target = target; self.count = count; self.parallel = max(1, parallel); self.beginning = beginning
            doneMovie = alreadyDone; openMovie = open
        }

        func begin(_ number: Int, movie: Double) { lock.lock(); running[number] = (movie, 0); lock.unlock() }
        func computes(_ number: Int, _ s: Double) {
            lock.lock(); if let l = running[number] { running[number] = (l.movie, min(l.movie, s)) }; lock.unlock()
        }
        func done(_ number: Int, seconds: Double) {
            lock.lock(); defer { lock.unlock() }
            guard let l = running.removeValue(forKey: number) else { return }
            doneMovie += l.movie; openMovie -= l.movie
            measuredTime += seconds; measuredMovie += l.movie
        }

        /// Fraction 0...1 and the running sections (1-based, ascending).
        var snapshot: (fraction: Double, running: [Int], movie: Double) {
            lock.lock(); defer { lock.unlock() }
            let movie = doneMovie + running.values.reduce(0) { $0 + $1.computed }
            return (target > 0 ? min(1, movie / target) : 0, running.keys.sorted().map { $0 + 1 }, movie)
        }

        /// Joining and self-check read the result twice; measured (Gattaca, Mac) at about 5 % of the
        /// compute time, less on the Pi. As a fraction of the estimated compute time of the whole job.
        static let completionFraction = 0.04

        /// Remaining time in seconds: from the measured section times of this job (compute time per
        /// movie second of a section, divided by the sections that can encode at the same time),
        /// plus joining and self-check. As long as none is finished: sequentially from the throughput
        /// since the start, in parallel nil (the first sections share the cores at first, measurement in session 22:
        /// 291 s estimated with 140 s remaining). nil if there is nothing to measure yet.
        func remainingTime(now: Date = Date()) -> Int? {
            lock.lock(); defer { lock.unlock() }
            let runningRest = running.values.reduce(0) { $0 + ($1.movie - $1.computed) }
            let rest = openMovie - running.values.reduce(0) { $0 + $1.computed }
            guard rest > 0 else { return 0 }
            if measuredMovie > 0 {
                let perMovie = measuredTime / measuredMovie
                // sections still to start: as many as there is movie left, at most `parallel` at a time
                let width = Double(min(parallel, max(1, running.count + Int(((rest - runningRest) / max(1, meanLength)).rounded(.up)))))
                let completion = Self.completionFraction * target * perMovie / Double(parallel)
                return Int((rest * perMovie / width + completion).rounded())
            }
            guard parallel == 1 else { return nil }
            let run = now.timeIntervalSince(beginning), movie = running.values.reduce(0) { $0 + $1.computed }
            guard movie > 5, run > 5 else { return nil }
            return Int((rest * run / movie).rounded())
        }

        private var meanLength: Double { count > 0 ? target / Double(count) : target }
    }

    /// One section: download (unless already downloaded for `idet`), smooth the timeline, extract subtitles,
    /// encode, store `part-k.mkv` and `part-k.json`. Runs alongside other sections with `--parallel`.
    static func sectionCompute(_ number: Int, _ fromPoint: Segment, _ length: Double?, plan: Plan, ffmpeg: String, server: ServerConnection,
                                 stream: String, folder: String, image videoFilter: VideoFilter, imageText text: String, loaded: Bool,
                                 movie: Double, snapshot: SectionStatus, report: Feedback) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let done = folder + "/part-\(number).json", mkv = folder + "/part-\(number).mkv", vob = folder + "/part-\(number).vob"
        let beginning = Date()
        let end = length.map { fromPoint.start + $0 } ?? (number + 1 < plan.sections.count ? plan.sections[number + 1].start : plan.duration)
        let count = snapshot.count
        snapshot.begin(number, movie: movie)
        let loadFrom = max(0, fromPoint.from - overlap), loadTo = min(plan.sections.last!.to, fromPoint.to + overlap)
        if !loaded || !fm.fileExists(atPath: vob) {
            report.progress(snapshot.snapshot.fraction, "Section \(number + 1) of \(count): downloading")
            try await server.rangeLoad(stream, from: loadFrom, to: loadTo, after: vob)
        }
        let partFolder = folder + "/part-\(number)"
        try? fm.removeItem(atPath: partFolder)
        try fm.createDirectory(atPath: partFolder, withIntermediateDirectories: true)
        // cells with their own time zero point: keep the timeline counting in the downloaded range
        let jumps = try timelineSmooth(vob)
        if !jumps.isEmpty {
            report.both(snapshot.snapshot.fraction, "Section \(number + 1): \(jumps.count) time jump\(jumps.count == 1 ? "" : "s") carried over")
        }
        var z = try parse(vob, folder: partFolder, range: (fromPoint.from - loadFrom)..<(fromPoint.to - loadFrom))
        // cut at the timestamp; if the PTS jumps within the section (cells with their own zero point), at the byte as before
        let expected = (number + 1 < plan.sections.count ? plan.sections[number + 1].start : plan.duration) - fromPoint.start
        var cut: (from: Double, to: Double?)?
        if let g = z.limit {
            var to: Double? = z.next.map { Double($0) / 90000 }
            if let n = z.next, n <= g || abs(Double(n - g) / 90000 - expected) > 5 {
                report.both(snapshot.snapshot.fraction, "Section \(number + 1): time jump in the program stream, cut at byte")
                to = nil
                z.limit = nil
            } else {
                if let length { to = Double(g) / 90000 + length }
                cut = (Double(g) / 90000, to)
            }
        }
        let durationPart = max(1, end - fromPoint.start)
        let line: @Sendable (Int, String) -> Void = { identifier, line in
            guard identifier == 1, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
            snapshot.computes(number, min(durationPart, max(0, us / 1e6)))
            let st = snapshot.snapshot
            let who = st.running.count > 1 ? "Sections \(st.running.map(String.init).joined(separator: ", "))" : "Section \(number + 1)"
            report.progress(st.fraction, "\(who) of \(count), \(Tools.time(st.movie)) of \(Tools.time(plan.target)), \(text)")
            if let r = snapshot.remainingTime() { report.remainingTime(r) }
        }
        var e = try await Subprocess(ffmpeg, sectionArguments(plan, input: vob, output: mkv + ".part", length: length,
                                                                   image: videoFilter, cut: cut)).run(line: line)
        try Task.checkCancellation()
        if e.status != 0, e.errorText.contains("setts") || e.errorText.contains("NEXT_PTS") {
            // older ffmpeg without setts/NEXT_PTS: no correction of the audio timestamps
            report.both(snapshot.snapshot.fraction, "Section \(number + 1): ffmpeg without setts, audio timestamps as read")
            e = try await Subprocess(ffmpeg, sectionArguments(plan, input: vob, output: mkv + ".part", length: length,
                                                                  image: videoFilter, cut: cut, audioTimes: false)).run(line: line)
            try Task.checkCancellation()
        }
        guard e.status == 0 else { throw ServiceError.program("ffmpeg \(e.status) in section \(number + 1): \(e.errorText.suffix(400))") }
        try fm.moveItem(atPath: mkv + ".part", toPath: mkv)
        try? fm.removeItem(atPath: vob)
        // length for concat: from boundary to boundary; the last one (and without a cut) from the file
        if let s = cut, let b = s.to { z.length = b - s.from } else { z.length = try await duration(ffmpeg, mkv) }
        if videoFilter == .telecine { z.image = "telecine" }
        try WireProtocol.encoder.encode(z).write(to: URL(fileURLWithPath: done))
        snapshot.done(number, seconds: Date().timeIntervalSince(beginning))
        if let r = snapshot.remainingTime() { report.remainingTime(r) }
    }

    static func run(_ a: Work, ffmpeg: String, server: ServerConnection, folder: String, report: Feedback,
                           parallel: Int = 1) async throws {
        let plan = try Plan(a.job)
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let stream = "/files/\(a.job.fileId ?? "")/title-stream"
        let parts = plan.tooCompute

        // resumption: finished sections (with a boundary; without one they come from a converter from before cutting
        // at the timestamp) stay, the rest is encoded
        func end(_ number: Int, _ fromPoint: Segment, _ length: Double?) -> Double {
            length.map { fromPoint.start + $0 } ?? (number + 1 < plan.sections.count ? plan.sections[number + 1].start : plan.duration)
        }
        let open = parts.filter { t in
            let mkv = folder + "/part-\(t.number).mkv"
            guard fm.fileExists(atPath: mkv), let d = fm.contents(atPath: folder + "/part-\(t.number).json") else { return true }
            return (try? WireProtocol.decoder.decode(Parsing.self, from: d))?.length == nil
        }
        let moviePer = { (t: (number: Int, section: Segment, length: Double?)) in max(0, end(t.number, t.section, t.length) - t.section.start) }
        let total = parts.reduce(0) { $0 + moviePer($1) }, openMovie = open.reduce(0) { $0 + moviePer($1) }
        let width = max(1, min(parallel, open.count))
        let snapshot = SectionStatus(target: plan.target, count: parts.count, parallel: width, alreadyDone: max(0, total - openMovie), open: openMovie)
        if width > 1 { report.hint("\(open.count) sections, \(width) in parallel") }

        // decide on interlacing once from the first sample (before distributing; all sections are encoded the same way)
        var videoFilter = VideoFilter.none
        var imageMessage = plan.image
        if let earliest = open.first {
            let vob = folder + "/part-\(earliest.number).vob"
            report.progress(snapshot.snapshot.fraction, "Section \(earliest.number + 1) of \(parts.count): downloading")
            let loadFrom = max(0, earliest.section.from - overlap), loadTo = min(plan.sections.last!.to, earliest.section.to + overlap)
            try await server.rangeLoad(stream, from: loadFrom, to: loadTo, after: vob)
            if plan.image == "interlaced" {
                let (f, text) = try await Self.videoFilter(ffmpeg, probe: vob)
                videoFilter = f
                imageMessage = switch f {
                case .deinterlace: "interlaced (\(text)), bwdif"
                case .telecine: "hard telecine (\(text)), fieldmatch,decimate"
                case .none: "progressive despite the flag (\(text))"
                }
                if f == .telecine { report.both(snapshot.snapshot.fraction, "Video: \(imageMessage)") }
            }
        }
        let filter = videoFilter, text = imageMessage
        let alreadyLoaded = open.first?.number
        struct Part: Sendable { var number: Int; var section: Segment; var length: Double?; var movie: Double }
        let jobParts = open.map { Part(number: $0.number, section: $0.section, length: $0.length, movie: moviePer($0)) }

        // at most `width` sections at a time; the order of the files stays (part-k), concat afterwards
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = jobParts.makeIterator()
            func start() {
                guard let t = next.next() else { return }
                group.addTask {
                    try await sectionCompute(t.number, t.section, t.length, plan: plan, ffmpeg: ffmpeg, server: server, stream: stream,
                                               folder: folder, image: filter, imageText: text, loaded: t.number == alreadyLoaded,
                                               movie: t.movie, snapshot: snapshot, report: report)
                }
            }
            for _ in 0..<width { start() }
            while try await group.next() != nil { start() }
        }
        try Task.checkCancellation()

        // join
        report.progress(0.99, "Joining sections")
        var list = "ffconcat version 1.0\n"
        var offset: [Double] = []
        var sum = 0.0
        var parsings: [Parsing] = []
        for (number, _, _) in parts {
            let z = try WireProtocol.decoder.decode(Parsing.self, from: Data(contentsOf: URL(fileURLWithPath: folder + "/part-\(number).json")))
            parsings.append(z)
            var l = z.length ?? 0
            if z.length == nil { l = try await duration(ffmpeg, folder + "/part-\(number).mkv") }
            list += "file 'part-\(number).mkv'\nduration \(String(format: "%.6f", l))\n"
            offset.append(sum)
            sum += l
        }
        try list.write(toFile: folder + "/list.txt", atomically: true, encoding: .utf8)
        // reference for chapters, subtitles and self-check: the IFO, unless it deviates by more than 1 %
        // from the stream (sum of the sections, boundaries from the source timestamps)
        let (expected, ifoHint) = Self.expectedDuration(ifo: plan.target, stream: sum)
        if let ifoHint { report.hint(ifoHint) }
        try chapterFile(plan.chapters, to: min(sum, expected)).write(toFile: folder + "/chapters.txt", atomically: true, encoding: .utf8)
        // subtitles per stream: the sections' .sub files joined, points in time with the section's offset
        var underInputs: [(MediaTrack, String)] = []
        for u in plan.subtitles {
            let sub = folder + "/sub-\(u.stream).sub"
            fm.createFile(atPath: sub, contents: nil)
            guard let off = FileHandle(forWritingAtPath: sub) else { continue }
            var items: [(Int64, Double)] = []
            var situation: Int64 = 0
            for (i, (number, _, _)) in parts.enumerated() {
                let z = parsings[i]
                let partSub = folder + "/part-\(number)/sub-\(u.stream).sub"
                // zero point: the boundary (where the section starts), without a cut the smallest PTS
                guard let data = fm.contents(atPath: partSub), let null = z.limit ?? z.zeroPoint else { continue }
                for e in z.streams[u.stream]?.items ?? [] where e.count == 2 {
                    let t = offset[i] + Double(e[1] - null) / 90000
                    if t >= 0, t < min(sum, expected) { items.append((situation + e[0], t)) }
                }
                try off.write(contentsOf: data)
                situation += Int64(data.count)
            }
            try off.close()
            guard !items.isEmpty else { try? fm.removeItem(atPath: sub); continue }
            let idxPath = folder + "/sub-\(u.stream).idx"
            try idx(plan, stream: u.stream, language: u.language, items: items).write(toFile: idxPath, atomically: true, encoding: .utf8)
            underInputs.append((u, idxPath))
        }
        var args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", folder + "/list.txt"]
        for (_, p) in underInputs { args += ["-i", p] }
        args += ["-f", "ffmetadata", "-i", folder + "/chapters.txt", "-map", "0:v", "-map", "0:a"]
        for i in underInputs.indices { args += ["-map", "\(i + 1):s"] }
        args += ["-map_metadata", "-1", "-map_chapters", "\(underInputs.count + 1)", "-c", "copy"]
        // default only for the first audio track; subtitles without default, forced ones as forced
        args += ["-disposition:a", "0", "-disposition:a:0", "default", "-disposition:s", "0"]
        for (k, t) in plan.audio.enumerated() { args += ["-metadata:s:a:\(k)", "language=\(t.language ?? "und")"] }   // language-check: german-data (ISO 639 code "und" = undetermined, not German)
        for (k, (u, _)) in underInputs.enumerated() {
            args += ["-metadata:s:s:\(k)", "language=\(u.language ?? "und")"]   // language-check: german-data (ISO 639 code "und" = undetermined, not German)
            if u.forced { args += ["-disposition:s:\(k)", "forced"] }
        }
        args += ["-f", "matroska", a.output]
        let e = try await Subprocess(ffmpeg, args).run()
        try Task.checkCancellation()
        guard e.status == 0 else { throw ServiceError.program("ffmpeg while joining \(e.status): \(e.errorText.suffix(400))") }
        // self-check before `done`: duration, frame count, timestamps per stream, decoding across every seam
        report.progress(0.995, "Checking result")
        let checkStart = Date()
        // hard telecine: at the seam the film frame sits on fields of the source (2 or 3 per frame),
        // `decimate` puts it on the grid only within the section; an offset of up to one field is genuine
        let telecine = parsings.contains { $0.image == "telecine" }
        let p = try await SelfCheck.run(ffmpeg: ffmpeg, path: a.output, expected: expected, seams: Array(offset.dropFirst()), folder: folder,
                                                    imageSeam: telecine ? SelfCheck.fieldNTSC : nil)
        for h in p.hints { report.hint(h) }
        guard p.findings.isEmpty else { throw ServiceError.check(SelfCheck.message(p.findings)) }
        report.hint("Self-check: \(p.images) frames, \(SelfCheck.seconds(p.duration)), \(offset.count - 1) seam\(offset.count == 2 ? "" : "s") without findings (\(Tools.time(Date().timeIntervalSince(checkStart))))")
        report.remainingTime(0)
    }
}
