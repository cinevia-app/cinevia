import FilmhortProtokoll
import Foundation

/// Metadaten, Filter und Genres wie beim Server (`GET /titel?genre=&jahr_von=&jahr_bis=&fsk=&sortierung=&sprache=`,
/// `GET /genres`, `metadaten` in `GET /titel/{id}`). Die Beispieldaten haben Demo-Metadaten (`quellen: ["demo"]`)
/// in de und en; der Demo-Katalog nimmt sie aus `katalog.json`.
public struct TitelFilter: Sendable, Equatable {
    public enum Sortierung: String, Sendable, CaseIterable { case name, jahr, hinzugefuegt, laufzeit }
    public var genre: String?
    public var jahrVon: Int?
    public var jahrBis: Int?
    public var fsk: Int?
    public var sortierung: Sortierung?
    public var absteigend = false
    /// "de" oder "en"
    public var sprache = "de"
    /// Nur DVD-Titel in diesem Stand der Umwandlung (`TitelKurz.umwandlung`).
    public var umwandlung: [Umwandlungsstand] = []
    /// Nur verfuegbare (true) oder nicht verfuegbare (false) Titel (`?verfuegbar=`).
    public var verfuegbar: Bool?

    public init(genre: String? = nil, jahrVon: Int? = nil, jahrBis: Int? = nil, fsk: Int? = nil,
                sortierung: Sortierung? = nil, absteigend: Bool = false, sprache: String = "de") {
        self.genre = genre; self.jahrVon = jahrVon; self.jahrBis = jahrBis; self.fsk = fsk
        self.sortierung = sortierung; self.absteigend = absteigend; self.sprache = sprache
    }

    /// Aus der Abfrage; Fehlertext fuer 400 bei ungueltigen Werten.
    public static func aus(_ q: [String: [String]], acceptLanguage: String?) -> Result<TitelFilter, Ungueltig> {
        var f = TitelFilter()
        f.genre = q["genre"]?.first.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        for (feld, pfad) in [("jahr_von", \TitelFilter.jahrVon), ("jahr_bis", \TitelFilter.jahrBis)] {
            guard let w = q[feld]?.first else { continue }
            guard w.count == 4, let j = Int(w) else { return .failure(.init(feld: feld, text: "\(feld): Jahreszahl (vierstellig)")) }
            f[keyPath: pfad] = j
        }
        if let v = f.jahrVon, let b = f.jahrBis, v > b { return .failure(.init(feld: "jahr_von", text: "jahr_von nicht nach jahr_bis")) }
        if let w = q["fsk"]?.first {
            guard let n = Int(w), [0, 6, 12, 16, 18].contains(n) else { return .failure(.init(feld: "fsk", text: "fsk: eine der Stufen 0, 6, 12, 16, 18")) }
            f.fsk = n
        }
        if let w = q["sortierung"]?.first, !w.isEmpty {
            let ab = w.hasPrefix("-")
            guard let s = Sortierung(rawValue: String(ab ? w.dropFirst() : Substring(w))) else {
                return .failure(.init(feld: "sortierung", text: "sortierung: eine von name, jahr, hinzugefuegt, laufzeit, mit - davor absteigend"))
            }
            f.sortierung = s
            f.absteigend = ab
        }
        for w in (q["umwandlung"] ?? []).flatMap({ $0.split(separator: ",").map(String.init) }) {
            let u = Umwandlungsstand(rawValue: w)
            guard Umwandlungsstand.bekannt.contains(u) else {
                return .failure(.init(feld: "umwandlung", text: "umwandlung: eins von \(Umwandlungsstand.bekannt.map(\.rawValue).joined(separator: ", "))"))
            }
            f.umwandlung.append(u)
        }
        if let w = q["verfuegbar"]?.first {
            guard w == "true" || w == "false" else { return .failure(.init(feld: "verfuegbar", text: "verfuegbar: true oder false")) }
            f.verfuegbar = w == "true"
        }
        guard let s = textsprache(q["sprache"]?.first, acceptLanguage: acceptLanguage) else {
            return .failure(.init(feld: "sprache", text: "sprache: de oder en (auch ger, eng, deu, de-DE ...)"))
        }
        f.sprache = s
        return .success(f)
    }

    public struct Ungueltig: Error, Sendable { public var feld: String, text: String }

