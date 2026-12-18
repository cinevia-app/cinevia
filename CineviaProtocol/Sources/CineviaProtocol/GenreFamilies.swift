/// Genre families: Wikidata provides fine-grained genres, separate for movies and series ("drama television
/// series", "drama film", "crime drama"), some without a German label ("fantasy television series").
/// `GET /genres` and the filter `genre=` work with families; the names are listed here in de and en,
/// so always in the requested language. A genre without a family is listed under `other` with its
/// name from Wikidata.
///
/// Matching in two stages: first the table `match` (Q-ID -> families, also empty for "deliberately
/// other"), otherwise word rules on the names in de and en (`words`). A genre can belong to several
/// families (action comedy: action and comedy). Families follow the TMDB genre list
/// (without "TV Movie"), which clients know anyway.
///
/// The table as a page: protocol/genre-families.md (written by `CineviaProtocol/scripts/genre-families.py`).
public enum GenreFamilies {
    public struct Family: Sendable, Equatable {
        public var id: String
        public var de: String
        public var en: String

        public func name(_ language: String) -> String { GenreFamilies.isEnglish(language) ? en : de }
    }

    public static let miscellaneous = "other"

    /// Order for ties and display; `other` last.
    public static let all: [Family] = [
        Family(id: "action", de: "Action", en: "Action"),
        Family(id: "adventure", de: "Abenteuer", en: "Adventure"), // language-check: german-data
        Family(id: "animation", de: "Animation", en: "Animation"),
        Family(id: "documentary", de: "Dokumentation", en: "Documentary"), // language-check: german-data
        Family(id: "drama", de: "Drama", en: "Drama"),
        Family(id: "family", de: "Familie", en: "Family"), // language-check: german-data
        Family(id: "fantasy", de: "Fantasy", en: "Fantasy"),
        Family(id: "history", de: "Historie", en: "History"), // language-check: german-data
        Family(id: "horror", de: "Horror", en: "Horror"),
        Family(id: "comedy", de: "Komödie", en: "Comedy"), // language-check: german-data
        Family(id: "war", de: "Krieg", en: "War"), // language-check: german-data
        Family(id: "crime", de: "Krimi", en: "Crime"), // language-check: german-data
        Family(id: "music", de: "Musik", en: "Music"), // language-check: german-data
        Family(id: "mystery", de: "Mystery", en: "Mystery"),
        Family(id: "romance", de: "Romantik", en: "Romance"), // language-check: german-data
        Family(id: "science-fiction", de: "Science-Fiction", en: "Science Fiction"), // language-check: german-data
        Family(id: "thriller", de: "Thriller", en: "Thriller"),
        Family(id: "western", de: "Western", en: "Western"),
        Family(id: miscellaneous, de: "Sonstiges", en: "Other"), // language-check: german-data
    ]

