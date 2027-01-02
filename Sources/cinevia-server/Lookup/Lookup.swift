#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import CineviaProtocol
import NIOConcurrencyHelpers

/// Lookup against external sources: Wikidata (SPARQL, no key) always, TMDB only with
/// `tmdbKey`. Returns candidates with points; what goes into the identity
/// is decided by `Catalog.lookUp` (never `confirmed`).
final class Lookup: @unchecked Sendable {
    let store: Store
    private let key: NIOLockedValueBox<String?>

    /// Changeable at runtime since server session 65 (`PATCH /settings` with `tmdb_key`): the lookup version
    /// states whether TMDB is on, so the next run looks up every title once more.
    var tmdbKey: String? { key.withLockedValue { $0 } }

    init(store: Store, tmdbKey: String?) {
        self.store = store
        key = NIOLockedValueBox(Self.clean(tmdbKey))
    }

    func tmdbSet(_ s: String?) { key.withLockedValue { $0 = Self.clean(s) } }

    private static func clean(_ s: String?) -> String? { s.flatMap { $0.withoutBorder(" ").isEmpty ? nil : $0.withoutBorder(" ") } }

    struct Candidate: Codable, Sendable, Equatable {
        var source: Origin
        var wikidataId: String?
        var tmdbId: Int?
        var tmdbSeries: Int?
        var imdbId: String?
        var title: String
        var originalTitle: String?
        var year: Int?
        /// Seconds; the first value (Wikidata) or the runtime from TMDB.
        var duration: Double?
        var series: Bool
        /// Address of the poster (Commons or TMDB).
        var poster: String?
        /// Logo (Wikidata P154), for series without a poster.
        var logo: String? = nil
        /// Landscape image: TMDB backdrop or Wikidata P18 (whether it is landscape is checked by `backdrop(_:)`).
        var backdrop: String? = nil
        /// Further names (aliases de/en), only for comparison.
        var names: [String]? = nil
        var points: Double = 0
        /// Only set if a later, shorter search text found it (0.1 points less).
        var searchText: String? = nil
        /// Why it has this many points (`reasons(_:_:)`), since lookup version 8; the texts are rebuilt on output.
        var reasons: [CheckItem.Candidate.Reason]? = nil
        /// All runtimes from Wikidata (P2047, seconds), only if there are several (server session 59): theatrical and
        /// longer variant, mostly without a qualifier. Compared against the closest one (`nextDuration`).
        var durations: [Double]? = nil
        /// Runtime from TMDB (seconds) next to the one from Wikidata (server session 65, only with a key): one more
        /// source in the comparison (`nextDuration`); if it matches, the evidence states `comparison_source` `tmdb`.
        var tmdbDuration: Double? = nil
        /// Source, author and license of `poster` (otherwise `logo`), only on the matched candidate (server session 60,
        /// lookup version 12; `imageAttribution(_:)`).
        var imageAttribution: ImageAttribution? = nil
        /// `image`: `poster` comes from Wikidata P18 (any image of the object), not from P3383 (film poster). Since
        /// server session 64 (lookup version 13) such an image is rated on the matched candidate (`imageVerdict`).
        var posterKind: String? = nil
        /// Why the image from P18 did not become a poster (`photo`, `without_reference`, `unchecked`); `poster` is then empty.
        var imageReason: String? = nil
    }

    enum Problem: Error, CustomStringConvertible {
        case service(String, Int, String? = nil)
        var description: String {
            switch self { case let .service(d, s, start): "\(d) responds \(s)\(start.map { ": " + $0 } ?? "")" }
        }
    }

    // MARK: Wikidata

    /// Film, feature film, animated film (2), television film, short film, animated short film, anime short film; television series, miniseries.
    /// The two short-film subclasses since server session 56: Big Buck Bunny (Q282456) and Sol Levante (Q90691447) are
    /// only those, not "short film" (run 53: no candidate).
    static let wikidataTypes = ["Q11424", "Q24869", "Q29168811", "Q202866", "Q506240", "Q24862", "Q17517379", "Q117209498", "Q5398426", "Q1259759"]
    static let seriesTypes: Set<String> = ["Q5398426", "Q1259759"]

    static func sparqlText(_ s: String) -> String {
        "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"").replacing("\n", with: " ") + "\""
    }

    /// Query by search text (EntitySearch), Wikidata ID or TMDB ID.
    static func sparql(search: String? = nil, language: String = "de", wikidataId: String? = nil, tmdbId: Int? = nil) -> String {
        var selection = ""
        if let search {
            selection = """
                SERVICE wikibase:mwapi { bd:serviceParam wikibase:endpoint "www.wikidata.org"; wikibase:api "EntitySearch";
                  mwapi:search \(sparqlText(search)); mwapi:language "\(language)"; mwapi:limit "50". ?item wikibase:apiOutputItem mwapi:item. }
                """
        } else if let wikidataId, wikidataId.allSatisfy({ $0.isLetter || $0.isNumber }) {
            selection = "VALUES ?item { wd:\(wikidataId) }"
        } else if let tmdbId {
            selection = "{ ?item wdt:P4947 \"\(tmdbId)\" } UNION { ?item wdt:P4983 \"\(tmdbId)\" }"
        }
        // fallback for the original title (server session 57): all values of P1476 and the codes of the original language;
        // the choice is made in Swift (`originalTitleFallback`). Only for the query by ID (one object): in the search
        // over 50 objects, the titles per language multiplied the rows (Q42051: eight) up to the limit.
        let fallback = search == nil ? """

              OPTIONAL { ?item wdt:P1476 ?every }
              OPTIONAL { ?item wdt:P364 ?us . OPTIONAL { ?us wdt:P424 ?uc1 } OPTIONAL { ?us wdt:P218 ?uc2 } }
            """ : ""
        return """
            SELECT ?item ?itemLabel ?type ?date ?start ?tmdb ?tmdbSeries ?imdb ?duration ?poster ?image ?logo ?original ?alias ?english\(search == nil ? " ?every ?uc1 ?uc2" : "") WHERE {
              \(selection)
              ?item wdt:P31 ?type . VALUES ?type { \(wikidataTypes.map { "wd:" + $0 }.joined(separator: " ")) }
              OPTIONAL { ?item wdt:P577 ?date }
              OPTIONAL { ?item wdt:P580 ?start }
              OPTIONAL { ?item wdt:P4947 ?tmdb } OPTIONAL { ?item wdt:P4983 ?tmdbSeries } OPTIONAL { ?item wdt:P345 ?imdb }
              OPTIONAL { ?item p:P2047/psv:P2047 [ wikibase:quantityAmount ?duration; wikibase:quantityUnit wd:Q7727 ] }
              OPTIONAL { ?item wdt:P3383 ?poster }
              OPTIONAL { ?item wdt:P18 ?image }
              OPTIONAL { ?item wdt:P154 ?logo }
              OPTIONAL { ?item wdt:P1476 ?original . ?item wdt:P364 ?originalLanguage . OPTIONAL { ?originalLanguage wdt:P424 ?code1 }
                OPTIONAL { ?originalLanguage wdt:P218 ?code2 } FILTER(LANGMATCHES(LANG(?original), ?code1) || LANGMATCHES(LANG(?original), ?code2)) }\(fallback)
              OPTIONAL { ?item skos:altLabel ?alias FILTER(LANG(?alias) = "\(language)" || LANG(?alias) = "en") }
              OPTIONAL { ?item rdfs:label ?en FILTER(LANG(?en) = "en") } OPTIONAL { ?item rdfs:label ?mul FILTER(LANG(?mul) = "mul") }
              BIND(COALESCE(?en, ?mul) AS ?english)
              SERVICE wikibase:label { bd:serviceParam wikibase:language "\(language),en". }
            } LIMIT 1000
            """
    }

