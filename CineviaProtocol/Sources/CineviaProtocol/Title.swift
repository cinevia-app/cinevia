// Catalog, identity and matching (tags `titles` and `match`).

/// Reference from an episode to its series.
public struct SeriesReference: Codable, Sendable, Equatable {
    /// TMDB ID of the series.
    public var tmdbId: Int?
    public var wikidataId: String?
    public var title: String
    public var season: Int
    public var episode: Int
    public var episodeTitle: String?

    public init(tmdbId: Int? = nil, wikidataId: String? = nil, title: String, season: Int, episode: Int,
                episodeTitle: String? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.title = title
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, tmdbId = "tmdb_id", wikidataId = "wikidata_id", title, season, episode, episodeTitle = "episode_title"
    }

    /// `ser-...` ID of the series (like `Series.id`): `ser-<tmdb>`, without TMDB `ser-Q<wikidata>`, otherwise
    /// `ser-n-<name>`. Output only: written along, ignored when reading.
    public var id: String {
        if let t = tmdbId { return "ser-\(t)" }
        if let w = wikidataId, w.count > 1, w.first == "Q", w.dropFirst().allSatisfy(\.isNumber) { return "ser-\(w)" }
        return "ser-n-" + Self.namePart(title)
    }

    /// Lowercase letters and digits, umlauts spelled out, everything else a hyphen.
    public static func namePart(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "ä": r += "ae"   // language-check: german-data
            case "ö": r += "oe"   // language-check: german-data
            case "ü": r += "ue"   // language-check: german-data
            case "ß": r += "ss"   // language-check: german-data
            case "a"..."z", "0"..."9": r.append(c)
            default: if !r.isEmpty, r.last != "-" { r += "-" }
            }
        }
        while r.last == "-" { r.removeLast() }
        return r.isEmpty ? "untitled" : r
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId)
        wikidataId = try c.decodeIfPresent(String.self, forKey: .wikidataId)
        title = try c.decode(String.self, forKey: .title)
        season = try c.decode(Int.self, forKey: .season)
        episode = try c.decode(Int.self, forKey: .episode)
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(tmdbId, forKey: .tmdbId)
        try c.encodeIfPresent(wikidataId, forKey: .wikidataId)
        try c.encode(title, forKey: .title)
        try c.encode(season, forKey: .season)
        try c.encode(episode, forKey: .episode)
        try c.encodeIfPresent(episodeTitle, forKey: .episodeTitle)
    }
}

/// Short form for lists and search.
public struct TitleSummary: Codable, Sendable, Equatable {
    public var id: String
    public var kind: TitleKind
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    public var status: MatchStatus
    public var series: SeriesReference?
    /// Seconds.
    public var runtimeExpected: Double?
    /// Relative path to the image.
    public var poster: String?
    /// Where `poster` comes from (`Title.Images.posterOrigin`, since server session 60); missing on older servers.
    public var posterOrigin: String?
    /// Relative path to the landscape image (`Title.Images.backdrop`, since server session 73), for landscape cards.
    public var backdrop: String?
    /// Where `backdrop` comes from (`Title.Images.backdropOrigin`, since server session 73).
    public var backdropOrigin: String?
    /// Relative path to the title logo (`Title.Images.logo`, since server session 73).
    public var logo: String?
    public var tmdbId: Int?
    /// 0...1, only in searches with search text.
    public var relevance: Double?
    /// Only in searches with search text: what the title was matched on (server session 30, `TitleSearch`).
    public var matchReason: MatchReason?
    /// At least one location of a variant is currently reachable.
    public var available: Bool
    /// Only with `available: false`: `disc_image_missing` (the file is gone, its sidecar still present; the title
    /// stays with progress and watchlist) or `source_unreachable` (server session 20).
    public var availableReason: String?
    /// Values of `available_reason`.
    public static let availableReasons = ["disc_image_missing", "source_unreachable", "being_copied"]
    /// Genre families in the language of the request (`language`), then genres without a family with their Wikidata name.
    public var genres: [String]?
    /// Seconds: from the metadata, otherwise `runtime_expected`.
    public var runtime: Double?
    /// Is on the watchlist of the requesting account (`/lists/watchlist`).
    public var watchlisted: Bool?
    /// Only for titles with a DVD variant (MPEG-2): status of the conversion to H.264.
    public var conversion: ConversionStatus?
    /// Formats of the reachable variants by resolution (since server session 73, task 68), best first:
    /// `uhd` (4K), `bluray` (HD, 720p/1080p), `hddvd` (HD, named as HD DVD), `dvd` (SD). Missing without a variant with video.
    public var formats: [String]?
    /// Highest resolution of the variants: `2160p`, `1080p`, `720p`, `576p`, `480p` (since server session 73).
    public var resolution: String?
    /// HDR types of all variants without `sdr` (since server session 73); missing for pure SDR.
    public var hdr: [HDR]?
    /// `true`: a variant has places the disc could not be read (`File.integrity`); the disc should be read again. Missing otherwise.
    public var damaged: Bool?
    /// Values of `formats`, best first.
    public static let formatValues = ["uhd", "bluray", "hddvd", "dvd"]

