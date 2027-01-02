import CineviaCore
import CineviaProtocol

/// Companion audio (server job 70, docs/server.md "Companion audio"): tracks in DTS, DTS-HD or TrueHD of a variant, once
/// as E-AC-3 in an audio file (`.mka`) next to the original. The converter encodes and checks (docs/umwandler.md 13),   // language-check: german-data (German doc file name)
/// the server prepares, accepts and serves.
///
/// The audio file is **not a variant**: it lives in its own table `companion_audio` and has an identifier from
/// `dat-1000000001` on, so that it shows up in no list, no duplicate and no title. `GET /files/{id}` and
/// `/stream` know it; the variant lists its tracks from 20001 on in `tech.audio` after its own, as long as it is
/// valid (size, modification time, playlist and, if known, checksum of the original as at encoding time).
extension Catalog {
    /// Identifiers of the audio files: `dat-<base + row>`.
    static let companionAudioBase: Int64 = 1_000_000_000
    static func isCompanionAudio(_ n: Int64) -> Bool { n > companionAudioBase }
    static let companionAudioCodecs: [AudioCodec] = audioSources
    /// Codecs that count as an equivalent substitute for a DTS track in the same language.
    static let companionAudioFallback: [AudioCodec] = [.ac3, .eac3, .aac, .flac, .pcm, .opus, .alac]

    /// State of the original against which an audio file is valid.
    struct CompanionAudioSource: Codable, Sendable, Equatable {
        var size: Int64
        var changed: Int64
        var playlist: String
        var sha256: String?

        func matches(_ now: CompanionAudioSource) -> Bool {
            guard size == now.size, changed == now.changed, playlist == now.playlist else { return false }
            if let a = sha256, let b = now.sha256 { return a == b }
            return true
        }

        var json: JSONValue {
            var o: [String: JSONValue] = ["size": .whole(Int(size)), "changed": .whole(Int(changed)), "playlist": .text(playlist)]
            if let sha256 { o["sha256"] = .text(sha256) }
            return .object(o)
        }

        init(size: Int64, changed: Int64, playlist: String, sha256: String?) {
            self.size = size; self.changed = changed; self.playlist = playlist; self.sha256 = sha256
        }

        init?(_ w: JSONValue?) {
            guard let o = w?.object, let g = o["size"]?.whole, let z = o["changed"]?.whole else { return nil }
            self.init(size: Int64(g), changed: Int64(z), playlist: o["playlist"]?.text ?? "", sha256: o["sha256"]?.text)
        }
    }

