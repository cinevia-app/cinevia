import CineviaProtocol

/// Six titles following docs/analyse.md and docs/plattformen-analyse.md:
///
/// - The Divide (2011), TMDB 38541: the pilot from section 11, confirmed, MKV at home and disc image in Lakeside.
/// - Game of Thrones S01E01 and S01E02: series episodes from a Blu-ray disc image with one playlist per episode
///   (section 11), as a suggestion based on disc order and runtime.
/// - DVD_0173: DVD image from the DVD move, only the file name known (status open), MPEG-2 (section 6.1).
/// - UHD_0007: UHD image with several long playlists and DV profile 7 in Lakeside (spike 2, section 5:
///   UHD over the Lakeside line only as a conversion). Placeholder name, no inventory entry.
/// - UHD_0012: UHD MKV at home with HDR10 and DV profile 8, DTS-HD MA and E-AC-3: shows the rules in
///   `Capabilities` (webOS: UHD only with DD/DD+/AAC, Dolby Vision not from MKV).
///
/// Plus two results of the converter (docs/converter.md) for The Divide: an MP4 smoothed to
/// 59.94 frames/s (only the AC-3 audio could be copied) and an E-AC-3 audio file
/// from the English DTS-HD track, with the two finished jobs.
///
/// The placeholders represent cases from the documents, not for real discs.
enum ExampleData {
    static let snapshot = "2026-11-08T03:00:00Z"

    static let sources: [Source] = [
        Source(id: "qu-raid-zuhause", name: "RAID home", kind: .local, root: "/srv/raid", reachable: true,
               lastScanned: snapshot, files: 7,
               bandwidth: [.init(site: "home", bitsPerSecond: 94_000_000, measuredAt: snapshot)]),
        Source(id: "qu-lakeside", name: "RAID Lakeside", kind: .serverFederation, root: "https://lake.example:8443",
               reachable: true, lastScanned: snapshot, files: 2,
               bandwidth: [.init(site: "home", bitsPerSecond: 40_000_000, measuredAt: snapshot)]),
    ]

    static let uhd = Resolution(width: 3840, height: 2160)
    static let frameRates: [Double] = [23.976, 24, 25, 29.97, 50, 59.94]

    // Profiles like the examples NegotiateAppleTV, -WebOS, -Tizen, -AndroidTV in openapi.yaml.
    // Apple TV: tvOS has no frame rate conversion (docs/converter.md 6.7), so upfront.
    static let appleTV = Capabilities(
        container: ["mkv", "m2ts", "iso", "img", "mp4", "hls"], video: ["hevc", "h264"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac", "alac", "flac"], audioPassThrough: [],
        subtitles: ["pgs", "vobsub", "webvtt", "tx3g"], maxBitrate: 90_000_000, maxResolution: uhd, frameRates: frameRates,
        frameRateMax: 60, frameRateSmoothing: .upfront,
        rules: [CapabilityRule(when: .init(container: ["hls", "mp4"]), only: .init(subtitles: ["webvtt", "tx3g"]),
                                  hint: "AVPlayer shows only WebVTT and tx3g in HLS and MP4")])

    static let webos = Capabilities(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "av1"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "aac", "pcm", "opus", "mp2", "dts", "dtshd"],
        subtitles: ["webvtt"], maxBitrate: 60_000_000, maxResolution: uhd, frameRates: frameRates,
        rules: [CapabilityRule(when: .init(container: ["mkv", "m2ts", "mp4"], fromResolution: uhd),
                                  only: .init(video: ["hevc", "h264"], audio: ["ac3", "eac3", "aac"]),
                                  hint: "webOS - for UHD in MKV, MP4 and TS only H.264/HEVC with DD, DD+ or AAC"),
                 CapabilityRule(when: .init(container: ["mkv", "m2ts", "mpeg_ps"]), only: .init(hdr: ["sdr", "hdr10", "hlg"]),
                                  hint: "webOS - Dolby Vision only from MP4 and HLS")])