    public init(id: String, kind: TitleKind, title: String, originalTitle: String? = nil, year: Int? = nil,
                status: MatchStatus, series: SeriesReference? = nil, runtimeExpected: Double? = nil, poster: String? = nil,
                tmdbId: Int? = nil, relevance: Double? = nil, available: Bool, genres: [String]? = nil, runtime: Double? = nil) {
        self.genres = genres
        self.runtime = runtime
        self.id = id
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.status = status
        self.series = series
        self.runtimeExpected = runtimeExpected
        self.poster = poster
        self.tmdbId = tmdbId
        self.relevance = relevance
        self.available = available
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, kind, title, originalTitle = "original_title", year, status, series, runtimeExpected = "runtime_expected", poster, posterOrigin = "poster_origin"
        case backdrop, backdropOrigin = "backdrop_origin", logo
        case tmdbId = "tmdb_id", relevance, matchReason = "match_reason", available, availableReason = "available_reason", genres, runtime, watchlisted, conversion
        case formats, resolution, hdr, damaged
    }
}

/// Movie or series episode with identity and all variants.
public struct Title: Codable, Sendable, Equatable {
    public struct Images: Codable, Sendable, Equatable {
        public var poster: String?
        public var backdrop: String?
        public var logo: String?
        /// Where `poster` comes from (since server session 60): `lookup` (poster from the lookup, portrait), `series` (the
        /// series' poster), `thumbnail` (frame from the movie by the converter, landscape), `candidate` (image of the matched
        /// candidate when there is no poster: logo or Wikidata image, often landscape or transparent). Open value list.
        public var posterOrigin: String?
        /// Source, author and license of the poster, as far as known.
        public var posterAttribution: ImageAttribution?
        /// Only without `poster` (since server session 64): why the title has none although the matched candidate lists an
        /// image. `image_photo` (photo of an event, location, people or advertising), `image_without_reference` (neither
        /// poster nor logo), `image_unchecked` (the image source did not respond during the lookup). Open value list.
        public var posterReason: String?
        /// Only with `backdrop` (since server session 66): source, author and license of the landscape image, as far as known
        /// (TMDB with `credit`, Commons at least with `page`).
        public var backdropAttribution: ImageAttribution?
        /// Only with `backdrop` (since server session 73): `lookup` (TMDB backdrop or Wikidata P18, landscape), `series` (the
        /// series' backdrop), `still` (frame from the own variant by the converter, job `backdrop_image`). Open value list.
        public var backdropOrigin: String?
        /// Only with `logo` (since server session 73): source of the logo (TMDB with `credit`).
        public var logoAttribution: ImageAttribution?

        /// Values of `backdrop_origin`.
        public static let backgroundOrigins = ["lookup", "series", "still"]
        /// Values of `poster_origin`.
        public static let posterOrigins = ["lookup", "series", "thumbnail", "candidate"]
        /// Values of `poster_reason`.
        public static let posterReasons = ["image_photo", "image_without_reference", "image_unchecked"]

        public init(poster: String? = nil, backdrop: String? = nil, logo: String? = nil, posterOrigin: String? = nil,
                    posterAttribution: ImageAttribution? = nil, posterReason: String? = nil, backdropAttribution: ImageAttribution? = nil) {
            self.poster = poster
            self.backdropAttribution = backdropAttribution
            self.backdrop = backdrop
            self.logo = logo
            self.posterOrigin = posterOrigin
            self.posterAttribution = posterAttribution
            self.posterReason = posterReason
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case poster, backdrop, logo, posterOrigin = "poster_origin", posterAttribution = "poster_attribution", posterReason = "poster_reason"
            case backdropAttribution = "backdrop_attribution", backdropOrigin = "backdrop_origin", logoAttribution = "logo_attribution"
        }
    }

