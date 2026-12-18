import CineviaProtocol
import Foundation

/// Metadata, filters and genres as on the server (`GET /titles?genre=&year_from=&year_to=&fsk=&sort=&language=`,
/// `GET /genres`, `metadata` in `GET /titles/{id}`). The example data have demo metadata (`sources: ["demo"]`)
/// in de and en; the demo catalog takes them from `catalog.json`.
public struct TitleFilter: Sendable, Equatable {
    public enum Sort: String, Sendable, CaseIterable { case name, year, added, runtime }
    public var genre: String?
    public var yearFrom: Int?
    public var yearTo: Int?
    public var fsk: Int?
    public var sort: Sort?
    public var descending = false
    /// "de" or "en"
    public var language = "de"
    /// Only DVD titles in this conversion state (`TitleSummary.conversion`).
    public var conversion: [ConversionStatus] = []
    /// Only available (true) or unavailable (false) titles (`?available=`).
    public var available: Bool?

    public init(genre: String? = nil, yearFrom: Int? = nil, yearTo: Int? = nil, fsk: Int? = nil,
                sort: Sort? = nil, descending: Bool = false, language: String = "de") {
        self.genre = genre; self.yearFrom = yearFrom; self.yearTo = yearTo; self.fsk = fsk
        self.sort = sort; self.descending = descending; self.language = language
    }

    /// From the query; error text for 400 on invalid values.
    public static func off(_ q: [String: [String]], acceptLanguage: String?) -> Result<TitleFilter, Invalid> {
        var f = TitleFilter()
        f.genre = q["genre"]?.first.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        for (field, path) in [("year_from", \TitleFilter.yearFrom), ("year_to", \TitleFilter.yearTo)] {
            guard let w = q[field]?.first else { continue }
            guard w.count == 4, let j = Int(w) else { return .failure(.init(field: field, text: "\(field): year (four digits)")) }
            f[keyPath: path] = j
        }
        if let v = f.yearFrom, let b = f.yearTo, v > b { return .failure(.init(field: "year_from", text: "year_from not after year_to")) }
        if let w = q["fsk"]?.first {
            guard let n = Int(w), [0, 6, 12, 16, 18].contains(n) else { return .failure(.init(field: "fsk", text: "fsk: one of the levels 0, 6, 12, 16, 18")) }
            f.fsk = n
        }
        if let w = q["sort"]?.first, !w.isEmpty {
            let fromPoint = w.hasPrefix("-")
            guard let s = Sort(rawValue: String(fromPoint ? w.dropFirst() : Substring(w))) else {
                return .failure(.init(field: "sort", text: "sort: one of name, year, added, runtime; prefix - for descending"))
            }
            f.sort = s
            f.descending = fromPoint
        }
        for w in (q["conversion"] ?? []).flatMap({ $0.split(separator: ",").map(String.init) }) {
            let u = ConversionStatus(rawValue: w)
            guard ConversionStatus.known.contains(u) else {
                return .failure(.init(field: "conversion", text: "conversion: one of \(ConversionStatus.known.map(\.rawValue).joined(separator: ", "))"))
            }
            f.conversion.append(u)
        }
        if let w = q["available"]?.first {
            guard w == "true" || w == "false" else { return .failure(.init(field: "available", text: "available: true or false")) }
            f.available = w == "true"
        }
        guard let s = textLanguage(q["language"]?.first, acceptLanguage: acceptLanguage) else {
            return .failure(.init(field: "language", text: "language: de or en (also ger, eng, deu, de-DE ...)"))
        }
        f.language = s
        return .success(f)
    }

    public struct Invalid: Error, Sendable { public var field: String, text: String }