    struct SparqlResponse: Decodable {
        struct Value: Decodable {
            var value: String
            var lang: String?
            enum CodingKeys: String, CodingKey { case value, lang = "xml:lang" }
        }
        struct Results: Decodable { var bindings: [[String: Value]] }
        var results: Results
    }

    /// Merges rows per object: earliest year, otherwise first values.
    static func candidates(sparql json: String) throws -> [Candidate] {
        let a = try JSONDecoder().decode(SparqlResponse.self, from: Data(json.utf8))
        var row: [String] = []
        var after: [String: Candidate] = [:]
        // P18 (image) only if there is no P3383 (film poster): posters are rarely free; on Commons
        // they are almost always missing (Pi 09.11.2026: 2 of 91 objects with P3383, 23 with P18)
        var images: [String: String] = [:]
        // series rarely have a publication date (P577), mostly only the start (P580): year from that
        var beginning: [String: Int] = [:]
        // fallback for the original title: all values of P1476 with language, codes of the original language (P364)
        var every: [String: [(value: String, language: String?)]] = [:]
        var originalLanguages: [String: Set<String>] = [:]
        // all values of P2047 (server session 59, owner 13.11.): the rows always came, only the first was read
        var durations: [String: [Double]] = [:]
        for b in a.results.bindings {
            guard let item = b["item"]?.value, let q = item.split(separator: "/").last.map(String.init) else { continue }
            let type = b["type"]?.value.split(separator: "/").last.map(String.init) ?? ""
            var k = after[q] ?? Candidate(source: .wikidata, wikidataId: q, title: b["itemLabel"]?.value ?? q, series: false)
            if after[q] == nil { row.append(q) }
            if seriesTypes.contains(type) { k.series = true }
            if let d = b["date"]?.value, d.count >= 4, let j = Int(d.prefix(4)), j > 1800 { k.year = min(k.year ?? j, j) }
            if let d = b["start"]?.value, d.count >= 4, let j = Int(d.prefix(4)), j > 1800 { beginning[q] = min(beginning[q] ?? j, j) }
            if k.tmdbId == nil, let t = b["tmdb"].flatMap({ Int($0.value) }) { k.tmdbId = t }
            if k.tmdbSeries == nil, let t = b["tmdbSeries"].flatMap({ Int($0.value) }) { k.tmdbSeries = t }
            if k.imdbId == nil { k.imdbId = b["imdb"]?.value }
            if let m = b["duration"].flatMap({ Double($0.value) }), m > 0 {
                if k.duration == nil { k.duration = m * 60 }
                if !(durations[q] ?? []).contains(m * 60) { durations[q, default: []].append(m * 60) }
            }
            if k.poster == nil, let p = b["poster"]?.value { k.poster = commonsImage(p) }
            if images[q] == nil, let p = b["image"]?.value { images[q] = commonsImage(p) }
            if k.backdrop == nil, let p = b["image"]?.value { k.backdrop = commonsImage(p, width: 1280) }
            if k.logo == nil, let p = b["logo"]?.value { k.logo = commonsImage(p) }
            if k.originalTitle == nil, let o = b["original"]?.value, o != k.title { k.originalTitle = o }
            if let j = b["every"], !(every[q] ?? []).contains(where: { $0.value == j.value && $0.language == j.lang }) { every[q, default: []].append((j.value, j.lang)) }
            for c in ["uc1", "uc2"] { if let w = b[c]?.value { originalLanguages[q, default: []].insert(w) } }
            // English label (session 55): for an English inventory list or disc when the German label differs.
            // Wikidata often lists it only as "mul" (multilingual), e.g. "Star Wars: Episode V – The Empire Strikes Back".
            if let en = b["english"]?.value, en != k.title, !(k.names ?? []).contains(en) { k.names = [en] + (k.names ?? []) }
            if let al = b["alias"]?.value, al != k.title, !(k.names ?? []).contains(al), (k.names?.count ?? 0) < 13 { k.names = (k.names ?? []) + [al] }
            after[q] = k
        }
        for (q, b) in images where after[q]?.poster == nil { after[q]?.poster = b; after[q]?.posterKind = "image" }
        for (q, j) in beginning where after[q]?.year == nil { after[q]?.year = j }
        for (q, d) in durations where d.count > 1 { after[q]?.durations = d }
        for (q, values) in every where after[q]?.originalTitle == nil {
            if let o = originalTitleFallback(values, originalLanguages: originalLanguages[q] ?? []), o != after[q]?.title { after[q]?.originalTitle = o }
        }
        // without a label in de/en the label service returns the ID: then original title or alias
        return row.compactMap { q in
            guard var k = after[q] else { return nil }
            if k.title == q, let fallback = k.originalTitle ?? k.names?.first {
                k.title = fallback
                if k.originalTitle == fallback { k.originalTitle = nil }
            }
            return k
        }
    }

    /// Original title when the query found none in the original language (server session 57). First the value whose
    /// language without region matches the original language (P364 "American English" `en-us` vs. the title in `en`:
    /// `LANGMATCHES` requires the full code), then the only value (also the same text in several languages; that was
    /// the behavior before session 56 for films without P364). With several different ones and no matching language, none: an arbitrary one
    /// was the Korean one for tit-222.
    static func originalTitleFallback(_ values: [(value: String, language: String?)], originalLanguages: Set<String>) -> String? {
        func stem(_ s: String) -> String { String(s.lowercased().prefix { $0 != "-" && $0 != "_" }) }
        let codes = Set(originalLanguages.map(stem))
        if let w = values.first(where: { w in w.language.map { s in codes.contains { $0 == stem(s) || LanguageCode.equal($0, stem(s)) } } ?? false }) {
            return w.value
        }
        let texts = Set(values.map(\.value))
        return texts.count == 1 ? texts.first : nil
    }

    /// `http://commons.wikimedia.org/wiki/Special:FilePath/X.jpg` -> https, 500 pixels wide.
    static func commonsImage(_ s: String, width: Int = 500) -> String {
        var u = s.hasPrefix("http://") ? "https://" + s.dropFirst(7) : s
        if !u.contains("?") { u += "?width=\(width)" }
        return u
    }