    /// Enriched data from the lookup (Wikidata, TMDB with key), not part of the
    /// identity. Texts in `text_language` (request `language`); if a text is missing there, the one in the
    /// other language (de/en) is given.
    public struct Metadata: Codable, Sendable, Equatable {
        public var director: [String]?
        /// Genre names in `text_language`, same order as `genreIds`.
        public var genres: [String]?
        /// Plot (TMDB `overview`, only with key).
        public var content: String?
        /// Original language, ISO 639-2/B.
        public var language: String?
        /// Language of the texts in this response, ISO 639-2/B (`ger`, `eng`).
        public var textLanguage: String?
        /// Short description (Wikidata `schema:description`).
        public var description: String?
        /// Wikidata IDs of the genres (filter `genre=`, `genres` of the families in `GET /genres`).
        public var genreIds: [String]?
        /// Genre families of the genres (`GenreFamilies`), names in `text_language`; `other` if a
        /// genre has no family.
        public var families: [GenreFamilyShort]?
        /// Seconds.
        public var runtime: Double?
        /// First release, `YYYY-MM-DD` or only `YYYY`.
        public var releaseDate: String?
        /// Main cast, at most 10.
        public var cast: [String]?
        public var originalTitle: String?
        public var imdbId: String?
        /// FSK rating (0, 6, 12, 16, 18), if known.
        public var fsk: Int?
        /// TMDB rating 0...10 (only with key).
        public var rating: Double?
        /// Only for episodes.
        public var episodeTitle: String?
        public var episodeDescription: String?
        /// `wikidata`, `tmdb`.
        public var sources: [String]?
        public var fetchedAt: Timestamp?

        public init(director: [String]? = nil, genres: [String]? = nil, content: String? = nil, language: String? = nil,
                    textLanguage: String? = nil, description: String? = nil, genreIds: [String]? = nil, runtime: Double? = nil,
                    releaseDate: String? = nil, cast: [String]? = nil, originalTitle: String? = nil,
                    imdbId: String? = nil, fsk: Int? = nil, rating: Double? = nil, episodeTitle: String? = nil,
                    episodeDescription: String? = nil, sources: [String]? = nil, fetchedAt: Timestamp? = nil) {
            self.director = director
            self.genres = genres
            self.content = content
            self.language = language
            self.textLanguage = textLanguage
            self.description = description
            self.genreIds = genreIds
            self.runtime = runtime
            self.releaseDate = releaseDate
            self.cast = cast
            self.originalTitle = originalTitle
            self.imdbId = imdbId
            self.fsk = fsk
            self.rating = rating
            self.episodeTitle = episodeTitle
            self.episodeDescription = episodeDescription
            self.sources = sources
            self.fetchedAt = fetchedAt
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case director, genres, content, language, textLanguage = "text_language", description, genreIds = "genre_ids", runtime, releaseDate = "release_date"
            case cast, originalTitle = "original_title", imdbId = "imdb_id", fsk, rating, episodeTitle = "episode_title", episodeDescription = "episode_description", sources
            case fetchedAt = "fetched_at", families
        }
    }

    public var id: String
    public var kind: TitleKind
    public var identity: Identity
    public var variants: [File]
    public var images: Images?
    public var metadata: Metadata?
    public var createdAt: Timestamp?
    public var changedAt: Timestamp?
    /// Newest check report; `nil` as long as there is none.
    public var lastCheck: CheckSummary?
    /// Is on the watchlist of the requesting account (only with token; the ETag then depends on it).
    public var watchlisted: Bool?

    public init(id: String, kind: TitleKind, identity: Identity, variants: [File], images: Images? = nil,
                metadata: Metadata? = nil, createdAt: Timestamp? = nil, changedAt: Timestamp? = nil,
                lastCheck: CheckSummary? = nil, watchlisted: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.identity = identity
        self.variants = variants
        self.images = images
        self.metadata = metadata
        self.createdAt = createdAt
        self.changedAt = changedAt
        self.lastCheck = lastCheck
        self.watchlisted = watchlisted
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, kind, identity, variants, images, metadata, createdAt = "created_at", changedAt = "changed_at"
        case lastCheck = "last_check", watchlisted
    }
}

