import CineviaMCP
import CineviaProtocol
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public typealias W = ToolData

/// In-memory catalog. All changes go through this actor; `observe` reports the
/// affected resource URIs (for notifications/resources/updated). Inputs and outputs are the
/// types from CineviaProtocol.
public actor Catalog {
    /// Stored title: variants only as IDs (the files live in `files`).
    public struct Entry: Sendable {
        public var id: String
        public var kind: TitleKind
        public var identity: Identity
        public var variants: [String]
        /// Enriched metadata in de (example data: demo metadata; demo catalog: from catalog.json).
        public var metadata: Title.Metadata? = nil
        /// The same metadata in en (`language=en`); if missing, the German one applies.
        public var metadataEn: Title.Metadata? = nil

        public init(id: String, kind: TitleKind, identity: Identity, variants: [String], metadata: Title.Metadata? = nil,
                    metadataEn: Title.Metadata? = nil) {
            self.id = id
            self.kind = kind
            self.identity = identity
            self.variants = variants
            self.metadata = metadata
            self.metadataEn = metadataEn
        }
    }

    var existing: [String: Entry]
    var order: [String]
    var files: [String: File]
    var sources: [Source]
    /// Orphaned sidecars per source (server session 20): in the example a DVD without a disc image whose title
    /// is no longer in the catalog; `cleanup` removes them (without files, only in memory).
    /// Titles whose file is being copied right now (`available_reason: being_copied`); empty in the example data.
    public var beingCopied = Set<String>()
    var orphaned: [String: [OrphanedSidecar]] = ["qu-raid-zuhause": [OrphanedSidecar(
        path: "dvd/Old Recording (1999).iso", kind: .iso, size: 7_400_000_000,
        title: [.init(id: "tit-9001", title: "Old Recording", year: 1999, inCatalog: false)])]]
    var devices: [Device]
    var progressUpdates: [String: PlaybackProgress]
    /// Audio and subtitle offset per file (`/files/{id}/offset`, Offset.swift)
    var offsets: [String: Offset] = [:]
    var jobs: [Job]
    /// `GET/PATCH /settings` in memory (Settings.swift); without night window and limits in job assignment.
    var settingsValues = ServerSettings(origin: Catalog.settingsStandard, tmdbKeySet: false)
    /// End of the "ingest" at startup, for `ingest` in `GET /settings` (server session 48): the example server
    /// ingests nothing; it reports a finished run without tech info, like a server after startup without changes.
    let started = now()
    /// Simulated converter for `recognize_subtitles` (Detect.swift); nil = none (default).
    var converterDemo: ConverterDemo?
    /// Recognized subtitle files per file (result of `recognize_subtitles`, only in memory).
    var detected: [String: [SubtitleFiles.Entry]] = [:]
    /// Starts above the IDs of the example data (job-0001, job-0002).
    var counter = 10
    // Events (Events.swift)
    var eventLog: [Event] = []
    var eventNumber = 18_000
    var subscribers: [Int: @Sendable (Event) -> Void] = [:]
    var subscriberNumber = 0
    var connections: [String: Int] = [:]
    /// Version per title for ETag and If-Match.
    var versions: [String: Int] = [:]
    /// Assigned jobs: editor and deadline expiry.
    var assignments: [String: (editor: String, deadline: Date)] = [:]
    /// Receipt confirmation (server session 52): job -> time by which the converter's first report with
    /// `confirm_receipt` must arrive; job -> editor it was taken away from for lack of confirmation.
    var confirmTo: [String: Date] = [:]
    var revoked: [String: String] = [:]
    /// Seconds for the confirmation (like the server: 5); tests set shorter ones.
    public var receiptDeadline: Double = 5
    public func receiptDeadlineSet(_ s: Double) { receiptDeadline = s }
    /// Job -> accepted result from `PUT /jobs/{id}/result`.
    var results: [String: String] = [:]
    /// Check reports per title (CheckReports.swift).
    var reports: [String: [CheckReport]] = ExampleData.checkReports
    var observer: [@Sendable ([String]) -> Void] = []
    /// Pause per scan step (tests set 0).
    let scanStep: Duration
    /// Test media (TestMedia.swift): file ID -> path on disk, and chapters from the expected values.
    var local: [String: String] = [:]
    var testChapter: [String: [ChapterInfo]] = [:]
    /// Demo catalog: folder with `<title-id>.png` for `GET /titles/{id}/images/poster`.
    var posterFolder: String?
    /// Candidates per title for the check list (demo catalog)
    var candidates: [String: [CheckItem.Candidate]] = [:]
    /// Image attribution per candidate identifier (demo catalog, `image_attribution`)
    var imageAttributions: [String: ImageAttribution] = [:]
    /// Demo: `poster_reason` per title without a poster (`"poster_reason": "image_photo"` in `catalog.json`).
    var posterReasons: [String: String] = [:]
    /// Demo: backdrop attribution per title (`"backdrop_attribution"` in `catalog.json`).
    var backgroundAttributions: [String: ImageAttribution] = [:]
    /// Groups of identical movies for `duplicates` of the check list (demo catalog); decided ones drop out
    var sameGroups: [Demo.Same] = []
    /// Normalized search fields per title (load test offen.md 56: without this cache 1.3 s per search at 10,000 titles)
    var searchMemory: [String: (key: String, data: SearchData)] = [:]
    /// Lists per account ("list|account" -> title -> time), only in memory (`List.swift`).
    var lists: [String: [String: Timestamp]] = [:]
    /// Permissions of newly paired devices (demo: `pairing_permissions`); otherwise read, play, control
    public var pairingPermissions: [Permission]?
    /// Name in `GET /server` (demo catalog: `"name"` in catalog.json)
    public var servername = "Example server"

    /// `testMedia`: titles from `check/test-media/` in addition to the example data (TestMedia.load).  // language-check: german-data (path)
    /// `additional`: further titles appended (load test, Synthetic.swift).
    public init(scanStep: Duration = .milliseconds(400), testMedia: [TestMedium] = [], additional: [Entry] = []) {
        existing = Dictionary(uniqueKeysWithValues: (ExampleData.title + testMedia.map(\.title) + additional).map { ($0.id, $0) })
        order = ExampleData.title.map(\.id) + testMedia.map(\.title.id) + additional.map(\.id)
        files = Dictionary(uniqueKeysWithValues: (ExampleData.files + testMedia.map(\.file)).map { ($0.id, $0) })
        sources = ExampleData.sources
        if let folder = testMedia.first.map({ Path.folder($0.path) }) {
            sources.append(TestMedia.source(folder, count: testMedia.count))
        }
        devices = ExampleData.devices
        progressUpdates = Dictionary(uniqueKeysWithValues: ExampleData.progressUpdates.map { ($0.titleId, $0) })
        jobs = ExampleData.jobs
        self.scanStep = scanStep
        for m in testMedia {
            local[m.file.id] = m.path
            testChapter[m.file.id] = m.chapters
        }
    }

    /// Only the demo catalog (Demo.swift): no example data, no jobs, one source.
    public init(scanStep: Duration = .milliseconds(400), demo: Demo) {
        existing = Dictionary(uniqueKeysWithValues: demo.title.map { ($0.id, $0) })
        order = demo.title.map(\.id)
        files = Dictionary(uniqueKeysWithValues: demo.files.map { ($0.id, $0) })
        sources = [demo.source]
        devices = []
        progressUpdates = Dictionary(demo.progressUpdates.map { ($0.titleId, $0) }, uniquingKeysWith: { a, _ in a })
        jobs = []
        reports = [:]
        self.scanStep = scanStep
        local = demo.local
        testChapter = demo.chapters
        posterFolder = demo.posterFolder
        candidates = demo.candidates
        imageAttributions = demo.imageAttributions
        posterReasons = demo.posterReasons
        backgroundAttributions = demo.backgroundAttributions
        sameGroups = demo.same
        pairingPermissions = demo.pairingPermissions
        servername = demo.name
    }

    /// PNG of the poster if the demo catalog has one; otherwise, as on the server, the image of the matched candidate.
    public func poster(_ id: String) -> Data? {
        guard let o = posterFolder, existing[id] != nil else { return nil }
        return FileManager.default.contents(atPath: Path.extra(o, "\(id).png"))
            ?? thumbnailPath(id).flatMap { FileManager.default.contents(atPath: $0) }
            ?? posterCandidate(id).flatMap { FileManager.default.contents(atPath: $0.path) }
    }

    /// Demo catalog: image from the film (on the server from the converter, job `thumbnail`) from
    /// `<folder>/thumbnail/<title-id>.png` (next to `poster/`, landscape). As on the server, it stands in for the poster
    /// after the poster file and before the candidate image; `images.poster_origin` is then `thumbnail` (server session 64,
    /// app finding 19: without such a title, "image from the film" could not be checked in the client).
    private func thumbnailPath(_ id: String) -> String? {
        guard let o = posterFolder, existing[id] != nil else { return nil }
        return Path.extra(Path.extra(Path.folder(o), "thumbnail"), "\(id).png")
    }

    /// Candidate whose image stands in for a missing poster (server rule since session 60): only for `suggestion`
    /// and `confirmed`, only the matched candidate (same Wikidata ID, without one the same TMDB ID), only with an image.
    func posterCandidate(_ id: String) -> (identifier: String, path: String)? {
        guard let i = existing[id]?.identity, i.status == .suggestion || i.status == .confirmed else { return nil }
        let k = candidates[id]?.first { k in
            if let w = i.wikidataId { return k.wikidataId == w }
            if let t = i.tmdbId { return k.tmdbId == t }
            return false
        }
        guard let k, let identifier = Self.candidateId(k), let p = candidateImagePath(identifier), FileManager.default.fileExists(atPath: p) else { return nil }
        return (identifier, p)
    }

    /// Demo catalog: landscape image from `<folder>/backdrop/<title-id>.png` (next to `poster/`).
    public func backdrop(_ id: String) -> Data? {
        guard let p = backgroundPath(id) else { return nil }
        return FileManager.default.contents(atPath: p)
    }

    /// Demo catalog: <folder>/logo/<title-id>.png (server session 73, like `GET /titles/{id}/images/logo` on the server).
    public func logo(_ id: String) -> Data? {
        guard let p = logoPath(id) else { return nil }
        return FileManager.default.contents(atPath: p)
    }

    private func logoPath(_ id: String) -> String? {
        guard let o = posterFolder, existing[id] != nil else { return nil }
        return Path.extra(Path.extra(Path.folder(o), "logo"), "\(id).png")
    }

    private func backgroundPath(_ id: String) -> String? {
        guard let o = posterFolder, existing[id] != nil else { return nil }
        return Path.extra(Path.extra(Path.folder(o), "backdrop"), "\(id).png")
    }

    /// Identifier of a candidate in the path, as on the server: the Wikidata ID, otherwise `tmdb-<id>`.
    static func candidateId(_ k: CheckItem.Candidate) -> String? { k.wikidataId ?? k.tmdbId.map { "tmdb-\($0)" } }

    /// Demo catalog: image of a candidate from `<folder>/candidates/<candidate>.png` (next to `poster/`).
    private func candidateImagePath(_ identifier: String) -> String? {
        guard let o = posterFolder, !identifier.contains("/"), !identifier.hasPrefix(".") else { return nil }
        return Path.extra(Path.extra(Path.folder(o), "candidates"), "\(identifier).png")
    }

    public enum CandidateImage: Sendable { case unknown, without, png(Data) }

    /// `GET /titles/{id}/candidates/{candidate}/image` (server session 54): only candidates of the title.
    public func candidateImage(_ titleID: String, _ identifier: String) -> CandidateImage {
        guard existing[titleID] != nil, candidates[titleID]?.contains(where: { Self.candidateId($0) == identifier }) == true else { return .unknown }
        return candidateImagePath(identifier).flatMap { FileManager.default.contents(atPath: $0) }.map(CandidateImage.png) ?? .without
    }

    /// Candidates with `image` if the demo has one and `catalog.json` names none (as on the server, only if one exists).
    func candidatesWithImage(_ titleID: String) -> [CheckItem.Candidate]? {
        candidates[titleID]?.map { k in
            var k = k
            if k.image == nil, let identifier = Self.candidateId(k), let p = candidateImagePath(identifier), FileManager.default.fileExists(atPath: p) {
                k.image = "/api/v2/titles/\(titleID)/candidates/\(identifier)/image"
            }
            return k
        }
    }

    /// Only name images that exist (app session: poster without a demo folder returned 404).
    func images(_ id: String) -> Title.Images? {
        func present(_ p: String?) -> Bool { p.map { FileManager.default.fileExists(atPath: $0) } ?? false }
        let poster = posterFolder.map { Path.extra($0, "\(id).png") }
        var b = Title.Images(backdrop: present(backgroundPath(id)) ? "/api/v2/titles/\(id)/images/backdrop" : nil)
        if b.backdrop != nil { b.backdropAttribution = backgroundAttributions[id]; b.backdropOrigin = "lookup" }
        if present(logoPath(id)) { b.logo = "/api/v2/titles/\(id)/images/logo" }
        // Origin only with a poster; the attribution belongs to the candidate image (the demo poster is self-made)
        if present(poster) {
            b.poster = "/api/v2/titles/\(id)/images/poster"
            b.posterOrigin = "lookup"
        } else if present(thumbnailPath(id)) {
            b.poster = "/api/v2/titles/\(id)/images/poster"
            b.posterOrigin = "thumbnail"
            b.posterAttribution = ImageAttribution(source: "converter")
        } else if let k = posterCandidate(id) {
            b.poster = "/api/v2/titles/\(id)/images/poster"
            b.posterOrigin = "candidate"
            b.posterAttribution = imageAttributions[k.identifier]
        } else if let g = posterReasons[id] {
            // as on the server since session 64: the candidate image is not usable as a poster
            b.posterReason = g
        }
        return b.poster == nil && b.backdrop == nil && b.posterReason == nil && b.logo == nil ? nil : b
    }

    // MARK: Progress (REST /progress/{title})

    public enum ProgressResult: Sendable {
        case saved(PlaybackProgress), stale(PlaybackProgress), titleUnknown
    }

    public func progress(_ title: String) -> PlaybackProgress? { progressUpdates[title] }

    /// F3: a stored entry with a more recent `changed_at` wins (409 with `current`).
    public func setProgress(_ title: String, _ m: ProgressMessage, device: String?) -> ProgressResult {
        guard existing[title] != nil else { return .titleUnknown }
        if let old = progressUpdates[title], old.changedAt > m.changedAt { return .stale(old) }
        let duration = m.duration ?? progressUpdates[title]?.duration
        let f = PlaybackProgress(titleId: title, fileId: m.fileId, position: max(0, m.position), duration: duration,
                            watched: m.watched ?? duration.map { m.position >= 0.92 * $0 } ?? false, changedAt: m.changedAt, deviceId: device)
        progressUpdates[title] = f
        return .saved(f)
    }

    public func deleteProgress(_ title: String) { progressUpdates[title] = nil }

    /// All progress entries, most recently changed first (ISO 8601 timestamps sort correctly as text)
    public func allProgressUpdates() -> [PlaybackProgress] {
        progressUpdates.values.sorted { ($0.changedAt, $0.titleId) > ($1.changedAt, $1.titleId) }
    }

    /// Path on disk if the file is a test medium; otherwise the server delivers a fixed byte pattern.
    public func localPath(_ id: String) -> String? { local[id] }

    /// Chapters: for a test medium from the expected values, otherwise evenly over the duration (like the `chapters` command).
    public func chapters(_ id: String) -> [ChapterInfo]? {
        if let k = testChapter[id] { return k }
        guard let d = files[id] else { return nil }
        let n = d.tech.chapterCount ?? 0, duration = d.tech.duration ?? 0
        return (0..<n).map { ChapterInfo(number: $0 + 1, start: (duration / Double(n) * Double($0)).rounded(), title: "Chapter \($0 + 1)") }
    }

    public func observe(_ f: @escaping @Sendable ([String]) -> Void) { observer.append(f) }

    func changed(_ uris: [String]) { for b in observer { b(uris) } }

    func newID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)-\(Self.digits(counter, 4))"
    }

    static func digits(_ n: Int, _ positions: Int) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, positions - s.count)) + s
    }

    // MARK: Reading

    public var allTitle: [Entry] { order.compactMap { existing[$0] } }

    func item(_ id: String) throws -> Entry {
        guard let t = existing[id] else { throw ToolError("Title \(id) does not exist. Use search_titles to find the ID.") }
        return t
    }

    func variants(_ t: Entry) -> [File] { t.variants.compactMap { files[$0] } }

    func available(_ t: Entry) -> Bool {
        !beingCopied.contains(t.id)
            && variants(t).contains { d in d.locations.contains { so in so.reachable && source(so.sourceId)?.reachable == true } }
    }

    func source(_ id: String) -> Source? { sources.first { $0.id == id } }

    func short(_ t: Entry, relevance: Double? = nil, language: String = "de") -> TitleSummary {
        let i = t.identity
        var k = TitleSummary(id: t.id, kind: t.kind, title: i.title, originalTitle: i.originalTitle, year: year(t), status: i.status,
                          series: i.series, runtimeExpected: i.runtimeExpected, poster: images(t.id)?.poster,
                          tmdbId: i.tmdbId, relevance: relevance, available: available(t),
                          genres: genreDisplay(t, language: language), runtime: runtime(t))
        let b = images(t.id)
        k.posterOrigin = k.poster == nil ? nil : b?.posterOrigin
        // as on the server since session 73: landscape image and logo for the home screen
        k.backdrop = b?.backdrop
        k.backdropOrigin = b?.backdropOrigin
        k.logo = b?.logo
        k.conversion = conversion(t)
        if !k.available { k.availableReason = availableReason(t) }
        return k
    }

    /// As on the server: `being_copied` (title in `beingCopied`), `source_unreachable` (no source
    /// of a location reachable), otherwise `disc_image_missing` (source there, location not).
    func availableReason(_ t: Entry) -> String {
        if beingCopied.contains(t.id) { return "being_copied" }
        let places = variants(t).flatMap(\.locations)
        return places.contains { source($0.sourceId)?.reachable == true } ? "disc_image_missing" : "source_unreachable"
    }

    /// As on the server: DVD original (`iso`/`img` with MPEG-2), converted variant (H.264) or an open
    /// `convert_video` job of this title; nil without a DVD variant.
    func conversion(_ t: Entry) -> ConversionStatus? {
        let f = variants(t)
        if f.contains(where: { $0.role == .conversion && $0.tech.video?.codec == .h264 }) { return .done }
        let open = jobs.filter { $0.kind == .convertVideo && $0.titleId == t.id && [.waiting, .running].contains($0.status) }
        if open.contains(where: { $0.status == .running }) { return .running }
        if !open.isEmpty { return .waiting }
        let dvd = f.contains { (d: File) -> Bool in
            guard d.role == .original, d.kind == .iso || d.kind == .img else { return false }
            return d.tech.video?.codec == .mpeg2
        }
        return dvd ? .possible : nil
    }

    func full(_ t: Entry, language: String = "de") -> Title {
        Title(id: t.id, kind: t.kind, identity: t.identity, variants: variants(t),
              images: images(t.id), metadata: metadata(t, language: language), lastCheck: lastCheck(t.id))
    }

    // MARK: Search

    static func normalize(_ s: String) -> String {
        withoutAccents(s.lowercased())
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    /// Base letters without accents for Latin script (instead of `folding`, which
    /// FoundationEssentials lacks). Sharp s becomes ss, combining characters (NFD) are dropped.
    static let baseLetters: [Character: String] = {
        let groups = ["a": "àáâãäåāăą", "c": "çćĉċč", "d": "ďđ", "e": "èéêëēĕėęě", "g": "ĝğġģ", "h": "ĥħ",  // language-check: german-data (accent table)
                       "i": "ìíîïĩīĭįı", "j": "ĵ", "k": "ķ", "l": "ĺļľŀł", "n": "ñńņňŉ", "o": "òóôõöøōŏő",  // language-check: german-data (accent table)
                       "r": "ŕŗř", "s": "śŝşšș", "t": "ţťŧț", "u": "ùúûüũūŭůűų", "w": "ŵ", "y": "ýÿŷ", "z": "źżž", "ss": "ß"]  // language-check: german-data
        var t: [Character: String] = [:]
        for (reason, variants) in groups { for v in variants { t[v] = reason } }
        return t
    }()

    static func withoutAccents(_ s: String) -> String {
        var result = ""
        for z in s {
            if let g = baseLetters[z] { result += g; continue }
            // decomposed form: base letter plus combining characters U+0300...U+036F
            let scalars = z.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }
            result.unicodeScalars.append(contentsOf: scalars)
        }
        return result
    }

    /// Normal form of a title for search (shared with the server: `TitleSearch`, server session 30)
    /// and the name for sorting.
    struct SearchData: Sendable {
        var form: TitleSearch.SearchForm
        var name: String
    }

    func searchData(_ t: Entry) -> SearchData {
        let i = t.identity
        let m = [t.metadata, t.metadataEn].compactMap { $0 }
        let key = [i.title, i.originalTitle ?? "", i.series?.title ?? "", i.series?.episodeTitle ?? "", year(t).map(String.init) ?? "",
                          i.series.map { "\($0.season)/\($0.episode)" } ?? ""].joined(separator: "\u{1}")
        if let c = searchMemory[t.id], c.key == key { return c.data }
        let episodeTitle = ([i.series?.episodeTitle] + m.map(\.episodeTitle)).compactMap { $0 }
        let d = SearchData(form: TitleSearch.SearchForm(
            title: i.title, originalTitle: i.originalTitle, series: i.series?.title,
            episodeTitle: episodeTitle.isEmpty ? nil : episodeTitle.joined(separator: " "),
            season: i.series?.season, episode: i.series?.episode, year: year(t),
            cast: m.flatMap { $0.cast ?? [] }, director: m.flatMap { $0.director ?? [] },
            content: m.flatMap { [$0.description, $0.content].compactMap { $0 } }), name: Self.normalize(i.title))
        searchMemory[t.id] = (key, d)
        return d
    }

    /// `search_titles`: like `GET /titles` with filters, paging via `after` (formerly `from`) and `limit`.
    public func search(_ e: W.TitleSearchInput) throws -> W.TitleSearchOutput {
        let f = try Self.filter(e)
        let all = list(search: e.search, status: e.status, kind: e.kind, filter: f)
        let fromPoint = try e.earliest(), limit = min(max(e.limit ?? 20, 1), 100)
        let page = Array(all.items.dropFirst(fromPoint).prefix(limit))
        return SearchResult(items: page, next: fromPoint + limit < all.items.count ? "o\(fromPoint + limit)" : nil, total: all.total)
    }

    /// Filter from the tool arguments; invalid values as tool errors.
    static func filter(_ e: W.TitleSearchInput) throws -> TitleFilter {
        var f = TitleFilter(genre: e.genre, yearFrom: e.yearFrom, yearTo: e.yearTo, fsk: e.fsk, descending: e.descending ?? false)
        f.available = e.available
        if let s = e.sort {
            guard let o = TitleFilter.Sort(rawValue: s) else {
                throw ToolError("sort: \(TitleFilter.Sort.allCases.map(\.rawValue).joined(separator: ", ")), not \(s).")
            }
            f.sort = o
        }
        if let v = e.yearFrom, let b = e.yearTo, v > b { throw ToolError("year_from (\(v)) is after year_to (\(b)).") }
        if let k = e.fsk, ![0, 6, 12, 16, 18].contains(k) { throw ToolError("fsk: 0, 6, 12, 16 or 18, not \(k).") }
        f.language = try language(e.language)
        return f
    }

    static func language(_ s: String?) throws -> String {
        guard let s else { return "de" }
        guard let k = TitleFilter.textLanguage(s, acceptLanguage: nil) else { throw ToolError("language: de or en, not \(s).") }
        return k
    }

    // MARK: Checking

    public func check(_ e: W.TitleCheckInput) throws -> W.TitleCheckOutput {
        let t = try item(e.titleId)
        let i = t.identity
        let matching = i.evidence.filter { $0.matches == true }.count
        let mismatched = i.evidence.filter { $0.matches == false }.count
        let without = i.evidence.filter { $0.matches == nil }.count
        var hints: [String] = []
        switch i.status {
        case .confirmed:
            hints.append(i.locked ? "Confirmed and locked (\(i.lockedBy ?? "?"), \(i.lockedAt ?? "?")). Scans no longer change anything." : "Confirmed, but not locked.")
        case .suggestion:
            hints.append(mismatched == 0 ? "Suggestion, all evidence matches: accept with confirm_match." : "Suggestion with \(mismatched) mismatched evidence items: check first.")
        default:
            hints.append("No reliable identity. Create a suggestion with set_match (tmdb_id or title/year).")
        }
        for b in i.evidence where b.matches == false {
            hints.append("Evidence \(b.field) does not match: \(b.source) \(b.value.jsonText()) vs. \(b.comparisonSource?.rawValue ?? "?") \(b.comparisonValue?.jsonText() ?? "?")")
        }
        if let expected = i.runtimeExpected, let actual = variants(t).first?.tech.duration, abs(expected - actual) > 180 {
            hints.append("Runtime differs by \(Int(abs(expected - actual) / 60)) min (file \(Int(actual / 60)) min, expected \(Int(expected / 60)) min).")
        }
        for d in variants(t) {
            if let p = d.tech.playlist, let further = p.further, further > 0, t.kind == .movie {
                hints.append("\(d.id): \(further) more playlists over 20 min; check main playlist \(p.name).")
            }
        }
        if !available(t) { hints.append("No variant reachable right now.") }
        var title = try full(t, language: try Self.language(e.language))
        // Like GET /files/{id}/subtitles: subtitle files as tracks from 10001
        for i in title.variants.indices { title.variants[i].tech.subtitles += subtitleFiles(title.variants[i].id) }
        return W.TitleCheckOutput(
            title: title, progress: progressUpdates[t.id],
            rating: W.Rating(status: i.status, matchingEvidenceItems: matching, mismatchedEvidence: mismatched,
                                   evidenceItemsWithoutComparison: without, hints: hints))
    }

    public func open(_ e: W.OpenMatchesInput) -> W.OpenMatchesOutput {
        let status = e.status ?? [.open, .suggestion]
        let list = allTitle.filter { status.contains($0.identity.status) }
            .sorted { a, b in
                let ra = a.identity.status == .open ? 0 : 1, rb = b.identity.status == .open ? 0 : 1
                if ra != rb { return ra < rb }
                return a.identity.evidence.filter { $0.matches == false }.count > b.identity.evidence.filter { $0.matches == false }.count
            }
        let items = list.prefix(e.limit ?? 50).map { t in
            CheckItem(title: short(t), reason: reason(t), mismatchedEvidence: t.identity.evidence.filter { $0.matches == false }.count,
                         candidates: candidatesWithImage(t.id), reasonCode: reasonMessage(t).code, reasonValues: reasonMessage(t).valuesOrNil)
        }
        let same = duplicates()
        return ReviewList(items: Array(items), total: list.count, perStatus: .init(
            open: allTitle.filter { $0.identity.status == .open }.count,
            suggestion: allTitle.filter { $0.identity.status == .suggestion }.count),
            duplicates: same.isEmpty ? nil : same)
    }

    func reason(_ t: Entry) -> String { reasonMessage(t).text }

    /// Reason in the check list with the same codes as on the server (`reason_code`, server session 48); without confidence,
    /// which only the server's matching computes.
    func reasonMessage(_ t: Entry) -> Message {
        let i = t.identity
        switch i.status {
        case .open:
            return Message(i.origin == .filename ? (i.year == nil ? "only_filename_without_year" : "only_filename") : "no_identity")
        case .suggestion:
            let u = i.evidence.filter { $0.matches == false }.count
            return u > 0 ? Message("suggestion_mismatched", ["count": .whole(u)])
                : Message("suggestion_unconfirmed", ["origin": .text(i.origin?.rawValue ?? "?")])
        default:
            return Message(i.status.rawValue)
        }
    }

    // MARK: Matching

    /// `event: false`: the caller bumps the version itself (PUT with further fields, one event).
    public func setMatch(_ a: W.MatchSetInput, from: String, event: Bool = true) throws -> W.MatchOutput {
        let id = a.titleId
        var t = try item(id)
        var i = t.identity
        if i.locked && a.unlock != true {
            throw ToolError("Title \(id) (\(i.title)) is confirmed and locked (\(i.lockedBy ?? "?"), \(i.lockedAt ?? "?")). To change it, send unlock: true.")
        }
        guard a.tmdbId != nil || a.wikidataId != nil || a.title != nil || a.year != nil || a.series != nil else {
            throw ToolError("Nothing to set: provide tmdb_id, wikidata_id, title, year or series.")
        }
        var evidence: [Evidence] = []
        if let tid = a.tmdbId {
            i.tmdbId = tid
            if let e = ExampleData.tmdb[tid] {
                if e.isSeries {
                    let s = a.series ?? i.series
                    guard let s else {
                        throw ToolError("TMDB \(tid) is a series (\(e.title)). For an episode, provide series with season and episode.")
                    }
                    i.series = SeriesReference(tmdbId: tid, wikidataId: s.wikidataId, title: e.title, season: s.season, episode: s.episode, episodeTitle: s.episodeTitle)
                    i.title = a.title ?? s.episodeTitle ?? i.title
                    t.kind = .episode
                } else {
                    i.title = a.title ?? e.title
                    i.originalTitle = e.originalTitle
                    i.year = a.year ?? e.year
                    i.runtimeExpected = e.runtime
                    i.series = nil
                    t.kind = .movie
                }
                let comparison = e.isSeries ? (i.series?.episodeTitle ?? i.title) : e.title
                evidence.append(Evidence(field: .title, source: .user, value: .text(i.title), comparisonSource: .tmdb, comparisonValue: .text(comparison),
                                    matches: Self.normalize(i.title) == Self.normalize(comparison)))
                if !e.isSeries {
                    evidence.append(Evidence(field: .year, source: .user, value: i.year.map { .whole($0) } ?? .null, comparisonSource: .tmdb,
                                        comparisonValue: .whole(e.year), matches: i.year == e.year))
                }
            } else {
                evidence.append(Evidence(field: .title, source: .user, value: .text(a.title ?? i.title), comparisonSource: .tmdb,
                                    comparisonValue: .text("TMDB \(tid) not looked up (example server without TMDB access)"), matches: nil))
            }
        }
        if let w = a.wikidataId { i.wikidataId = w }
        if a.tmdbId == nil {
            if let s = a.series { i.series = s; t.kind = .episode }
            if let new = a.title { i.title = new }
            if let j = a.year { i.year = j }
            evidence.append(Evidence(field: .title, source: .user, value: .text(i.title), matches: nil))
        }
        if let ot = a.originalTitle { i.originalTitle = ot }
        // Runtime of the main variant vs. expected
        if let actual = variants(t).first?.tech.duration {
            if let expected = i.runtimeExpected {
                evidence.append(Evidence(field: .runtime, source: .disc, value: .number(actual), comparisonSource: .tmdb, comparisonValue: .number(expected),
                                    tolerance: 180, matches: abs(actual - expected) <= 180))
            } else {
                evidence.append(Evidence(field: .runtime, source: .disc, value: .number(actual), matches: nil))
            }
        }
        if let n = a.note { evidence.append(Evidence(field: .note, source: .user, value: .text(n), matches: nil)) }
        i.evidence = evidence
        i.status = .suggestion
        i.origin = .user
        i.locked = false
        i.lockedAt = nil
        i.lockedBy = nil
        t.identity = i
        existing[id] = t
        if event {
            changed(uris(id))
            newVersion(id)
        }
        return W.MatchOutput(titleId: id, identity: i, hint: "Status is suggestion. Check the evidence, then confirm_match.")
    }

    public func confirm(_ e: W.MatchConfirmInput, from: String) throws -> W.MatchOutput {
        let id = e.titleId
        let lock = e.lock ?? true
        var t = try item(id)
        var i = t.identity
        if i.status == .open {
            throw ToolError("Title \(id) (\(i.title)) has no identity to confirm (status open). Use set_match first.")
        }
        let mismatched = i.evidence.filter { $0.matches == false }
        if !mismatched.isEmpty && e.despiteConflict != true {
            let list = mismatched.map { "\($0.field): \($0.value.jsonText()) vs. \($0.comparisonValue?.jsonText() ?? "?")" }.joined(separator: "; ")
            throw ToolError("\(mismatched.count) evidence items do not match (\(list)). Confirm only with despite_conflict: true.")
        }
        i.status = .confirmed
        i.locked = lock
        i.lockedAt = lock ? now() : nil
        i.lockedBy = lock ? from : nil
        t.identity = i
        existing[id] = t
        changed(uris(id))
        newVersion(id)
        return W.MatchOutput(titleId: id, identity: i)
    }

    func uris(_ id: String) -> [String] {
        let sidecars = (existing[id]?.variants ?? []).map { "cinevia://files/\($0)/sidecar" }
        return ["cinevia://catalog", "cinevia://review_list", "cinevia://titles/\(id)"] + sidecars
    }

    // MARK: Sources, jobs

    public func sourcesList() -> Listing<Source> { Listing(sources) }

    /// `GET /sources/{id}`: the source with `orphaned_sidecars`.
    public func sourceSingle(_ id: String) -> Source? {
        guard var q = sources.first(where: { $0.id == id }) else { return nil }
        q.orphanedSidecars = orphaned[id] ?? []
        return q
    }

    /// `POST /sources/{id}/cleanup` and MCP `clean_up_source`; nil: unknown source. In the example
    /// no title has progress attached (the orphaned ones are not in the catalog).
    public func cleanup(_ id: String, probe: Bool) -> Cleanup? {
        guard sources.contains(where: { $0.id == id }) else { return nil }
        let paths = (orphaned[id] ?? []).map(\.path)
        if !probe { orphaned[id] = [] }
        let values: [String: JSONValue] = ["moved": .whole(paths.count), "target": .text(".orphaned"), "title": .whole(0), "remains": .whole(0)]
        return Cleanup(probe: probe, sourceId: id, target: ".orphaned", moved: paths, titleRemoved: [], remains: [],
                          message: Message(probe ? "cleanup_dry_run" : "cleanup", values))
    }

    /// `GET /sources/{id}/content` and MCP `list_source_content`: in the example the source's locations (with
    /// sidecar) and its orphaned sidecars, by path; nil: unknown source. Cursor `s<n>` like the server.
    public func sourceContent(_ e: W.SourceContentInput) -> SourceContent? {
        guard let q = source(e.sourceId) else { return nil }
        var all: [SourceItem] = []
        for d in files.values {
            for o in d.locations where o.sourceId == q.id {
                let kind: MediaKind = [.iso, .img, .bdmvFolder, .videoTsFolder].contains(d.kind) ? .discImage : .video
                all.append(SourceItem(path: o.path, size: o.size ?? d.size ?? 0, changedAt: o.lastSeen ?? now(),
                                           mediaKind: kind, fileIds: [d.id], sidecar: "present"))
            }
        }
        for v in orphaned[q.id] ?? [] {
            all.append(SourceItem(path: v.path + WireProtocol.sidecarSuffix, size: 0, changedAt: v.missingSince ?? now(), mediaKind: .other,
                                       sidecar: "orphaned", availableReason: v.title.contains(where: \.inCatalog) ? "disc_image_missing" : nil))
        }
        // Several episodes in one disc image: one entry with all variants
        var together: [String: SourceItem] = [:]
        for x in all {
            if var present = together[x.path] { present.fileIds = (present.fileIds ?? []) + (x.fileIds ?? []); together[x.path] = present } else { together[x.path] = x }
        }
        let p = e.path.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let filtered = together.values.sorted { $0.path < $1.path }.filter { x in
            (p == nil || x.path.hasPrefix(p!)) && (e.mediaKind?.contains(x.mediaKind) ?? true) && (e.sidecar == nil || x.sidecar == e.sidecar)
        }
        let fromPoint = e.after.flatMap { $0.first == "s" ? Int($0.dropFirst()) : nil } ?? 0
        let limit = e.limit ?? 50
        let page = Array(filtered.dropFirst(fromPoint).prefix(limit))
        return Listing(page, next: fromPoint + limit < filtered.count ? "s\(fromPoint + limit)" : nil)
    }

    /// MCP `get_source_findings` (like `GET /sources/{id}/findings`): one finding per orphaned sidecar; candidates are
    /// locations of all sources with the same name or the same size (from 1 MiB), rules as in the server.
    /// nil: unknown source.
    public func findings(_ id: String) -> SourceFindings? {
        guard source(id) != nil else { return nil }
        func name(_ p: String) -> String { p.split(separator: "/").last.map(String.init) ?? p }
        var places: [(source: String, path: String, size: Int64, file: String)] = []
        for d in files.values.sorted(by: { $0.id < $1.id }) {
            for o in d.locations { places.append((o.sourceId, o.path, o.size ?? d.size ?? 0, d.id)) }
        }
        let findings = (orphaned[id] ?? []).map { v -> SourceFinding in
            var hit: [(Int, String, String, Int64, String, String)] = []
            for o in places {
                if name(o.path) == name(v.path) {
                    let equal = o.size == v.size
                    hit.append((equal ? 0 : 1, o.source, o.path, o.size, o.file, equal ? "name_and_size" : "name"))
                } else if let g = v.size, g >= 1 << 20, o.size == g {
                    hit.append((2, o.source, o.path, o.size, o.file, "size"))
                }
            }
            hit.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
            let k = hit.first.map { SourceFinding.Candidate(sourceId: $0.1, path: $0.2, size: $0.3, matches: $0.5, fileIds: [$0.4]) }
            let hang = v.title.filter { !($0.attached ?? []).isEmpty }
            let suggestion: String, m: Message
            if let k {
                let location: JSONValue = .text(k.sourceId + ":" + k.path)
                (suggestion, m) = k.matches == "name_and_size"
                    ? ("move", Message("finding_move", ["candidate": location, "path": .text(v.path)]))
                    : ("recompute", Message("finding_recompute", ["candidate": location, "matches": .text(k.matches)]))
            } else if !hang.isEmpty {
                (suggestion, m) = ("keep", Message("finding_keep", ["title_ids": .text(hang.map(\.id).joined(separator: ", ")),
                                                                         "attached": .text(Set(hang.flatMap { $0.attached ?? [] }).sorted().joined(separator: ", "))]))
            } else {
                (suggestion, m) = ("sidecar_orphan", Message("finding_sidecar_orphan", ["target": .text(".orphaned")]))
            }
            return SourceFinding(path: v.path, reason: v.title.contains(where: \.inCatalog) ? "disc_image_missing" : "sidecar_orphaned", kind: v.kind,
                                 size: v.size, missingSince: v.missingSince, title: v.title, candidate: k, candidates: hit.count,
                                 suggestion: suggestion, message: m)
        }
        return SourceFindings(sourceId: id, readAt: now(), findings: findings.sorted { $0.path < $1.path })
    }

    public func createScanOn(_ e: W.SourceScanInput) throws -> Job {
        guard let q = source(e.sourceId) else {
            throw ToolError("Source \(e.sourceId) does not exist. Available: \(sources.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
        }
        guard q.reachable else { throw ToolError("Source \(q.name) is not reachable.") }
        if let running = jobs.first(where: { $0.sourceId == e.sourceId && $0.kind == .scan && ($0.status == .running || $0.status == .waiting) }) {
            throw ToolError("A scan is already running for \(q.name) (\(running.id)).")
        }
        let a = Job(id: newID("job"), kind: .scan, status: .running, sourceId: e.sourceId,
                        parameter: e.path.map { ["path": .text($0)] }, progress: 0, message: "Scan started",
                        createdAt: now(), startedAt: now())
        jobs.insert(a, at: 0)
        return a
    }

    func update(_ id: String, _ f: (inout Job) -> Void) -> Job? {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return nil }
        f(&jobs[i])
        return jobs[i]
    }

    /// Simulated scan: walks through the files of the source, reports progress.
    public func scan(_ jobID: String, report: CineviaMCP.ProgressReporter?) async -> Job? {
        guard let a = jobs.first(where: { $0.id == jobID }), let qid = a.sourceId else { return nil }
        let path = a.parameter?["path"]?.text
        let affected = files.values.filter { d in d.locations.contains { $0.sourceId == qid && (path == nil || $0.path.hasPrefix(path!)) } }
            .sorted { $0.id < $1.id }
        let total = Double(max(affected.count, 1))
        for (n, d) in affected.enumerated() {
            await report?(Double(n), total, "Reading \(d.locations.first?.path ?? d.id)")
            if scanStep > .zero { try? await Task.sleep(for: scanStep) }
            _ = update(jobID) { $0.progress = Double(n + 1) / total }
        }
        await report?(total, total, "done")
        let nowTime = now()
        if let i = sources.firstIndex(where: { $0.id == qid }) { sources[i].lastScanned = nowTime }
        let done = update(jobID) {
            $0.status = .done
            $0.progress = 1
            $0.endedAt = nowTime
            $0.message = "\(affected.count) files checked, 0 new, 0 changed, 0 removed"
        }
        changed(["cinevia://sources", "cinevia://jobs"])
        return done
    }

    public func createJobOn(_ e: W.JobCreateInput) throws -> Job { try createJobOnOrPresent(e).job }

    /// Like `POST /jobs`: `new` false if an identical one is open (then `200` with it instead of `201`).
    public func createJobOnOrPresent(_ e: W.JobCreateInput) throws -> (job: Job, new: Bool) {
        var file = e.fileId
        var parameter = e.parameter
        switch e.kind {
        case .conversion:
            if file == nil, let tid = e.titleId {
                file = variants(try item(tid)).first(where: { $0.role == .original })?.id
            }
            guard let d = file, files[d] != nil else { throw ToolError("For a conversion, provide title_id or file_id.") }
        case .import:
            guard e.parameter?["format"]?.text != nil, e.parameter?["path"]?.text != nil else {
                throw ToolError("Import needs parameter.format (bestand_csv, nfo, jellyfin) and parameter.path.")  // language-check: german-data (enum value bestand_csv)
            }
        case .enrichment, .checksum:
            if let tid = e.titleId { _ = try item(tid) }
        case .recognizeSubtitles:
            // as on the server, only with file_id of a file that is itself the variant
            guard let d = e.fileId.flatMap({ files[$0] }) else {
                throw e.fileId == nil ? invalid("file_id", Message("file_or_title"))
                    : invalid("file_id", Message("does_not_exist", ["id": .text(e.fileId!)]))
            }
            parameter = try detectParameter(d, e.parameter)
            if let open = openDetect(d.id, track: parameter?["track"]?.whole) { return (open, false) }
        case .smooth, .convertAudio, .convertVideo:
            if file == nil, let tid = e.titleId {
                file = variants(try item(tid)).first(where: { $0.role == .original })?.id
            }
            guard let d = file.flatMap({ files[$0] }) else {
                throw file == nil && e.titleId == nil ? invalid("file_id", Message("file_or_title"))
                    : invalid(e.fileId != nil ? "file_id" : "title_id", Message("does_not_exist", ["id": .text(file ?? e.titleId ?? "")]))
            }
            if e.kind == .smooth {
                try checkSmooth(d, e.target, renew: e.parameter?["renew"]?.bool == true)
            } else if e.kind == .convertVideo {
                parameter = try videoParameter(d, e.parameter)
            } else {
                try checkAudio(d, e.target)
            }
        default:
            throw ToolError("Job kind \(e.kind) is not possible here (scans via scan_source).")
        }
        var target = e.target
        switch e.kind {
        case .conversion: target = e.target ?? ConversionTarget(container: .mp4, video: .hevc, audio: .eac3)
        case .smooth:
            if var z = target {
                z.container = z.container ?? .mp4
                z.video = z.video ?? .hevc
                target = z
            }
        case .convertVideo: target = ConversionTarget(container: .mkv, video: .h264)
        default: break
        }
        let converter: Set<JobKind> = [.conversion, .smooth, .convertAudio, .convertVideo, .recognizeSubtitles]
        // Waiting message with code as on the server (waiting_on_converter)
        let waitFor = Message("waiting_on_converter")
        var a = Job(id: newID("job"), kind: e.kind, status: .waiting, titleId: e.titleId ?? file.flatMap { files[$0]?.titleId },
                        fileId: file, target: target, parameter: parameter, progress: 0,
                        message: converter.contains(e.kind) ? waitFor.text : "Waiting",
                        createdAt: now())
        if converter.contains(e.kind) { a.messageCode = waitFor.code }
        jobs.insert(a, at: 0)
        changed(["cinevia://jobs"])
        report(.jobChanged, ["job_id": .text(a.id), "status": .text(a.status.rawValue)])
        if a.kind == .recognizeSubtitles, converterDemo?.tesseract == true {
            let id = a.id
            Task { await self.detectSimulated(id) }
        }
        return (a, true)
    }

    /// `create_jobs` as on the server (`POST /jobs/batch`): one job per title or per episode of a series
    /// (play order); identical open jobs not twice; for `convert_video`, titles with a converted variant or
    /// without a DVD go to `rejected`.
    public func batchCreate(_ s: JobBatch) throws -> BatchResult {
        let kinds: [JobKind] = [.smooth, .convertAudio, .convertVideo]
        guard kinds.contains(s.kind) else {
            throw invalid("kind", Message("job_kind_server", ["kinds": .list(kinds.map { .text($0.rawValue) })]))
        }
        let list = s.titleIds ?? []
        guard list.isEmpty != (s.seriesId == nil) else { throw invalid("title_ids", Message("batch_title_or_series")) }
        if s.season != nil, s.seriesId == nil { throw invalid("season", Message("season_without_series")) }
        guard list.count <= 500 else { throw invalid("title_ids", Message("range_between", ["from": .whole(1), "to": .whole(500)])) }
        var title = list
        if let series = s.seriesId {
            guard let f = seriesEpisodes(series) else { throw failure(404, .notFound, Message("series_unknown", ["series_id": .text(series)])) }
            title = f.filter { s.season == nil || $0.series?.season == s.season }.map(\.id)
        }
        var r = BatchResult(items: [], new: 0, rejected: [])
        var watched = Set<String>()
        func reject(_ id: String, _ m: Message) {
            r.rejected.append(.init(titleId: id, reason: m.text, reasonCode: m.code, reasonValues: m.valuesOrNil))
        }
        for id in title where watched.insert(id).inserted {
            guard let t = existing[id] else { reject(id, Message("title_unknown", ["title_id": .text(id)])); continue }
            if s.kind == .convertVideo {
                switch conversion(t) {
                case .done: reject(id, Message("already_converted", ["title_id": .text(id)])); continue
                case nil: reject(id, Message("convert_video_only_dvd")); continue
                default: break
                }
            }
            if let open = jobs.first(where: { $0.kind == s.kind && $0.titleId == id && [.waiting, .running].contains($0.status) }) {
                r.items.append(open); continue
            }
            do {
                r.items.append(try createJobOn(W.JobCreateInput(kind: s.kind, titleId: id, target: s.target, parameter: s.parameter)))
                r.new += 1
            } catch let f as ToolError {
                r.rejected.append(.init(titleId: id, reason: f.message))
            }
        }
        return r
    }

    /// `enqueue_dvds` as on the server (`POST /jobs/enqueue`): movies by year (newer first), then
    /// series by name, season by season; a season is not split at the limit. The example server
    /// knows no per-profile progress for the order and has no night window.
    public func enqueue(_ e: Enqueue) throws -> EnqueueResult {
        let limit = e.limit ?? Enqueue.limitStandard
        guard (1...Enqueue.limitAtMost).contains(limit) else {
            throw invalid("cap", Message("range_between", ["from": .whole(1), "to": .whole(Enqueue.limitAtMost)]))
        }
        let possible = existing.values.filter { conversion($0) == .possible }
        let movies = possible.filter { $0.identity.series == nil }.sorted {
            ($0.identity.year ?? Int.min, $1.identity.title, $1.id) > ($1.identity.year ?? Int.min, $0.identity.title, $0.id)
        }
        let episodes = possible.filter { $0.identity.series != nil }.sorted {
            let a = $0.identity.series!, b = $1.identity.series!
            return (a.title.lowercased(), a.season, a.episode, $0.id) < (b.title.lowercased(), b.season, b.episode, $1.id)
        }
        var selection = Array(movies.prefix(limit))
        var i = 0
        while i < episodes.count, selection.count < limit {
            let s = episodes[i].identity.series!
            let block = episodes[i...].prefix { $0.identity.series!.title == s.title && $0.identity.series!.season == s.season }
            if block.count <= limit - selection.count { selection += block } else {
                if selection.isEmpty { selection += block.prefix(limit) }
                break
            }
            i += block.count
        }
        let probe = e.probe == true
        var items = selection.map { t in
            EnqueueResult.Entry(titleId: t.id, title: t.identity.title, year: t.identity.year, seriesId: t.identity.series?.id,
                               season: t.identity.series?.season, episode: t.identity.series?.episode,
                               duration: variants(t).first { $0.role == .original }?.tech.duration)
        }
        var new = selection.count, rejected: [BatchResult.Rejection] = []
        if !probe, !selection.isEmpty {
            let r = try batchCreate(JobBatch(kind: .convertVideo, titleIds: items.map(\.titleId), parameter: e.parameter))
            for k in items.indices {
                let a = r.items.first { $0.titleId == items[k].titleId }
                items[k].jobId = a?.id
                items[k].space = a.map(withSpace)?.space
            }
            new = r.new
            rejected = r.rejected
            items.removeAll { t in rejected.contains { $0.titleId == t.titleId } }
        }
        let countMovies = items.filter { $0.seriesId == nil }.count
        let duration = items.compactMap(\.duration).reduce(0, +)
        let remaining = possible.count - new
        // Like the server: DVD titles without conversion possible, with a reason (the example catalog has no
        // moved disc images and no hard links)
        var skipped: [EnqueueResult.Skipped] = []
        for t in existing.values.sorted(by: { $0.id < $1.id }) {
            let dvd = variants(t).contains { $0.role == .original && ($0.kind == .iso || $0.kind == .img) }
            switch conversion(t) {
            case .done? where dvd: skipped.append(.init(titleId: t.id, reason: Message("already_converted", ["title_id": .text(t.id)])))
            case let s? where dvd && (s == .waiting || s == .running):
                if let a = jobs.first(where: { $0.kind == .convertVideo && $0.titleId == t.id && $0.status.rawValue == s.rawValue }) {
                    skipped.append(.init(titleId: t.id, reason: Message("skipped_job_open", ["job_id": .text(a.id), "status": .text(s.rawValue)])))
                }
            default: break
            }
        }
        return EnqueueResult(probe: probe, possible: possible.count, new: new, remaining: remaining, movies: countMovies, episodes: items.count - countMovies,
                          duration: duration, title: items, rejected: rejected, skipped: skipped.isEmpty ? nil : skipped,
                          message: EnqueueResult.summary(probe: probe, new: new, movies: countMovies, episodes: items.count - countMovies,
                                                              remaining: remaining, duration: duration))
    }

    public func jobList() -> Listing<Job> { Listing(jobs) }

    // MARK: Devices and playback

    public func devicesList() -> Listing<Device> { Listing(devices) }

    func deviceIndex(_ identifier: String) throws -> Int {
        let b = Self.normalize(identifier)
        if let i = devices.firstIndex(where: { $0.id == identifier || Self.normalize($0.name) == b }) { return i }
        throw ToolError("Device \"\(identifier)\" unknown. Available: \(devices.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")).")
    }

    /// Negotiate with the stored capabilities of a device (languages de, en).
    public func handleFrom(titleID: String, deviceID: String) throws -> NegotiateResponse {
        let g = devices[try deviceIndex(deviceID)]
        guard let f = g.capabilities else { throw ToolError("\(g.name) has not reported any capabilities.") }
        return try handleFrom(titleID: titleID, capabilities: f, languages: ["ger", "eng"])
    }

    /// Capability matching following openapi.yaml /playback/negotiate, with `capabilities.rules`.
    /// `frame_rate`: desired frame rate (otherwise, with `frame_rate_smoothing: upfront`, `frame_rate_max`).
    public func handleFrom(titleID: String, capabilities f: Capabilities, languages: [String], onlyFile: String? = nil,
                          frameRate: Double? = nil) throws -> NegotiateResponse {
        // Language codes in any form (de, deu, de-DE) to ISO 639-2/B as in the tracks.
        var languages = languages.compactMap(LanguageCode.normalize)
        languages = languages.enumerated().filter { i, s in !languages[..<i].contains(s) }.map(\.1)
        let t = try item(titleID)
        var offers: [(Int, Offer)] = []
        var rejected: [NegotiateResponse.Rejection] = []
        // Audio files from convert_audio are not a variant, only a track source (see foreignTracks).
        for d in variants(t) where (onlyFile == nil || d.id == onlyFile) && !Self.isAudioFile(d) {
            var reasons: [Reason] = []
            var limitations: [Reason] = []
            let tech = d.tech
            let reachable = d.locations.first { so in so.reachable && source(so.sourceId)?.reachable == true }
            if reachable == nil { reasons.append(Reason(code: .sourceOffline, text: "No location reachable")) }

            // Container -> kind of offer
            var kind: OfferKind = .original
            var method: PlaybackMethod = .range
            var container = tech.container
            let codec = tech.video?.codec
            if d.kind == .bdmvFolder || d.kind == .videoTsFolder {
                // Disc folder (test media): always via /content; there is no file as a whole.
                guard f.container.contains(tech.container) else {
                    reasons.append(Reason(code: .container, text: "The device cannot read a disc folder with \(tech.container)"))
                    rejected.append(.init(fileId: d.id, reasons: reasons))
                    continue
                }
                kind = .discImageContent
            } else if !f.container.contains(tech.container) {
                let inner: Container = tech.container == .iso ? .mpegPs : .m2ts
                if (tech.container == .img || tech.container == .iso) && f.container.contains(inner) {
                    kind = .discImageContent
                    container = inner
                } else if f.container.contains(.hls) && codec != .mpeg2 && codec != .vc1 {
                    kind = .remux
                    method = .hls
                    container = .hls
                } else {
                    reasons.append(Reason(code: .container, text: "The device cannot read container \(tech.container)"))
                }
            }
            // Rules for this offer (container by kind, video and resolution of the variant)
            let w = f.effective(forValue: OfferFeatures(container: container, video: codec,
                                                     width: tech.video?.width, height: tech.video?.height))
            let e = w.capabilities
            let eHDR = e.hdr ?? [], eSubtitle = e.subtitles ?? []
            if let codec, !e.video.contains(codec) {
                reasons.append(w.reason(.videoCodec, "This device cannot decode \(Self.codecName(codec.rawValue))",
                                       rule: w.rule(video: codec)))
            }
            if let max = e.maxResolution, let v = tech.video, v.width > max.width || v.height > max.height {
                reasons.append(Reason(code: .resolution, text: "\(v.width)x\(v.height) above \(max.width)x\(max.height)"))
            }
            // HDR: best format of the variant that the offer can show
            let hdr = tech.video?.hdr ?? [.sdr]
            let precedence: [HDR] = [.dv5, .dv7, .dv8, .hdr10plus, .hdr10, .hlg, .sdr]
            var hdrEffective: HDR = .sdr
            if let matching = precedence.first(where: { hdr.contains($0) && (eHDR.contains($0) || $0 == .sdr) }) {
                hdrEffective = matching
                // better format in the file that does not work here: report the fallback
                if let better = precedence.prefix(while: { $0 != matching }).first(where: hdr.contains) {
                    limitations.append(w.reason(.hdrFallback, "\(Self.hdrName(better)) is shown as \(Self.hdrName(matching))",
                                                    rule: w.rule(hdr: better)))
                }
            } else {
                let rule = hdr.lazy.compactMap { w.rule(hdr: $0) }.first
                reasons.append(w.reason(.hdr, "HDR format \(hdr.map(\.rawValue).joined(separator: "/")) cannot be displayed", rule: rule))
            }
            // Smoothed variant: the original's Dolby Vision is lost, even if the client could show it
            if d.origin == .converter, let o = d.derivedFrom.flatMap({ files[$0] }),
               let dv = (o.tech.video?.hdr ?? []).first(where: { $0.rawValue.hasPrefix("dv") && eHDR.contains($0) }) {
                limitations.append(Reason(code: .hdrFallback, text: "\(Self.hdrName(dv)) only in the original"))
            }
            // Frame rate above what the device outputs
            if let fb = tech.video?.frameRate, let bmax = f.frameRateMax, fb > bmax + 0.01 {
                reasons.append(Reason(code: .frameRate, text: "\(Self.number(fb)) frames/s above \(Self.number(bmax)) (frame_rate_max)"))
            }
            // Audio
            let all = e.audio + (e.audioPassThrough ?? [])
            var audio: [Offer.Audio] = []
            for s in tech.audio {
                if all.contains(s.codec) {
                    audio.append(.init(track: s.track, codec: s.codec, language: s.language, viaCore: false))
                } else if let k = s.core, all.contains(k) {
                    audio.append(.init(track: s.track, codec: k, language: s.language, viaCore: true))
                    limitations.append(w.reason(.audioOnlyCore, "Track \(s.track) (\(Self.codecName(s.codec.rawValue)), \(s.language ?? "?")) only as \(Self.codecName(k.rawValue)) core",
                                                    rule: w.rule(audio: s.codec)))
                } else {
                    limitations.append(w.reason(.audioCodec, "Track \(s.track) (\(Self.codecName(s.codec.rawValue)), \(s.language ?? "?")) not playable",
                                                    rule: w.rule(audio: s.codec)))
                }
            }
            // Missing languages from the original or an audio file (same time base)
            audio += foreignTracks(d, present: audio, languages: languages, codecs: all)
            if audio.isEmpty {
                // If a rule excluded tracks, the rejection reason names it (Reason.rule).
                let rule = tech.audio.lazy.compactMap { w.rule(audio: $0.codec) }.first
                reasons.append(w.reason(.audioCodec, "No playable audio track", rule: rule))
            }
            if !languages.isEmpty, !audio.contains(where: { languages.contains($0.language ?? "") }) {
                limitations.append(Reason(code: .language, text: "No playable audio track in \(languages.joined(separator: "/"))"))
            }
            // Bitrate: client limit (after rules) and measured line to the source
            if let so = reachable, let bitrate = tech.bitrate {
                let line = source(so.sourceId)?.bandwidth?.first?.bitsPerSecond ?? Int.max
                let limit = min(e.maxBitrate ?? Int.max, line)
                if bitrate > limit {
                    let location = line < (e.maxBitrate ?? Int.max) ? "line to \(source(so.sourceId)?.name ?? so.sourceId)" : "device"
                    reasons.append(w.reason(.bitrate, "Bitrate \(bitrate / 1_000_000) Mbit/s above \(limit / 1_000_000) Mbit/s (\(location))",
                                           rule: location == "device" ? w.ruleBitrate() : nil))
                }
            }
            // Subtitles: embedded if the offer supports the format, otherwise image timeline or WebVTT
            var uts: [Offer.Subtitle] = []
            for u in tech.subtitles {
                if eSubtitle.contains(u.format) {
                    uts.append(.init(track: u.track, language: u.language, method: .embedded))
                    continue
                }
                if u.offered?.contains(.images) == true { uts.append(.init(track: u.track, language: u.language, method: .images)) }
                else if u.offered?.contains(.webvtt) == true { uts.append(.init(track: u.track, language: u.language, method: .webvtt)) }
                if let r = w.rule(subtitles: u.format) {
                    limitations.append(w.reason(.subtitles, "Subtitle track \(u.track) (\(u.format)) not embedded", rule: r))
                }
            }
            // Subtitle files next to the movie (from 10001): in HLS and with WebVTT as WebVTT, otherwise in the original if
            // the client supports the format; without either they are left out without a limitation (as on the server)
            for u in subtitleFiles(d.id) {
                let method: SubtitleGone? = kind == .remux || eSubtitle.contains(.webvtt) ? .webvtt : eSubtitle.contains(u.format) ? .file : nil
                if let method {
                    uts.append(.init(track: u.track, language: u.language, method: method, forced: u.forced == true ? true : nil,
                                     sdh: u.sdh == true ? true : nil, file: u.file))
                }
            }

            if !reasons.isEmpty {
                rejected.append(.init(fileId: d.id, reasons: reasons))
                continue
            }
            let url: String
            switch kind {
            case .discImageContent where d.kind == .videoTsFolder: url = "/api/v2/files/\(d.id)/content/VIDEO_TS%2FVTS_01_1.VOB?access=z1_example"
            case .discImageContent: url = "/api/v2/files/\(d.id)/content/BDMV%2FSTREAM%2F\(Self.digits(tech.playlist?.number ?? 0, 5)).m2ts?access=z1_example"
            case .remux: url = "/api/v2/files/\(d.id)/hls/master.m3u8?access=z1_example"
            default: url = "/api/v2/files/\(d.id)/stream?access=z1_example"
            }
            let endKind: OfferKind = d.role == .conversion ? .conversion : kind
            let rankKind: [OfferKind: Int] = [.original: 0, .discImageContent: 1, .remux: 2, .conversion: 3]
            let weight = (rankKind[endKind] ?? 9) * 10 + (limitations.isEmpty ? 0 : 1)
            offers.append((weight, Offer(
                rank: 0, kind: endKind, fileId: d.id, locationId: reachable!.id, url: url, proto: method,
                container: container, videoCodec: codec, hdrEffective: hdrEffective, audio: audio, subtitles: uts,
                bitrate: tech.bitrate, frameRate: tech.video?.frameRate, suitability: limitations.isEmpty ? .full : .limited,
                limitations: limitations, playlist: tech.playlist?.number)))
        }
        // Upfront smoothing: best-fitting smoothed variant (highest frame rate up to the wish) ahead of the original
        let wish = frameRate ?? (f.frameRateSmoothing == .upfront ? f.frameRateMax : nil)
        var smoothed: String?
        if f.frameRateSmoothing == .upfront, let wish {
            let candidates = offers.indices.filter { i in
                let a = offers[i].1
                return files[a.fileId]?.origin == .converter && (a.frameRate ?? 0) <= wish + 0.01 && (a.frameRate ?? 0) > 30
            }
            if let best = candidates.max(by: { (offers[$0].1.frameRate ?? 0) < (offers[$1].1.frameRate ?? 0) }) {
                offers[best].0 = -10 + (offers[best].1.limitations?.isEmpty == false ? 1 : 0)
                smoothed = offers[best].1.fileId
            }
        }
        offers.sort { $0.0 < $1.0 }
        let list = offers.enumerated().map { n, a in
            var x = a.1
            x.rank = n + 1
            return x
        }
        var response = NegotiateResponse(titleId: titleID, offers: list, rejected: rejected)
        if f.frameRateSmoothing == .upfront, smoothed == nil, onlyFile == nil,
           let o = list.first(where: { $0.kind == .original || $0.kind == .discImageContent }).flatMap({ files[$0.fileId] }),
           Self.smoothable(o), let sourceRate = o.tech.video?.frameRate, sourceRate < (wish ?? 59.94) - 0.5 {
            let target = Self.targetFrameRate(source: sourceRate, atMost: wish ?? 59.94)
            response.suggestion = .init(action: .requestSmoothing,
                                      text: "No smoothed variant. Have it smoothed upfront to \(Self.number(target)) frames/s (create_job, kind smooth)?",
                                      job: JobCreation(kind: .smooth, titleId: titleID, fileId: o.id,
                                                             target: ConversionTarget(container: .mp4, video: .hevc, frameRate: target)))
        }
        if list.isEmpty, let first = variants(t).first(where: { !Self.isAudioFile($0) }) {
            let target = f.video.contains(.hevc)
                ? ConversionTarget(container: .mp4, video: .hevc, audio: .eac3, maxBitrate: min(f.maxBitrate ?? 30_000_000, 30_000_000))
                : ConversionTarget(container: .mp4, video: .h264, audio: .aac)
            let reasons = rejected.flatMap(\.reasons).map(\.text)
            response.suggestion = .init(action: .requestConversion,
                                      text: "\(reasons.first ?? "Nothing playable"). Request a conversion (create_job)?",
                                      job: JobCreation(kind: .conversion, fileId: first.id, target: target))
        }
        return response
    }

    static func isAudioFile(_ d: File) -> Bool { d.tech.video == nil }

    /// Whether the file can be smoothed (docs/converter.md 4.1): MKV or MP4 with HEVC or H.264.
    static func smoothable(_ d: File) -> Bool {
        (d.kind == .mkv || d.kind == .mp4) && [VideoCodec.hevc, .h264].contains(d.tech.video?.codec ?? "")
    }

    /// 23.976 -> 59.94, 25 -> 50, 29.97 -> 59.94: double or 2.5 times, at most `atMost`.
    static func targetFrameRate(source: Double, atMost: Double) -> Double {
        let ntsc = abs(source * 1.001 - source.rounded()) < 0.01
        let candidates: [Double] = ntsc ? [119.88, 59.94, 47.952] : [120, 100, 60, 50, 48]
        return candidates.first { $0 <= atMost + 0.01 && $0 > source } ?? atMost
    }

    static func number(_ x: Double) -> String {
        x == x.rounded() ? "\(Int(x))" : "\(x)"
    }

    /// Tracks in missing languages from the original (for a conversion) and from audio files.
    func foreignTracks(_ d: File, present: [Offer.Audio], languages: [String], codecs: [AudioCodec]) -> [Offer.Audio] {
        let original = d.derivedFrom ?? d.id
        var sources: [File] = []
        if let o = files[original], o.id != d.id { sources.append(o) }
        sources += files.values.filter { Self.isAudioFile($0) && $0.derivedFrom == original }.sorted { $0.id < $1.id }
        var extra: [Offer.Audio] = []
        let requested = languages.isEmpty ? [nil] : languages.map { Optional($0) }
        for language in requested {
            if (present + extra).contains(where: { language == nil || $0.language == language }) { continue }
            for q in sources where q.locations.contains(where: \.reachable) {
                guard let s = q.tech.audio.first(where: { (language == nil || $0.language == language) && codecs.contains($0.codec) }) else { continue }
                extra.append(.init(track: s.track, codec: s.codec, language: s.language, viaCore: false, fileId: q.id,
                                  url: "/api/v2/files/\(q.id)/stream?access=z1_example"))
                break
            }
        }
        return extra
    }

    static func hdrName(_ h: HDR) -> String {
        ["dv5": "Dolby Vision profile 5", "dv7": "Dolby Vision profile 7", "dv8": "Dolby Vision profile 8",
         "hdr10plus": "HDR10+", "hdr10": "HDR10", "hlg": "HLG", "sdr": "SDR"][h.rawValue] ?? h.rawValue
    }

    static func codecName(_ c: String) -> String {
        ["mpeg2": "MPEG-2 Video", "vc1": "VC-1", "hevc": "HEVC", "h264": "H.264", "dts": "DTS", "dtshd": "DTS-HD MA",
         "truehd": "TrueHD", "ac3": "AC-3", "eac3": "E-AC-3", "pcm": "LPCM", "aac": "AAC"][c] ?? c
    }

    public func startPlayback(_ e: W.PlaybackStartInput) throws -> W.PlaybackStartOutput {
        let gi = try deviceIndex(e.device)
        let g = devices[gi]
        let t = try item(e.titleId)
        guard g.connected else {
            throw ToolError("\(g.name) is not reachable (last connected \(g.lastConnected ?? "never")). The app must be running on the device.")
        }
        guard let capabilities = g.capabilities else { throw ToolError("\(g.name) has not reported any capabilities.") }
        let languages = [e.audioLanguage].compactMap { $0 } + ["ger", "eng"]
        let negotiation = try handleFrom(titleID: e.titleId, capabilities: capabilities, languages: languages, onlyFile: e.fileId)
        guard let offer = negotiation.offers.first else {
            throw ToolError("\(t.identity.title) is not playable on \(g.name). " + (negotiation.suggestion?.text ?? ""),
                                 data: try? JSONValue.off(negotiation))
        }
        let tech = files[offer.fileId]?.tech
        let saved = progressUpdates[e.titleId]
        let start = e.position ?? ((saved?.watched == false) ? saved?.position ?? 0 : 0)
        let audioList = offer.audio ?? []
        let audioTrack = audioList.first { LanguageCode.equal($0.language, e.audioLanguage ?? "ger") }?.track ?? audioList.first?.track
        let utTrack = e.subtitleLanguage.flatMap { s in tech?.subtitles.first { LanguageCode.equal($0.language, s) && $0.forced != true }?.track }
        let state = PlaybackState(status: .playing, titleId: e.titleId, fileId: offer.fileId, position: start, duration: tech?.duration,
                                        audioTrack: audioTrack, subtitleTrack: utTrack, volume: g.state?.volume ?? 0.6, time: now())
        devices[gi].state = state
        changed(["cinevia://devices"])
        return W.PlaybackStartOutput(commandId: newID("bef"), deviceId: g.id, title: t.identity.title, offer: offer, state: state)
    }

    public func control(_ e: W.PlaybackControlInput) throws -> W.PlaybackControlOutput {
        let gi = try deviceIndex(e.device)
        let g = devices[gi]
        let command = e.command
        guard g.connected else { throw ToolError("\(g.name) is not reachable.") }
        guard var z = g.state, z.titleId != nil, z.status != .empty, z.status != .finished else {
            throw ToolError("Nothing is playing on \(g.name). Use start_playback first.")
        }
        let tech = z.fileId.flatMap { files[$0]?.tech }
        let duration = z.duration ?? .greatestFiniteMagnitude
        func needed<T>(_ value: T?, _ name: String) throws -> T {
            guard let value else { throw ToolError("Command \(command) needs \(name).") }
            return value
        }
        switch command {
        case .pause: z.status = .paused
        case .next: z.status = .playing
        case .stop:
            z.status = .finished
            if let tid = z.titleId, let p = z.position {
                progressUpdates[tid] = PlaybackProgress(titleId: tid, fileId: z.fileId, position: p, duration: z.duration,
                                                watched: z.duration.map { p >= 0.92 * $0 } ?? false, changedAt: now(), deviceId: g.id)
            }
        case .jump: z.position = min(max(0, try needed(e.position, "position")), duration)
        case .relative: z.position = min(max(0, (z.position ?? 0) + (try needed(e.seconds, "seconds"))), duration)
        case .chapters:
            let k = try needed(e.chapters, "chapters")
            let count = tech?.chapterCount ?? 0
            guard k >= 1, k <= count else { throw ToolError("Chapter \(k) does not exist (1 to \(count)).") }
            z.position = ((z.duration ?? 0) / Double(count) * Double(k - 1)).rounded()
        case .audioTrack:
            let s = try needed(e.track, "track")
            guard tech?.audio.contains(where: { $0.track == s }) == true else {
                throw ToolError("Audio track \(s) does not exist. Available: \(tech?.audio.map { "\($0.track) (\($0.codec), \($0.language ?? "?"))" }.joined(separator: ", ") ?? "-").")
            }
            z.audioTrack = s
        case .subtitles:
            if let s = e.track {
                guard tech?.subtitles.contains(where: { $0.track == s }) == true else {
                    throw ToolError("Subtitle track \(s) does not exist. Available: \(tech?.subtitles.map { "\($0.track) (\($0.language ?? "?")\($0.forced == true ? ", forced" : ""))" }.joined(separator: ", ") ?? "-").")
                }
                z.subtitleTrack = s
            } else {
                z.subtitleTrack = nil
            }
        case .volume: z.volume = try needed(e.value, "value")
        default: throw ToolError("Unknown command \(command).")
        }
        z.time = now()
        devices[gi].state = z
        changed(["cinevia://devices"])
        return W.PlaybackControlOutput(commandId: newID("bef"), deviceId: g.id, state: z)
    }

    // MARK: Resources

    public func catalog() -> W.Catalog { W.Catalog(snapshot: now(), title: allTitle.map { short($0) }) }

    public func title(_ id: String, language: String = "de") -> Title? { existing[id].map { full($0, language: language) } }

    public func file(_ id: String) -> File? { files[id] }

    /// FSK of the titles the file belongs to (media lock); empty for unknown files.
    public func fskToFile(_ id: String) -> [Int?] {
        guard let d = files[id] else { return [] }
        let with = existing.values.filter { $0.variants.contains(id) || $0.id == d.titleId }
        return with.map { ($0.metadata ?? $0.metadataEn)?.fsk }
    }

    /// FSK of a title (outer nil: unknown title).
    public func fsk(title id: String) -> Int?? { existing[id].map { ($0.metadata ?? $0.metadataEn)?.fsk } }

    /// Content of `<file>.cinevia.json` for the file that holds the variant `fileID`: all
    /// variants at this path (for series disc images one per episode) with their titles.
    public func sidecar(file fileID: String) -> Sidecar? {
        guard let d = files[fileID], let path = d.locations.first?.path else { return nil }
        let equal = files.values.filter { $0.locations.contains { $0.path == path } }.sorted { $0.id < $1.id }
        let title = equal.compactMap { f -> SidecarTitle? in
            guard let t = existing[f.titleId] else { return nil }
            return SidecarTitle(titleId: t.id, kind: t.kind, playlist: f.tech.playlist?.name, duration: f.tech.duration,
                                identity: t.identity)
        }
        let paths = Array(Set(equal.flatMap { $0.locations.map(\.path) })).sorted()
        // Origin for the scanner: a conversion must not count as a new original when re-ingesting
        var conversion: Sidecar.SidecarConversion?
        if d.origin == .converter, let a = jobs.first(where: { $0.resultFileId == d.id }),
           let source = a.fileId.flatMap({ files[$0]?.locations.first?.path }) {
            var target: [String: JSONValue]?
            if case .object(let o)? = a.target.flatMap({ try? JSONValue.off($0) }) { target = o }
            conversion = .init(kind: a.kind, source: source, target: target, parameter: a.parameter, converter: a.editor,
                               generatedAt: a.endedAt)
        }
        return Sidecar(file: .init(kind: d.kind, size: d.size ?? 0, sha256: d.sha256, paths: paths,
                                    origin: d.origin, conversion: conversion),
                       title: title, writtenAt: now())
    }

    /// One variant (the first) per file on the storage medium, for `resources/list`.
    public var sidecarFiles: [(id: String, path: String)] {
        var watched = Set<String>()
        return files.values.sorted { $0.id < $1.id }.compactMap { d in
            guard let p = d.locations.first?.path, watched.insert(p).inserted else { return nil }
            return (d.id, p)
        }
    }
}

func now() -> Timestamp {
    Date().formatted(.iso8601)
}