    /// `sprache=` (de, en, ger, eng, deu, de-DE), sonst Accept-Language, sonst de; nil bei ungueltigem Parameter.
    public static func textsprache(_ parameter: String?, acceptLanguage: String?) -> String? {
        func kurz(_ s: String) -> String? {
            switch Sprachcode.normalisiere(s.trimmingCharacters(in: .whitespaces)) {
            case "ger": "de"
            case "eng": "en"
            default: nil
            }
        }
        if let p = parameter { return kurz(p) }
        for teil in (acceptLanguage ?? "").split(separator: ",") {
            if let k = kurz(String(teil.split(separator: ";").first ?? "")) { return k }
        }
        return "de"
    }
}

extension Katalog {
    func metadaten(_ t: Eintrag, sprache: String) -> Titel.Metadaten? {
        guard var m = sprache == "en" ? (t.metadatenEn ?? t.metadaten) : (t.metadaten ?? t.metadatenEn) else { return nil }
        let e = Self.einordnung(t)
        if !e.familien.isEmpty {
            m.familien = e.familien.compactMap { GenreFamilien.familie($0).map { GenreFamilieKurz(id: $0.id, name: $0.name(sprache)) } }
        }
        return m
    }

    /// Genres eines Titels mit Namen je Sprache (aus `genre_ids` und `genres` beider Saetze).
    static func genreNamen(_ t: Eintrag) -> [(id: String, de: String?, en: String?)] {
        var r: [(id: String, de: String?, en: String?)] = []
        for (m, en) in [(t.metadaten, false), (t.metadatenEn, true)] {
            guard let m, let ids = m.genreIds, let namen = m.genres else { continue }
            for (id, name) in zip(ids, namen) {
                if let i = r.firstIndex(where: { $0.id == id }) {
                    if en { r[i].en = name } else { r[i].de = name }
                } else {
                    r.append((id, en ? nil : name, en ? name : nil))
                }
            }
        }
        return r
    }

    /// Genre-Familien und Genres ohne Familie (IDs), wie beim Server (`GenreFamilien`).
    static func einordnung(_ t: Eintrag) -> (familien: [String], sonstige: [String]) {
        var speicher: [String: [String]] = [:]
        return GenreFamilien.ordne(Self.genreNamen(t).map { ($0.id, [$0.de, $0.en].compactMap { $0 }) }, speicher: &speicher)
    }

    /// Kurzfassung: Familiennamen in `sprache`, danach Genres ohne Familie.
    func genreAnzeige(_ t: Eintrag, sprache: String) -> [String]? {
        let e = Self.einordnung(t)
        let namen = Self.genreNamen(t)
        let r = GenreFamilien.namen(familien: e.familien, sonstige: e.sonstige, sprache: sprache) { id in
            namen.first { $0.id == id }.flatMap { sprache == "en" ? ($0.en ?? $0.de) : ($0.de ?? $0.en) }
        }
        return r.isEmpty ? nil : r
    }

    func jahr(_ t: Eintrag) -> Int? {
        t.identitaet.jahr ?? (t.metadaten ?? t.metadatenEn)?.erscheinungsdatum.flatMap { Int($0.prefix(4)) }
    }

    func laufzeit(_ t: Eintrag) -> Double? { (t.metadaten ?? t.metadatenEn)?.laufzeit ?? t.identitaet.laufzeitSoll }

    static func passt(_ t: Eintrag, jahr: Int?, _ f: TitelFilter) -> Bool {
        let m = [t.metadaten, t.metadatenEn].compactMap { $0 }
        if let familie = f.genre.flatMap(GenreFamilien.finde) {
            guard einordnung(t).familien.contains(familie.id) else { return false }
        } else if let g = f.genre?.lowercased() {
            let ids = m.flatMap { $0.genreIds ?? [] }.map { $0.lowercased() }
            let namen = m.flatMap { $0.genres ?? [] }.map { $0.lowercased() }
            guard ids.contains(g) || namen.contains(g) else { return false }
        }
        if f.jahrVon != nil || f.jahrBis != nil {
            guard let j = jahr, j >= (f.jahrVon ?? .min), j <= (f.jahrBis ?? .max) else { return false }
        }
        if let grenze = f.fsk {
            guard let x = m.first?.fsk, x <= grenze else { return false }
        }
        return true
    }