/// Who the title is, with status and evidence.
public struct Identity: Codable, Sendable, Equatable {
    public var tmdbId: Int?
    /// `Q` followed by digits.
    public var wikidataId: String?
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    /// Seconds according to the database.
    public var runtimeExpected: Double?
    public var series: SeriesReference?
    public var status: MatchStatus
    public var evidence: [Evidence]
    public var locked: Bool
    public var lockedAt: Timestamp?
    /// Name of the token or user.
    public var lockedBy: String?
    public var origin: Origin?

    public init(tmdbId: Int? = nil, wikidataId: String? = nil, title: String, originalTitle: String? = nil,
                year: Int? = nil, runtimeExpected: Double? = nil, series: SeriesReference? = nil, status: MatchStatus,
                evidence: [Evidence] = [], locked: Bool = false, lockedAt: Timestamp? = nil, lockedBy: String? = nil,
                origin: Origin? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.runtimeExpected = runtimeExpected
        self.series = series
        self.status = status
        self.evidence = evidence
        self.locked = locked
        self.lockedAt = lockedAt
        self.lockedBy = lockedBy
        self.origin = origin
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tmdbId = "tmdb_id", wikidataId = "wikidata_id", title, originalTitle = "original_title", year, runtimeExpected = "runtime_expected"
        case series, status, evidence, locked, lockedAt = "locked_at", lockedBy = "locked_by", origin
    }
}

/// A comparison that supports or questions the identity.
public struct Evidence: Codable, Sendable, Equatable {
    public var field: EvidenceField
    /// Where `value` comes from.
    public var source: Origin
    public var value: JSONValue
    public var comparisonSource: Origin?
    public var comparisonValue: JSONValue?
    /// For `runtime`: allowed deviation in seconds (default 180).
    public var tolerance: Double?
    /// `nil` when there is nothing to compare.
    public var matches: Bool?
    /// If `value` is a server text (note): its code and its values (Message.swift).
    public var valueCode: String?
    public var valueValues: [String: JSONValue]?
    /// Why `matches` stayed empty although a comparison was made (since server session 59): for `runtime` the code
    /// `runtime_other_variant` (file up to 8 % longer, up to 25 % with a variant word in the name, a second piece of evidence matches).
    /// Since server session 65 also with `matches: true`: `runtime_parts` (the file is one part, all parts together match).
    /// Text, code and values like `reason`.
    public var hint: String?
    public var hintCode: String?
    public var hintValues: [String: JSONValue]?

    public init(field: EvidenceField, source: Origin, value: JSONValue, comparisonSource: Origin? = nil,
                comparisonValue: JSONValue? = nil, tolerance: Double? = nil, matches: Bool?, valueCode: String? = nil,
                valueValues: [String: JSONValue]? = nil, hint: Message? = nil) {
        self.valueCode = valueCode
        self.valueValues = valueValues
        self.hint = hint?.text
        self.hintCode = hint?.code
        self.hintValues = hint?.valuesOrNil
        self.field = field
        self.source = source
        self.value = value
        self.comparisonSource = comparisonSource
        self.comparisonValue = comparisonValue
        self.tolerance = tolerance
        self.matches = matches
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case field, source, value, comparisonSource = "comparison_source", comparisonValue = "comparison_value", tolerance, matches
        case valueCode = "value_code", valueValues = "value_values"
        case hint, hintCode = "hint_code", hintValues = "hint_values"
    }

    /// Evidence whose value is a server text.
    public init(field: EvidenceField, source: Origin, _ m: Message, comparisonSource: Origin? = nil, comparisonValue: JSONValue? = nil,
                matches: Bool?) {
        self.init(field: field, source: source, value: .text(m.text), comparisonSource: comparisonSource, comparisonValue: comparisonValue,
                  matches: matches, valueCode: m.code, valueValues: m.valuesOrNil)
    }
}

/// `PUT /titles/{id}/identity`. `Changeable` fields distinguish missing (unchanged) and `null`
/// (delete); the others cannot be deleted.
public struct IdentityChange: Codable, Sendable, Equatable {
    public var tmdbId: Changeable<Int>
    public var wikidataId: Changeable<String>
    public var title: String?
    public var originalTitle: Changeable<String>
    public var year: Changeable<Int>
    public var kind: TitleKind?
    public var series: Changeable<SeriesReference>
    public var status: MatchStatus?
    public var locked: Bool?
    /// Appears as evidence with source `user`.
    public var note: String?

