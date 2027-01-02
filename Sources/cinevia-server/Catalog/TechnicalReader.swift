import CineviaCore
import CineviaProtocol

/// `Tech` (schema of the description) from the header of a file: Matroska via the header reader,
/// Blu-ray disc images via UDF and MPLS (main movie or a specific playlist). Nothing is
/// decoded; whatever the header does not say stays empty (docs/offen.md 18).
enum TechnicalReader {
    struct Outcome: Sendable {
        var tech: Tech
        var kind: FileKind
        /// For disc images: playlist that `tech` comes from.
        var playlist: String?
        /// For disc images: what the disc says about itself (for matching).
        var disc: DiscHint? = nil
    }

    /// Volume label, title from `BDMV/META/DL/bdmt_*.xml` and all pieces (playlists or DVD titles)
    /// with duration, in disc order.
    struct DiscHint: Sendable, Equatable {
        struct Piece: Sendable, Equatable {
            var name: String
            var duration: Double
            /// Content, to recognize copies: DVD bytes, Blu-ray clips with in and out points.
            var content: String? = nil
        }
        var label: String
        /// Language (ISO 639-2 from the file name) -> title.
        var metaTitle: [String: String] = [:]
        var pieces: [Piece] = []
        var main: String?
    }

    /// `<di:name>` from a bdmt file, entities resolved.
    static func metaName(_ xml: String) -> String? {
        for (on, too) in [("<di:name>", "</di:name>"), ("<name>", "</name>")] {
            guard let a = xml.firstRange(of: on), let b = xml[a.upperBound...].firstRange(of: too) else { continue }
            let t = String(xml[a.upperBound..<b.lowerBound]).replacing("&amp;", with: "&").replacing("&lt;", with: "<")
                .replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&apos;", with: "'").withoutBorder(" ")
            if !t.isEmpty { return t }
        }
        return nil
    }

    static func metaTitle(_ files: DiscImageFiles, bdmv: String) async -> [String: String] {
        let folder = (bdmv.isEmpty ? "" : bdmv + "/") + "META/DL"
        var r: [String: String] = [:]
        for n in (try? await files.list(folder)) ?? [] where n.lowercased().hasPrefix("bdmt_") && n.lowercased().hasSuffix(".xml") {
            guard let b = try? await files.contents(of: folder + "/" + n), let name = metaName(String(decoding: b, as: UTF8.self)) else { continue }
            r[String(n.lowercased().dropFirst(5).dropLast(4))] = name
        }
        return r
    }

    static func fileKind(_ name: String) -> FileKind {
        switch MediaKind.suffix(name) {
        case "mkv", "mk3d", "webm": .mkv
        case "mka": .mka
        case "iso": .iso
        case "img", "udf": .img
        case "mp4", "m4v": .mp4
        case "mov": "mov"
        case "m2ts", "mts", "ts": .m2ts
        case let e: FileKind(rawValue: e)
        }
    }

    static func container(_ kind: FileKind) -> Container {
        switch kind {
        case .mkv: .mkv
        case .iso: .iso
        case .img: .img
        case .mp4: .mp4
        case .m2ts: .m2ts
        case .mka: .mka
        default: Container(rawValue: kind.rawValue)
        }
    }

    /// `playlist` only for disc images: this one instead of the main movie.
    /// `openFile`: reader for the file (with read throttle when scanning).
    static func readInto(path: String, size: UInt64, playlist: String? = nil, kind preset: FileKind? = nil,
                     openFile: @Sendable (String) throws -> any RangeReader = { try LocalFile(path: $0) }) async throws -> Outcome {
        var e = try await readRaw(path: path, size: size, playlist: playlist, kind: preset, openFile: openFile)
        e.tech = e.tech.languagesInBForm()
        return e
    }