    /// `GET /titel` mit Suche (auch ueber die Metadaten), Filtern und Sortierung.
    public func liste(suche: String?, status: [Zuordnungsstatus]?, art: TitelArt?, filter f: TitelFilter) -> Suchergebnis {
        let anfrage = Titelsuche.Anfrage(suche ?? "")
        var treffer: [(Titelsuche.Treffer?, Eintrag)] = []
        for t in alleTitel {
            if let status, !status.contains(t.identitaet.status) { continue }
            if let art, t.art != art { continue }
            if !Self.passt(t, jahr: jahr(t), f) { continue }
            if !f.umwandlung.isEmpty { guard let u = umwandlung(t), f.umwandlung.contains(u) else { continue } }
            if let v = f.verfuegbar, verfuegbar(t) != v { continue }
            if anfrage.leer { treffer.append((nil, t)); continue }
            if let r = Titelsuche.treffer(anfrage, suchdaten(t).form) { treffer.append((r, t)) }
        }
        if let s = f.sortierung {
            // Schluessel einmal berechnen, Indizes sortieren (Lasttest offen.md 56)
            let ab = f.absteigend
            var folge = Array(treffer.indices)
            if s == .name {
                let namen = treffer.map { suchdaten($0.1).name }
                folge.sort { a, b in namen[a] == namen[b] ? a < b : (ab ? namen[a] > namen[b] : namen[a] < namen[b]) }
            } else {
                let werte: [Double?] = treffer.indices.map { n in
                    switch s {
                    case .jahr: jahr(treffer[n].1).map(Double.init)
                    // Beispieldaten: Reihenfolge der Aufnahme in den Katalog
                    case .hinzugefuegt: Double(n)
                    case .laufzeit: laufzeit(treffer[n].1)
                    case .name: nil
                    }
                }
                folge.sort { a, b in
                    switch (werte[a], werte[b]) {
                    case let (x?, y?): x == y ? a < b : (ab ? x > y : x < y)
                    case (.some, nil): true
                    case (nil, .some): false
                    default: a < b
                    }
                }
            }
            treffer = folge.map { treffer[$0] }
        } else if !anfrage.leer {
            // Guete wie beim Server, dann Katalogreihenfolge; Folgen einer Serie nach Staffel und Folge
            var folge = Array(treffer.indices)
            let serien = treffer.map { $0.1.identitaet.serie.map { ($0.titel, $0.staffel, $0.folge) } }
            folge.sort { a, b in
                if let v = Titelsuche.Treffer.vor(treffer[a].0!, treffer[b].0!) { return v }
                if let x = serien[a], let y = serien[b], x.0 == y.0, (x.1, x.2) != (y.1, y.2) { return (x.1, x.2) < (y.1, y.2) }
                return a < b
            }
            treffer = folge.map { treffer[$0] }
        }
        return Suchergebnis(eintraege: treffer.map { r, t in
            var k = kurz(t, relevanz: r?.relevanz, sprache: f.sprache)
            k.trefferGrund = r?.grund
            return k
        }, gesamt: treffer.count)
    }

    /// `GET /genres`: Genre-Familien, haeufigste zuerst, `sonstiges` zuletzt, darin die Genres (wie beim Server).
    public func genres(sprache: String) -> GenreListe {
        var jeFamilie: [String: Int] = [:]
        var jeGenre: [String: [String: (String, Int)]] = [:]
        for t in alleTitel {
            let e = Self.einordnung(t)
            for f in e.familien { jeFamilie[f, default: 0] += 1 }
            for g in Self.genreNamen(t) {
                guard let name = sprache == "en" ? (g.en ?? g.de) : (g.de ?? g.en) else { continue }
                var familien = GenreFamilien.familien(id: g.id, namen: [g.de, g.en].compactMap { $0 })
                if familien.isEmpty { familien = [GenreFamilien.sonstiges] }
                for f in familien { jeGenre[f, default: [:]][g.id, default: (name, 0)].1 += 1 }
            }
        }
        func ordnen(_ a: Genre, _ b: Genre) -> Bool { (b.anzahl, a.name.lowercased()) < (a.anzahl, b.name.lowercased()) }
        let e = jeFamilie.compactMap { id, n -> Genre? in
            guard let f = GenreFamilien.familie(id) else { return nil }
            let teile = (jeGenre[id] ?? [:]).map { Genre(id: $0.key, name: $0.value.0, anzahl: $0.value.1) }.sorted(by: ordnen)
            return Genre(id: id, name: f.name(sprache), anzahl: n, genres: teile)
        }.sorted { a, b in
            let sa = a.id == GenreFamilien.sonstiges, sb = b.id == GenreFamilien.sonstiges
            if sa != sb { return sb }
            return a.anzahl != b.anzahl ? a.anzahl > b.anzahl : GenreFamilien.position(a.id) < GenreFamilien.position(b.id)
        }
        return GenreListe(eintraege: e, sprache: sprache == "en" ? "eng" : "ger")
    }
}

