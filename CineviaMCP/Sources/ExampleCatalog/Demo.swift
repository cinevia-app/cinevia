import CineviaProtocol
import Foundation

/// Demo catalog (`mcp-example-server --demo <folder> --test-media <folder>`): titles, series and progress from
/// `<folder>/catalog.json` instead of the example data, posters from `<folder>/poster/<title-id>.png`. Each variant
/// borrows bytes, tech info and chapters from a test medium (`"medium"`), so that it is really playable.
/// Meant for demos and store screenshots of the clients; the content (made-up titles) is up to the client.
///
/// ```json
/// {"name": "Library", "source": "Demo library",
///  "title": [{"id": "tit-2001", "title": "The Lighthouse", "year": 2021, "runtime": 5940, "medium": "h264-1080p23976-sdr",
///             "status": "confirmed", "content": "…", "director": ["…"], "genres": ["Drama"],
///             "description": "…", "genre_ids": ["Q130232"], "cast": ["…"], "fsk": 12, "releaseDate": "2021-05-01",
///             "en": {"description": "…", "content": "…", "genres": ["drama film"], "episodeTitle": "…"},
///             "series": {"title": "…", "season": 1, "episode": 2, "episodeTitle": "…"},
///             "evidence": [{"field": "title", "source": "filename", "value": "…", "matches": true}]}],
///  "progressUpdates": [{"title": "tit-2001", "position": 2400, "watched": false, "before_minutes": 30}]}
/// ```
/// Per title optionally `"bitmapSubtitle": [{"track": 3, "format": "pgs", "language": "ger"}]` (server session 48): bitmap
/// tracks for `recognize_subtitles` with `--converter-demo`. Backdrops live in `<folder>/backdrop/<title-id>.png`
/// (`CineviaMCP/scripts/demo-backdrop.py`); `images.backdrop` is set only for titles that have the file.
///
/// Poster from the candidate image as on the server (server session 61): a title without `poster/<title-id>.png` with
/// `"wikidata_id"` or `"tmdb_id"` and status `suggestion` or `confirmed` shows the image of the candidate with
/// the same identifier (`candidates/<candidate>.png`); `images.poster_origin` is then `candidate`. The candidate carries
/// the image attribution in `catalog.json`:
/// `{"wikidata_id": "Q1", "title": "…", "image_attribution": {"source": "commons", "page": "https://…", "license": "CC BY-SA 4.0",
///   "license_url": "https://…", "author": "…"}}`. With `poster/<title-id>.png` the origin is `lookup`.
///
/// Image from the film (server session 64): `<folder>/thumbnail/<title-id>.png` (landscape) stands in for the poster when
/// there is no `poster/<title-id>.png`, ahead of the candidate image; `images.poster_origin` is `thumbnail`, the attribution
/// `{"source": "converter"}`. `"poster_reason": "image_photo"` on the title shows up as `images.poster_reason` as long as it
/// has no poster (on the server: the candidate's image is a photo, not a poster).
///
/// Since server session 68, evidence takes `comparison_source`, `comparison_value`, `tolerance`, `hint_code` and
/// `hint_values` (runtime hints as on the server); `"not_readable": n` at the top level sets `unreadable` of the demo source.
/// ```
/// ```
/// `runtime` replaces the duration of the test medium in tech info and progress (display); what plays is the short
/// test medium. Without `status`, `confirmed` applies.
public struct Demo: Sendable {
    public var title: [Catalog.Entry]
    public var files: [File]
    public var progressUpdates: [PlaybackProgress]
    public var source: Source
    public var local: [String: String]
    public var chapters: [String: [ChapterInfo]]
    public var posterFolder: String
    public var name: String
    public var candidates: [String: [CheckItem.Candidate]]
    /// Image attribution per candidate (identifier as in the path: Wikidata ID or `tmdb-<id>`), from `image_attribution`.
    public var imageAttributions: [String: ImageAttribution] = [:]
    /// `poster_reason` per title (server session 64): why a title without a poster has none.
    public var posterReasons: [String: String] = [:]
    /// `backdrop_attribution` per title (server session 66): attribution of the landscape image, if the file exists.
    public var backgroundAttributions: [String: ImageAttribution] = [:]
    public var same: [Same]
    public var pairingPermissions: [Permission]?

    /// Group of identical movies (`"same": [{"title": ["tit-2006", "tit-2008"], "tmdb_id": 1, "reason": "…"}]`)
    public struct Same: Sendable, Decodable {
        public var title: [String]
        public var tmdb_id: Int?
        public var reason: String
    }