    private static func readRaw(path: String, size: UInt64, playlist: String?, kind preset: FileKind?,
                                openFile: @Sendable (String) throws -> any RangeReader) async throws -> Outcome {
        let kind = preset ?? fileKind(path)
        switch kind {
        case .mkv, .mka:
            let k = try await Matroska.header(try openFile(path))
            var t = tech(k, size: size)
            if kind == .mka { t.container = .mka }
            return Outcome(tech: t, kind: kind)
        case .iso, .img:
            let fs = try await DiscImage.openFile(try openFile(path))
            let files = try await DiscImageFiles.openFile(fs)
            guard let disc = try? await BlurayDisc.open(files) else {
                // DVD via VIDEO_TS (IFO), HD DVD via HVDVD_TS, otherwise only the container
                var hint = DiscHint(label: fs.label)
                guard let dvd = try? await DVDDisc.open(files),
                      let t = playlist.flatMap({ n in dvd.title.first { $0.name == n } }) ?? dvd.mainTitle else {
                    var x = Tech(container: container(kind))
                    if let hd = try await HDDVDDisc.open(files) {
                        x.discFormat = .hddvd
                        x.encrypted = hd.encrypted ? true : nil
                    }
                    return Outcome(tech: x, kind: kind, disc: hint)
                }
                hint.pieces = dvd.title.map { .init(name: $0.name, duration: $0.duration, content: "\($0.titleRecord):\($0.bytes)") }
                hint.main = dvd.mainTitle?.name
                var x = tech(t, disc: dvd, container: container(kind))
                // interlacing and pulldown from the first VOB of the title set (offen.md 44)
                let vob = "VTS_" + (t.titleRecord < 10 ? "0\(t.titleRecord)" : "\(t.titleRecord)") + "_1.VOB"
                for p in ["VIDEO_TS/" + vob, vob] {
                    guard let q = try? files.source(p), let k = try? await MediaStream.header(q) else { continue }
                    sampling(&x.video, k.tracks.first { $0.kind == .video }?.video)
                    break
                }
                return Outcome(tech: x, kind: kind, playlist: t.name, disc: hint)
            }
            var hint = DiscHint(label: fs.label, metaTitle: await metaTitle(files, bdmv: disc.bdmv))
            hint.pieces = disc.playlists.filter { !$0.items.isEmpty }.sorted { $0.name < $1.name }
                .map { .init(name: $0.name, duration: Double($0.duration) / 1e9, content: $0.items.map { "\($0.clip)@\($0.inTime)-\($0.outTime)" }.joined(separator: ",")) }
            hint.main = disc.mainPlaylist?.name
            let p = playlist.flatMap { n in disc.playlists.first { $0.name == n } } ?? disc.mainPlaylist
            guard let p else { return Outcome(tech: Tech(container: container(kind)), kind: kind, disc: hint) }
            var t = tech(p, disc: disc, container: container(kind), size: size)
            // the CLPI states the channel count only for mono and stereo; the stream of the first clip tells it (offen.md 44).
            // display: from the stream (SPS VUI, MPEG-2 sequence header), otherwise aspect_ratio of the CLPI (server session 17)
            if let clip = p.items.first?.clip {
                if let k = try? await MediaStream.header(disc.streamSource(clip)) {
                    t.audio = channels(t.audio, off: k)
                    display(&t.video, k.tracks.first { $0.kind == .video }?.video)
                }
                if t.video?.displayWidth == nil, let ci = try? await disc.clipInfo(clip),
                   let a = ci.streams.first(where: { $0.kind == .video })?.aspectRatio, let h = t.video?.height, h > 0 {
                    let d: Double? = a == 2 ? 4.0 / 3 : a == 3 ? 16.0 / 9 : nil
                    if let d { t.video?.display(width: Int(saturating: (Double(h) * d).rounded()), height: h) }
                }
            }
            return Outcome(tech: t, kind: kind, playlist: p.name,
                            disc: hint)
        case .mp4, "mov":
            let k = try await MP4.header(try openFile(path))
            return Outcome(tech: tech(k, size: size, container: container(kind)), kind: kind)
        case .m2ts, "vob", "mpg", "mpeg", "m2p":
            guard let k = try await MediaStream.header(try openFile(path)) else {
                return Outcome(tech: Tech(container: container(kind)), kind: kind)
            }
            let c: Container = if case .programStream = k.format { .mpegPs } else { .m2ts }
            return Outcome(tech: tech(k, size: size, container: c), kind: kind)
        default:
            return Outcome(tech: Tech(container: container(kind)), kind: kind)
        }
    }