/// Demo-Metadaten der Beispieldaten (frei formuliert, `quellen: ["demo"]`).
enum DemoMetadaten {
    static func satz(de: Bool, beschreibung: String, genres: [String], genreIds: [String], laufzeit: Double?, datum: String?,
                     regie: [String], besetzung: [String], original: String?, imdb: String?, fsk: Int?, sprache: String,
                     folgentitel: String? = nil, folgenbeschreibung: String? = nil) -> Titel.Metadaten {
        Titel.Metadaten(regie: regie, genres: genres, sprache: sprache, textsprache: de ? "ger" : "eng", beschreibung: beschreibung,
                        genreIds: genreIds, laufzeit: laufzeit, erscheinungsdatum: datum, besetzung: besetzung, originaltitel: original,
                        imdbId: imdb, fsk: fsk, folgentitel: folgentitel, folgenbeschreibung: folgenbeschreibung,
                        quellen: ["demo"], abgerufenAm: Beispieldaten.stand)
    }

    static let divide = (
        satz(de: true, beschreibung: "Endzeitfilm: Nach einem Atomschlag sitzen Hausbewohner im Keller fest (Demo-Text)",
             genres: ["Horrorfilm", "Science-Fiction-Film"], genreIds: ["Q200092", "Q471839"], laufzeit: 6720, datum: "2011-03-13",
             regie: ["Xavier Gens"], besetzung: ["Lauren German", "Michael Biehn", "Milo Ventimiglia", "Rosanna Arquette"],
             original: "The Divide", imdb: "tt1535616", fsk: 18, sprache: "eng"),
        satz(de: false, beschreibung: "Post-apocalyptic film: after a nuclear attack, tenants are trapped in a basement (demo text)",
             genres: ["horror film", "science fiction film"], genreIds: ["Q200092", "Q471839"], laufzeit: 6720, datum: "2011-03-13",
             regie: ["Xavier Gens"], besetzung: ["Lauren German", "Michael Biehn", "Milo Ventimiglia", "Rosanna Arquette"],
             original: "The Divide", imdb: "tt1535616", fsk: 18, sprache: "eng"))

    static func got(_ folgeDe: String, _ folgeEn: String, titel: String, datum: String) -> (Titel.Metadaten, Titel.Metadaten) {
        (satz(de: true, beschreibung: "Fantasy-Fernsehserie nach den Romanen von George R. R. Martin (Demo-Text)",
              genres: ["Fantasyfilm", "Filmdrama"], genreIds: ["Q157394", "Q130232"], laufzeit: nil, datum: datum,
              regie: ["Tim Van Patten"], besetzung: ["Sean Bean", "Lena Headey", "Emilia Clarke", "Peter Dinklage"],
              original: titel, imdb: nil, fsk: 16, sprache: "eng", folgentitel: titel, folgenbeschreibung: folgeDe),
         satz(de: false, beschreibung: "Fantasy television series based on the novels by George R. R. Martin (demo text)",
              genres: ["fantasy film", "drama film"], genreIds: ["Q157394", "Q130232"], laufzeit: nil, datum: datum,
              regie: ["Tim Van Patten"], besetzung: ["Sean Bean", "Lena Headey", "Emilia Clarke", "Peter Dinklage"],
              original: titel, imdb: nil, fsk: 16, sprache: "eng", folgentitel: titel, folgenbeschreibung: folgeEn))
    }

    static let gotEins = got("Ein Bote aus dem Norden bringt beunruhigende Nachrichten (Demo-Text)",
                             "A messenger from the north brings troubling news (demo text)", titel: "Winter Is Coming", datum: "2011-04-17")
    static let gotZwei = got("Die Reise nach Süden beginnt (Demo-Text)", "The journey south begins (demo text)",
                             titel: "The Kingsroad", datum: "2011-04-24")
}