    /// `language=` (de, en, ger, eng, deu, de-DE), otherwise Accept-Language, otherwise de; nil for an invalid parameter.
    public static func textLanguage(_ parameter: String?, acceptLanguage: String?) -> String? {
        func short(_ s: String) -> String? {
            switch LanguageCode.normalize(s.trimmingCharacters(in: .whitespaces)) {
            case "ger": "de"
            case "eng": "en"
            default: nil
            }
        }
        if let p = parameter { return short(p) }
        for part in (acceptLanguage ?? "").split(separator: ",") {
            if let k = short(String(part.split(separator: ";").first ?? "")) { return k }
        }
        return "de"
    }
}

extension Catalog {
    func metadata(_ t: Entry, language: String) -> Title.Metadata? {
        guard var m = language == "en" ? (t.metadataEn ?? t.metadata) : (t.metadata ?? t.metadataEn) else { return nil }
        let e = Self.classification(t)
        if !e.families.isEmpty {
            m.families = e.families.compactMap { GenreFamilies.family($0).map { GenreFamilyShort(id: $0.id, name: $0.name(language)) } }
        }
        return m
    }

    /// Genres of a title with names per language (from `genre_ids` and `genres` of both records).
    static func genreNames(_ t: Entry) -> [(id: String, de: String?, en: String?)] {
        var r: [(id: String, de: String?, en: String?)] = []
        for (m, en) in [(t.metadata, false), (t.metadataEn, true)] {
            guard let m, let ids = m.genreIds, let names = m.genres else { continue }
            for (id, name) in zip(ids, names) {
                if let i = r.firstIndex(where: { $0.id == id }) {
                    if en { r[i].en = name } else { r[i].de = name }
                } else {
                    r.append((id, en ? nil : name, en ? name : nil))
                }
            }
        }
        return r
    }

    /// Genre families and genres without a family (IDs), as on the server (`GenreFamilies`).
    static func classification(_ t: Entry) -> (families: [String], other: [String]) {
        var memory: [String: [String]] = [:]
        return GenreFamilies.sort(Self.genreNames(t).map { ($0.id, [$0.de, $0.en].compactMap { $0 }) }, memory: &memory)
    }

    /// Short form: family names in `language`, then genres without a family.
    func genreDisplay(_ t: Entry, language: String) -> [String]? {
        let e = Self.classification(t)
        let names = Self.genreNames(t)
        let r = GenreFamilies.names(families: e.families, other: e.other, language: language) { id in
            names.first { $0.id == id }.flatMap { language == "en" ? ($0.en ?? $0.de) : ($0.de ?? $0.en) }
        }
        return r.isEmpty ? nil : r
    }

    func year(_ t: Entry) -> Int? {
        t.identity.year ?? (t.metadata ?? t.metadataEn)?.releaseDate.flatMap { Int($0.prefix(4)) }
    }

    func runtime(_ t: Entry) -> Double? { (t.metadata ?? t.metadataEn)?.runtime ?? t.identity.runtimeExpected }

    static func matches(_ t: Entry, year: Int?, _ f: TitleFilter) -> Bool {
        let m = [t.metadata, t.metadataEn].compactMap { $0 }
        if let family = f.genre.flatMap(GenreFamilies.find) {
            guard classification(t).families.contains(family.id) else { return false }
        } else if let g = f.genre?.lowercased() {
            let ids = m.flatMap { $0.genreIds ?? [] }.map { $0.lowercased() }
            let names = m.flatMap { $0.genres ?? [] }.map { $0.lowercased() }
            guard ids.contains(g) || names.contains(g) else { return false }
        }
        if f.yearFrom != nil || f.yearTo != nil {
            guard let j = year, j >= (f.yearFrom ?? .min), j <= (f.yearTo ?? .max) else { return false }
        }
        if let limit = f.fsk {
            guard let x = m.first?.fsk, x <= limit else { return false }
        }
        return true
    }