    // MARK: Loose streams (TS, M2TS, VOB)

    /// Channel count per track (PID) from the stream, where it knows it.
    /// Interlacing and pulldown from the stream. Soft pulldown: progressive frames, repeated as
    /// fields; `movie_frame_rate` gives the stored rate (29.97 * 4/5 = 23.976).
    static func sampling(_ v: inout Tech.Video?, _ s: StreamTrack.Video?) {
        guard v != nil, let s else { return }
        if let z = s.interlaced { v?.interlaced = z }
        // 3:2 exists only with NTSC (29.97, 59.94 fields); 2:2 with PAL does not change the rate
        guard s.pulldown == true else { return }
        v?.interlaced = false
        if let r = v?.frameRate, abs(r - 29.97) < 0.01 || abs(r - 59.94) < 0.02 { v?.movieFrameRate = (r * 0.8 * 1000).rounded() / 1000 }
    }

    /// Display size from the stream (H.264/HEVC: pixel aspect ratio in the VUI, MPEG-2:
    /// aspect_ratio_information), server session 17; without that information it stays empty.
    static func display(_ v: inout Tech.Video?, _ s: StreamTrack.Video?) {
        guard v != nil, let b = s?.displayWidth, let h = s?.displayHeight, b > 0, h > 0 else { return }
        v?.display(width: b, height: h)
    }

    static func channels(_ audio: [AudioTrack], off k: StreamHeader) -> [AudioTrack] {
        audio.map { a in
            var a = a
            if let s = k.tracks.first(where: { $0.identifier == a.track }) {
                if let n = s.channels { a.channels = n }
                if a.core == nil, let c = s.core { a.core = AudioCodec(rawValue: c) }
            }
            return a
        }
    }

    static func tech(_ k: StreamHeader, size: UInt64, container: Container) -> Tech {
        var t = Tech(duration: k.duration, bitrate: bitrate(size, k.duration), container: container)
        if let v = k.tracks.first(where: { $0.kind == .video }) {
            let codec = VideoCodec(rawValue: v.format)
            let vv = v.video
            let profile: String? = switch (codec, vv?.profile) {
            case (.hevc, 1?): "main"
            case (.hevc, 2?): "main10"
            case (.h264, 66?): "baseline"
            case (.h264, 77?): "main"
            case (.h264, 100?): "high"
            case (.h264, 110?): "high10"
            case (.mpeg2, 4?): "main"
            case (.mpeg2, 1?): "high"
            default: nil
            }
            let hdr: [HDR] = switch vv?.transfer { case 16?: [.hdr10]; case 18?: [.hlg]; default: [.sdr] }
            t.video = Tech.Video(codec: codec, profile: profile, width: vv?.width ?? 0, height: vv?.height ?? 0,
                                    frameRate: vv?.frameRate, interlaced: vv?.interlaced, hdr: hdr)
            sampling(&t.video, vv)
            display(&t.video, vv)
        }
        for s in k.tracks {
            switch s.kind {
            case .audio:
                t.audio.append(AudioTrack(track: s.identifier, codec: AudioCodec(rawValue: s.format), core: s.core.map(AudioCodec.init(rawValue:)),
                                         channels: s.channels, language: s.language))
            case .subtitles:
                t.subtitles.append(SubtitleTrack(track: s.identifier, format: SubtitleFormat(rawValue: s.format), language: s.language))
            default: break
            }
        }
        return t
    }

    // MARK: MP4

