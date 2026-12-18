import CineviaProtocol

/// Synthetic catalog for the load test (offen.md 56): in addition to the example data, movies and
/// `series` series with `episodes` episodes each, with metadata (two genres, FSK, runtime, cast).
/// The titles point to the first example file; that is enough for lists, search and filters.
/// `mcp-example-server --synthetic 10000` (9,000 movies, 50 series of 20 episodes).
public enum Synthetic {
    // Genre names: Wikidata ID, German label (metadata for language de), English label.
    static let genres = [("Q130232", "Filmdrama", "drama film"), ("Q471839", "Science-Fiction-Film", "science fiction film"),  // language-check: german-data
                         ("Q157443", "Filmkomoedie", "comedy film"), ("Q2484376", "Thriller", "thriller film"),  // language-check: german-data
                         ("Q200092", "Horrorfilm", "horror film"), ("Q188473", "Actionfilm", "action film"),  // language-check: german-data
                         ("Q959790", "Kriminalfilm", "crime film"), ("Q93204", "Dokumentarfilm", "documentary film")]  // language-check: german-data
    static let words = ["Shadow", "Night", "City", "Journey", "Sea", "Light", "Winter", "Fire", "Mirror", "Garden",
                          "Time", "Dream", "Wolf", "Star", "Bridge", "Island"]

    static func metadata(_ n: Int, en: Bool) -> Title.Metadata {
        let g = [genres[n % genres.count], genres[(n / 3) % genres.count]]
        var ids: [String] = [], names: [String] = []
        for x in g where !ids.contains(x.0) { ids.append(x.0); names.append(en ? x.2 : x.1) }
        return Title.Metadata(director: ["Director \(n % 120)"], genres: names, textLanguage: en ? "eng" : "ger",
                               description: en ? "A film about things." : "Ein Film ueber \(words[n % words.count]) und \(words[(n + 3) % words.count]).",  // language-check: german-data (de metadata)
                               genreIds: ids, runtime: Double(4800 + (n * 37) % 4000), cast: ["Actor \(n % 300)", "Actress \((n * 7) % 300)"],
                               fsk: [0, 6, 12, 16, 18][n % 5], sources: ["synthetic"])
    }

    /// `total` titles, `series * episodes` of them episodes.
    public static func items(total: Int, series: Int = 50, episodes: Int = 20, file: String) -> [Catalog.Entry] {
        let movies = max(total - series * episodes, 0)
        var r: [Catalog.Entry] = []
        r.reserveCapacity(total)
        let status: [MatchStatus] = [.confirmed, .confirmed, .suggestion, .open]
        for i in 0..<movies {
            let title = "\(words[i % words.count]) \(words[(i / 7) % words.count]) \(i)"
            r.append(Catalog.Entry(id: "tit-s\(i)", kind: .movie,
                                     identity: Identity(title: title, year: 1950 + i % 75, status: status[i % status.count], origin: .filename),
                                     variants: [file], metadata: metadata(i, en: false), metadataEn: metadata(i, en: true)))
        }
        for s in 0..<series {
            for f in 0..<episodes {
                let n = movies + s * episodes + f
                let reference = SeriesReference(tmdbId: 900_000 + s, title: "Series \(s)", season: f / 10 + 1, episode: f % 10 + 1, episodeTitle: "Episode \(f + 1)")
                r.append(Catalog.Entry(id: "tit-s\(n)", kind: .episode,
                                         identity: Identity(title: "Episode \(f + 1)", year: 2000 + s % 25, series: reference, status: .suggestion, origin: .filename),
                                         variants: [file], metadata: metadata(n, en: false), metadataEn: metadata(n, en: true)))
            }
        }
        return r
    }
}

extension Catalog {
    /// Example data plus synthetic titles (Synthetic.items).
    public static func synthetic(_ total: Int, series: Int = 50, episodes: Int = 20) -> Catalog {
        let file = ExampleData.files.first?.id ?? "dat-0001"
        return Catalog(scanStep: .zero, additional: Synthetic.items(total: total, series: series, episodes: episodes, file: file))
    }
}