    /// Address of a backdrop that is usable as one: a TMDB backdrop is always landscape, an image from
    /// Commons (P18) only if it is at least 4:3 wide. For that the server fetches it once into the
    /// cache (`images/`), from which it is later also served. `nil` without an image, for
    /// portrait format, or when Commons is not responding (the next lookup tries again).
    func backdrop(_ k: Candidate?) async -> String? {
        guard let u = k?.backdrop else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return u }
        guard let (path, _) = try? await store.image(u), let b = Posix.readFile(path, atMost: 20 << 20) else { return nil }
        return ImageDimensions.landscape(b) ? u : nil
    }

    /// Address of a poster that is usable as one (list 15 item 5): TMDB posters are always portrait;
    /// an image from Commons (P3383, fallback P18, logo P154) only if it is taller than wide. A landscape
    /// P18 thus only becomes a backdrop (`backdrop(_:)`). If Commons is not responding, the image stays
    /// unchecked (as before the check; a poster is better than none).
    func poster(_ u: String?) async -> String? {
        guard let u else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return u }
        guard let (path, _) = try? await store.image(u), let b = Posix.readFile(path, atMost: 20 << 20) else { return u }
        return ImageDimensions.dimensions(b) == nil || ImageDimensions.portrait(b) ? u : nil
    }

    /// Attribution of an image (server session 60): for Commons the file page, license and author from `imageinfo`
    /// (`extmetadata`), via the cache like the Wikidata responses (30 days); for TMDB only the source.
    /// If Commons does not respond, source and page remain (the page also states the license).
    func imageAttribution(_ u: String?) async -> ImageAttribution? { await imageSpecs(u)?.attribution }

    /// What Commons says about an image: the attribution and, for rating an image from P18, categories and
    /// description. One query per image (version 13: the same as for the attribution, with two more fields).
    struct ImageSpecs: Sendable, Equatable {
        var attribution: ImageAttribution
        /// Categories of the file page as Commons lists them (`A|B|C`); nil if Commons did not respond.
        var categories: String?
        var description: String?
    }

    static func commonsApi(_ name: String) -> String {
        "https://commons.wikimedia.org/w/api.php?action=query&format=json&prop=imageinfo&iiprop=extmetadata"
            + "&iiextmetadatafilter=LicenseShortName%7CLicenseUrl%7CArtist%7CCategories%7CImageDescription&titles=File%3A" + name
    }

    /// Did Commons give no answer for an image of this candidate (network error, 429, 5xx)? Then backdrop, poster or its rating
    /// are only provisional, and the lookup has to ask again. A final answer, also "not found", is in the cache. Ask after
    /// `rated`, `poster` and `backdrop`; `poster` is the one of the candidate before the rating.
    func imagesOpen(_ k: Candidate?, poster: String?) -> Bool {
        guard let k else { return false }
        func open(_ key: String) -> Bool { (try? store.item(key)) == .some(nil) }
        func image(_ u: String?) -> Bool { u.map { !$0.hasPrefix("https://image.tmdb.org/") && open($0) } ?? false }
        if k.imageReason == "unchecked", let file = poster.flatMap(Self.commonsFile), open(Self.commonsApi(file)) { return true }
        return image(k.backdrop) || image(k.poster)
    }

    func imageSpecs(_ u: String?) async -> ImageSpecs? {
        guard let u else { return nil }
        if u.hasPrefix("https://image.tmdb.org/") { return ImageSpecs(attribution: .tmdb) }
        guard let name = Self.commonsFile(u) else { return nil }
        var a = ImageSpecs(attribution: ImageAttribution(source: "commons", page: "https://commons.wikimedia.org/wiki/File:" + name))
        if let (status, text, _) = try? await store.text(Self.commonsApi(name), distance: .milliseconds(200), valid: Self.isJSON), status == 200, let text {
            if let m = Self.commonsLicense(text) { a.attribution.license = m.license; a.attribution.licenseUrl = m.url; a.attribution.author = m.author }
            if let m = Self.commonsMetadata(text) {
                a.categories = m["Categories"] ?? ""
                a.description = m["ImageDescription"].map(Self.plaintext)
            }
        }
        return a
    }

    // MARK: Rating an image from P18 (server session 64, app finding 19)

    /// Does an image from Wikidata P18 fit the work as a poster? P18 is "any image of the object": on the Pi, of 21
    /// such images 11 were photos (convention cosplay for Shaun of the Dead, premiere, festival, filming location, bus ad,
    /// theme park, museum) or unrelated (a screensaver for Matrix), 10 were posters or logotypes.
    enum ImageVerdict: Equatable, Sendable {
        /// A poster: counts like P3383.
        case poster
        /// Logotype or title card: counts like P154, after a logo from P154.
        case logo
        /// Not a poster. `photo`: shot of an event, filming location, people or advertising; `without_reference`: neither poster nor
        /// logotype recognizable; `unchecked`: Commons did not respond.
        case mismatched(String)
    }

    /// Words that name a poster or a logotype (categories, file name, description; lowercase).
    static let posterWords = ["poster", "plakat", "affiche", "locandina"]   // language-check: german-data
    static let logoWords = ["logo", "title card", "titelkarte", "wordmark", "schriftzug"]   // language-check: german-data
    /// Categories Commons attaches to photos: camera, Flickr, events, filming locations, exhibitions, advertising.
    static let photoWords = ["taken with", "flickr", "cosplay", "premiere", "festival", "convention", "wondercon", "comic-con", "comic con",
                              "location shooting", "film set", "studio tour", "museum", "advertisement", "photographed in",
                              "photographs taken on"]

    /// Verdict from what Commons says about the file. A photo stays a photo even if its name contains "Poster" (the
    /// photographed poster at the bus stop); without a photo feature, a poster or logo word in the
    /// categories, the file name or the description suffices. The aspect ratio then decides as before whether a
    /// poster is shown in portrait as `lookup` or fitted as `candidate` (`poster(_:)`); it does not turn a photo
    /// into a poster: the convention photo was 3:4 portrait.
    static func imageVerdict(categories: String?, description: String?, file: String) -> ImageVerdict {
        guard let categories else { return .mismatched("unchecked") }
        let k = categories.lowercased()
        if photoWords.contains(where: { k.contains($0) }) { return .mismatched("photo") }
        let name = Query.decode(Substring(file)).lowercased().replacing("_", with: " ")
        let texts = [k, name, (description ?? "").lowercased()]
        if texts.contains(where: { t in posterWords.contains { t.contains($0) } }) { return .poster }
        if texts.contains(where: { t in logoWords.contains { t.contains($0) } }) { return .logo }
        return .mismatched("without_reference")
    }

    /// The matched candidate with a rated image (order P3383 poster, P154 logo, P18 only if it fits):
    /// - `poster` from P3383 or TMDB: unchanged.
    /// - `poster` from P18, verdict poster: stays.
    /// - verdict logo: stays only without a logo from P154 (otherwise the logo applies).
    /// - mismatched: `poster` empty, `imageReason` set; with a logo from P154 the title shows the logo, otherwise nothing.
    /// Plus the details of the image that applies afterwards (for the attribution).
    func rated(_ k: Candidate) async -> (candidate: Candidate, attribution: ImageAttribution?) {
        var k = k
        guard k.posterKind == "image", let p = k.poster, let file = Self.commonsFile(p) else {
            return (k, await imageAttribution(k.poster ?? k.logo))
        }
        let a = await imageSpecs(p)
        switch Self.imageVerdict(categories: a?.categories, description: a?.description, file: file) {
        case .poster: return (k, a?.attribution)
        case .logo:
            if k.logo == nil { return (k, a?.attribution) }
            k.poster = nil
        case .mismatched(let reason):
            k.poster = nil; k.imageReason = reason
        }
        return (k, await imageAttribution(k.logo))
    }

    /// File name (encoded as in the address) from `.../wiki/Special:FilePath/<name>?width=500`.
    static func commonsFile(_ u: String) -> String? {
        guard u.hasPrefix("https://commons.wikimedia.org/"), let r = u.range(of: "/Special:FilePath/") else { return nil }
        let name = u[r.upperBound...].prefix { $0 != "?" && $0 != "#" }
        return name.isEmpty ? nil : String(name)
    }

    /// `extmetadata` of the first page from the `imageinfo` response (raw values); `nil` without a page or details.
    static func commonsMetadata(_ text: String) -> [String: String]? {
        struct Value: Decodable { var value: String? }
        struct Info: Decodable { var extmetadata: [String: Value]? }
        struct Page: Decodable { var imageinfo: [Info]? }
        struct Query: Decodable { var pages: [String: Page]? }
        struct Response: Decodable { var query: Query? }
        guard let a = try? JSONDecoder().decode(Response.self, from: Data(text.utf8)),
              let m = a.query?.pages?.values.first?.imageinfo?.first?.extmetadata else { return nil }
        return m.compactMapValues(\.value)
    }

    /// License, license address and author from the `imageinfo` response; `nil` without a page or details.
    static func commonsLicense(_ text: String) -> (license: String?, url: String?, author: String?)? {
        guard let m = commonsMetadata(text) else { return nil }
        func value(_ k: String) -> String? {
            m[k].map(plaintext).flatMap { $0.isEmpty ? nil : $0 }
        }
        let r = (license: value("LicenseShortName"), url: value("LicenseUrl"), author: value("Artist"))
        return r.license == nil && r.url == nil && r.author == nil ? nil : r
    }

    /// HTML (Commons delivers `Artist` as a link) as one line of text: tags removed, the usual entities resolved.
    static func plaintext(_ html: String) -> String {
        var r = "", inDay = false
        for z in html {
            if z == "<" { inDay = true } else if z == ">" { inDay = false } else if !inDay { r.append(z.isNewline ? " " : z) }
        }
        for (e, z) in [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            r = r.replacing(e, with: z)
        }
        return r.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// Complete JSON (not truncated, not HTML)?
    @Sendable static func isJSON(_ t: String) -> Bool {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(t.utf8))) != nil
    }

    func wikidata(_ sparql: String) async throws -> [Candidate] {
        let url = "https://query.wikidata.org/sparql?format=json&query=" + Fetch.encoded(sparql)
        // Wikidata itself aborts queries after 60 s
        let (status, text, start) = try await store.text(url, header: [("Accept", "application/sparql-results+json")], timeout: 65,
                                                           valid: Self.isJSON)
        guard status == 200, let text else {
            if status == 400 || status == 404 { return [] }
            throw Problem.service("Wikidata", status, start)
        }
        return try Self.candidates(sparql: text)
    }

    // MARK: TMDB

    struct TMDBHit: Decodable {
        var id: Int
        var title: String?
        var name: String?
        var original_title: String?
        var original_name: String?
        var release_date: String?
        var first_air_date: String?
        var runtime: Int?
        var poster_path: String?
        var backdrop_path: String? = nil
    }

    struct TMDBSearch: Decodable { var results: [TMDBHit] }

    /// v3 key (32 hex characters) as `api_key`, otherwise as a read token (v4, Bearer).
    func tmdb(_ path: String, _ query: [(String, String)]) async throws -> String? {
        guard let s = tmdbKey else { return nil }
        let parts = query.map { "\($0.0)=\(Fetch.encoded($0.1))" }
        let without = "https://api.themoviedb.org/3" + path + (parts.isEmpty ? "" : "?" + parts.joined(separator: "&"))
        let v3 = s.count == 32 && s.allSatisfy(\.isHexDigit)
        let url = v3 ? without + (parts.isEmpty ? "?" : "&") + "api_key=" + Fetch.encoded(s) : without
        let (status, text, start) = try await store.text(url, key: without, header: v3 ? [] : [("Authorization", "Bearer " + s)],
                                                           distance: .milliseconds(100), valid: Self.isJSON)
        if status == 404 { return nil }
        guard status == 200 else { throw Problem.service("TMDB", status, start) }
        return text
    }

    static func tmdbCandidate(_ t: TMDBHit, series: Bool) -> Candidate {
        let date = series ? t.first_air_date : t.release_date
        let title = (series ? t.name : t.title) ?? ""
        let original = series ? t.original_name : t.original_title
        return Candidate(source: .tmdb, tmdbId: series ? nil : t.id, tmdbSeries: series ? t.id : nil, title: title,
                        originalTitle: original == title ? nil : original, year: date.flatMap { Int($0.prefix(4)) },
                        duration: t.runtime.flatMap { $0 > 0 ? Double($0 * 60) : nil }, series: series,
                        poster: t.poster_path.map { "https://image.tmdb.org/t/p/w500" + $0 },
                        backdrop: t.backdrop_path.map { "https://image.tmdb.org/t/p/w1280" + $0 })
    }

    /// Adds details for a TMDB ID (German title, runtime, poster).
    func tmdbSupplement(_ k: Candidate) async throws -> Candidate {
        guard tmdbKey != nil, let id = k.series ? k.tmdbSeries : k.tmdbId else { return k }
        guard let text = try await tmdb(k.series ? "/tv/\(id)" : "/movie/\(id)", [("language", "de-DE")]) else { return k }
        let d = Self.tmdbCandidate(try JSONDecoder().decode(TMDBHit.self, from: Data(text.utf8)), series: k.series)
        var r = k
        // for a candidate from Wikidata its runtime stays; the one from TMDB is added (server session 65)
        if k.source == .tmdb || k.duration == nil { r.duration = d.duration ?? k.duration }
        else if let t = d.duration, t != k.duration, !(k.durations ?? []).contains(t) { r.tmdbDuration = t }
        // a TMDB poster is a film poster: rating an image from Wikidata P18 is not needed
        if d.poster != nil { r.posterKind = nil; r.imageReason = nil }
        r.poster = d.poster ?? k.poster
        r.backdrop = d.backdrop ?? k.backdrop
        r.year = k.year ?? d.year
        if r.originalTitle == nil, let o = d.originalTitle { r.originalTitle = o }
        return r
    }

    // MARK: Candidates

    struct Request: Sendable, Equatable {
        var title: String
        var year: Int?
        var series: Bool
        /// Seconds, from the file.
        var duration: Double?
        var wikidataId: String?
        var tmdbId: Int?
        /// PAL DVD (25 frames/s): films run 4 % faster than in the cinema.
        var pal: Bool = false
        /// Part of a variant on several discs (server session 65): all parts together.
        var parts: Parts?
    }

    /// Parts of a variant (disc 1/2, part A/B, Extended across two discs): count and sum of the runtimes in seconds.
    struct Parts: Sendable, Equatable {
        var count: Int
        var sum: Double
    }

    static func request(_ i: Identity, kind: TitleKind, duration: Double?, pal: Bool = false, parts: Parts? = nil) -> Request {
        let series = kind == .episode || i.series != nil
        return Request(title: i.series?.title ?? i.title, year: series ? nil : i.year, series: series, duration: series ? nil : duration,
                       wikidataId: series ? i.series?.wikidataId : i.wikidataId, tmdbId: series ? i.series?.tmdbId : i.tmdbId, pal: pal,
                       parts: series ? nil : parts)
    }

    /// The runtimes that points and reasons compare: the file's, and if it does not match but all parts
    /// together match, the sum (server session 65).
    static func durationToComparison(_ k: Candidate, _ a: Request) -> (actual: Double, expected: Double)? {
        guard !a.series, let d = a.duration, let kd = nextDuration(k, actual: d, pal: a.pal) else { return nil }
        if !runtimeMatches(actual: d, expected: kd, pal: a.pal), let t = a.parts, let s = nextDuration(k, actual: t.sum, pal: a.pal),
           runtimeMatches(actual: t.sum, expected: s, pal: a.pal) {
            return (t.sum, s)
        }
        return (d, kd)
    }

    /// Part marker at the end of a file name ("… (2001) - disc1.iso", "… Teil 2.mkv", "… CD-B"): stem without the marker   // language-check: german-data
    /// (normalized, with title and year) and the part (1 to 9 or a to d). Otherwise nil.
    static func partSpec(_ name: String) -> (stem: String, part: String)? {
        var stem = name
        if let p = stem.lastIndex(of: "."), stem.distance(from: p, to: stem.endIndex) <= 5 { stem = String(stem[..<p]) }
        var w = Match.normal(stem).split(separator: " ").map(String.init)
        guard let last = w.last else { return nil }
        let words = ["disc", "disk", "cd", "dvd", "part", "teil", "pt"]   // "teil": German file names ("Teil 2")   // language-check: german-data
        func value(_ x: String) -> String? {
            if let n = Int(x), (1...9).contains(n), x.count <= 2 { return String(n) }
            return x.count == 1 && "abcd".contains(x) ? x : nil
        }
        if let word = words.first(where: { last.hasPrefix($0) && last.count > $0.count }), let t = value(String(last.dropFirst(word.count))) {
            w.removeLast()
            return w.isEmpty ? nil : (w.joined(separator: " "), t)
        }
        if w.count >= 3, words.contains(w[w.count - 2]), let t = value(last) {
            w.removeLast(2)
            return (w.joined(separator: " "), t)
        }
        return nil
    }

    /// Words in the name that indicate a longer variant (server session 65, owner 16.11.2026).
    static let variantWords = ["extended", "director s cut", "directors cut", "director cut", "super duper cut", "langfassung",   // language-check: german-data
                                  "unrated", "uncut", "final cut", "ultimate cut", "ultimate edition", "special edition",
                                  "erweiterte fassung", "lange fassung", "redux"]   // language-check: german-data

    /// The first variant word in one of the texts (title, file name), otherwise nil.
    static func variantWord(_ texts: [String]) -> String? {
        for t in texts {
            let n = " " + Match.normal(t).split(separator: " ").joined(separator: " ") + " "
            if let w = variantWords.first(where: { n.contains(" " + $0 + " ") }) { return w }
        }
        return nil
    }

    /// Theatrical runtime vs. the file: equal within 3 minutes, for PAL also after 24/25.
    static func runtimeMatches(actual: Double, expected: Double, pal: Bool) -> Bool {
        abs(actual - expected) <= 180 || (pal && abs(actual - expected * 24_000 / 1001 / 25) <= 180)
    }

    /// The candidate's runtime the file is compared with (server session 59, (a)): the first one that matches,
    /// otherwise the closest. Wikidata often lists theatrical and longer variant (Return of the Jedi 130 and 134 min, disc 134.8).
    static func nextDuration(_ k: Candidate, actual: Double, pal: Bool) -> Double? {
        var all = k.duration.map { [$0] } ?? []
        for d in (k.durations ?? []) + (k.tmdbDuration.map { [$0] } ?? []) where !all.contains(d) { all.append(d) }
        if let p = all.first(where: { runtimeMatches(actual: actual, expected: $0, pal: pal) }) { return p }
        return all.min { abs(actual - $0) < abs(actual - $1) }
    }

    /// Where the runtime `expected` comes from: TMDB if only the second runtime from there names it, otherwise the candidate's source.
    static func durationSource(_ k: Candidate, _ expected: Double) -> Origin {
        expected == k.tmdbDuration && expected != k.duration && !(k.durations ?? []).contains(expected) ? .tmdb : k.source
    }

    /// Up to this fraction longer than Wikidata/TMDB, the file may be a different variant (server session 59, (b)).
    static let otherVariantFraction = 0.08
    /// With a variant word in the name (Extended, Director's Cut, Super Duper Cut ...) up to this fraction
    /// (server session 65, owner 16.11.2026; on the Pi Deadpool 2 Super Duper Cut at 12.6 %).
    static let variantWordFraction = 0.25

    /// If the file runs more than 3 minutes but at most 8 % longer than the candidate, and a second piece of evidence supports
    /// the work, the runtime is not counter-evidence but a hint (server session 59, owner 13.11.: Special Edition
    /// vs. theatrical cut, 10 titles on the Pi). Second evidence: the candidate's title matches, plus the checksum of the
    /// inventory list, title and year of the inventory list, or the disc label. Shorter or further off stays
    /// `matches: false`; so does it without second evidence (otherwise the runtime would say nothing against namesakes).
    static func otherVariant(actual: Double, expected: Double, evidence: [Evidence], candidate k: Candidate, variantWord word: String? = nil) -> Message? {
        guard actual > expected + 180, actual <= expected * (1 + (word == nil ? otherVariantFraction : variantWordFraction)) else { return nil }
        let q = k.source
        guard let title = evidence.last(where: { $0.field == .title && $0.source == q }), title.matches == true else { return nil }
        if evidence.contains(where: { $0.field == .year && $0.source == q && $0.matches == false }) { return nil }
        let checksum = evidence.contains { $0.field == .discId && $0.source == .existing && $0.matches == true }
        let year = k.year.map { kj in evidence.contains { $0.field == .year && $0.source == .existing && $0.value.number.map { abs($0 - Double(kj)) <= 1 } == true } } ?? false
        let titleAndYear = title.comparisonSource == .existing && year
        let label = evidence.contains { $0.field == .discTitle && $0.source == .disc && $0.matches == true }
        guard checksum || titleAndYear || label else { return nil }
        var values: [String: JSONValue] = ["minutes": .whole(Int(saturating: ((actual - expected) / 60).rounded())), "percent": .whole(Int(saturating: (100 * (actual / expected - 1)).rounded()))]
        // the word only if it carries the hint (more than 8 %): otherwise the rule applies as before
        if let word, actual > expected * (1 + otherVariantFraction) { values["variant"] = .text(word) }
        return Message("runtime_other_variant", values)
    }

    /// Runtime evidence of the file vs. the candidate: with the closest runtime (a), neutral with a hint for a
    /// possible different variant (b).
    static func runtimeEvidence(actual: Double, candidate k: Candidate, pal: Bool, evidence: [Evidence], variantWord word: String? = nil,
                              parts: Parts? = nil) -> Evidence? {
        guard let expected = nextDuration(k, actual: actual, pal: pal) else { return nil }
        let matches = runtimeMatches(actual: actual, expected: expected, pal: pal)
        // part of a variant (server session 65, owner 16.11.2026): all parts together vs. the runtime; if the sum matches,
        // the evidence matches with hint `runtime_parts`; if it is longer, the other-variant rules apply to the sum.
        if !matches, let t = parts, t.count > 1, let s = nextDuration(k, actual: t.sum, pal: pal) {
            let minutes = JSONValue.whole(Int(saturating: (t.sum / 60).rounded()))
            if runtimeMatches(actual: t.sum, expected: s, pal: pal) {
                return Evidence(field: .runtime, source: .disc, value: .number(actual), comparisonSource: durationSource(k, s), comparisonValue: .number(s),
                             tolerance: 180, matches: true, hint: Message("runtime_parts", ["parts": .whole(t.count), "minutes": minutes]))
            }
            if let h = otherVariant(actual: t.sum, expected: s, evidence: evidence, candidate: k, variantWord: word) {
                return Evidence(field: .runtime, source: .disc, value: .number(actual), comparisonSource: durationSource(k, s), comparisonValue: .number(s),
                             tolerance: 180, matches: nil, hint: h)
            }
        }
        let hint = matches ? nil : otherVariant(actual: actual, expected: expected, evidence: evidence, candidate: k, variantWord: word)
        return Evidence(field: .runtime, source: .disc, value: .number(actual), comparisonSource: durationSource(k, expected), comparisonValue: .number(expected),
                     tolerance: 180, matches: hint == nil ? matches : nil, hint: hint)
    }

    /// Media type at the end of a disc title ("Rogue One: A Star Wars Story - Blu-ray™"), server session 55.
    static let carrier = ["blu ray", "bluray", "hd dvd", "dvd", "uhd", "4k", "ultra hd", "4k ultra hd"]

    /// A name (of the candidate, of a disc) and a title mean the same work: similar via the search texts of both
    /// (without variant, disc and media-type suffix, series prefix), or the name ends with the title without its
    /// series prefix ("Star Wars Episode VI: Return of the Jedi" for "Star Wars – Return of the Jedi"; server session 55,
    /// run 52: two discs stayed open because Wikidata puts the episode first).
    static func sameWork(_ name: String, _ title: String) -> Bool {
        // the name itself first: everything that matched before session 55 still matches
        let names = [name] + searchTexts(name), texts = searchTexts(title)
        if names.contains(where: { n in texts.contains { Match.similar(n, $0) } }) { return true }
        let normal = names.map(Match.normal)
        for t in texts.dropFirst() {
            let x = Match.normal(t)
            guard x.split(separator: " ").count >= 2, x.count >= 8 else { continue }
            if normal.contains(where: { $0.hasSuffix(" " + x) }) { return true }
        }
        return false
    }

    /// Leading articles that a disc label often omits ("EMPIRE_STRIKES_BACK" for "The Empire Strikes Back").
    static let article = Search.articles

    /// Like `sameWork`, plus without leading articles on both sides (server session 56). Only for disc labels and
    /// disc titles vs. a title: there the article is often missing; when comparing titles with each other it counts.
    /// The rest must have at least two words and eight characters ("The Thing" vs. "THING" stays without evidence).
    static func sameLabel(_ label: String, _ title: String) -> Bool {
        if sameWork(label, title) { return true }
        func without(_ s: String) -> String {
            let w = Match.normal(s).split(separator: " ")
            return (w.count > 1 && article.contains(String(w[0])) ? w.dropFirst() : w[...]).joined(separator: " ")
        }
        let b = without(label)
        guard b.split(separator: " ").count >= 2, b.count >= 8 else { return false }
        return searchTexts(title).contains { without($0) == b }
    }

    static let variants = ["kinofassung", "extended",   // language-check: german-data
                             "extended edition", "extended cut", "directors cut", "director s cut",
                            "super duper cut", "special edition", "uncut", "remastered", "unrated", "theatrical cut"]

    /// Search texts, best first: the title without variant/disc suffix, without series prefix
    /// ("Star Wars – A New Hope" -> "A New Hope"), with umlauts instead of ae/oe/ue.
    static func searchTexts(_ title: String) -> [String] {
        var t = title
        // " - disc1", " - Disc 2", " - Kinofassung" at the end   // language-check: german-data
        for separator in [" - ", " – "] {
            if let r = t.ranges(of: separator).last {
                let rest = Match.normal(String(t[r.upperBound...]))
                if rest.hasPrefix("disc") || rest.hasPrefix("cd") || variants.contains(rest) || carrier.contains(where: { rest == $0 || rest.hasPrefix($0 + " ") }) {
                    t = String(t[..<r.lowerBound])
                }
            }
        }
        let n = Match.normal(t)
        for f in variants where n.hasSuffix(" " + f) {
            let words = t.split(separator: " ")
            t = words.dropLast(f.split(separator: " ").count).joined(separator: " ")
            break
        }
        var r = [t.withoutBorder(" ")]
        for separator in [" – ", " - ", ": "] {
            if let x = t.firstRange(of: separator) {
                let after = String(t[x.upperBound...]).withoutBorder(" ")
                if after.count >= 4 { r.append(after) }
                break
            }
        }
        if t.contains("oe") || t.contains("ae") || t.contains("ue") {
            r.append(t.replacing("oe", with: "ö").replacing("ae", with: "ä").replacing("ue", with: "ü"))   // language-check: german-data
        }
        var watched = Set<String>()
        return r.filter { !$0.isEmpty && watched.insert($0).inserted }
    }

    /// Candidates, best first: via known IDs, otherwise search per search text (de, then en) until
    /// one is unique, otherwise TMDB search. Hits from later search texts count 0.1 less.
    func candidates(_ a: Request) async throws -> [Candidate] {
        var k: [Candidate] = []
        if a.wikidataId != nil || a.tmdbId != nil {
            k = try await wikidata(Self.sparql(wikidataId: a.wikidataId, tmdbId: a.wikidataId == nil ? a.tmdbId : nil))
        } else {
            for (n, text) in Self.searchTexts(a.title).enumerated() {
                var b = a
                b.title = text
                var new = try await wikidata(Self.sparql(search: text))
                if new.isEmpty { new = try await wikidata(Self.sparql(search: text, language: "en")) }
                for x in new.indices {
                    new[x].points = max(0, Self.points(new[x], b) - (n == 0 ? 0 : 0.1))
                    if n > 0 { new[x].searchText = text }
                }
                for x in new where !k.contains(where: { $0.wikidataId == x.wikidataId }) { k.append(x) }
                if Self.unique(k.sorted { $0.points > $1.points }, a) != nil { break }
            }
        }
        if k.isEmpty, a.wikidataId == nil, tmdbKey != nil {
            var q = [("query", a.title), ("language", "de-DE")]
            if let j = a.year { q.append((a.series ? "first_air_date_year" : "year", "\(j)")) }
            if let text = try await tmdb(a.series ? "/search/tv" : "/search/movie", q) {
                k = try JSONDecoder().decode(TMDBSearch.self, from: Data(text.utf8)).results.prefix(10).map { Self.tmdbCandidate($0, series: a.series) }
            }
        }
        for n in k.indices {
            let full = Self.points(k[n], a)
            // if the full title scores just as high, the shorter search text no longer counts
            if full >= k[n].points { k[n].searchText = nil }
            k[n].points = max(k[n].points, full)
        }
        k.sort { $0.points > $1.points }
        k = Array(k.filter { $0.points > 0 }.prefix(8))
        if let earliest = k.first, earliest.points >= 0.7 {
            k[0] = try await tmdbSupplement(earliest)
            k[0].points = max(earliest.points, Self.points(k[0], a))
        }
        for n in k.indices { k[n].reasons = Self.reasons(k[n], a).map(CheckItem.Candidate.Reason.init) }
        // if the first one wins only because the others are merely similarly named, that is added as a reason (no silent winner)
        if let a1 = k.first, a1.points >= 0.7 {
            let near = k.dropFirst().filter { $0.points > a1.points - 0.15 && $0.wikidataId != a1.wikidataId }
            if !near.isEmpty, Self.onlyEqual(a1, near, a) {
                k[0].reasons = (k[0].reasons ?? []) + [CheckItem.Candidate.Reason(Message("candidate_only_match", ["count": .whole(near.count)]))]
            }
        }
        return k
    }

    /// The reasons behind `points(_:_:)` for humans (review list), in the same order; only what counts.
    static func reasons(_ k: Candidate, _ a: Request) -> [Message] {
        let overId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.series ? k.tmdbSeries : k.tmdbId))
        let names = [k.title, k.originalTitle].compactMap { $0 } + (k.names ?? [])
        let searched = k.searchText ?? a.title
        var r: [Message] = []
        if overId { r.append(Message("candidate_via_id")) }
        else if names.contains(where: { Match.normal($0) == Match.normal(searched) }) { r.append(Message("candidate_title_equal")) }
        else if names.contains(where: { Match.similar($0, searched) }) { r.append(Message("candidate_title_similar")) }
        if let s = k.searchText { r.append(Message("candidate_search_text", ["search_text": .text(s)])) }
        if let j = a.year, let kj = k.year {
            let w: [String: JSONValue] = ["year": .whole(kj), "expected": .whole(j)]
            r.append(j == kj ? Message("candidate_year_equal", ["year": .whole(kj)]) : Message(abs(j - kj) == 1 ? "candidate_year_near" : "candidate_year_different", w))
        }
        if let v = durationToComparison(k, a) {
            let d = v.actual, kd = v.expected, m = Int(saturating: (kd / 60).rounded())
            r.append(runtimeMatches(actual: d, expected: kd, pal: a.pal) ? Message("candidate_runtime_matches", ["minutes": .whole(m)])
                     : Message("candidate_runtime_different", ["minutes": .whole(m), "file_minutes": .whole(Int(saturating: (d / 60).rounded()))]))
        }
        if (a.series ? k.tmdbSeries : k.tmdbId) != nil { r.append(Message("candidate_tmdb_id")) }
        if k.series != a.series { r.append(Message(k.series ? "candidate_is_series" : "candidate_is_movie")) }
        return r
    }

    /// Title equal (1, also via a known ID or an alias), similar (0.8) or not (0).
    static func titleLevel(_ k: Candidate, _ a: Request) -> Double {
        let overId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.series ? k.tmdbSeries : k.tmdbId))
        let names = [k.title, k.originalTitle].compactMap { $0 } + (k.names ?? [])
        return overId || names.contains(where: { Match.normal($0) == Match.normal(a.title) }) ? 1
            : names.contains(where: { Match.similar($0, a.title) }) ? 0.8 : 0
    }

    /// 0...1: title 0.6 (equal, also alias) or 0.48 (similar), year +0.25 (equal) / +0.1 (one
    /// year off) / -0.3, title and year exact +0.1, runtime +0.15 (3 minutes) / -0.15, TMDB ID
    /// +0.1, wrong kind halved. Via a
    /// known ID the title counts as equal.
    static func points(_ k: Candidate, _ a: Request) -> Double {
        let overId = (a.wikidataId != nil && a.wikidataId == k.wikidataId) || (a.tmdbId != nil && a.tmdbId == (a.series ? k.tmdbSeries : k.tmdbId))
        let t = titleLevel(k, a)
        guard t > 0 else { return 0 }
        var p = 0.6 * t
        if let j = a.year, let kj = k.year { p += abs(j - kj) == 0 ? 0.25 : abs(j - kj) == 1 ? 0.1 : -0.3 }
        // title and year exact: ahead of prologues, making-ofs and short films with the same name
        if t == 1, !overId, let j = a.year, j == k.year { p += 0.1 }
        if let v = durationToComparison(k, a) { p += runtimeMatches(actual: v.actual, expected: v.expected, pal: a.pal) ? 0.15 : -0.15 }
        // with a TMDB ID it is the work itself, not a season or a side entry.
        if (a.series ? k.tmdbSeries : k.tmdbId) != nil { p += 0.1 }
        if k.series != a.series { p *= 0.5 }
        return (min(1, max(0, p)) * 100).rounded() / 100
    }

    /// The best candidate if it is unique: at least 0.7 points and 0.15 ahead of the next one. With the request
    /// also if it is the only one of the right kind with exactly that name and all that come closer than 0.15 are only
    /// similarly named ("Misfits" ahead of "Misfits & Monsters" and "Misfits of Science"; server session 55, run 52:
    /// 37 episodes stayed open because of this). A candidate with the same title remains a tie.
    static func unique(_ k: [Candidate], _ request: Request? = nil) -> Candidate? {
        guard let a = k.first, a.points >= 0.7 else { return nil }
        let near = k.dropFirst().filter { $0.points > a.points - 0.15 && $0.wikidataId != a.wikidataId }
        if near.isEmpty { return a }
        return onlyEqual(a, near, request) ? a : nil
    }

    /// `a` is the only one named exactly as searched, has the right kind, and none in `near` has that name.
    static func onlyEqual(_ a: Candidate, _ near: [Candidate], _ request: Request?) -> Bool {
        guard let q = request, a.series == q.series, titleLevel(a, q) == 1 else { return false }
        return near.allSatisfy { titleLevel($0, q) < 1 }
    }

    /// All names of the candidate: label, original title, aliases.
    static func names(_ k: Candidate) -> [String] {
        [k.title, k.originalTitle].compactMap { $0 } + (k.names ?? [])
    }

    /// Disc titles that did not match the title, re-evaluated after the lookup (server session 55): a German disc title
    /// (e.g. the German title of Return of the Jedi) vs. an English one from the inventory list is no contradiction if the
    /// work both match carries it as a name. Only after a candidate whose title evidence matches; the evidence
    /// then compares with the candidate. Disc labels ("RETURN_OF_THE_JEDI") without counter-evidence match
    /// if they name the same work.
    static func discTitleNew(_ evidence: [Evidence], _ k: Candidate) -> [Evidence] {
        evidence.map { b in
            guard b.field == .discTitle, b.source == .disc, b.matches != true, case let .text(raw) = b.value else { return b }
            let value = String(raw.map { $0 == "_" ? " " : $0 })
            if case let .text(v)? = b.comparisonValue, sameLabel(value, v) {
                var x = b
                x.matches = true
                return x
            }
            guard let n = names(k).first(where: { sameLabel(value, $0) }) else { return b }
            return Evidence(field: .discTitle, source: .disc, value: b.value, comparisonSource: k.source, comparisonValue: .text(n), matches: true)
        }
    }

    /// Identity with the candidate's details and evidence for them. Never `confirmed`; existing
    /// details (year, IDs) stay, contradictions become evidence with `matches: false`. `durations`: the durations of all
    /// original variants of the title (nil if one is missing); a movie keeps only disc runtimes that match one of them.
    static func apply(_ k: Candidate, on old: Identity, kind: TitleKind, duration: Double?, pal: Bool = false,
                         durations: [Double]? = nil, parts: Parts? = nil) -> Identity {
        var i = old
        let q = k.source
        let movie = !(kind == .episode || i.series != nil)
        // drop evidence from an earlier lookup; file runtime without the old comparison (same position)
        i.evidence = old.evidence.compactMap { b in
            if b.source == .wikidata || b.source == .tmdb { return nil }
            if b.field == .runtime, b.source == .disc {
                // stale (server session 56): created with an earlier main playlist (21 films on the Pi, e.g. 18750.7 s
                // for loop 00020 instead of 8087.4 s for the film); the variant's technical data has been re-read since.
                if movie, let durations, !durations.isEmpty, let w = b.value.number, !durations.contains(where: { abs(w - ($0 * 10).rounded() / 10) < 0.05 }) {
                    return nil
                }
                if b.comparisonSource != nil { return Evidence(field: .runtime, source: .disc, value: b.value, matches: nil) }
            }
            return b
        }
        let extern: Set<String> = ["wikidata", "tmdb"]
        let comparison = i.evidence.last { $0.field == .title && !extern.contains($0.source.rawValue) }?.source ?? .filename
        if kind == .episode || i.series != nil {
            if var s = i.series {
                s.wikidataId = s.wikidataId ?? k.wikidataId
                s.tmdbId = s.tmdbId ?? k.tmdbSeries
                i.evidence.append(Evidence(field: .title, source: q, value: .text(k.title), comparisonSource: comparison, comparisonValue: .text(s.title),
                                      matches: names(k).contains { sameWork($0, s.title) }))
                i.series = s
            }
        } else {
            i.wikidataId = i.wikidataId ?? k.wikidataId
            i.tmdbId = i.tmdbId ?? k.tmdbId
            i.evidence.append(Evidence(field: .title, source: q, value: .text(k.title), comparisonSource: comparison, comparisonValue: .text(old.title),
                                  matches: names(k).contains { sameWork($0, old.title) }))
            if i.evidence.last?.matches == true { i.evidence = discTitleNew(i.evidence, k) }
            if let kj = k.year {
                i.evidence.append(Evidence(field: .year, source: q, value: .whole(kj), comparisonSource: old.year == nil ? nil : comparison,
                                      comparisonValue: old.year.map { .whole($0) }, matches: old.year.map { abs($0 - kj) <= 1 }))
                if i.year == nil { i.year = kj }
            }
            if let first = k.duration {
                i.runtimeExpected = first
                // the runtime of the main variant (`duration`) is compared: the disc evidence with exactly that one, without `duration` the first.
                // A title with several files has several disc evidence items (session 55, run 52: 13067 s next to 6404.9 s).
                // .number or .whole: an integer comes back from the database as .whole; until session 55 such
                // evidence was missed, and every run appended another one from the variant.
                let disc = i.evidence.indices.filter { i.evidence[$0].field == .runtime && i.evidence[$0].source == .disc && i.evidence[$0].value.number != nil }
                let file = duration.map { d in disc.first { abs(i.evidence[$0].value.number! - (d * 10).rounded() / 10) < 0.05 } } ?? disc.first
                // variant word in the title or file name (server session 65)
                let word = variantWord([old.title] + old.evidence.compactMap { b in
                    guard b.field == .title, b.source == .filename, case let .text(t) = b.value else { return nil }
                    return t
                })
                // against the candidate's closest runtime, which then also becomes `runtimeExpected` (server session 59).
                if let n = file, let actual = i.evidence[n].value.number,
                   let b = runtimeEvidence(actual: actual, candidate: k, pal: pal, evidence: i.evidence, variantWord: word, parts: parts) {
                    i.evidence[n] = b
                    i.runtimeExpected = b.comparisonValue?.number ?? first
                } else if let d = duration, var b = runtimeEvidence(actual: d, candidate: k, pal: pal, evidence: i.evidence, variantWord: word, parts: parts) {
                    b.value = .number((d * 10).rounded() / 10)
                    i.evidence.append(b)
                    i.runtimeExpected = b.comparisonValue?.number ?? first
                }
            }
            // an original title from an earlier lookup of the same work gives way to the new one, even to none (language by P364,
            // server session 56: tit-222 carried the Korean one); one set by hand (origin `user`) is never changed.
            let same = k.wikidataId != nil && i.wikidataId == k.wikidataId || k.tmdbId != nil && i.tmdbId == k.tmdbId
            if same && old.origin != .user { i.originalTitle = k.originalTitle } else if i.originalTitle == nil { i.originalTitle = k.originalTitle }
        }
        if !i.locked, i.status != .confirmed {
            if old.origin != .user { i.origin = q }
            i.status = Match.trust(i) >= Match.thresholdSuggestion ? .suggestion : .open
        }
        return i
    }
}