    static func tech(_ k: MP4Header, size: UInt64, container: Container) -> Tech {
        var t = Tech(duration: k.duration, bitrate: bitrate(size, k.duration), container: container,
                        chapterCount: k.chapters > 0 ? k.chapters : nil)
        if let v = k.tracks.first(where: { $0.kind == .video && $0.active }) ?? k.tracks.first(where: { $0.kind == .video }), let vv = v.video {
            let codec = mp4VideoCodec(v.format)
            var hdr: [HDR] = []
            switch vv.transfer {
            case 16?: hdr.append(.hdr10)
            case 18?: hdr.append(.hlg)
            default: break
            }
            switch vv.doviProfile ?? (["dvh1", "dvhe", "dva1", "dvav"].contains(v.format) ? 5 : nil) {
            case 5?: hdr = [.dv5]
            case 7?: hdr.append(.dv7)
            case 8?: hdr.append(.dv8)
            case let p?: hdr.append(HDR(rawValue: "dv\(p)"))
            case nil: break
            }
            let profile: String? = switch (codec, vv.profile) {
            case (.hevc, 1?): "main"
            case (.hevc, 2?): "main10"
            case (.h264, 66?): "baseline"
            case (.h264, 77?): "main"
            case (.h264, 100?): "high"
            case (.h264, 110?): "high10"
            default: nil
            }
            t.video = Tech.Video(codec: codec, profile: profile, width: vv.width, height: vv.height, frameRate: v.frameRate,
                                    hdr: hdr.isEmpty ? [.sdr] : hdr)
            // display from tkhd (width with pixel aspect ratio), otherwise as stored
            if v.displayWidth > 0, v.displayHeight > 0 { t.video?.display(width: v.displayWidth, height: v.displayHeight) }
            else { t.video?.display(width: vv.width, height: vv.height) }
        }
        for s in k.tracks {
            let language = s.language == "und" ? nil : s.language   // language-check: german-data (ISO 639 "und" = undetermined)
            switch s.kind {
            case .audio:
                t.audio.append(AudioTrack(track: Int(s.number), codec: mp4AudioCodec(s.format, s.audio?.objectType),
                                         channels: s.audio.flatMap { $0.channels > 0 ? $0.channels : nil }, language: language,
                                         standard: s.active))
            case .subtitles:
                let format: SubtitleFormat = switch s.format {
                case "wvtt": .webvtt
                case "stpp": "ttml"
                case "c608": "cea608"
                default: SubtitleFormat(rawValue: s.format.lowercased())
                }
                t.subtitles.append(SubtitleTrack(track: Int(s.number), format: format, language: language))
            default: break
            }
        }
        return t
    }

    static func mp4VideoCodec(_ f: String) -> VideoCodec {
        switch f {
        case "hvc1", "hev1", "dvh1", "dvhe": .hevc
        case "avc1", "avc3", "dva1", "dvav": .h264
        case "av01": .av1
        case "mp4v", "xd5b", "mx5p", "hdv6", "m2v1", "xdvc": .mpeg2
        case "vp09": "vp9"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x": "prores"
        default: VideoCodec(rawValue: f.lowercased())
        }
    }

    static func mp4AudioCodec(_ f: String, _ objectType: Int?) -> AudioCodec {
        switch f {
        case "mp4a":
            switch objectType {
            case 0x6B?, 0x69?: return "mp3"
            case 0xA5?: return .ac3
            case 0xA6?: return .eac3
            case 0xA9?: return .dts
            default: return .aac
            }
        case "ac-3": return .ac3
        case "ec-3": return .eac3
        case "alac": return .alac
        case "fLaC": return .flac
        case "Opus": return .opus
        case "mlpa": return .truehd
        case "dtsc", "dtse": return .dts
        case "dtsh", "dtsl": return .dtshd
        case "ipcm", "lpcm", "sowt", "twos", "in24", "in32", "fl32", "fl64", "raw ": return .pcm
        default: return AudioCodec(rawValue: f.lowercased())
        }
    }

    // MARK: Matroska