    /// `GET /titles` with search (also across the metadata), filters and sorting.
    public func list(search: String?, status: [MatchStatus]?, kind: TitleKind?, filter f: TitleFilter) -> SearchResult {
        let request = TitleSearch.Request(search ?? "")
        var hit: [(TitleSearch.Hit?, Entry)] = []
        for t in allTitle {
            if let status, !status.contains(t.identity.status) { continue }
            if let kind, t.kind != kind { continue }
            if !Self.matches(t, year: year(t), f) { continue }
            if !f.conversion.isEmpty { guard let u = conversion(t), f.conversion.contains(u) else { continue } }
            if let v = f.available, available(t) != v { continue }
            if request.empty { hit.append((nil, t)); continue }
            if let r = TitleSearch.hit(request, searchData(t).form) { hit.append((r, t)) }
        }
        if let s = f.sort {
            // Compute the keys once, sort indexes (load test offen.md 56)
            let fromPoint = f.descending
            var episode = Array(hit.indices)
            if s == .name {
                let names = hit.map { searchData($0.1).name }
                episode.sort { a, b in names[a] == names[b] ? a < b : (fromPoint ? names[a] > names[b] : names[a] < names[b]) }
            } else {
                let values: [Double?] = hit.indices.map { n in
                    switch s {
                    case .year: year(hit[n].1).map(Double.init)
                    // Example data: order of addition to the catalog
                    case .added: Double(n)
                    case .runtime: runtime(hit[n].1)
                    case .name: nil
                    }
                }
                episode.sort { a, b in
                    switch (values[a], values[b]) {
                    case let (x?, y?): x == y ? a < b : (fromPoint ? x > y : x < y)
                    case (.some, nil): true
                    case (nil, .some): false
                    default: a < b
                    }
                }
            }
            hit = episode.map { hit[$0] }
        } else if !request.empty {
            // Quality as on the server, then catalog order; episodes of a series by season and episode
            var episode = Array(hit.indices)
            let series = hit.map { $0.1.identity.series.map { ($0.title, $0.season, $0.episode) } }
            episode.sort { a, b in
                if let v = TitleSearch.Hit.before(hit[a].0!, hit[b].0!) { return v }
                if let x = series[a], let y = series[b], x.0 == y.0, (x.1, x.2) != (y.1, y.2) { return (x.1, x.2) < (y.1, y.2) }
                return a < b
            }
            hit = episode.map { hit[$0] }
        }
        return SearchResult(items: hit.map { r, t in
            var k = short(t, relevance: r?.relevance, language: f.language)
            k.matchReason = r?.reason
            return k
        }, total: hit.count)
    }

    /// `GET /genres`: genre families, most frequent first, `other` last, with their genres (as on the server).
    public func genres(language: String) -> GenreList {
        var perFamily: [String: Int] = [:]
        var perGenre: [String: [String: (String, Int)]] = [:]
        for t in allTitle {
            let e = Self.classification(t)
            for f in e.families { perFamily[f, default: 0] += 1 }
            for g in Self.genreNames(t) {
                guard let name = language == "en" ? (g.en ?? g.de) : (g.de ?? g.en) else { continue }
                var families = GenreFamilies.families(id: g.id, names: [g.de, g.en].compactMap { $0 })
                if families.isEmpty { families = [GenreFamilies.miscellaneous] }
                for f in families { perGenre[f, default: [:]][g.id, default: (name, 0)].1 += 1 }
            }
        }
        func sort(_ a: Genre, _ b: Genre) -> Bool { (b.count, a.name.lowercased()) < (a.count, b.name.lowercased()) }
        let e = perFamily.compactMap { id, n -> Genre? in
            guard let f = GenreFamilies.family(id) else { return nil }
            let parts = (perGenre[id] ?? [:]).map { Genre(id: $0.key, name: $0.value.0, count: $0.value.1) }.sorted(by: sort)
            return Genre(id: id, name: f.name(language), count: n, genres: parts)
        }.sorted { a, b in
            let sa = a.id == GenreFamilies.miscellaneous, sb = b.id == GenreFamilies.miscellaneous
            if sa != sb { return sb }
            return a.count != b.count ? a.count > b.count : GenreFamilies.position(a.id) < GenreFamilies.position(b.id)
        }
        return GenreList(items: e, language: language == "en" ? "eng" : "ger")
    }
}