    public init(tmdbId: Changeable<Int> = .unchanged, wikidataId: Changeable<String> = .unchanged,
                title: String? = nil, originalTitle: Changeable<String> = .unchanged, year: Changeable<Int> = .unchanged,
                kind: TitleKind? = nil, series: Changeable<SeriesReference> = .unchanged, status: MatchStatus? = nil,
                locked: Bool? = nil, note: String? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.kind = kind
        self.series = series
        self.status = status
        self.locked = locked
        self.note = note
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tmdbId = "tmdb_id", wikidataId = "wikidata_id", title, originalTitle = "original_title", year, kind, series, status, locked, note
    }
}

/// Item of the review list.
public struct CheckItem: Codable, Sendable, Equatable {
    public struct Candidate: Codable, Sendable, Equatable {
        /// A reason for or against the candidate, as a message (`text_code`, `text_values`).
        public struct Reason: Codable, Sendable, Equatable {
            public var text: String
            public var textCode: String?
            public var textValues: [String: JSONValue]?

            public init(text: String, textCode: String? = nil, textValues: [String: JSONValue]? = nil) {
                self.text = text
                self.textCode = textCode
                self.textValues = textValues
            }

            public init(_ m: Message) { self.init(text: m.text, textCode: m.code, textValues: m.valuesOrNil) }

            enum CodingKeys: String, CodingKey, CaseIterable { case text, textCode = "text_code", textValues = "text_values" }
        }

        public var tmdbId: Int?
        public var wikidataId: String?
        public var title: String
        public var year: Int?
        /// 0...1
        public var points: Double?
        /// Where the candidate comes from (`wikidata` or `tmdb`), since server session 54.
        public var source: Origin?
        public var originalTitle: String?
        /// Poster of the candidate via the server (`/titles/{id}/candidates/{candidate}/image`), only if the source names one.
        public var image: String?
        /// Why the candidate has this many points, in scoring order.
        public var reasons: [Reason]?

        public init(tmdbId: Int? = nil, wikidataId: String? = nil, title: String, year: Int? = nil, points: Double? = nil,
                    source: Origin? = nil, originalTitle: String? = nil, image: String? = nil, reasons: [Reason]? = nil) {
            self.tmdbId = tmdbId
            self.wikidataId = wikidataId
            self.title = title
            self.year = year
            self.points = points
            self.source = source
            self.originalTitle = originalTitle
            self.image = image
            self.reasons = reasons
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case tmdbId = "tmdb_id", wikidataId = "wikidata_id", title, year, points, source, originalTitle = "original_title", image, reasons
        }
    }

    public var title: TitleSummary
    /// Short, for humans.
    public var reason: String
    /// Code and values for `reason` (Message.swift). The confidence is in `reason_values.trust` (percent).
    public var reasonCode: String?
    public var reasonValues: [String: JSONValue]?
    public var mismatchedEvidence: Int?
    /// Possible identities, best first.
    public var candidates: [Candidate]?

    public init(title: TitleSummary, reason: String, mismatchedEvidence: Int? = nil, candidates: [Candidate]? = nil,
                reasonCode: String? = nil, reasonValues: [String: JSONValue]? = nil) {
        self.title = title
        self.reason = reason
        self.mismatchedEvidence = mismatchedEvidence
        self.candidates = candidates
        self.reasonCode = reasonCode
        self.reasonValues = reasonValues
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case title, reason, reasonCode = "reason_code", reasonValues = "reason_values", mismatchedEvidence = "mismatched_evidence", candidates
    }
}

/// `GET /titles`.
public struct SearchResult: Codable, Sendable, Equatable {
    public var items: [TitleSummary]
    public var next: Cursor?
    /// Total hits, across all pages.
    public var total: Int?

    public init(items: [TitleSummary], next: Cursor? = nil, total: Int? = nil) {
        self.items = items
        self.next = next
        self.total = total
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case items, next, total }
}

/// Series, aggregated from its episodes in the catalog (`GET /series`).
public struct Series: Codable, Sendable, Equatable {
    public struct Season: Codable, Sendable, Equatable {
        public var number: Int
        public var episodes: Int