    static func tech(_ k: MatroskaHeader, size: UInt64) -> Tech {
        let duration = k.duration.map { ($0.seconds * 1000).rounded() / 1000 }
        var t = Tech(duration: duration, bitrate: bitrate(size, duration), container: .mkv,
                        chapterCount: k.chapters.isEmpty ? nil : k.chapters.count)
        if let v = k.tracks.first(where: { $0.kind == .video }), let vv = v.video {
            t.video = Tech.Video(codec: videoCodec(v.codecID, v.codecPrivate), profile: profile(v),
                                    width: Int(vv.width), height: Int(vv.height), frameRate: v.frameRate,
                                    interlaced: vv.interlaced == 1 ? true : vv.interlaced == 2 ? false : nil, hdr: hdr(v))
            // display: DisplayWidth/Height in pixels, with DisplayUnit 1 to 3 only as a ratio (then computed from the height)
            let (b, h) = (Int(vv.width), Int(vv.height))
            if let dw = vv.displayWidth, let dh = vv.displayHeight, dw > 0, dh > 0 {
                if vv.displayUnit == 0 { t.video?.display(width: dw, height: dh) }
                else { t.video?.display(width: Int(saturating: (Double(h) * Double(dw) / Double(dh)).rounded()), height: h) }
            } else {
                t.video?.display(width: b, height: h)
            }
        }
        for s in k.tracks {
            let language = s.languageBCP47 ?? (s.language == "und" ? nil : s.language)   // language-check: german-data (ISO 639 "und" = undetermined)
            switch s.kind {
            case .audio:
                t.audio.append(AudioTrack(track: Int(s.number), codec: audioCodec(s.codecID),
                                         channels: s.audio.map { Int($0.channels) }, language: language,
                                         label: s.name, standard: s.standard))
            case .subtitles:
                t.subtitles.append(SubtitleTrack(track: Int(s.number), format: subtitleFormat(s.codecID), language: language,
                                                   forced: s.forced ? true : nil, standard: s.standard))
            default: break
            }
        }
        return t
    }