    func companionAudioTable() throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS companion_audio (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                variant INTEGER NOT NULL,
                source TEXT NOT NULL,
                path TEXT NOT NULL,
                size INTEGER NOT NULL,
                changed INTEGER NOT NULL,
                tech TEXT NOT NULL,
                snapshot TEXT NOT NULL,
                check_result TEXT,
                job INTEGER,
                created INTEGER NOT NULL,
                UNIQUE (source, path)
            );
            CREATE INDEX IF NOT EXISTS companion_audio_variant ON companion_audio (variant)
            """)
    }

    /// Current state of a variant's original (inside the lock).
    func companionAudioStatusNow(_ variant: Int64) throws -> CompanionAudioSource? {
        let s = try db.instruction("SELECT d.size, d.changed, f.playlist, d.sha256 FROM variant f JOIN file d ON d.id = f.place WHERE f.id = ?")
        s.bindTo(1, variant)
        guard try s.line() else { return nil }
        return CompanionAudioSource(size: s.number(0), changed: s.number(1), playlist: s.text(2), sha256: s.textOrNil(3))
    }

    struct CompanionAudioLine: Sendable {
        var id: Int64
        var variant: Int64
        var source: String
        var path: String
        var size: Int64
        var changed: Int64
        var tech: Tech
        var snapshot: CompanionAudioSource
        var check: [String: JSONValue]?
        var job: Int64?
        var identifier: String { Catalog.fileId(Catalog.companionAudioBase + id) }
    }

    private func companionAudioLines(_ location: String, _ value: Int64?) throws -> [CompanionAudioLine] {
        let s = try db.instruction("SELECT id, variant, source, path, size, changed, tech, snapshot, check_result, job FROM companion_audio \(location) ORDER BY id DESC")
        if let value { s.bindTo(1, value) }
        var r: [CompanionAudioLine] = []
        while try s.line() {
            guard let t = try? Self.fromJSON(Tech.self, s.text(6)), let q = try? Self.fromJSON(CompanionAudioSource.self, s.text(7)) else { continue }
            r.append(CompanionAudioLine(id: s.number(0), variant: s.number(1), source: s.text(2), path: s.text(3), size: s.number(4), changed: s.number(5),
                                     tech: t, snapshot: q, check: s.textOrNil(8).flatMap { try? Self.fromJSON([String: JSONValue].self, $0) },
                                     job: s.numberOrNil(9)))
        }
        return r
    }

    /// Entries that `companionAudioLines` has to skip because their JSON cannot be read (inside the lock): never
    /// silently, they are logged when the catalog is opened and reported as a finding of the source.
    func companionAudioUnreadable() throws -> [(id: Int64, variant: Int64, source: String, path: String)] {
        let s = try db.instruction("SELECT id, variant, source, path, tech, snapshot FROM companion_audio ORDER BY id")
        var r: [(id: Int64, variant: Int64, source: String, path: String)] = []
        while try s.line() {
            if (try? Self.fromJSON(Tech.self, s.text(4))) != nil, (try? Self.fromJSON(CompanionAudioSource.self, s.text(5))) != nil { continue }
            r.append((s.number(0), s.number(1), s.text(2), s.text(3)))
        }
        return r
    }

    /// The valid audio file of a variant (the newest), inside the lock. Valid: original unchanged and the file
    /// not missing at the last scan.
    func companionAudioValid(_ variant: Int64) throws -> CompanionAudioLine? {
        guard let now = try companionAudioStatusNow(variant) else { return nil }
        for z in try companionAudioLines("WHERE variant = ?", variant) where z.snapshot.matches(now) {
            let f = try db.instruction("SELECT 1 FROM file WHERE source = ? AND path = ? AND missing IS NOT NULL")
            f.bindTo(1, z.source); f.bindTo(2, z.path)
            if try f.line() { continue }
            return z
        }
        return nil
    }

    /// Tracks of the valid audio file for the variant's `tech.audio` (inside the lock).
    func companionAudioTracks(_ variant: Int64) throws -> [AudioTrack] {
        try companionAudioValid(variant)?.tech.audio ?? []
    }

    /// `GET /files/{id}` of an audio file (inside the lock).
    func companionAudioFile(_ n: Int64, reachable: [String: Bool]) throws -> File? {
        guard Self.isCompanionAudio(n), let z = try companionAudioLines("WHERE id = ?", n - Self.companionAudioBase).first else { return nil }
        let t = try db.instruction("SELECT title FROM variant WHERE id = ?")
        t.bindTo(1, z.variant)
        guard try t.line() else { return nil }
        let names = Dictionary(sources.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a })
        let place = Location(id: Self.placeId(n), sourceId: names[z.source] ?? "qu-?", path: z.path, size: z.size,
                              reachable: reachable[z.source] == true)
        var tech = z.tech
        tech.container = .mka
        return File(id: z.identifier, titleId: Self.titleId(t.number(0)), kind: .mka, role: .companionAudio, derivedFrom: Self.fileId(z.variant),
                     origin: .converter, label: "Companion audio E-AC-3", size: z.size, locations: [place], tech: tech)
    }

    /// Location of an audio file (stream).
    func companionAudioPlace(_ n: Int64) throws -> Place? {
        guard Self.isCompanionAudio(n) else { return nil }
        let z = try db.withLock { try companionAudioLines("WHERE id = ?", n - Self.companionAudioBase).first }
        guard let z else { return nil }
        return within(Place(id: n, source: z.source, path: z.path, size: UInt64(clamping: z.size), changed: z.changed,
                             fullPath: z.source + "/" + z.path, sourcePath: z.source))
    }

    // MARK: Job

    /// Should `convert_audio` become companion audio? Yes, unless `parameter.copy: true`, `companion_audio: false` or a
    /// target other than E-AC-3 (`target.audio: flac` stays the full copy as before).
    static func companionAudioRequested(_ a: JobCreation) -> Bool {
        guard a.kind == .convertAudio else { return false }
        if let z = a.target?.audio, z != .eac3 { return false }
        if let b = a.parameter?["companion_audio"]?.bool { return b }
        return a.parameter?["copy"]?.bool != true
    }

    /// Is this track, by its label, not the sound of the movie (commentary, audio description)? Discs do not label
    /// their tracks; there only the channel count tells (an audio description is usually stereo).
    static func isSupplementary(_ label: String?) -> Bool {
        guard let l = label?.lowercased() else { return false }
        return ["comment", "kommentar", "description", "descriptive", "impaired", "audiodeskription", "h\u{F6}rfilm"].contains { l.contains($0) }   // language-check: german-data
    }

    /// Tracks that need companion audio: DTS, DTS-HD, TrueHD whose language has no equivalent playable track
    /// (another track in the same language in a substitute codec with at least as many channels, at most 6 required).
    static func companionAudioAffected(_ t: Tech) -> [AudioTrack] {
        t.audio.filter { s in
            guard companionAudioCodecs.contains(s.codec), s.track < AudioTrack.firstCompanionTrack else { return false }
            let needed = min(s.channels ?? 6, 6)
            return !t.audio.contains { o in
                o.track != s.track && o.track < AudioTrack.firstCompanionTrack && companionAudioFallback.contains(o.codec) && o.language == s.language
                    && (o.channels ?? 2) >= needed && !isSupplementary(o.label)
            }
        }
    }

    /// Before `jobCreate`: tracks, their PIDs or positions, duration, state of the original and, for disc images, the parts
    /// of the title stream (PlayItems: bytes, IN, OUT, start, entry points) in `parameter`.
    func companionAudioPrepare(_ a: JobCreation) async throws -> JobCreation {
        let (variant, place, tech, snapshot) = try db.withLock { () throws -> (Int64, Place, Tech, CompanionAudioSource) in
            let (f, _, t) = try variantFor(a)
            guard !Self.isCompanionAudio(f) else { throw JobError.invalid(field: "file_id", message: Message("companion_audio_of_companion_audio")) }
            guard let o = try places("SELECT d.id, d.source, d.path, d.size, d.changed FROM file d JOIN variant f ON f.place = d.id WHERE f.id = ?", f).first,
                  let s = try companionAudioStatusNow(f) else {
                throw JobError.invalid(field: "file_id", message: Message("original_gone"))
            }
            return (f, o, t, s)
        }
        var p = a.parameter ?? [:]
        let discImage = [.iso, .img].contains(tech.container)
        // files only MKV: their time starts at 0, like that of the audio file (a loose M2TS starts at its first PTS)
        if !discImage, tech.container != .mkv {
            throw JobError.invalid(field: "file_id", message: Message("companion_audio_not_possible", ["reason": .text("only Blu-ray disc images and MKV")]))
        }
        if discImage, tech.playlist?.name.lowercased().hasSuffix(".mpls") != true {
            throw JobError.invalid(field: "file_id", message: Message("companion_audio_not_possible", ["reason": .text("only Blu-ray playlists, no DVD")]))
        }
        guard let a0 = a.target?.audio ?? .eac3 as AudioCodec?, a0 == .eac3 else {
            throw JobError.invalid(field: "target.audio", message: Message("companion_audio_only_eac3"))
        }
        // tracks
        var tracks: [AudioTrack]
        if let requested = p["tracks"] {
            guard let l = requested.list?.compactMap(\.whole), l.count == requested.list?.count, !l.isEmpty else {
                throw JobError.invalid(field: "parameter.tracks", message: Message("track_list"))
            }
            tracks = try l.map { n in
                guard let s = tech.audio.first(where: { $0.track == n }) else {
                    throw JobError.invalid(field: "parameter.tracks", message: Message("track_unknown", ["track": .whole(n)]))
                }
                return s
            }
            tracks = tracks.filter { $0.codec != .eac3 }
        } else {
            tracks = Self.companionAudioAffected(tech)
        }
        guard !tracks.isEmpty else { throw JobError.invalid(field: "parameter.tracks", message: Message("no_track_convert")) }
        guard let duration = tech.duration, duration > 0 else {
            throw JobError.invalid(field: "file_id", message: Message("companion_audio_not_possible", ["reason": .text("duration unknown")]))
        }
        p["companion_audio"] = .bool(true)
        p["copy"] = nil
        p["tracks"] = .list(tracks.map { .whole($0.track) })
        p["track_info"] = .list(tracks.map { s in
            var o: [String: JSONValue] = ["track": .whole(s.track), "codec": .text(s.codec.rawValue)]
            if let k = s.channels { o["channels"] = .whole(k) }
            if let l = s.language { o["language"] = .text(l) }
            if let b = s.label { o["label"] = .text(b) }
            if discImage { o["pid"] = .whole(s.track) } else if let i = tech.audio.firstIndex(where: { $0.track == s.track }) { o["index"] = .whole(i) }
            return .object(o)
        })
        p["duration"] = .number((duration * 1000).rounded() / 1000)
        p["source"] = snapshot.json
        if discImage, let playlist = tech.playlist {
            do { p["parts"] = try await Self.companionAudioParts(path: place.fullPath, playlist: playlist.name) } catch let f as JobError {
                throw f
            } catch {
                throw JobError.invalid(field: "file_id", message: Message("companion_audio_not_possible", ["reason": .text("\(error)")]))
            }
        }
        var r = a
        r.fileId = Self.fileId(variant)
        r.parameter = p
        r.target = ConversionTarget(container: .mka, audio: .eac3)
        return r
    }

    /// Parts of a playlist's title stream: per PlayItem the bytes in `/title-stream`, IN and OUT (90 kHz, clip time),
    /// start in the playlist and entry points (EP map of the video track, about every 30 s) as `[pts, byte]`.
    static func companionAudioParts(path: String, playlist name: String) async throws -> JSONValue {
        let files = try await DiscImageFiles.openFile(try await DiscImage.openFile(try LocalFile(path: path)))
        let disc = try await BlurayDisc.open(files)
        guard let pl = disc.playlists.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            throw JobError.invalid(field: "file_id", message: Message("playlist_unknown", ["playlist": .text(name)]))
        }
        let stream = try await TitleStream.bluray(files, disc, playlist: pl)
        var start: Int64 = 0
        var r: [JSONValue] = []
        for t in stream.parts {
            let one = Int64(t.inTime) * 2, off = Int64(t.outTime) * 2
            var markers: [JSONValue] = []
            if let ci = try await disc.clipInfo(t.clip),
               let video = ci.streams.first(where: { $0.kind == .video })?.pid ?? ci.entryPoints.keys.min(), let eps = ci.entryPoints[video] {
                var last: Int64?
                for ep in eps where last.map({ ep.pts - $0 >= 30 * 90_000 }) ?? true || ep == eps.last {
                    guard let b = t.situation(UInt64(ep.spn) * 192) else { continue }
                    markers.append(.list([.whole(Int(ep.pts)), .whole(Int(b))]))
                    last = ep.pts
                }
            }
            r.append(.object(["from": .whole(Int(t.from)), "to": .whole(Int(t.from + t.length)), "one": .whole(Int(one)), "off": .whole(Int(off)),
                              "start": .whole(Int(start)), "clip": .text(t.clip), "markers": .list(markers)]))
            start += off - one
        }
        return .list(r)
    }

    /// Name of the audio file next to the original: `<stem>.p<playlist>.eac3.mka` or `<stem>.eac3.mka`.
    static func companionAudioPath(original: String, playlist: String) -> String {
        var stem = original
        if let p = stem.lastIndex(of: "."), p > (stem.lastIndex(of: "/") ?? stem.startIndex) { stem = String(stem[..<p]) }
        let n = playlist.lowercased().hasSuffix(".mpls") ? Int(playlist.prefix { $0 != "." }) : nil
        return stem + (n.map { ".p\($0)" } ?? "") + ".eac3.mka"
    }

    /// Check the result: only E-AC-3, one track per requested track.
    static func companionAudioCheck(_ t: Tech, _ creation: JobCreation) -> Message? {
        let expected = creation.parameter?["tracks"]?.list?.count ?? 0
        guard t.video == nil, t.audio.count == expected, t.audio.allSatisfy({ $0.codec == .eac3 }) else {
            return Message("companion_audio_result", ["should": .whole(expected), "actual": .whole(t.audio.count)])
        }
        return nil
    }

    /// Register the audio file (already in place): tracks from 20001 on with `file_id` and `derived_from`.
    func companionAudioAccept(_ z: ResultTarget, _ e: TechnicalReader.Outcome, info: Posix.FileInfo, now: Int64) throws -> File {
        let n = try db.withLock { () throws -> Int64 in
            try db.transaction {
                let sources = z.creation.parameter?["track_info"]?.list ?? []
                let now0 = try companionAudioStatusNow(z.original)
                let snapshot = CompanionAudioSource(z.creation.parameter?["source"]) ?? now0 ?? CompanionAudioSource(size: 0, changed: 0, playlist: "", sha256: nil)
                let d = try db.instruction("""
                    INSERT INTO companion_audio (variant, source, path, size, changed, tech, snapshot, check_result, job, created)
                    VALUES (?, ?, ?, ?, ?, '{}', ?, ?, ?, ?)
                    ON CONFLICT (source, path) DO UPDATE SET variant = excluded.variant, size = excluded.size, changed = excluded.changed,
                        snapshot = excluded.snapshot, check_result = excluded.check_result, job = excluded.job, created = excluded.created
                    """)
                d.bindTo(1, z.original); d.bindTo(2, z.sourcePath); d.bindTo(3, z.path); d.bindTo(4, Int64(info.size)); d.bindTo(5, info.changed)
                d.bindTo(6, try Self.json(snapshot)); d.bindTo(7, try z.check.map { try Self.json($0) }); d.bindTo(8, z.job); d.bindTo(9, now)
                try d.done()
                let o = try db.instruction("SELECT id FROM companion_audio WHERE source = ? AND path = ?")
                o.bindTo(1, z.sourcePath); o.bindTo(2, z.path)
                _ = try o.line()
                let id = o.number(0)
                let identifier = Self.fileId(Self.companionAudioBase + id)
                var t = e.tech
                t.container = .mka
                t.audio = t.audio.enumerated().map { k, s in
                    let q = k < sources.count ? sources[k].object : nil
                    let name = q?["label"]?.text ?? q?["codec"]?.text.map { ($0 == "dtshd" ? "DTS-HD" : $0 == "truehd" ? "TrueHD" : $0.uppercased()) }
                    return AudioTrack(track: AudioTrack.firstCompanionTrack + k, codec: s.codec, channels: s.channels,
                                     language: q?["language"]?.text ?? s.language,
                                     label: (name.map { $0 + " " } ?? "") + "(companion audio E-AC-3)",
                                     fileId: identifier, derivedFrom: q?["track"]?.whole)
                }
                let u = try db.instruction("UPDATE companion_audio SET tech = ? WHERE id = ?")
                u.bindTo(1, try Self.json(t)); u.bindTo(2, id)
                try u.done()
                // result: the audio file and the summary of the self-check
                let a = try db.instruction("UPDATE job SET result = ?, result_target = NULL, result_info = ?, message = 'Result accepted', message_code = NULL, message_values = NULL WHERE id = ?")
                a.bindTo(1, Self.companionAudioBase + id)
                a.bindTo(2, try z.check.map { try Self.json(Job.Outcome(check: $0)) })
                a.bindTo(3, z.job)
                try a.done()
                return Self.companionAudioBase + id
            }
        }
        forget(title: [z.title])
        events?.sendMessage(.titleChanged, ["title_id": .text(Self.titleId(z.title))])
        if let a = try job(z.job) { report(a) }
        let reachable = reachability()
        guard let d = try db.withLock({ try companionAudioFile(n, reachable: reachable) }) else { throw JobError.notFound }
        return d
    }

    /// Audio files that are no longer valid (original changed or gone): the file stays where it is and is reported as
    /// orphaned (like a sidecar without a file). `variant` nil: the variant no longer exists.
    struct CompanionAudioOrphaned: Sendable, Equatable { var identifier: String; var source: String; var path: String; var variant: String?; var reason: String }

    func companionAudioOrphaned() throws -> [CompanionAudioOrphaned] {
        try db.withLock {
            var r: [CompanionAudioOrphaned] = []
            for z in try companionAudioUnreadable() {
                r.append(.init(identifier: Self.fileId(Self.companionAudioBase + z.id), source: z.source, path: z.path,
                               variant: Self.fileId(z.variant), reason: "unreadable"))
            }
            var valid: [Int64: Int64] = [:]
            for z in try companionAudioLines("", nil) {
                guard let now = try companionAudioStatusNow(z.variant) else {
                    r.append(.init(identifier: z.identifier, source: z.source, path: z.path, variant: nil, reason: "variant_gone")); continue
                }
                if !z.snapshot.matches(now) {
                    r.append(.init(identifier: z.identifier, source: z.source, path: z.path, variant: Self.fileId(z.variant), reason: "original_changed"))
                } else if valid[z.variant] != nil {
                    r.append(.init(identifier: z.identifier, source: z.source, path: z.path, variant: Self.fileId(z.variant), reason: "replaced"))
                } else {
                    valid[z.variant] = z.id
                }
            }
            return r.sorted { $0.path < $1.path }
        }
    }
}
