import CineviaCore
import CineviaProtocol

/// HLS remux from Blu-ray disc images (`.iso`/`.img`, docs/offen.md 28 and 43): the clips of the
/// PlayItems of a playlist one after another, with the EP map of the CLPI as index. The entry points of the
/// video track are keyframes with position (SPN) and time (PTS accurate to 512 ticks); the
/// segment boundaries lie on them (at least 6 s per segment), so `EXTINF` is accurate to within
/// fractions of a frame, unlike the estimate by bytes for large loose streams.
///
/// Time: each PlayItem starts in the playlist at the sum of the lengths before it (OUT - IN). In the
/// fMP4, IN of a PlayItem lies at this sum plus a fixed lead-in, so that the
/// decode time of the first frame does not become negative. Audio ends at OUT per PlayItem.
///
/// Angles (server session 28, choice since 29): without `angle` the first one, i.e. the clip of the PlayItem; the
/// other angles are separate clips with the same times (`BlurayPlayItem.clip(angle:)`). Not included: clips without an EP map, a change of tracks between the
/// clips (video and audio come from the first clip; the PIDs must be the same in all of them).
extension HLS {
    static func discImageIndex(_ discImage: any RangeReader, playlist number: Int, angle: Int = 1) async throws -> Index {
        let fs = try await DiscImage.openFile(discImage)
        let files = try await DiscImageFiles.openFile(fs)
        guard let disc = try? await BlurayDisc.open(files) else { throw Problem.notPossible(Message("hls_no_bluray")) }
        guard let p = disc.playlists.first(where: { Int($0.name.prefix { $0 != "." }) == number }) else {
            throw Problem.unknown(Message("playlist_unknown", ["playlist": .whole(number)]))
        }
        guard !p.items.isEmpty else { throw Problem.notPossible(Message("hls_playlist_empty")) }
        try AngleChoice.check(angle, count: p.angle)
        let folder = disc.bdmv.isEmpty ? "" : disc.bdmv + "/"

        var sp: TSTracks?
        var sources: [TSSource] = []
        var sections: [Segment] = []
        var playlistTime: Int64 = 0     // 90 kHz, start of the PlayItem
        var leadIn: Int64 = 0
        func ns(_ t90: Int64) -> Int64 { t90 * 100_000 / 9 }
        for (k, item) in p.items.enumerated() {
            let name = item.clip(angle: angle)
            let path = folder + "STREAM/\(name).m2ts"
            guard let e = files.item(path) else { throw Problem.unknown(Message("in_disc_image_unknown", ["path": .text(path)])) }
            let clip = fs.file(e)
            if sp == nil { sp = try await tsTracks(clip) }
            let s = sp!
            guard let ci = try await disc.clipInfo(name), let eps = ci.entryPoints[UInt16(s.video.identifier)], !eps.isEmpty else {
                throw Problem.notPossible(Message("hls_without_ep_map", ["clip": .text(name)]))
            }
            let one = Int64(item.inTime) * 2, off = Int64(item.outTime) * 2
            let range = TitleStream.range(item, ci, clipSize: e.size)
            // Entry points from the last one before IN to before OUT, boundaries from targetDuration on
            let fromPoint = eps.lastIndex { $0.pts <= one } ?? 0
            var limits: [BlurayClipInfo.EntryPoint] = []
            for ep in eps[fromPoint...] where ep.pts < off {
                if let g = limits.last, ns(ep.pts - g.pts) < targetDuration { continue }
                limits.append(ep)
            }
            guard !limits.isEmpty else { playlistTime += off - one; continue }
            let positions = limits.map { UInt64($0.spn) * 192 }
            var q = TSSource(packet: s.packet, start: s.start, size: range.upperBound, video: s.video.identifier, format: s.video.format,
                             audio: s.kinds, null: one, markers: Markers(known: [:], estimate: positions), count: limits.count,
                             offset: 0, end: off, clip: e)
            if k == 0 {
                // Lead-in: the decode time of the first keyframe lies before IN (B-frames, entry point before IN)
                let m = try await q.markers.marker(0, q, clip)
                leadIn = max(0, HLS.rel(one, m.dts))
            }
            q.offset = playlistTime + leadIn
            q.parameterInStream = s.parameterInStream
            for (j, g) in limits.enumerated() {
                let from = j == 0 ? playlistTime : playlistTime + max(0, g.pts - one)
                let to = j + 1 < limits.count ? playlistTime + max(0, limits[j + 1].pts - one) : playlistTime + (off - one)
                sections.append(Segment(start: ns(from), end: ns(max(to, from + 1)), cluster: positions[j],
                                            readTo: j + 1 < positions.count ? positions[j + 1] : range.upperBound, part: sources.count, inPart: j))
            }
            sources.append(q)
            playlistTime += off - one
        }
        guard let s = sp, !sections.isEmpty else { throw Problem.notPossible(Message("hls_no_entries")) }
        var i = Index(tick: 1, video: s.videoTrack, videoItem: s.videoItem, videoCodecs: s.videoCodecs, audio: s.audio, sections: sections)
        i.parts = sources
        // Languages: on Blu-ray the PMT of the clips usually does not name them, the STN table of the playlist does
        let stn = Dictionary(p.items[0].streams.filter { $0.kind == .audio }.compactMap { s in s.language.map { (UInt64(s.pid), $0) } },
                             uniquingKeysWith: { a, _ in a })
        for k in i.audio.indices where ["", "und"].contains(i.audio[k].track.language) {  // language-check: german-data
            if let l = stn[i.audio[k].track.number], !l.isEmpty { i.audio[k].track.language = l }
        }
        return i
    }
}