    static func videoCodec(_ id: String, _ cp: [UInt8]?) -> VideoCodec {
        switch id {
        case "V_MPEGH/ISO/HEVC": return .hevc
        case "V_MPEG4/ISO/AVC": return .h264
        case "V_MPEG2", "V_MPEG1": return .mpeg2
        case "V_AV1": return .av1
        case "V_MS/VFW/FOURCC":
            // BITMAPINFOHEADER: biCompression at byte 16
            if let cp, cp.count >= 20, Array(cp[16..<20]) == Array("WVC1".utf8) { return .vc1 }
            return "vfw"
        default:
            return VideoCodec(rawValue: id.hasPrefix("V_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    static func profile(_ s: MatroskaTrack) -> String? {
        guard let n = s.profileNumber else { return nil }
        switch (s.codecID, n) {
        case ("V_MPEGH/ISO/HEVC", 1): return "main"
        case ("V_MPEGH/ISO/HEVC", 2): return "main10"
        case ("V_MPEG4/ISO/AVC", 66): return "baseline"
        case ("V_MPEG4/ISO/AVC", 77): return "main"
        case ("V_MPEG4/ISO/AVC", 100): return "high"
        case ("V_MPEG4/ISO/AVC", 110): return "high10"
        default: return nil
        }
    }

    /// PQ = hdr10, HLG = hlg, Dolby Vision from the configuration block. HDR10+ is only in the bitstream (SEI).
    static func hdr(_ s: MatroskaTrack) -> [HDR] {
        var r: [HDR] = []
        switch s.video?.color?.transfer {
        case 16?: r.append(.hdr10)
        case 18?: r.append(.hlg)
        default: break
        }
        switch s.doviProfile {
        case 5?: r = [.dv5]          // without HDR10 base
        case 7?: r.append(.dv7)
        case 8?: r.append(.dv8)
        case let p?: r.append(HDR(rawValue: "dv\(p)"))
        case nil: break
        }
        return r.isEmpty ? [.sdr] : r
    }

    /// DTS and DTS-HD carry the same CodecID in Matroska; whether a DTS-HD part follows is only in the blocks.
    static func audioCodec(_ id: String) -> AudioCodec {
        switch id {
        case "A_AC3", "A_AC3/BSID9", "A_AC3/BSID10": return .ac3
        case "A_EAC3": return .eac3
        case "A_DTS", "A_DTS/EXPRESS", "A_DTS/LOSSLESS": return id == "A_DTS/LOSSLESS" ? .dtshd : .dts
        case "A_TRUEHD", "A_MLP": return .truehd
        case "A_PCM/INT/LIT", "A_PCM/INT/BIG", "A_PCM/FLOAT/IEEE": return .pcm
        case "A_FLAC": return .flac
        case "A_OPUS": return .opus
        case "A_ALAC": return .alac
        case "A_MPEG/L2": return .mp2
        case "A_MPEG/L3": return "mp3"
        case "A_VORBIS": return "vorbis"
        case _ where id.hasPrefix("A_AAC"): return .aac
        default: return AudioCodec(rawValue: id.hasPrefix("A_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    static func subtitleFormat(_ id: String) -> SubtitleFormat {
        switch id {
        case "S_TEXT/UTF8", "S_TEXT/ASCII": .srt
        case "S_TEXT/ASS", "S_TEXT/SSA", "S_ASS", "S_SSA": .ass
        case "S_HDMV/PGS": .pgs
        case "S_VOBSUB": .vobsub
        case "S_TEXT/WEBVTT": .webvtt
        default: SubtitleFormat(rawValue: id.hasPrefix("S_") ? String(id.dropFirst(2)).lowercased() : id.lowercased())
        }
    }

    // MARK: Blu-ray

    static func tech(_ p: BlurayPlaylist, disc: BlurayDisc, container: Container, size: UInt64) -> Tech {
        let duration = (p.duration.seconds * 1000).rounded() / 1000
        let number = Int(p.name.prefix { $0 != "." }) ?? 0
        let lang = disc.playlists.filter { $0.name != p.name && $0.duration.seconds > 20 * 60 }.count
        // bitrate of the playlist: size of the clips, not of the whole disc image
        var clipBytes: UInt64 = 0
        for c in Set(p.items.map(\.clip)) { clipBytes += (try? disc.streamSource(c).size) ?? 0 }
        var t = Tech(duration: duration, bitrate: bitrate(clipBytes > 0 ? clipBytes : size, duration), container: container,
                        playlist: Tech.Playlist(number: number, name: p.name, further: lang, angle: p.angle > 1 ? p.angle : nil),
                        chapterCount: p.chapters.isEmpty ? nil : p.chapters.count)
        let streams = p.items.first?.streams ?? []
        if let v = streams.first(where: { $0.kind == .video }) {
            let (b, h, i) = resolution(v.videoFormat)
            t.video = Tech.Video(codec: blurayVideo(v.codingType), width: b, height: h, frameRate: frameRate(v.frameRate),
                                    interlaced: i, hdr: blurayHDR(v))
        }
        for s in streams {
            switch s.kind {
            case .audio:
                let (codec, core) = blurayAudio(s.codingType)
                // audio_presentation_type 6 only means "multichannel"; the number is only in the stream.
                let channels = s.audioPresentation.flatMap { $0 == 1 ? 1 : $0 == 3 ? 2 : nil }
                t.audio.append(AudioTrack(track: Int(s.pid), codec: codec, core: core, channels: channels, language: s.language))
            case .pg:
                t.subtitles.append(SubtitleTrack(track: Int(s.pid), format: .pgs, language: s.language))
            case .text:
                t.subtitles.append(SubtitleTrack(track: Int(s.pid), format: "textst", language: s.language))
            default: break
            }
        }
        return t
    }

    // MARK: DVD

    static func tech(_ t: DVDTitle, disc: DVDDisc, container: Container) -> Tech {
        let duration = (t.duration * 1000).rounded() / 1000
        let lang = disc.title.filter { $0.number != t.number && $0.duration > 20 * 60 }.count
        var x = Tech(duration: duration, bitrate: bitrate(t.bytes, duration), container: container,
                        playlist: Tech.Playlist(number: t.number, name: t.name, further: lang, angle: t.angle > 1 ? t.angle : nil),
                        chapterCount: t.chapters > 0 ? t.chapters : nil)
        let v = t.video
        // interlacing and pulldown are only in the stream; the TV standard gives the frame rate of the signal.
        x.video = Tech.Video(codec: v.mpeg == 1 ? "mpeg1" : .mpeg2, width: v.width, height: v.height, frameRate: v.frameRate,
                                hdr: [.sdr])
        // display from the IFO (4:3 or 16:9), height as stored
        x.video?.display(width: Int(saturating: (Double(v.height) * (v.aspectRatio == "16:9" ? 16.0 / 9 : 4.0 / 3)).rounded()), height: v.height)
        for a in t.audio {
            let codec: AudioCodec = switch a.format {
            case .ac3: .ac3
            case .dts: .dts
            case .lpcm: .pcm
            case .mpeg1, .mpeg2: .mp2
            case .sdds: "sdds"
            case .unknown: "unknown"
            }
            let label: String? = switch a.addition { case 2: "For the visually impaired"; case 3, 4: "Commentary"; default: nil }
            x.audio.append(AudioTrack(track: a.identifier, codec: codec, channels: a.channels, language: a.language, label: label))
        }
        for u in t.subtitles {
            x.subtitles.append(SubtitleTrack(track: u.identifier, format: .vobsub, language: u.language, forced: u.addition == 9 ? true : nil))
        }
        return x
    }

    static func blurayVideo(_ c: UInt8) -> VideoCodec {
        switch c {
        case 0x01, 0x02: .mpeg2
        case 0x1B: .h264
        case 0x24: .hevc
        case 0xEA: .vc1
        default: VideoCodec(rawValue: "0x" + String(c, radix: 16))
        }
    }

    static func blurayAudio(_ c: UInt8) -> (AudioCodec, AudioCodec?) {
        switch c {
        case 0x80: (.pcm, nil)
        case 0x81: (.ac3, nil)
        case 0x82: (.dts, nil)
        case 0x83: (.truehd, .ac3)      // on Blu-ray always with an AC-3 core
        case 0x84, 0xA1: (.eac3, nil)
        case 0x85, 0x86, 0xA2: (.dtshd, .dts)
        default: (AudioCodec(rawValue: "0x" + String(c, radix: 16)), nil)
        }
    }

    /// BD-ROM video_format: width, height, interlaced.
    static func resolution(_ f: Int?) -> (Int, Int, Bool?) {
        switch f {
        case 1?: (720, 480, true)
        case 2?: (720, 576, true)
        case 3?: (720, 480, false)
        case 4?: (1920, 1080, true)
        case 5?: (1280, 720, false)
        case 6?: (1920, 1080, false)
        case 7?: (720, 576, false)
        case 8?: (3840, 2160, false)
        default: (0, 0, nil)
        }
    }

    static func frameRate(_ f: Int?) -> Double? {
        switch f {
        case 1?: 23.976
        case 2?: 24
        case 3?: 25
        case 4?: 29.97
        case 6?: 50
        case 7?: 59.94
        default: nil
        }
    }

    /// UHD: dynamic_range_type from the STN. Dolby Vision on Blu-ray is profile 7 with an HDR10 base.
    static func blurayHDR(_ s: BlurayStream) -> [HDR] {
        var r: [HDR]
        switch s.dynamicRange {
        case 1?: r = [.hdr10]
        case 2?: r = [.hdr10, .dv7]
        default: r = [.sdr]
        }
        if s.hdrPlus == true { r.append(.hdr10plus) }
        return r
    }

    static func bitrate(_ size: UInt64, _ duration: Double?) -> Int? {
        guard let duration, duration > 1 else { return nil }
        return Int(saturating: (Double(size) * 8 / duration).rounded())
    }
}