    struct Input: Decodable {
        struct T: Decodable {
            var id: String
            var title: String
            var originalTitle: String?
            var year: Int?
            var runtime: Double?
            var medium: String
            var status: String?
            var content: String?
            var director: [String]?
            var genres: [String]?
            var description: String?
            var genre_ids: [String]?
            var cast: [String]?
            var fsk: Int?
            var releaseDate: String?
            var en: En?
            var series: S?
            var evidence: [B]?
            var candidates: [K]?
            /// Identifier of the matched movie; the candidate with the same one lends the title its image as poster.
            var wikidata_id: String?
            var tmdb_id: Int?
            /// As on the server since session 64: the candidate has an image that is not a poster (`image_photo`,
            /// `image_unrelated`, `image_unchecked`). Shows up as `images.poster_reason` as long as the title has no poster.
            var poster_reason: String?
            /// Attribution of the backdrop (`backdrop/<title-id>.png`), like `image_attribution` of a candidate.
            var backdrop_attribution: ImageAttribution?
            /// Bitmap tracks (PGS, VobSub) in addition to the test medium's tech info, so that `recognize_subtitles` has
            /// something to recognize in the demo (the MKV test media have none): `[{"track": 3, "format": "pgs", "language": "ger"}]`.
            /// Only in the track list; the example server does not deliver images.
            var bitmapSubtitle: [U]?
        }
        /// Candidate as in the protocol, plus `image_attribution` (the protocol has the attribution only on the title's poster).
        struct K: Decodable {
            var candidate: CheckItem.Candidate
            var attribution: ImageAttribution?
            enum LookupKey: String, CodingKey { case attribution = "image_attribution" }
            init(from decoder: Decoder) throws {
                candidate = try CheckItem.Candidate(from: decoder)
                attribution = try decoder.container(keyedBy: LookupKey.self).decodeIfPresent(ImageAttribution.self, forKey: .attribution)
            }
        }
        struct U: Decodable { var track: Int, format: String, language: String? }
        struct S: Decodable { var title: String, season: Int, episode: Int, episodeTitle: String? }
        struct En: Decodable { var description: String?, content: String?, genres: [String]?, episodeTitle: String? }
        /// Evidence as in the protocol; `value` and `comparison_value` as text or number. Since server session 68 also
        /// `hint_code`/`hint_values` (such as `runtime_other_variant`, `runtime_parts`): the text comes from the
        /// message catalog template, as on the server.
        struct B: Decodable {
            var field: String, source: String, value: JSONValue, matches: Bool?
            var comparison_source: String?, comparison_value: JSONValue?, tolerance: Double?
            var hint_code: String?, hint_values: [String: JSONValue]?
        }
        struct F: Decodable { var title: String, position: Double, watched: Bool?, before_minutes: Int? }
        var name: String?
        var source: String?
        var title: [T]
        var progressUpdates: [F]?
        var same: [Same]?
        var pairing_permissions: [String]?
        /// `unreadable` of the demo source (server session 68): this many files the server may not read. Only for
        /// the display in `GET /sources`; stream and HLS of the demo stay readable.
        var not_readable: Int?
    }

    public enum Problem: Error, CustomStringConvertible {
        case mediumMissing(title: String, medium: String)
        public var description: String {
            switch self {
            case .mediumMissing(let t, let m): "\(t): test medium \(m) missing (check/test-media.sh, --test-media)"  // language-check: german-data (path)
            }
        }
    }

    public static let sourceId = "qu-demo"