        public init(number: Int, episodes: Int) {
            self.number = number
            self.episodes = episodes
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case number, episodes }
    }

    /// `ser-<tmdb_id>`, without TMDB `ser-<Wikidata ID>`, otherwise `ser-n-<name>`.
    public var id: String
    public var title: String
    public var tmdbId: Int?
    public var wikidataId: String?
    /// Ascending, with the number of episodes in the catalog.
    public var seasons: [Season]
    public var episodes: Int
    /// Episodes with progress `watched`.
    public var watched: Int
    /// Lowest season and episode.
    public var firstEpisode: TitleSummary
    /// Where to continue: the most recently started episode, after a watched one the next unwatched one,
    /// without progress the first; missing when nothing comes after the last watched one.
    public var nextEpisode: TitleSummary?
    /// Poster of the series (`/series/{id}/images/poster`), otherwise that of the first episode that has one.
    public var poster: String?
    /// Landscape image of the series (`/series/{id}/images/backdrop`), if its lookup found one.
    public var backdrop: String?
    /// Logo of the series (`/series/{id}/images/logo`, since server session 73), if TMDB has one.
    public var logo: String?
    /// At least one episode is reachable.
    public var available: Bool

    public init(id: String, title: String, tmdbId: Int? = nil, wikidataId: String? = nil, seasons: [Season], episodes: Int,
                watched: Int, firstEpisode: TitleSummary, nextEpisode: TitleSummary? = nil, poster: String? = nil, backdrop: String? = nil,
                available: Bool) {
        self.id = id
        self.title = title
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.seasons = seasons
        self.episodes = episodes
        self.watched = watched
        self.firstEpisode = firstEpisode
        self.nextEpisode = nextEpisode
        self.poster = poster
        self.backdrop = backdrop
        self.available = available
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, tmdbId = "tmdb_id", wikidataId = "wikidata_id", seasons, episodes, watched
        case firstEpisode = "first_episode", nextEpisode = "next_episode", poster, backdrop, logo, available
    }
}

/// `GET /serien`.
public struct SeriesList: Codable, Sendable, Equatable {
    public var items: [Series]
    public var next: Cursor?
    public var total: Int?

    public init(items: [Series], next: Cursor? = nil, total: Int? = nil) {
        self.items = items
        self.next = next
        self.total = total
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case items, next, total }
}

/// `GET /review`.
public struct ReviewList: Codable, Sendable, Equatable {
    public struct PerStatus: Codable, Sendable, Equatable {
        public var open: Int?
        public var suggestion: Int?

        public init(open: Int? = nil, suggestion: Int? = nil) {
            self.open = open
            self.suggestion = suggestion
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case open, suggestion }
    }

    public var items: [CheckItem]
    public var next: Cursor?
    public var total: Int
    public var perStatus: PerStatus?
    /// Movies that may be the same (same ID, different file name); not paged.
    public var duplicates: [Duplicates]?

    public init(items: [CheckItem], next: Cursor? = nil, total: Int, perStatus: PerStatus? = nil,
                duplicates: [Duplicates]? = nil) {
        self.items = items
        self.next = next
        self.total = total
        self.perStatus = perStatus
        self.duplicates = duplicates
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case items, next, total, perStatus = "per_status", duplicates = "duplicates"
    }
}

/// Titles that may be the same movie: same TMDB or Wikidata ID, but a different
/// file name (theatrical cut and final cut, MKV and disc image under another name). Part of `GET /review`.
public struct Duplicates: Codable, Sendable, Equatable {
    /// First the title that remains when consolidating.
    public var title: [TitleSummary]
    public var tmdbId: Int?
    public var wikidataId: String?
    /// Short, for humans.
    public var reason: String
    public var reasonCode: String?
    public var reasonValues: [String: JSONValue]?

    public init(title: [TitleSummary], tmdbId: Int? = nil, wikidataId: String? = nil, reason: String, reasonCode: String? = nil,
                reasonValues: [String: JSONValue]? = nil) {
        self.reasonCode = reasonCode
        self.reasonValues = reasonValues
        self.title = title
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case title, tmdbId = "tmdb_id", wikidataId = "wikidata_id", reason, reasonCode = "reason_code", reasonValues = "reason_values"
    }
}