    static let afterId: [String: Family] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let rank: [String: Int] = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, $0) })

    public static func family(_ id: String) -> Family? { afterId[id] }

    /// Position in `all` (for stable orderings).
    public static func position(_ id: String) -> Int { rank[id] ?? all.count }

    /// Family for an input of the filter: ID or name in de or en, case-insensitive.
    public static func find(_ input: String) -> Family? {
        let k = input.lowercased()
        return all.first { $0.id == k || $0.de.lowercased() == k || $0.en.lowercased() == k }
    }

    /// Families of a genre; empty means `other`. `names` are the labels in de and en.
    public static func families(id: String, names: [String]) -> [String] {
        if let t = match[id] { return t }
        var r: [String] = []
        for n in names {
            let k = n.lowercased()
            for (word, f) in words where k.contains(word) {
                for x in f where !r.contains(x) { r.append(x) }
            }
        }
        return r.sorted { position($0) < position($1) }
    }

    /// Families of a title from its genres (ID with names de/en), in the order of `all`;
    /// `other` is included if at least one genre has no family. `other` in the result holds the
    /// IDs of these genres. `memory` keeps the match per genre ID across many titles.
    public static func sort(_ genres: [(id: String, names: [String])], memory: inout [String: [String]]) -> (families: [String], other: [String]) {
        var f = Set<String>()
        var rest: [String] = []
        for g in genres {
            let z: [String]
            if let s = memory[g.id] { z = s } else { z = families(id: g.id, names: g.names); memory[g.id] = z }
            if z.isEmpty { if !rest.contains(g.id) { rest.append(g.id) } } else { f.formUnion(z) }
        }
        if !rest.isEmpty { f.insert(miscellaneous) }
        return (f.sorted { position($0) < position($1) }, rest)
    }

    /// Display: family names in `language`, then the names of the genres without a family (`name` returns
    /// the name of a genre in `language`, otherwise in the other language).
    public static func names(families: [String], other: [String], language: String, name: (String) -> String?) -> [String] {
        families.filter { $0 != miscellaneous }.compactMap { family($0)?.name(language) } + other.compactMap(name)
    }

    public static func isEnglish(_ language: String) -> Bool {
        let s = language.lowercased()
        return s == "en" || s == "eng" || s.hasPrefix("en-") || s.hasPrefix("en_")
    }

    // Table: Q-ID -> families. It covers all genres the lookup on the Pi (556 titles) found,
    // and common ones without a hit in the word rules. Comment: name in Wikidata (de).
    public static let match: [String: [String]] = [
        "Q56064758": ["adventure"], // Abenteuerserie // language-check: german-data
        "Q343782": ["action"], // Actionserie // language-check: german-data
        "Q1366112": ["drama"], // Dramaserie // language-check: german-data
        "Q98526245": ["fantasy"], // fantasy television series // language-check: german-data
        "Q1786567": ["drama"], // Krankenhausserie // language-check: german-data
        "Q20220309": ["horror"], // Horror-Fernsehserie // language-check: german-data
        "Q188473": ["action"], // Actionfilm // language-check: german-data
        "Q23653": [], // Anthologieserie (Form, kein Genre) // language-check: german-data
        "Q170238": ["comedy"], // Sitcom // language-check: german-data
        "Q471839": ["science-fiction"], // Science-Fiction-Film // language-check: german-data
        "Q319221": ["adventure"], // Abenteuerfilm // language-check: german-data
        "Q2484376": ["thriller"], // Thriller // language-check: german-data
        "Q157394": ["fantasy"], // Fantasyfilm // language-check: german-data
        "Q130232": ["drama"], // Filmdrama // language-check: german-data
        "Q140472311": ["science-fiction"], // science fiction television series // language-check: german-data
        "Q7644030": ["fantasy", "mystery"], // supernatural fiction // language-check: german-data
        "Q67175872": ["thriller"], // Thrillerserie // language-check: german-data
        "Q20443008": ["science-fiction"], // Dystopiefilm // language-check: german-data
        "Q200092": ["horror"], // Horrorfilm // language-check: german-data
        "Q468478": ["science-fiction"], // Space Opera // language-check: german-data
        "Q1535153": ["action", "fantasy"], // Superheldenfilm // language-check: german-data
        "Q174526": ["science-fiction"], // Cyberpunk // language-check: german-data
        "Q1200678": ["mystery"], // Mysteryfilm // language-check: german-data
        "Q3990883": ["action", "thriller"], // Actionthriller // language-check: german-data
        "Q19367312": ["crime", "thriller"], // Krimi-Thriller // language-check: german-data
        "Q959790": ["crime"], // Kriminalfilm // language-check: german-data
        "Q652256": ["history"], // Monumentalfilm // language-check: german-data
        "Q2297927": ["action", "thriller"], // Agentenfilm // language-check: german-data
        "Q9335576": ["comedy"], // komoediantische Fernsehserie // language-check: german-data
        "Q1341051": ["science-fiction"], // Endzeitfilm // language-check: german-data
        "Q47009776": ["science-fiction"], // Endzeitfilm (post-apokalyptisch) // language-check: german-data
        "Q369747": ["war"], // Kriegsfilm // language-check: german-data
        "Q2421031": ["crime"], // Neo-Noir // language-check: german-data
        "Q20656232": ["action", "science-fiction"], // Science-Fiction-Action-Film // language-check: german-data
        "Q11304653": ["thriller"], // spannender Film // language-check: german-data
        "Q2973181": [], // Spekulativer Spielfilm (Oberbegriff) // language-check: german-data
        "Q157443": ["comedy"], // Filmkomoedie // language-check: german-data
        "Q20442589": [], // LGBT-Film (Thema) // language-check: german-data
        "Q185867": ["crime"], // Film noir // language-check: german-data
        "Q17013749": ["history"], // Historienfilm // language-check: german-data
        "Q113485322": ["drama", "crime"], // Krimidrama // language-check: german-data
        "Q109733333": ["thriller"], // Politthrillerfilm // language-check: german-data
        "Q5778924": ["comedy"], // Schwarze Komoedie // language-check: german-data
        "Q172980": ["western"], // Western // language-check: german-data
        "Q2678111": ["action", "comedy"], // Actionkomoedie // language-check: german-data
        "Q491158": ["western"], // Anti-Western // language-check: german-data
        "Q15898171": ["adventure"], // Survival-Film // language-check: german-data
        "Q104765957": ["science-fiction"], // Zeitreisefilm // language-check: german-data
        "Q3072049": ["horror"], // Zombiefilm // language-check: german-data
        "Q102429885": ["drama"], // Coming-of-Age-Film // language-check: german-data
        "Q859369": ["drama", "comedy"], // Dramedy // language-check: german-data
        "Q645928": ["drama", "history"], // Filmbiografie // language-check: german-data
        "Q622548": ["comedy"], // Filmparodie // language-check: german-data
        "Q31888058": ["horror"], // Geisterfilm // language-check: german-data
        "Q496523": ["crime"], // Heist-Movie // language-check: german-data
        "Q326439": ["fantasy"], // High Fantasy // language-check: german-data
        "Q116514801": ["drama", "history"], // historisches Filmdrama // language-check: german-data
        "Q1033891": ["action"], // Martial-Arts-Film // language-check: german-data
        "Q1342372": ["horror"], // Monsterfilm // language-check: german-data
        "Q628165": ["drama"], // Roadmovie // language-check: german-data
        "Q860626": ["comedy", "romance"], // romantische Komoedie // language-check: german-data
        "Q10663882": ["horror", "science-fiction"], // Sciencefiction-Horrorfilm // language-check: german-data
        "Q4235011": ["science-fiction", "western"], // Space Western // language-check: german-data
        "Q1894374": ["science-fiction"], // tech noir // language-check: german-data
        "Q580850": ["thriller"], // Techno-Thriller // language-check: german-data
        "Q2137852": ["horror"], // Vampirfilm // language-check: german-data
        "Q15858553": ["action"], // Wuxia-Film // language-check: german-data
        "Q20656352": ["science-fiction"], // Alternativer Historienfilm (Alternativweltgeschichte) // language-check: german-data
        "Q1077883": ["science-fiction"], // Biopunk // language-check: german-data
        "Q883179": [], // Blaxploitation (Stroemung) // language-check: german-data
        "Q663106": ["comedy"], // Buddy-Film // language-check: german-data
        "Q2642760": ["action"], // Buergerwehrfilm // language-check: german-data
        "Q16538713": ["action"], // chase film // language-check: german-data
        "Q93204": ["documentary"], // Dokumentarfilm // language-check: german-data
        "Q599558": [], // Erotikfilm // language-check: german-data
        "Q5442753": ["comedy"], // Female Buddy-Film // language-check: german-data
        "Q1776156": ["action"], // Frauen mit Waffen // language-check: german-data
        "Q846544": ["action"], // Katastrophenfilm // language-check: german-data
        "Q542475": ["history"], // Kostuemfilm // language-check: german-data
        "Q904447": ["war", "science-fiction"], // Military-Science-Fiction // language-check: german-data
        "Q25110269": [], // Mischfilm // language-check: german-data
        "Q3745429": ["action"], // Ninjafilm // language-check: german-data
        "Q7210294": ["drama"], // political drama // language-check: german-data
        "Q7225114": ["comedy"], // politische Satire // language-check: german-data
        "Q604725": ["horror"], // Psycho-Horror // language-check: german-data
        "Q590103": ["thriller"], // Psychothriller // language-check: german-data
        "Q123291714": ["horror"], // religious horror // language-check: german-data
        "Q21401869": [], // Rueckblenden-Film (Erzaehlform) // language-check: german-data
        "Q909586": ["horror"], // Splatterfilm // language-check: german-data
        "Q116456802": ["drama", "war"], // war drama // language-check: german-data
        "Q132803402": [], // white savior film (Motiv) // language-check: german-data
        "Q1747837": ["horror", "comedy"], // Zombiekomoedie // language-check: german-data
        "Q3634883": ["fantasy"], // Uebernatuerlicher Film // language-check: german-data
        "Q202866": ["animation"], // Animationsfilm // language-check: german-data
        "Q581714": ["animation"], // Zeichentrickserie // language-check: german-data
        "Q1054574": ["romance"], // Liebesfilm // language-check: german-data
        "Q842256": ["music"], // Musikfilm // language-check: german-data
    ]

    // Word rules for genres without an entry, on the names in de and en (lower case, substring).
    public static let words: [(String, [String])] = [
        ("action", ["action"]), ("martial", ["action"]), ("wuxia", ["action"]),
        ("abenteuer", ["adventure"]), ("adventure", ["adventure"]), // language-check: german-data
        ("animation", ["animation"]), ("animated", ["animation"]), ("zeichentrick", ["animation"]), ("anime", ["animation"]), // language-check: german-data
        ("dokument", ["documentary"]), ("documentary", ["documentary"]), // language-check: german-data
        ("drama", ["drama"]),
        ("kinder", ["family"]), ("children", ["family"]), ("famili", ["family"]), // language-check: german-data
        ("fantasy", ["fantasy"]), ("übernatürlich", ["fantasy"]), ("supernatural", ["fantasy"]), // language-check: german-data
        ("histori", ["history"]), ("biograf", ["history"]), ("biograph", ["history"]), ("biopic", ["history"]), // language-check: german-data
        ("horror", ["horror"]), ("zombie", ["horror"]), ("vampir", ["horror"]), ("splatter", ["horror"]), // language-check: german-data
        ("slasher", ["horror"]), ("gruselfilm", ["horror"]), // language-check: german-data
        ("komödi", ["comedy"]), ("comedy", ["comedy"]), ("sitcom", ["comedy"]), ("parodie", ["comedy"]), // language-check: german-data
        ("parody", ["comedy"]), ("satire", ["comedy"]), // language-check: german-data
        ("krieg", ["war"]), ("war film", ["war"]), ("war drama", ["war"]), ("war television", ["war"]), // language-check: german-data
        ("krimi", ["crime"]), ("kriminal", ["crime"]), ("crime", ["crime"]), ("noir", ["crime"]), ("heist", ["crime"]), // language-check: german-data
        ("detektiv", ["crime"]), ("detective", ["crime"]), ("polizei", ["crime"]), ("police", ["crime"]), ("gangster", ["crime"]), // language-check: german-data
        ("musical", ["music"]), ("musik", ["music"]), ("music", ["music"]), // language-check: german-data
        ("mystery", ["mystery"]),
        ("romant", ["romance"]), ("romance", ["romance"]), ("liebesfilm", ["romance"]), // language-check: german-data
        ("science-fiction", ["science-fiction"]), ("science fiction", ["science-fiction"]), ("sciencefiction", ["science-fiction"]),
        ("sci-fi", ["science-fiction"]), ("cyberpunk", ["science-fiction"]), ("dystop", ["science-fiction"]),
        ("space", ["science-fiction"]), ("weltraum", ["science-fiction"]), // language-check: german-data
        ("thriller", ["thriller"]),
        ("western", ["western"]),
    ]
}