    public static func load(folder: String, testMedia: [TestMedium]) throws -> Demo {
        let url = URL(fileURLWithPath: folder)
        let e = try JSONDecoder().decode(Input.self, from: Data(contentsOf: url.appendingPathComponent("catalog.json")))
        let media = Dictionary(testMedia.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var title: [Catalog.Entry] = [], files: [File] = []
        var local: [String: String] = [:], chapters: [String: [ChapterInfo]] = [:]
        var candidates: [String: [CheckItem.Candidate]] = [:]
        var imageAttributions: [String: ImageAttribution] = [:]
        var posterReasons: [String: String] = [:]
        var backgroundAttributions: [String: ImageAttribution] = [:]
        for t in e.title {
            guard let m = media[t.medium] else { throw Problem.mediumMissing(title: t.id, medium: t.medium) }
            let did = t.id.replacingOccurrences(of: "tit-", with: "dat-")
            var d = m.file
            d.id = did
            d.titleId = t.id
            d.label = m.file.tech.video.map { "\($0.height)\($0.interlaced == true ? "i" : "p") \(m.file.kind.rawValue.uppercased())" }
            d.locations = d.locations.map { o in
                var o = o
                o.id = t.id.replacingOccurrences(of: "tit-", with: "so-")
                o.sourceId = sourceId
                o.path = t.title + "." + Path.suffix(m.path)
                return o
            }
            if let l = t.runtime { d.tech.duration = l }
            // Do not show the test media labels ("AC3 test tone")
            d.tech.audio = d.tech.audio.map { var a = $0; a.label = nil; return a }
            for u in t.bitmapSubtitle ?? [] where !d.tech.subtitles.contains(where: { $0.track == u.track }) {
                d.tech.subtitles.append(SubtitleTrack(track: u.track, format: SubtitleFormat(rawValue: u.format), language: u.language,
                                                           forced: false, offered: ["raw"]))
            }
            files.append(d)
            local[did] = m.path
            chapters[did] = m.chapters
            if let g = t.poster_reason { posterReasons[t.id] = g }
            if let h = t.backdrop_attribution { backgroundAttributions[t.id] = h }
            if let k = t.candidates {
                candidates[t.id] = k.map(\.candidate)
                for x in k { if let n = x.attribution, let identifier = Catalog.candidateId(x.candidate) { imageAttributions[identifier] = n } }
            }
            let evidence = (t.evidence ?? []).map { b in
                Evidence(field: EvidenceField(rawValue: b.field), source: Origin(rawValue: b.source), value: b.value,
                      comparisonSource: b.comparison_source.map { Origin(rawValue: $0) }, comparisonValue: b.comparison_value,
                      tolerance: b.tolerance, matches: b.matches, hint: b.hint_code.map { Message($0, b.hint_values ?? [:]) })
            }
            let series = t.series.map { SeriesReference(title: $0.title, season: $0.season, episode: $0.episode, episodeTitle: $0.episodeTitle) }
            // Episodes are named as on the server: "Series S01E02"
            func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
            let name = t.series.map { "\($0.title) S\(two($0.season))E\(two($0.episode))" } ?? t.title
            // Episodes without a year in the identity (as on the server); the season's year is only in the catalog
            let identity = Identity(tmdbId: t.tmdb_id, wikidataId: t.wikidata_id, title: name, originalTitle: t.originalTitle, year: t.series == nil ? t.year : nil, runtimeExpected: t.runtime,
                                        series: series, status: MatchStatus(rawValue: t.status ?? "confirmed"),
                                        evidence: evidence, origin: evidence.first?.source ?? .filename)
            let has = t.content != nil || t.director != nil || t.genres != nil || t.description != nil || t.cast != nil || t.fsk != nil
            func record(_ en: Bool) -> Title.Metadata {
                Title.Metadata(director: t.director, genres: en ? (t.en?.genres ?? t.genres) : t.genres, content: en ? (t.en?.content ?? t.content) : t.content,
                                textLanguage: en ? "eng" : "ger", description: en ? (t.en?.description ?? t.description) : t.description,
                                genreIds: t.genre_ids, runtime: t.runtime, releaseDate: t.releaseDate ?? t.year.map(String.init),
                                cast: t.cast.map { Array($0.prefix(10)) }, originalTitle: t.originalTitle, fsk: t.fsk,
                                episodeTitle: en ? (t.en?.episodeTitle ?? t.series?.episodeTitle) : t.series?.episodeTitle, sources: ["demo"])
            }
            title.append(Catalog.Entry(id: t.id, kind: series == nil ? .movie : .episode, identity: identity,
                                         variants: [did], metadata: has ? record(false) : nil, metadataEn: has && t.en != nil ? record(true) : nil))
        }
        let now = Date()
        let progressUpdates = (e.progressUpdates ?? []).compactMap { f -> PlaybackProgress? in
            guard let d = files.first(where: { $0.titleId == f.title }) else { return nil }
            let time = now.addingTimeInterval(-60 * Double(f.before_minutes ?? 60)).formatted(.iso8601)
            return PlaybackProgress(titleId: f.title, fileId: d.id, position: f.position, duration: d.tech.duration,
                               watched: f.watched ?? false, changedAt: time, deviceId: nil)
        }
        var source = Source(id: sourceId, name: e.source ?? "Demo", kind: .local, root: folder, reachable: true,
                            lastScanned: ExampleData.snapshot, files: files.count)
        if let n = e.not_readable, n > 0 { source.unreadable = n }
        return Demo(title: title, files: files, progressUpdates: progressUpdates, source: source, local: local, chapters: chapters,
                    posterFolder: url.appendingPathComponent("poster").path, name: e.name ?? "Demo",
                    candidates: candidates, imageAttributions: imageAttributions, posterReasons: posterReasons, backgroundAttributions: backgroundAttributions, same: e.same ?? [], pairingPermissions: e.pairing_permissions?.map { Permission(rawValue: $0) })
    }
}