/// `POST /review/duplicates`: `consolidate` turns the titles into one (with all variants),
/// `separated` remembers that they are different movies; they then no longer appear in
/// `duplicates`, and ingest does not consolidate them even after a confirmation.
public struct DuplicatesDecision: Codable, Sendable, Equatable {
    public struct Choice: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let consolidate: Self = "consolidate"
        public static let separated: Self = "separated"

        public static let known: [Self] = [.consolidate, .separated]
    }

    public var title: [String]
    public var decision: Choice

    public init(title: [String], decision: Choice) {
        self.title = title
        self.decision = decision
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case title, decision }
}

/// Response to `POST /review/duplicates`.
public struct DuplicatesResult: Codable, Sendable, Equatable {
    public var decision: DuplicatesDecision.Choice
    /// With `consolidate`: the title that remains (with all variants).
    public var remains: String?
    /// With `consolidate`: the titles that were dropped (event `title.removed`).
    public var removed: [String]?

    public init(decision: DuplicatesDecision.Choice, remains: String? = nil, removed: [String]? = nil) {
        self.decision = decision
        self.remains = remains
        self.removed = removed
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case decision, remains, removed }
}

/// Content of `<file>.cinevia.json` next to the file or disc image: portable match without
/// server IDs for sources and locations. One sidecar per file, containing all titles of the file.
public struct Sidecar: Codable, Sendable, Equatable {
    public static let formatName = "library-sidecar"

    /// The file next to which the sidecar lies.
    public struct SidecarFile: Codable, Sendable, Equatable {
        public var kind: FileKind
        public var size: Int64
        public var sha256: String?
        /// Relative to the source; copies with the same content.
        public var paths: [String]
        /// Missing = `original`.
        public var origin: FileOrigin?
        /// With `origin: converter`: from what and how it was generated.
        public var conversion: SidecarConversion?
        /// Tech of the file as the server read it, if the file is exactly one variant (movie,
        /// episode, result of a converter); missing for disc images with several titles. For information only:
        /// the server reads the tech from the file itself.
        public var tech: Tech?

        public init(kind: FileKind, size: Int64, sha256: String? = nil, paths: [String], origin: FileOrigin? = nil,
                    conversion: SidecarConversion? = nil, tech: Tech? = nil) {
            self.kind = kind
            self.size = size
            self.sha256 = sha256
            self.paths = paths
            self.origin = origin
            self.conversion = conversion
            self.tech = tech
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case kind, size, sha256, paths, origin, conversion, tech }
    }

    /// How a conversion was made, so that it can be recomputed later.
    public struct SidecarConversion: Codable, Sendable, Equatable {
        public var kind: JobKind
        /// Path of the original relative to the source.
        public var source: String
        public var target: [String: JSONValue]?
        public var parameter: [String: JSONValue]?
        /// Name and version, e.g. `cinevia-converter 0.1.0`.
        public var converter: String?
        public var generatedAt: Timestamp?

        public init(kind: JobKind, source: String, target: [String: JSONValue]? = nil, parameter: [String: JSONValue]? = nil,
                    converter: String? = nil, generatedAt: Timestamp? = nil) {
            self.kind = kind
            self.source = source
            self.target = target
            self.parameter = parameter
            self.converter = converter
            self.generatedAt = generatedAt
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case kind, source, target, parameter, converter, generatedAt = "generated_at" }
    }

    public var format: String
    public var version: Int
    public var file: SidecarFile
    /// All titles in this file (several for series disc images, distinguished by `playlist`).
    public var title: [SidecarTitle]
    public var writtenAt: Timestamp

    public init(file: SidecarFile, title: [SidecarTitle], writtenAt: Timestamp,
                format: String = Sidecar.formatName, version: Int = 1) {
        self.format = format
        self.version = version
        self.file = file
        self.title = title
        self.writtenAt = writtenAt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case format, version, file, title, writtenAt = "written_at"
    }
}

/// A title in a sidecar.
public struct SidecarTitle: Codable, Sendable, Equatable {
    /// ID on the server that wrote the file.
    public var titleId: String
    public var kind: TitleKind
    /// Playlist in the disc image, e.g. `00800.mpls`; missing for plain files.
    public var playlist: String?
    public var duration: Double?
    public var identity: Identity

    public init(titleId: String, kind: TitleKind, playlist: String? = nil, duration: Double? = nil, identity: Identity) {
        self.titleId = titleId
        self.kind = kind
        self.playlist = playlist
        self.duration = duration
        self.identity = identity
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titleId = "title_id", kind, playlist, duration, identity }
}

