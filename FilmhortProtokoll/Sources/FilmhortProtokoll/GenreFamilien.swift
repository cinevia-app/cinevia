/// Genre-Familien: Wikidata liefert feine, nach Film und Serie getrennte Genres ("Dramaserie",
/// "Filmdrama", "Krimidrama"), teils ohne deutsche Bezeichnung ("fantasy television series").
/// `GET /genres` und der Filter `genre=` arbeiten mit Familien; die Namen stehen hier in de und en,
/// also immer in der angefragten Sprache. Ein Genre ohne Familie steht unter `sonstiges` mit seinem
/// Namen aus Wikidata.
///
/// Zuordnung in zwei Stufen: zuerst die Tabelle `zuordnung` (Q-ID -> Familien, auch leer fuer "bewusst
/// Sonstiges"), sonst Wortregeln auf den Namen de und en (`woerter`). Ein Genre kann zu mehreren
/// Familien gehoeren (Actionkomoedie: Action und Komoedie). Familien nach der Genre-Liste von TMDB
/// (ohne "TV-Film"), die Clients ohnehin kennen.
///
/// Die Tabelle als Seite: protokoll/genre-familien.md (schreibt `FilmhortProtokoll/scripts/genre-familien.py`).
public enum GenreFamilien {
    public struct Familie: Sendable, Equatable {
        public var id: String
        public var de: String
        public var en: String

        public func name(_ sprache: String) -> String { GenreFamilien.istEnglisch(sprache) ? en : de }
    }

    public static let sonstiges = "sonstiges"

    /// Reihenfolge fuer Gleichstand und Anzeige; `sonstiges` zuletzt.
    public static let alle: [Familie] = [
        Familie(id: "action", de: "Action", en: "Action"),
        Familie(id: "abenteuer", de: "Abenteuer", en: "Adventure"),
        Familie(id: "animation", de: "Animation", en: "Animation"),
        Familie(id: "dokumentation", de: "Dokumentation", en: "Documentary"),
        Familie(id: "drama", de: "Drama", en: "Drama"),
        Familie(id: "familie", de: "Familie", en: "Family"),
        Familie(id: "fantasy", de: "Fantasy", en: "Fantasy"),
        Familie(id: "historie", de: "Historie", en: "History"),
        Familie(id: "horror", de: "Horror", en: "Horror"),
        Familie(id: "komoedie", de: "Komödie", en: "Comedy"),
        Familie(id: "krieg", de: "Krieg", en: "War"),
        Familie(id: "krimi", de: "Krimi", en: "Crime"),
        Familie(id: "musik", de: "Musik", en: "Music"),
        Familie(id: "mystery", de: "Mystery", en: "Mystery"),
        Familie(id: "romantik", de: "Romantik", en: "Romance"),
        Familie(id: "science-fiction", de: "Science-Fiction", en: "Science Fiction"),
        Familie(id: "thriller", de: "Thriller", en: "Thriller"),
        Familie(id: "western", de: "Western", en: "Western"),
        Familie(id: sonstiges, de: "Sonstiges", en: "Other"),
    ]

    static let nachId: [String: Familie] = Dictionary(uniqueKeysWithValues: alle.map { ($0.id, $0) })
    static let rang: [String: Int] = Dictionary(uniqueKeysWithValues: alle.enumerated().map { ($1.id, $0) })

    public static func familie(_ id: String) -> Familie? { nachId[id] }

    /// Position in `alle` (fuer stabile Reihenfolgen).
    public static func position(_ id: String) -> Int { rang[id] ?? alle.count }

    /// Familie zu einer Eingabe des Filters: ID oder Name in de oder en, ohne Gross-/Kleinschreibung.
    public static func finde(_ eingabe: String) -> Familie? {
        let k = eingabe.lowercased()
        return alle.first { $0.id == k || $0.de.lowercased() == k || $0.en.lowercased() == k }
    }

    /// Familien eines Genres; leer heisst `sonstiges`. `namen` sind die Bezeichnungen in de und en.
    public static func familien(id: String, namen: [String]) -> [String] {
        if let t = zuordnung[id] { return t }
        var r: [String] = []
        for n in namen {
            let k = n.lowercased()
            for (wort, f) in woerter where k.contains(wort) {
                for x in f where !r.contains(x) { r.append(x) }
            }
        }
        return r.sorted { position($0) < position($1) }
    }

    /// Familien eines Titels aus seinen Genres (ID mit Namen de/en), in der Reihenfolge von `alle`;
    /// `sonstiges` steht dabei, wenn mindestens ein Genre keine Familie hat. `sonstige` sind die
    /// IDs dieser Genres. `speicher` haelt die Zuordnung je Genre-ID ueber viele Titel.
    public static func ordne(_ genres: [(id: String, namen: [String])], speicher: inout [String: [String]]) -> (familien: [String], sonstige: [String]) {
        var f = Set<String>()
        var rest: [String] = []
        for g in genres {
            let z: [String]
            if let s = speicher[g.id] { z = s } else { z = familien(id: g.id, namen: g.namen); speicher[g.id] = z }
            if z.isEmpty { if !rest.contains(g.id) { rest.append(g.id) } } else { f.formUnion(z) }
        }
        if !rest.isEmpty { f.insert(sonstiges) }
        return (f.sorted { position($0) < position($1) }, rest)
    }