/// Demo metadata of the example data (freely written, `sources: ["demo"]`).
enum DemoMetadata {
    static func record(de: Bool, description: String, genres: [String], genreIds: [String], runtime: Double?, date: String?,
                     director: [String], cast: [String], original: String?, imdb: String?, fsk: Int?, language: String,
                     episodeTitle: String? = nil, episodeDescription: String? = nil) -> Title.Metadata {
        Title.Metadata(director: director, genres: genres, language: language, textLanguage: de ? "ger" : "eng", description: description,
                        genreIds: genreIds, runtime: runtime, releaseDate: date, cast: cast, originalTitle: original,
                        imdbId: imdb, fsk: fsk, episodeTitle: episodeTitle, episodeDescription: episodeDescription,
                        sources: ["demo"], fetchedAt: ExampleData.snapshot)
    }

    static let divide = (
        record(de: true, description: "Endzeitfilm: Nach einem Atomschlag sitzen Hausbewohner im Keller fest (Demo-Text)",  // language-check: german-data (de metadata)
             genres: ["Horrorfilm", "Science-Fiction-Film"], genreIds: ["Q200092", "Q471839"], runtime: 6720, date: "2011-03-13",  // language-check: german-data (de metadata)
             director: ["Xavier Gens"], cast: ["Lauren German", "Michael Biehn", "Milo Ventimiglia", "Rosanna Arquette"],
             original: "The Divide", imdb: "tt1535616", fsk: 18, language: "eng"),
        record(de: false, description: "Post-apocalyptic film: after a nuclear attack, tenants are trapped in a basement (demo text)",
             genres: ["horror film", "science fiction film"], genreIds: ["Q200092", "Q471839"], runtime: 6720, date: "2011-03-13",
             director: ["Xavier Gens"], cast: ["Lauren German", "Michael Biehn", "Milo Ventimiglia", "Rosanna Arquette"],
             original: "The Divide", imdb: "tt1535616", fsk: 18, language: "eng"))

    static func got(_ episodeDe: String, _ episodeEn: String, title: String, date: String) -> (Title.Metadata, Title.Metadata) {
        (record(de: true, description: "Fantasy-Fernsehserie nach den Romanen von George R. R. Martin (Demo-Text)",  // language-check: german-data (de metadata)
              genres: ["Fantasyfilm", "Filmdrama"], genreIds: ["Q157394", "Q130232"], runtime: nil, date: date,
              director: ["Tim Van Patten"], cast: ["Sean Bean", "Lena Headey", "Emilia Clarke", "Peter Dinklage"],
              original: title, imdb: nil, fsk: 16, language: "eng", episodeTitle: title, episodeDescription: episodeDe),
         record(de: false, description: "Fantasy television series based on the novels by George R. R. Martin (demo text)",
              genres: ["fantasy film", "drama film"], genreIds: ["Q157394", "Q130232"], runtime: nil, date: date,
              director: ["Tim Van Patten"], cast: ["Sean Bean", "Lena Headey", "Emilia Clarke", "Peter Dinklage"],
              original: title, imdb: nil, fsk: 16, language: "eng", episodeTitle: title, episodeDescription: episodeEn))
    }

    static let gotOne = got("Ein Bote aus dem Norden bringt beunruhigende Nachrichten (Demo-Text)",  // language-check: german-data (de metadata)
                             "A messenger from the north brings troubling news (demo text)", title: "Winter Is Coming", date: "2011-04-17")
    static let gotTwo = got("Die Reise nach Süden beginnt (Demo-Text)", "The journey south begins (demo text)",  // language-check: german-data (de metadata)
                             title: "The Kingsroad", date: "2011-04-24")
}