/// A genre family (`GET /genres`) or a Wikidata genre (in `genres` of a family) with
/// the number of titles.
public struct Genre: Codable, Sendable, Equatable {
    /// Family (`drama`, `science-fiction`, `other`, `GenreFamilies.all`) or Wikidata ID of the
    /// genres in it, e.g. `Q471839`.
    public var id: String
    /// Name in the language of the request (for genres without a label there, in the other one).
    public var name: String
    public var count: Int
    /// Only for families: the Wikidata genres in it, most frequent first.
    public var genres: [Genre]?

    public init(id: String, name: String, count: Int, genres: [Genre]? = nil) {
        self.id = id
        self.name = name
        self.count = count
        self.genres = genres
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, name, count, genres }
}

/// Family of a title in `metadata.families`.
public struct GenreFamilyShort: Codable, Sendable, Equatable {
    /// `drama`, `science-fiction`, ... or `other`.
    public var id: String
    /// Name in `text_language`.
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, name }
}

/// Response of `GET /genres`: genre families, most frequent first, `other` last.
public struct GenreList: Codable, Sendable, Equatable {
    public var items: [Genre]
    /// Language of the names, ISO 639-2/B.
    public var language: String

    public init(items: [Genre], language: String) {
        self.items = items
        self.language = language
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case items, language }
}

/// `GET /export` (schema `CatalogExport`), from a client's point of view: read the header, pass the rest on.
/// The server defines the content of `title` and `access` (Sources/cinevia-server/Catalog/Catalog+Export.swift).
public struct ExportFile: Codable, Sendable, Equatable {
    public var format: String
    public var version: Int
    public var created: Timestamp
    public var program: String
    public var title: [JSONValue]
    public var separated: [[Int]]
    /// From version 2
    public var profiles: [JSONValue]?
    public var access: JSONValue?
    /// From version 3
    public var jobs: [JSONValue]?
    /// From version 4: partial export of only this source (`GET /export?source=`)
    public var source: String?
    /// From version 4: lookup per series
    public var seriesLookup: [JSONValue]?

    public init(format: String = "cinevia-export", version: Int = 4, created: Timestamp, program: String, title: [JSONValue] = [],   // matches Catalog+Export.formatName
                separated: [[Int]] = [], profiles: [JSONValue]? = nil, access: JSONValue? = nil, jobs: [JSONValue]? = nil,
                source: String? = nil, seriesLookup: [JSONValue]? = nil) {
        self.format = format
        self.version = version
        self.created = created
        self.program = program
        self.title = title
        self.separated = separated
        self.profiles = profiles
        self.access = access
        self.jobs = jobs
        self.source = source
        self.seriesLookup = seriesLookup
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case format, version, created, program, title, separated, profiles, access, jobs, source, seriesLookup = "series_lookup" }
}

/// Origin of an image for display (server session 60): images from Wikimedia Commons are mostly under a
/// free license that requires attribution of author and license.
public struct ImageAttribution: Codable, Sendable, Equatable {
    /// `commons`, `tmdb` or `converter` (frame from the movie). Open value list.
    public var source: String
    /// Page of the image (Commons file page) with all details.
    public var page: String?
    /// Short name of the license as Commons calls it (`CC BY-SA 4.0`, `Public domain`).
    public var license: String?
    public var licenseUrl: String?
    /// Author as plain text (without HTML).
    public var author: String?
    /// Sentence the source requires when shown (server session 65): for `tmdb` `tmdbCredit`. Clients show it as is.
    public var credit: String?

    public init(source: String, page: String? = nil, license: String? = nil, licenseUrl: String? = nil, author: String? = nil,
                credit: String? = nil) {
        self.credit = credit
        self.source = source
        self.page = page
        self.license = license
        self.licenseUrl = licenseUrl
        self.author = author
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case source, page, license, licenseUrl = "license_url", author, credit }

    /// Credit that the TMDB terms require for every application using the TMDB API (verbatim, English).
    public static let tmdbCredit = "This product uses the TMDB API but is not endorsed or certified by TMDB."
    /// Images from TMDB (poster, backdrop): source, page and credit.
    public static let tmdb = ImageAttribution(source: "tmdb", page: "https://www.themoviedb.org/", credit: tmdbCredit)
}