    /// Anzeige: Familiennamen in `sprache`, danach die Namen der Genres ohne Familie (`name` liefert
    /// den Namen eines Genres in `sprache`, sonst in der anderen Sprache).
    public static func namen(familien: [String], sonstige: [String], sprache: String, name: (String) -> String?) -> [String] {
        familien.filter { $0 != sonstiges }.compactMap { familie($0)?.name(sprache) } + sonstige.compactMap(name)
    }

    public static func istEnglisch(_ sprache: String) -> Bool {
        let s = sprache.lowercased()
        return s == "en" || s == "eng" || s.hasPrefix("en-") || s.hasPrefix("en_")
    }

    // Tabelle: Q-ID -> Familien. Erfasst sind alle Genres, die der Abgleich am Pi (556 Titel) fand,
    // und gaengige ohne Treffer in den Wortregeln. Kommentar: Name in Wikidata (de).
    public static let zuordnung: [String: [String]] = [
        "Q56064758": ["abenteuer"], // Abenteuerserie
        "Q343782": ["action"], // Actionserie
        "Q1366112": ["drama"], // Dramaserie
        "Q98526245": ["fantasy"], // fantasy television series
        "Q1786567": ["drama"], // Krankenhausserie
        "Q20220309": ["horror"], // Horror-Fernsehserie
        "Q188473": ["action"], // Actionfilm
        "Q23653": [], // Anthologieserie (Form, kein Genre)
        "Q170238": ["komoedie"], // Sitcom
        "Q471839": ["science-fiction"], // Science-Fiction-Film
        "Q319221": ["abenteuer"], // Abenteuerfilm
        "Q2484376": ["thriller"], // Thriller
        "Q157394": ["fantasy"], // Fantasyfilm
        "Q130232": ["drama"], // Filmdrama
        "Q140472311": ["science-fiction"], // science fiction television series
        "Q7644030": ["fantasy", "mystery"], // supernatural fiction
        "Q67175872": ["thriller"], // Thrillerserie
        "Q20443008": ["science-fiction"], // Dystopiefilm
        "Q200092": ["horror"], // Horrorfilm
        "Q468478": ["science-fiction"], // Space Opera
        "Q1535153": ["action", "fantasy"], // Superheldenfilm
        "Q174526": ["science-fiction"], // Cyberpunk
        "Q1200678": ["mystery"], // Mysteryfilm
        "Q3990883": ["action", "thriller"], // Actionthriller
        "Q19367312": ["krimi", "thriller"], // Krimi-Thriller
        "Q959790": ["krimi"], // Kriminalfilm
        "Q652256": ["historie"], // Monumentalfilm
        "Q2297927": ["action", "thriller"], // Agentenfilm
        "Q9335576": ["komoedie"], // komoediantische Fernsehserie
        "Q1341051": ["science-fiction"], // Endzeitfilm
        "Q47009776": ["science-fiction"], // Endzeitfilm (post-apokalyptisch)
        "Q369747": ["krieg"], // Kriegsfilm
        "Q2421031": ["krimi"], // Neo-Noir
        "Q20656232": ["action", "science-fiction"], // Science-Fiction-Action-Film
        "Q11304653": ["thriller"], // spannender Film
        "Q2973181": [], // Spekulativer Spielfilm (Oberbegriff)
        "Q157443": ["komoedie"], // Filmkomoedie
        "Q20442589": [], // LGBT-Film (Thema)
        "Q185867": ["krimi"], // Film noir
        "Q17013749": ["historie"], // Historienfilm
        "Q113485322": ["drama", "krimi"], // Krimidrama
        "Q109733333": ["thriller"], // Politthrillerfilm
        "Q5778924": ["komoedie"], // Schwarze Komoedie
        "Q172980": ["western"], // Western
        "Q2678111": ["action", "komoedie"], // Actionkomoedie
        "Q491158": ["western"], // Anti-Western
        "Q15898171": ["abenteuer"], // Survival-Film
        "Q104765957": ["science-fiction"], // Zeitreisefilm
        "Q3072049": ["horror"], // Zombiefilm
        "Q102429885": ["drama"], // Coming-of-Age-Film
        "Q859369": ["drama", "komoedie"], // Dramedy
        "Q645928": ["drama", "historie"], // Filmbiografie
        "Q622548": ["komoedie"], // Filmparodie
        "Q31888058": ["horror"], // Geisterfilm
        "Q496523": ["krimi"], // Heist-Movie
        "Q326439": ["fantasy"], // High Fantasy
        "Q116514801": ["drama", "historie"], // historisches Filmdrama
        "Q1033891": ["action"], // Martial-Arts-Film
        "Q1342372": ["horror"], // Monsterfilm
        "Q628165": ["drama"], // Roadmovie
        "Q860626": ["komoedie", "romantik"], // romantische Komoedie
        "Q10663882": ["horror", "science-fiction"], // Sciencefiction-Horrorfilm
        "Q4235011": ["science-fiction", "western"], // Space Western
        "Q1894374": ["science-fiction"], // tech noir
        "Q580850": ["thriller"], // Techno-Thriller
        "Q2137852": ["horror"], // Vampirfilm
        "Q15858553": ["action"], // Wuxia-Film
        "Q20656352": ["science-fiction"], // Alternativer Historienfilm (Alternativweltgeschichte)
        "Q1077883": ["science-fiction"], // Biopunk
        "Q883179": [], // Blaxploitation (Stroemung)
        "Q663106": ["komoedie"], // Buddy-Film
        "Q2642760": ["action"], // Buergerwehrfilm
        "Q16538713": ["action"], // chase film
        "Q93204": ["dokumentation"], // Dokumentarfilm
        "Q599558": [], // Erotikfilm
        "Q5442753": ["komoedie"], // Female Buddy-Film
        "Q1776156": ["action"], // Frauen mit Waffen
        "Q846544": ["action"], // Katastrophenfilm
        "Q542475": ["historie"], // Kostuemfilm
        "Q904447": ["krieg", "science-fiction"], // Military-Science-Fiction
        "Q25110269": [], // Mischfilm
        "Q3745429": ["action"], // Ninjafilm
        "Q7210294": ["drama"], // political drama
        "Q7225114": ["komoedie"], // politische Satire
        "Q604725": ["horror"], // Psycho-Horror
        "Q590103": ["thriller"], // Psychothriller
        "Q123291714": ["horror"], // religious horror
        "Q21401869": [], // Rueckblenden-Film (Erzaehlform)
        "Q909586": ["horror"], // Splatterfilm
        "Q116456802": ["drama", "krieg"], // war drama
        "Q132803402": [], // white savior film (Motiv)
        "Q1747837": ["horror", "komoedie"], // Zombiekomoedie
        "Q3634883": ["fantasy"], // Uebernatuerlicher Film
        "Q202866": ["animation"], // Animationsfilm
        "Q581714": ["animation"], // Zeichentrickserie
        "Q1054574": ["romantik"], // Liebesfilm
        "Q842256": ["musik"], // Musikfilm
    ]