    static let tizen = Capabilities(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "av1"],
        hdr: ["sdr", "hdr10", "hdr10plus", "hlg"], audio: ["ac3", "eac3", "aac", "pcm", "opus"],
        subtitles: ["webvtt"], maxBitrate: 80_000_000, maxResolution: uhd, frameRates: frameRates,
        rules: [CapabilityRule(when: .init(container: ["mkv", "m2ts", "mpeg_ps", "mp4"]), only: .init(subtitles: []),
                                  hint: "AVPlay does not show embedded subtitles, only external ones")])

    static let mac = Capabilities(
        container: ["mkv", "m2ts", "iso", "img", "mp4", "hls"], video: ["hevc", "h264", "mpeg2"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac"], audioPassThrough: [],
        subtitles: ["pgs", "vobsub", "webvtt"], maxBitrate: 400_000_000)

    static let shield = Capabilities(
        container: ["mkv", "m2ts", "mpeg_ps", "mp4", "hls"], video: ["hevc", "h264", "mpeg2", "vc1"],
        hdr: ["sdr", "hdr10", "hlg", "dv5", "dv8"], audio: ["ac3", "eac3", "pcm", "aac", "flac", "opus"],
        audioPassThrough: ["dts", "dtshd", "truehd"], subtitles: ["pgs", "vobsub", "srt", "ass", "webvtt"],
        maxBitrate: 90_000_000, maxResolution: uhd, frameRates: frameRates,
        rules: [CapabilityRule(when: .init(container: ["mkv"]), only: .init(hdr: ["sdr", "hdr10", "hlg"]),
                                  hint: "Media3 - Dolby Vision from MKV not reliable")])

    static let devices: [Device] = [
        Device(id: "ger-living-room", name: "Living Room", kind: .tv, platform: "tvos", status: .paired, connected: true,
               lastConnected: snapshot, controllable: true, capabilities: appleTV,
               state: PlaybackState(status: "empty", time: snapshot)),
        Device(id: "ger-study", name: "Study", kind: .computer, platform: "macos", status: .paired, connected: false,
               lastConnected: "2026-11-07T22:40:00Z", controllable: true, capabilities: mac, state: nil),
        Device(id: "ger-shield", name: "Shield", kind: .tv, platform: "androidtv", status: .paired, connected: true,
               lastConnected: snapshot, controllable: true, capabilities: shield,
               state: PlaybackState(status: "empty", time: snapshot)),
        Device(id: "ger-bedroom", name: "Bedroom", kind: .tv, platform: "webos", status: .paired, connected: true,
               lastConnected: snapshot, controllable: true, capabilities: webos,
               state: PlaybackState(status: "empty", time: snapshot)),
        Device(id: "ger-kitchen", name: "Kitchen", kind: .tv, platform: "tizen", status: .paired, connected: true,
               lastConnected: snapshot, controllable: true, capabilities: tizen,
               state: PlaybackState(status: "empty", time: snapshot)),
    ]

    static func place(_ id: String, _ source: String, _ path: String, _ size: Int64) -> Location {
        Location(id: id, sourceId: source, path: path, size: size, lastSeen: snapshot, reachable: true)
    }

    static let files: [File] = [
        // The Divide: MKV at home
        File(id: "dat-0001", titleId: "tit-0001", kind: "mkv", label: "Blu-ray MKV",
              size: 24_614_813_696, locations: [place("so-0001", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).mkv", 24_614_813_696)],
              tech: Tech(duration: 6721, bitrate: 29_300_000, container: "mkv", playlist: nil,
                               video: Tech.Video(codec: "h264", profile: "high", width: 1920, height: 1080, frameRate: 23.976, interlaced: false, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "dtshd", core: "dts", channels: 6, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "ac3", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 16)),
        // The Divide: Blu-ray disc image in Lakeside
        File(id: "dat-0002", titleId: "tit-0001", kind: "img", label: "Blu-ray image",
              size: 41_203_449_856, locations: [place("so-0002", "qu-lakeside", "Sicherung/BD_0031.img", 41_203_449_856)],
              tech: Tech(duration: 6721, bitrate: 34_800_000, container: "img",
                               playlist: Tech.Playlist(number: 800, name: "00800.mpls", further: 0),
                               video: Tech.Video(codec: "h264", profile: "high", width: 1920, height: 1080, frameRate: 23.976, interlaced: false, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "dtshd", core: "dts", channels: 6, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "ac3", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 16)),
        // Game of Thrones S01, disc 1: one disc image, one playlist per episode
        File(id: "dat-0003", titleId: "tit-0002", kind: "img", label: "Blu-ray image, episode 1",
              size: 46_871_150_592, locations: [place("so-0003", "qu-raid-zuhause", "Serien/Game of Thrones/S01_D1.img", 46_871_150_592)],
              tech: Tech(duration: 3711, bitrate: 31_000_000, container: "img",
                               playlist: Tech.Playlist(number: 1, name: "00001.mpls", further: 1),
                               video: Tech.Video(codec: "h264", profile: "high", width: 1920, height: 1080, frameRate: 23.976, interlaced: false, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "dtshd", core: "dts", channels: 6, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "dts", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 9)),
        File(id: "dat-0004", titleId: "tit-0003", kind: "img", label: "Blu-ray image, episode 2",
              size: 46_871_150_592, locations: [place("so-0004", "qu-raid-zuhause", "Serien/Game of Thrones/S01_D1.img", 46_871_150_592)],
              tech: Tech(duration: 3358, bitrate: 30_500_000, container: "img",
                               playlist: Tech.Playlist(number: 2, name: "00002.mpls", further: 1),
                               video: Tech.Video(codec: "h264", profile: "high", width: 1920, height: 1080, frameRate: 23.976, interlaced: false, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "dtshd", core: "dts", channels: 6, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "dts", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 8)),
        // DVD from the DVD move
        File(id: "dat-0005", titleId: "tit-0004", kind: "iso", label: "DVD image",
              size: 7_412_350_976, locations: [place("so-0005", "qu-raid-zuhause", "DVD/DVD_0173.iso", 7_412_350_976)],
              tech: Tech(duration: 5932, bitrate: 7_800_000, container: "iso",
                               playlist: Tech.Playlist(number: 1, name: "PGC 1 (VTS_01)", further: 0),
                               video: Tech.Video(codec: "mpeg2", profile: "main", width: 720, height: 576, frameRate: 25, interlaced: true, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "ac3", channels: 2, language: "ger", standard: true)],
                               subtitles: [SubtitleTrack(track: 2, format: "vobsub", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 12)),
        // UHD disc image in Lakeside
        File(id: "dat-0006", titleId: "tit-0005", kind: "img", label: "UHD image",
              size: 88_046_829_568, locations: [place("so-0006", "qu-lakeside", "Sicherung/UHD_0007.img", 88_046_829_568)],
              tech: Tech(duration: 7845, bitrate: 68_000_000, container: "img",
                               playlist: Tech.Playlist(number: 800, name: "00800.mpls", further: 3),
                               video: Tech.Video(codec: "hevc", profile: "main10", width: 3840, height: 2160, frameRate: 23.976, interlaced: false, hdr: ["hdr10", "dv7"]),
                               audio: [AudioTrack(track: 1, codec: "truehd", core: "ac3", channels: 8, atmos: true, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "eac3", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"]),
                                            SubtitleTrack(track: 4, format: "pgs", language: "ger", forced: true, offered: ["images", "raw"])],
                               chapterCount: 24)),
        // UHD MKV at home
        File(id: "dat-0007", titleId: "tit-0006", kind: "mkv", label: "UHD MKV",
              size: 58_211_467_264, locations: [place("so-0007", "qu-raid-zuhause", "Filme/UHD_0012/UHD_0012.mkv", 58_211_467_264)],
              tech: Tech(duration: 7020, bitrate: 52_000_000, container: "mkv", playlist: nil,
                               video: Tech.Video(codec: "hevc", profile: "main10", width: 3840, height: 2160, frameRate: 23.976, interlaced: false, hdr: ["hdr10", "dv8"]),
                               audio: [AudioTrack(track: 1, codec: "dtshd", core: "dts", channels: 8, language: "eng", standard: true),
                                       AudioTrack(track: 2, codec: "eac3", channels: 6, language: "ger", standard: false)],
                               subtitles: [SubtitleTrack(track: 3, format: "pgs", language: "ger", forced: false, offered: ["images", "raw"])],
                               chapterCount: 20)),
        // The Divide: smoothed to 59.94 frames/s by the converter (job job-0001). HEVC Main (8-bit source),
        // only AC-3 copied; MP4 cannot carry DTS-HD.
        File(id: "dat-0008", titleId: "tit-0001", kind: "mp4", role: .conversion, derivedFrom: "dat-0001", origin: .converter,
              label: "60p smoothed", size: 13_946_075_328,
              locations: [place("so-0008", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).60p.mp4", 13_946_075_328)],
              tech: Tech(duration: 6721, bitrate: 16_600_000, container: "mp4", playlist: nil,
                               video: Tech.Video(codec: "hevc", profile: "main", width: 1920, height: 1080, frameRate: 59.94, interlaced: false, hdr: ["sdr"]),
                               audio: [AudioTrack(track: 1, codec: "ac3", channels: 6, language: "ger", standard: true)],
                               subtitles: [], chapterCount: 0)),
        // The Divide: E-AC-3 from the English DTS-HD track (job job-0002), audio-only file.
        File(id: "dat-0009", titleId: "tit-0001", kind: "mka", role: .conversion, derivedFrom: "dat-0001", origin: .converter,
              label: "Audio en E-AC-3", size: 645_216_000,
              locations: [place("so-0009", "qu-raid-zuhause", "Filme/The Divide (2011)/The Divide (2011).en.eac3.mka", 645_216_000)],
              tech: Tech(duration: 6721, bitrate: 768_000, container: "mka", playlist: nil, video: nil,
                               audio: [AudioTrack(track: 1, codec: "eac3", channels: 6, language: "eng", standard: true)],
                               subtitles: [], chapterCount: 0)),
    ]

    static let jobs: [Job] = [
        Job(id: "job-0002", kind: .convertAudio, status: .done, titleId: "tit-0001", fileId: "dat-0001",
                target: ConversionTarget(audio: .eac3, tracks: [1]), progress: 1, message: "E-AC-3 5.1, 768 kBit/s",
                createdAt: "2026-11-07T22:10:00Z", startedAt: "2026-11-07T22:10:04Z", endedAt: "2026-11-07T22:16:51Z",
                editor: "pi-converter (ffmpeg 7.1)", resultFileId: "dat-0009"),
        Job(id: "job-0001", kind: .smooth, status: .done, titleId: "tit-0001", fileId: "dat-0001",
                target: ConversionTarget(container: .mp4, video: .hevc, frameRate: 59.94), parameter: ["mode": "highQuality"],
                progress: 1, message: "Audio dtshd not copied (convert_audio)",
                createdAt: "2026-11-07T20:00:00Z", startedAt: "2026-11-07T20:00:12Z", endedAt: "2026-11-07T21:01:40Z",
                editor: "cinevia-converter 0.1.0", resultFileId: "dat-0008"),
    ]

    static let title: [Catalog.Entry] = [
        Catalog.Entry(id: "tit-0001", kind: .movie, identity: Identity(
            tmdbId: 38541, title: "The Divide", originalTitle: "The Divide", year: 2011, runtimeExpected: 6720, series: nil,
            status: .confirmed,
            evidence: [
                Evidence(field: "title", source: "existing", value: "The Divide", comparisonSource: "tmdb", comparisonValue: "The Divide", matches: true),
                Evidence(field: "year", source: "existing", value: 2011, comparisonSource: "tmdb", comparisonValue: 2011, matches: true),
                Evidence(field: "runtime", source: "disc", value: 6721, comparisonSource: "tmdb", comparisonValue: 6720, tolerance: 180, matches: true),
            ],
            locked: true, lockedAt: "2026-11-08T14:12:00Z", lockedBy: "Web interface", origin: .existing),
              variants: ["dat-0001", "dat-0002", "dat-0008", "dat-0009"], metadata: DemoMetadata.divide.0, metadataEn: DemoMetadata.divide.1),
        Catalog.Entry(id: "tit-0002", kind: .episode, identity: Identity(
            title: "Winter Is Coming", originalTitle: "Winter Is Coming", year: 2011, runtimeExpected: 3720,
            series: SeriesReference(tmdbId: 1399, title: "Game of Thrones", season: 1, episode: 1, episodeTitle: "Winter Is Coming"),
            status: .suggestion,
            evidence: [
                Evidence(field: "title", source: "existing", value: "Game of Thrones Season 1", comparisonSource: "tmdb", comparisonValue: "Game of Thrones", matches: true),
                Evidence(field: "episode", source: "disc", value: "Disc 1, Playlist 00001.mpls (1st long playlist)", comparisonSource: "tmdb", comparisonValue: "S01E01", matches: true),
                Evidence(field: "runtime", source: "disc", value: 3711, comparisonSource: "tmdb", comparisonValue: 3720, tolerance: 180, matches: true),
            ],
            locked: false, origin: .disc),
              variants: ["dat-0003"], metadata: DemoMetadata.gotOne.0, metadataEn: DemoMetadata.gotOne.1),
        Catalog.Entry(id: "tit-0003", kind: .episode, identity: Identity(
            title: "The Kingsroad", originalTitle: "The Kingsroad", year: 2011, runtimeExpected: 3360,
            series: SeriesReference(tmdbId: 1399, title: "Game of Thrones", season: 1, episode: 2, episodeTitle: "The Kingsroad"),
            status: .suggestion,
            evidence: [
                Evidence(field: "title", source: "existing", value: "Game of Thrones Season 1", comparisonSource: "tmdb", comparisonValue: "Game of Thrones", matches: true),
                Evidence(field: "episode", source: "disc", value: "Disc 1, Playlist 00002.mpls (2nd long playlist)", comparisonSource: "tmdb", comparisonValue: "S01E02", matches: true),
                Evidence(field: "runtime", source: "disc", value: 3358, comparisonSource: "tmdb", comparisonValue: 3360, tolerance: 180, matches: true),
            ],
            locked: false, origin: .disc),
              variants: ["dat-0004"], metadata: DemoMetadata.gotTwo.0, metadataEn: DemoMetadata.gotTwo.1),
        Catalog.Entry(id: "tit-0004", kind: .movie, identity: Identity(
            title: "DVD_0173", status: .open,
            evidence: [
                Evidence(field: "title", source: "filename", value: "DVD_0173", matches: nil),
                Evidence(field: "disc_title", source: "disc", value: "DVD_0173 (volume label)", matches: nil),
            ],
            locked: false, origin: .filename),
              variants: ["dat-0005"]),
        Catalog.Entry(id: "tit-0005", kind: .movie, identity: Identity(
            title: "UHD_0007", status: .open,
            evidence: [
                Evidence(field: "title", source: "filename", value: "UHD_0007", matches: nil),
                Evidence(field: "disc_title", source: "disc", value: "no bdmt_ger.xml", matches: nil),
                Evidence(field: "runtime", source: "disc", value: 7845, matches: nil),
            ],
            locked: false, origin: .filename),
              variants: ["dat-0006"]),
        Catalog.Entry(id: "tit-0006", kind: .movie, identity: Identity(
            title: "UHD_0012", status: .open,
            evidence: [
                Evidence(field: "title", source: "filename", value: "UHD_0012", matches: nil),
                Evidence(field: "runtime", source: "disc", value: 7020, matches: nil),
            ],
            locked: false, origin: .filename),
              variants: ["dat-0007"]),
    ]

    static let progressUpdates: [PlaybackProgress] = [
        PlaybackProgress(titleId: "tit-0001", fileId: "dat-0001", position: 2712.4, duration: 6721, watched: false,
                    changedAt: "2026-11-07T21:02:11Z", deviceId: "ger-living-room"),
    ]

    /// Small substitute for TMDB: what the example server can "look up" for an ID.
    struct TMDBItem {
        var title: String
        var originalTitle: String
        var year: Int
        var runtime: Double?
        var isSeries: Bool
    }

    static let tmdb: [Int: TMDBItem] = [
        38541: TMDBItem(title: "The Divide", originalTitle: "The Divide", year: 2011, runtime: 6720, isSeries: false),
        1399: TMDBItem(title: "Game of Thrones", originalTitle: "Game of Thrones", year: 2011, runtime: nil, isSeries: true),
    ]
}