    // Wortregeln fuer Genres ohne Eintrag, auf den Namen in de und en (klein geschrieben, Teilwort).
    public static let woerter: [(String, [String])] = [
        ("action", ["action"]), ("martial", ["action"]), ("wuxia", ["action"]),
        ("abenteuer", ["abenteuer"]), ("adventure", ["abenteuer"]),
        ("animation", ["animation"]), ("animated", ["animation"]), ("zeichentrick", ["animation"]), ("anime", ["animation"]),
        ("dokument", ["dokumentation"]), ("documentary", ["dokumentation"]),
        ("drama", ["drama"]),
        ("kinder", ["familie"]), ("children", ["familie"]), ("famili", ["familie"]),
        ("fantasy", ["fantasy"]), ("übernatürlich", ["fantasy"]), ("supernatural", ["fantasy"]),
        ("histori", ["historie"]), ("biograf", ["historie"]), ("biograph", ["historie"]), ("biopic", ["historie"]),
        ("horror", ["horror"]), ("zombie", ["horror"]), ("vampir", ["horror"]), ("splatter", ["horror"]),
        ("slasher", ["horror"]), ("gruselfilm", ["horror"]),
        ("komödi", ["komoedie"]), ("comedy", ["komoedie"]), ("sitcom", ["komoedie"]), ("parodie", ["komoedie"]),
        ("parody", ["komoedie"]), ("satire", ["komoedie"]),
        ("krieg", ["krieg"]), ("war film", ["krieg"]), ("war drama", ["krieg"]), ("war television", ["krieg"]),
        ("krimi", ["krimi"]), ("kriminal", ["krimi"]), ("crime", ["krimi"]), ("noir", ["krimi"]), ("heist", ["krimi"]),
        ("detektiv", ["krimi"]), ("detective", ["krimi"]), ("polizei", ["krimi"]), ("police", ["krimi"]), ("gangster", ["krimi"]),
        ("musical", ["musik"]), ("musik", ["musik"]), ("music", ["musik"]),
        ("mystery", ["mystery"]),
        ("romant", ["romantik"]), ("romance", ["romantik"]), ("liebesfilm", ["romantik"]),
        ("science-fiction", ["science-fiction"]), ("science fiction", ["science-fiction"]), ("sciencefiction", ["science-fiction"]),
        ("sci-fi", ["science-fiction"]), ("cyberpunk", ["science-fiction"]), ("dystop", ["science-fiction"]),
        ("space", ["science-fiction"]), ("weltraum", ["science-fiction"]),
        ("thriller", ["thriller"]),
        ("western", ["western"]),
    ]
}
