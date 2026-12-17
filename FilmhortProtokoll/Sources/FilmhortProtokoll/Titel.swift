// Katalog, Identitaet und Zuordnung (Tags `titel` und `zuordnung`).

/// Bezug einer Folge auf ihre Serie.
public struct SerienBezug: Codable, Sendable, Equatable {
    /// TMDB-ID der Serie.
    public var tmdbId: Int?
    public var wikidataId: String?
    public var titel: String
    public var staffel: Int
    public var folge: Int
    public var folgentitel: String?

    public init(tmdbId: Int? = nil, wikidataId: String? = nil, titel: String, staffel: Int, folge: Int,
                folgentitel: String? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.titel = titel
        self.staffel = staffel
        self.folge = folge
        self.folgentitel = folgentitel
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, tmdbId = "tmdb_id", wikidataId = "wikidata_id", titel, staffel, folge, folgentitel
    }

    /// `ser-...`-ID der Serie (wie `Serie.id`): `ser-<tmdb>`, ohne TMDB `ser-Q<wikidata>`, sonst
    /// `ser-n-<name>`. Nur Ausgabe: wird mitgeschrieben, beim Lesen nicht beachtet.
    public var id: String {
        if let t = tmdbId { return "ser-\(t)" }
        if let w = wikidataId, w.count > 1, w.first == "Q", w.dropFirst().allSatisfy(\.isNumber) { return "ser-\(w)" }
        return "ser-n-" + Self.namensteil(titel)
    }

    /// Kleinbuchstaben und Ziffern, Umlaute ausgeschrieben, alles andere ein Bindestrich.
    public static func namensteil(_ s: String) -> String {
        var r = ""
        for c in s.lowercased() {
            switch c {
            case "ä": r += "ae"
            case "ö": r += "oe"
            case "ü": r += "ue"
            case "ß": r += "ss"
            case "a"..."z", "0"..."9": r.append(c)
            default: if !r.isEmpty, r.last != "-" { r += "-" }
            }
        }
        while r.last == "-" { r.removeLast() }
        return r.isEmpty ? "unbenannt" : r
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId)
        wikidataId = try c.decodeIfPresent(String.self, forKey: .wikidataId)
        titel = try c.decode(String.self, forKey: .titel)
        staffel = try c.decode(Int.self, forKey: .staffel)
        folge = try c.decode(Int.self, forKey: .folge)
        folgentitel = try c.decodeIfPresent(String.self, forKey: .folgentitel)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(tmdbId, forKey: .tmdbId)
        try c.encodeIfPresent(wikidataId, forKey: .wikidataId)
        try c.encode(titel, forKey: .titel)
        try c.encode(staffel, forKey: .staffel)
        try c.encode(folge, forKey: .folge)
        try c.encodeIfPresent(folgentitel, forKey: .folgentitel)
    }
}

/// Kurzform fuer Listen und Suche.
public struct TitelKurz: Codable, Sendable, Equatable {
    public var id: String
    public var art: TitelArt
    public var titel: String
    public var originaltitel: String?
    public var jahr: Int?
    public var status: Zuordnungsstatus
    public var serie: SerienBezug?
    /// Sekunden.
    public var laufzeitSoll: Double?
    /// Relativer Pfad zum Bild.
    public var poster: String?
    /// Woher `poster` kommt (`Titel.Bilder.posterHerkunft`, seit Server-Sitzung 60); fehlt bei aelteren Servern.
    public var posterHerkunft: String?
    /// Relativer Pfad zum Querformat-Bild (`Titel.Bilder.hintergrund`, seit Server-Sitzung 73), fuer Querformat-Karten.
    public var hintergrund: String?
    /// Woher `hintergrund` kommt (`Titel.Bilder.hintergrundHerkunft`, seit Server-Sitzung 73).
    public var hintergrundHerkunft: String?
    /// Relativer Pfad zum Titel-Schriftzug (`Titel.Bilder.logo`, seit Server-Sitzung 73).
    public var logo: String?
    public var tmdbId: Int?
    /// 0...1, nur bei Suche mit Suchtext.
    public var relevanz: Double?
    /// Nur bei Suche mit Suchtext: worueber der Titel getroffen wurde (Server-Sitzung 30, `Titelsuche`).
    public var trefferGrund: TrefferGrund?
    /// Mindestens ein Speicherort einer Fassung ist gerade erreichbar.
    public var verfuegbar: Bool
    /// Nur bei `verfuegbar: false`: `abbild_fehlt` (die Datei ist weg, ihre Sidecar noch da; der Titel
    /// bleibt mit Fortschritt und Merkliste stehen) oder `quelle_nicht_erreichbar` (Server-Sitzung 20).
    public var verfuegbarGrund: String?
    /// Werte von `verfuegbar_grund`.
    public static let verfuegbarGruende = ["abbild_fehlt", "quelle_nicht_erreichbar", "wird_kopiert"]
    /// Genre-Familien in der Sprache der Abfrage (`sprache`), danach Genres ohne Familie mit ihrem Namen aus Wikidata.
    public var genres: [String]?
    /// Sekunden: aus den Metadaten, sonst `laufzeit_soll`.
    public var laufzeit: Double?
    /// Steht auf der Merkliste des Kontos, das fragt (`/listen/merkliste`).
    public var gemerkt: Bool?
    /// Nur bei Titeln mit DVD-Fassung (MPEG-2): Stand der Umwandlung nach H.264.
    public var umwandlung: Umwandlungsstand?
    /// Formate der erreichbaren Fassungen nach der Aufloesung (seit Server-Sitzung 73, Auftrag 68), bestes zuerst:
    /// `uhd` (4K), `bluray` (HD, 720p/1080p), `dvd` (SD). Fehlt ohne Fassung mit Video.
    public var formate: [String]?
    /// Hoechste Aufloesung der Fassungen: `2160p`, `1080p`, `720p`, `576p`, `480p` (seit Server-Sitzung 73).
    public var aufloesung: String?
    /// HDR-Arten aller Fassungen ohne `sdr` (seit Server-Sitzung 73); fehlt bei reinem SDR.
    public var hdr: [HDR]?
    /// Werte von `formate`, bestes zuerst.
    public static let formatWerte = ["uhd", "bluray", "dvd"]

    public init(id: String, art: TitelArt, titel: String, originaltitel: String? = nil, jahr: Int? = nil,
                status: Zuordnungsstatus, serie: SerienBezug? = nil, laufzeitSoll: Double? = nil, poster: String? = nil,
                tmdbId: Int? = nil, relevanz: Double? = nil, verfuegbar: Bool, genres: [String]? = nil, laufzeit: Double? = nil) {
        self.genres = genres
        self.laufzeit = laufzeit
        self.id = id
        self.art = art
        self.titel = titel
        self.originaltitel = originaltitel
        self.jahr = jahr
        self.status = status
        self.serie = serie
        self.laufzeitSoll = laufzeitSoll
        self.poster = poster
        self.tmdbId = tmdbId
        self.relevanz = relevanz
        self.verfuegbar = verfuegbar
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, art, titel, originaltitel, jahr, status, serie, laufzeitSoll = "laufzeit_soll", poster, posterHerkunft = "poster_herkunft"
        case hintergrund, hintergrundHerkunft = "hintergrund_herkunft", logo
        case tmdbId = "tmdb_id", relevanz, trefferGrund = "treffer_grund", verfuegbar, verfuegbarGrund = "verfuegbar_grund", genres, laufzeit, gemerkt, umwandlung
        case formate, aufloesung, hdr
    }
}

/// Film oder Serienfolge mit Identitaet und allen Fassungen.
public struct Titel: Codable, Sendable, Equatable {
    public struct Bilder: Codable, Sendable, Equatable {
        public var poster: String?
        public var hintergrund: String?
        public var logo: String?
        /// Woher `poster` kommt (seit Server-Sitzung 60): `abgleich` (Plakat aus dem Abgleich, hochkant), `serie` (das
        /// der Serie), `vorschaubild` (Bild aus dem Film vom Umwandler, quer), `kandidat` (Bild des zugeordneten
        /// Kandidaten, wenn es kein Plakat gibt: Logo oder Wikidata-Bild, oft quer oder freigestellt). Offene Werteliste.
        public var posterHerkunft: String?
        /// Quelle, Urheber und Lizenz des Posters, soweit bekannt.
        public var posterNachweis: BildNachweis?
        /// Nur ohne `poster` (seit Server-Sitzung 64): warum der Titel keins hat, obwohl der zugeordnete Kandidat ein Bild
        /// fuehrt. `bild_foto` (Foto von Veranstaltung, Drehort, Personen oder Werbung), `bild_ohne_bezug` (weder Plakat
        /// noch Schriftzug), `bild_ungeprueft` (die Bildquelle hat beim Abgleich nicht geantwortet). Offene Werteliste.
        public var posterGrund: String?
        /// Nur mit `hintergrund` (seit Server-Sitzung 66): Quelle, Urheber und Lizenz des Querformat-Bildes, soweit bekannt
        /// (TMDB mit `nennung`, Commons mindestens mit `seite`).
        public var hintergrundNachweis: BildNachweis?
        /// Nur mit `hintergrund` (seit Server-Sitzung 73): `abgleich` (TMDB-Backdrop oder Wikidata P18, quer), `serie` (der
        /// der Serie), `standbild` (Bild aus der eigenen Fassung vom Umwandler, Auftrag `hintergrundbild`). Offene Werteliste.
        public var hintergrundHerkunft: String?
        /// Nur mit `logo` (seit Server-Sitzung 73): Quelle des Schriftzugs (TMDB mit `nennung`).
        public var logoNachweis: BildNachweis?

        /// Werte von `hintergrund_herkunft`.
        public static let hintergrundHerkuenfte = ["abgleich", "serie", "standbild"]
        /// Werte von `poster_herkunft`.
        public static let posterHerkuenfte = ["abgleich", "serie", "vorschaubild", "kandidat"]
        /// Werte von `poster_grund`.
        public static let posterGruende = ["bild_foto", "bild_ohne_bezug", "bild_ungeprueft"]

        public init(poster: String? = nil, hintergrund: String? = nil, logo: String? = nil, posterHerkunft: String? = nil,
                    posterNachweis: BildNachweis? = nil, posterGrund: String? = nil, hintergrundNachweis: BildNachweis? = nil) {
            self.poster = poster
            self.hintergrundNachweis = hintergrundNachweis
            self.hintergrund = hintergrund
            self.logo = logo
            self.posterHerkunft = posterHerkunft
            self.posterNachweis = posterNachweis
            self.posterGrund = posterGrund
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case poster, hintergrund, logo, posterHerkunft = "poster_herkunft", posterNachweis = "poster_nachweis", posterGrund = "poster_grund"
            case hintergrundNachweis = "hintergrund_nachweis", hintergrundHerkunft = "hintergrund_herkunft", logoNachweis = "logo_nachweis"
        }
    }

    /// Angereicherte Angaben aus dem Abgleich (Wikidata, TMDB mit Schluessel), nicht Teil der
    /// Identitaet. Texte in `textsprache` (Abfrage `sprache`), fehlt ein Text dort, steht der der
    /// anderen Sprache (de/en) da.
    public struct Metadaten: Codable, Sendable, Equatable {
        public var regie: [String]?
        /// Genre-Namen in `textsprache`, gleiche Reihenfolge wie `genreIds`.
        public var genres: [String]?
        /// Handlung (TMDB `overview`, nur mit Schluessel).
        public var inhalt: String?
        /// Originalsprache, ISO 639-2/B.
        public var sprache: String?
        /// Sprache der Texte dieser Antwort, ISO 639-2/B (`ger`, `eng`).
        public var textsprache: String?
        /// Kurzbeschreibung (Wikidata `schema:description`).
        public var beschreibung: String?
        /// Wikidata-IDs der Genres (Filter `genre=`, `genres` der Familien in `GET /genres`).
        public var genreIds: [String]?
        /// Genre-Familien der Genres (`GenreFamilien`), Namen in `textsprache`; `sonstiges`, wenn ein
        /// Genre keine Familie hat.
        public var familien: [GenreFamilieKurz]?
        /// Sekunden.
        public var laufzeit: Double?
        /// Erste Veroeffentlichung, `JJJJ-MM-TT` oder nur `JJJJ`.
        public var erscheinungsdatum: String?
        /// Hauptdarsteller, hoechstens 10.
        public var besetzung: [String]?
        public var originaltitel: String?
        public var imdbId: String?
        /// FSK-Freigabe (0, 6, 12, 16, 18), wenn bekannt.
        public var fsk: Int?
        /// TMDB-Bewertung 0...10 (nur mit Schluessel).
        public var bewertung: Double?
        /// Nur bei Folgen.
        public var folgentitel: String?
        public var folgenbeschreibung: String?
        /// `wikidata`, `tmdb`.
        public var quellen: [String]?
        public var abgerufenAm: Zeitpunkt?

        public init(regie: [String]? = nil, genres: [String]? = nil, inhalt: String? = nil, sprache: String? = nil,
                    textsprache: String? = nil, beschreibung: String? = nil, genreIds: [String]? = nil, laufzeit: Double? = nil,
                    erscheinungsdatum: String? = nil, besetzung: [String]? = nil, originaltitel: String? = nil,
                    imdbId: String? = nil, fsk: Int? = nil, bewertung: Double? = nil, folgentitel: String? = nil,
                    folgenbeschreibung: String? = nil, quellen: [String]? = nil, abgerufenAm: Zeitpunkt? = nil) {
            self.regie = regie
            self.genres = genres
            self.inhalt = inhalt
            self.sprache = sprache
            self.textsprache = textsprache
            self.beschreibung = beschreibung
            self.genreIds = genreIds
            self.laufzeit = laufzeit
            self.erscheinungsdatum = erscheinungsdatum
            self.besetzung = besetzung
            self.originaltitel = originaltitel
            self.imdbId = imdbId
            self.fsk = fsk
            self.bewertung = bewertung
            self.folgentitel = folgentitel
            self.folgenbeschreibung = folgenbeschreibung
            self.quellen = quellen
            self.abgerufenAm = abgerufenAm
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case regie, genres, inhalt, sprache, textsprache, beschreibung, genreIds = "genre_ids", laufzeit, erscheinungsdatum
            case besetzung, originaltitel, imdbId = "imdb_id", fsk, bewertung, folgentitel, folgenbeschreibung, quellen
            case abgerufenAm = "abgerufen_am", familien
        }
    }

    public var id: String
    public var art: TitelArt
    public var identitaet: Identitaet
    public var fassungen: [Datei]
    public var bilder: Bilder?
    public var metadaten: Metadaten?
    public var angelegtAm: Zeitpunkt?
    public var geaendertAm: Zeitpunkt?
    /// Neuester Pruefbericht; `nil`, solange keiner vorliegt.
    public var letztePruefung: PruefungKurz?
    /// Steht auf der Merkliste des anfragenden Kontos (nur mit Token; der ETag haengt dann davon ab).
    public var gemerkt: Bool?

    public init(id: String, art: TitelArt, identitaet: Identitaet, fassungen: [Datei], bilder: Bilder? = nil,
                metadaten: Metadaten? = nil, angelegtAm: Zeitpunkt? = nil, geaendertAm: Zeitpunkt? = nil,
                letztePruefung: PruefungKurz? = nil, gemerkt: Bool? = nil) {
        self.id = id
        self.art = art
        self.identitaet = identitaet
        self.fassungen = fassungen
        self.bilder = bilder
        self.metadaten = metadaten
        self.angelegtAm = angelegtAm
        self.geaendertAm = geaendertAm
        self.letztePruefung = letztePruefung
        self.gemerkt = gemerkt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, art, identitaet, fassungen, bilder, metadaten, angelegtAm = "angelegt_am", geaendertAm = "geaendert_am"
        case letztePruefung = "letzte_pruefung", gemerkt
    }
}

/// Wer der Titel ist, mit Status und Belegen.
public struct Identitaet: Codable, Sendable, Equatable {
    public var tmdbId: Int?
    /// `Q` gefolgt von Ziffern.
    public var wikidataId: String?
    public var titel: String
    public var originaltitel: String?
    public var jahr: Int?
    /// Sekunden laut Datenbank.
    public var laufzeitSoll: Double?
    public var serie: SerienBezug?
    public var status: Zuordnungsstatus
    public var belege: [Beleg]
    public var gesperrt: Bool
    public var gesperrtAm: Zeitpunkt?
    /// Name des Tokens bzw. Nutzers.
    public var gesperrtVon: String?
    public var herkunft: Herkunft?

    public init(tmdbId: Int? = nil, wikidataId: String? = nil, titel: String, originaltitel: String? = nil,
                jahr: Int? = nil, laufzeitSoll: Double? = nil, serie: SerienBezug? = nil, status: Zuordnungsstatus,
                belege: [Beleg] = [], gesperrt: Bool = false, gesperrtAm: Zeitpunkt? = nil, gesperrtVon: String? = nil,
                herkunft: Herkunft? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.titel = titel
        self.originaltitel = originaltitel
        self.jahr = jahr
        self.laufzeitSoll = laufzeitSoll
        self.serie = serie
        self.status = status
        self.belege = belege
        self.gesperrt = gesperrt
        self.gesperrtAm = gesperrtAm
        self.gesperrtVon = gesperrtVon
        self.herkunft = herkunft
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tmdbId = "tmdb_id", wikidataId = "wikidata_id", titel, originaltitel, jahr, laufzeitSoll = "laufzeit_soll"
        case serie, status, belege, gesperrt, gesperrtAm = "gesperrt_am", gesperrtVon = "gesperrt_von", herkunft
    }
}

/// Ein Vergleich, der die Identitaet stuetzt oder in Frage stellt.
public struct Beleg: Codable, Sendable, Equatable {
    public var feld: BelegFeld
    /// Woher `wert` stammt.
    public var quelle: Herkunft
    public var wert: JSONWert
    public var vergleichQuelle: Herkunft?
    public var vergleichWert: JSONWert?
    /// Bei `laufzeit`: erlaubte Abweichung in Sekunden (Standard 180).
    public var toleranz: Double?
    /// `nil`, wenn nichts zum Vergleichen da ist.
    public var passt: Bool?
    /// Ist `wert` ein Text des Servers (Notiz): sein Code und seine Werte (Meldung.swift).
    public var wertCode: String?
    public var wertWerte: [String: JSONWert]?
    /// Warum `passt` leer blieb, obwohl verglichen wurde (seit Server-Sitzung 59): bei `laufzeit` der Code
    /// `laufzeit_andere_fassung` (Datei bis 8 % laenger, mit Fassungswort im Namen bis 25 %, ein zweiter Beleg passt).
    /// Seit Server-Sitzung 65 auch bei `passt: true`: `laufzeit_teile` (die Datei ist ein Teil, alle Teile zusammen passen).
    /// Text, Code und Werte wie `grund`.
    public var hinweis: String?
    public var hinweisCode: String?
    public var hinweisWerte: [String: JSONWert]?

    public init(feld: BelegFeld, quelle: Herkunft, wert: JSONWert, vergleichQuelle: Herkunft? = nil,
                vergleichWert: JSONWert? = nil, toleranz: Double? = nil, passt: Bool?, wertCode: String? = nil,
                wertWerte: [String: JSONWert]? = nil, hinweis: Meldung? = nil) {
        self.wertCode = wertCode
        self.wertWerte = wertWerte
        self.hinweis = hinweis?.text
        self.hinweisCode = hinweis?.code
        self.hinweisWerte = hinweis?.werteOderNil
        self.feld = feld
        self.quelle = quelle
        self.wert = wert
        self.vergleichQuelle = vergleichQuelle
        self.vergleichWert = vergleichWert
        self.toleranz = toleranz
        self.passt = passt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case feld, quelle, wert, vergleichQuelle = "vergleich_quelle", vergleichWert = "vergleich_wert", toleranz, passt
        case wertCode = "wert_code", wertWerte = "wert_werte"
        case hinweis, hinweisCode = "hinweis_code", hinweisWerte = "hinweis_werte"
    }

    /// Beleg, dessen Wert ein Text des Servers ist.
    public init(feld: BelegFeld, quelle: Herkunft, _ m: Meldung, vergleichQuelle: Herkunft? = nil, vergleichWert: JSONWert? = nil,
                passt: Bool?) {
        self.init(feld: feld, quelle: quelle, wert: .text(m.text), vergleichQuelle: vergleichQuelle, vergleichWert: vergleichWert,
                  passt: passt, wertCode: m.code, wertWerte: m.werteOderNil)
    }
}

/// `PUT /titel/{id}/identitaet`. `Aenderbar`-Felder unterscheiden fehlend (unveraendert) und `null`
/// (loeschen); die uebrigen lassen sich nicht loeschen.
public struct IdentitaetAenderung: Codable, Sendable, Equatable {
    public var tmdbId: Aenderbar<Int>
    public var wikidataId: Aenderbar<String>
    public var titel: String?
    public var originaltitel: Aenderbar<String>
    public var jahr: Aenderbar<Int>
    public var art: TitelArt?
    public var serie: Aenderbar<SerienBezug>
    public var status: Zuordnungsstatus?
    public var gesperrt: Bool?
    /// Erscheint als Beleg mit Quelle `nutzer`.
    public var notiz: String?

    public init(tmdbId: Aenderbar<Int> = .unveraendert, wikidataId: Aenderbar<String> = .unveraendert,
                titel: String? = nil, originaltitel: Aenderbar<String> = .unveraendert, jahr: Aenderbar<Int> = .unveraendert,
                art: TitelArt? = nil, serie: Aenderbar<SerienBezug> = .unveraendert, status: Zuordnungsstatus? = nil,
                gesperrt: Bool? = nil, notiz: String? = nil) {
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.titel = titel
        self.originaltitel = originaltitel
        self.jahr = jahr
        self.art = art
        self.serie = serie
        self.status = status
        self.gesperrt = gesperrt
        self.notiz = notiz
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tmdbId = "tmdb_id", wikidataId = "wikidata_id", titel, originaltitel, jahr, art, serie, status, gesperrt, notiz
    }
}

/// Eintrag der Pruefliste.
public struct PruefEintrag: Codable, Sendable, Equatable {
    public struct Kandidat: Codable, Sendable, Equatable {
        /// Ein Grund fuer oder gegen den Kandidaten, als Meldung (`text_code`, `text_werte`).
        public struct Grund: Codable, Sendable, Equatable {
            public var text: String
            public var textCode: String?
            public var textWerte: [String: JSONWert]?

            public init(text: String, textCode: String? = nil, textWerte: [String: JSONWert]? = nil) {
                self.text = text
                self.textCode = textCode
                self.textWerte = textWerte
            }

            public init(_ m: Meldung) { self.init(text: m.text, textCode: m.code, textWerte: m.werteOderNil) }

            enum CodingKeys: String, CodingKey, CaseIterable { case text, textCode = "text_code", textWerte = "text_werte" }
        }

        public var tmdbId: Int?
        public var wikidataId: String?
        public var titel: String
        public var jahr: Int?
        /// 0...1
        public var punkte: Double?
        /// Woher der Kandidat stammt (`wikidata` oder `tmdb`), seit Server-Sitzung 54.
        public var quelle: Herkunft?
        public var originaltitel: String?
        /// Poster des Kandidaten ueber den Server (`/titel/{id}/kandidaten/{kandidat}/bild`), nur wenn die Quelle eins nennt.
        public var bild: String?
        /// Warum der Kandidat so viele Punkte hat, in der Reihenfolge der Wertung.
        public var gruende: [Grund]?

        public init(tmdbId: Int? = nil, wikidataId: String? = nil, titel: String, jahr: Int? = nil, punkte: Double? = nil,
                    quelle: Herkunft? = nil, originaltitel: String? = nil, bild: String? = nil, gruende: [Grund]? = nil) {
            self.tmdbId = tmdbId
            self.wikidataId = wikidataId
            self.titel = titel
            self.jahr = jahr
            self.punkte = punkte
            self.quelle = quelle
            self.originaltitel = originaltitel
            self.bild = bild
            self.gruende = gruende
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case tmdbId = "tmdb_id", wikidataId = "wikidata_id", titel, jahr, punkte, quelle, originaltitel, bild, gruende
        }
    }

    public var titel: TitelKurz
    /// Kurz, fuer Menschen.
    public var grund: String
    /// Code und Werte zu `grund` (Meldung.swift). Das Vertrauen steht in `grund_werte.vertrauen` (Prozent).
    public var grundCode: String?
    public var grundWerte: [String: JSONWert]?
    public var unpassendeBelege: Int?
    /// Moegliche Identitaeten, beste zuerst.
    public var kandidaten: [Kandidat]?

    public init(titel: TitelKurz, grund: String, unpassendeBelege: Int? = nil, kandidaten: [Kandidat]? = nil,
                grundCode: String? = nil, grundWerte: [String: JSONWert]? = nil) {
        self.titel = titel
        self.grund = grund
        self.unpassendeBelege = unpassendeBelege
        self.kandidaten = kandidaten
        self.grundCode = grundCode
        self.grundWerte = grundWerte
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titel, grund, grundCode = "grund_code", grundWerte = "grund_werte", unpassendeBelege = "unpassende_belege", kandidaten
    }
}

/// `GET /titel`.
public struct Suchergebnis: Codable, Sendable, Equatable {
    public var eintraege: [TitelKurz]
    public var weiter: Cursor?
    /// Treffer insgesamt, ueber alle Seiten.
    public var gesamt: Int?

    public init(eintraege: [TitelKurz], weiter: Cursor? = nil, gesamt: Int? = nil) {
        self.eintraege = eintraege
        self.weiter = weiter
        self.gesamt = gesamt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, weiter, gesamt }
}

/// Serie, zusammengefasst aus ihren Folgen im Katalog (`GET /serien`).
public struct Serie: Codable, Sendable, Equatable {
    public struct Staffel: Codable, Sendable, Equatable {
        public var nummer: Int
        public var folgen: Int

        public init(nummer: Int, folgen: Int) {
            self.nummer = nummer
            self.folgen = folgen
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case nummer, folgen }
    }

    /// `ser-<tmdb_id>`, ohne TMDB `ser-<Wikidata-ID>`, sonst `ser-n-<Name>`.
    public var id: String
    public var titel: String
    public var tmdbId: Int?
    public var wikidataId: String?
    /// Aufsteigend, mit der Zahl der Folgen im Katalog.
    public var staffeln: [Staffel]
    public var folgen: Int
    /// Folgen mit Fortschritt `gesehen`.
    public var gesehen: Int
    /// Niedrigste Staffel und Folge.
    public var ersteFolge: TitelKurz
    /// Wo es weitergeht: die zuletzt angefangene Folge, nach einer gesehenen die naechste ungesehene,
    /// ohne Fortschritt die erste; fehlt, wenn nach der zuletzt gesehenen nichts mehr kommt.
    public var naechsteFolge: TitelKurz?
    /// Poster der Serie (`/serien/{id}/bilder/poster`), sonst das der ersten Folge, die eines hat.
    public var poster: String?
    /// Querformat-Bild der Serie (`/serien/{id}/bilder/hintergrund`), wenn ihr Abgleich eines gefunden hat.
    public var hintergrund: String?
    /// Schriftzug der Serie (`/serien/{id}/bilder/logo`, seit Server-Sitzung 73), wenn TMDB einen hat.
    public var logo: String?
    /// Mindestens eine Folge ist erreichbar.
    public var verfuegbar: Bool

    public init(id: String, titel: String, tmdbId: Int? = nil, wikidataId: String? = nil, staffeln: [Staffel], folgen: Int,
                gesehen: Int, ersteFolge: TitelKurz, naechsteFolge: TitelKurz? = nil, poster: String? = nil, hintergrund: String? = nil,
                verfuegbar: Bool) {
        self.id = id
        self.titel = titel
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.staffeln = staffeln
        self.folgen = folgen
        self.gesehen = gesehen
        self.ersteFolge = ersteFolge
        self.naechsteFolge = naechsteFolge
        self.poster = poster
        self.hintergrund = hintergrund
        self.verfuegbar = verfuegbar
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, titel, tmdbId = "tmdb_id", wikidataId = "wikidata_id", staffeln, folgen, gesehen
        case ersteFolge = "erste_folge", naechsteFolge = "naechste_folge", poster, hintergrund, logo, verfuegbar
    }
}

/// `GET /serien`.
public struct Serienliste: Codable, Sendable, Equatable {
    public var eintraege: [Serie]
    public var weiter: Cursor?
    public var gesamt: Int?

    public init(eintraege: [Serie], weiter: Cursor? = nil, gesamt: Int? = nil) {
        self.eintraege = eintraege
        self.weiter = weiter
        self.gesamt = gesamt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, weiter, gesamt }
}

/// `GET /pruefen`.
public struct Pruefliste: Codable, Sendable, Equatable {
    public struct JeStatus: Codable, Sendable, Equatable {
        public var offen: Int?
        public var vorschlag: Int?

        public init(offen: Int? = nil, vorschlag: Int? = nil) {
            self.offen = offen
            self.vorschlag = vorschlag
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case offen, vorschlag }
    }

    public var eintraege: [PruefEintrag]
    public var weiter: Cursor?
    public var gesamt: Int
    public var jeStatus: JeStatus?
    /// Filme, die moeglicherweise derselbe sind (gleiche ID, anderer Dateiname); nicht seitenweise.
    public var gleicheFilme: [GleicheFilme]?

    public init(eintraege: [PruefEintrag], weiter: Cursor? = nil, gesamt: Int, jeStatus: JeStatus? = nil,
                gleicheFilme: [GleicheFilme]? = nil) {
        self.eintraege = eintraege
        self.weiter = weiter
        self.gesamt = gesamt
        self.jeStatus = jeStatus
        self.gleicheFilme = gleicheFilme
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case eintraege, weiter, gesamt, jeStatus = "je_status", gleicheFilme = "gleiche_filme"
    }
}

/// Titel, die moeglicherweise derselbe Film sind: gleiche TMDB- oder Wikidata-ID, aber anderer
/// Dateiname (Kinofassung und Final Cut, MKV und Abbild unter anderem Namen). Teil von `GET /pruefen`.
public struct GleicheFilme: Codable, Sendable, Equatable {
    /// Zuerst der Titel, der beim Zusammenlegen bleibt.
    public var titel: [TitelKurz]
    public var tmdbId: Int?
    public var wikidataId: String?
    /// Kurz, fuer Menschen.
    public var grund: String
    public var grundCode: String?
    public var grundWerte: [String: JSONWert]?

    public init(titel: [TitelKurz], tmdbId: Int? = nil, wikidataId: String? = nil, grund: String, grundCode: String? = nil,
                grundWerte: [String: JSONWert]? = nil) {
        self.grundCode = grundCode
        self.grundWerte = grundWerte
        self.titel = titel
        self.tmdbId = tmdbId
        self.wikidataId = wikidataId
        self.grund = grund
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case titel, tmdbId = "tmdb_id", wikidataId = "wikidata_id", grund, grundCode = "grund_code", grundWerte = "grund_werte"
    }
}

/// `POST /pruefen/gleiche-filme`: `zusammenlegen` macht aus den Titeln einen (mit allen Fassungen),
/// `getrennt` merkt sich, dass sie verschiedene Filme sind; sie erscheinen dann nicht mehr in
/// `gleiche_filme`, und das Einlesen legt sie auch nach einer Bestaetigung nicht zusammen.
public struct GleicheFilmeEntscheidung: Codable, Sendable, Equatable {
    public struct Wahl: OffeneAufzaehlung {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let zusammenlegen: Self = "zusammenlegen"
        public static let getrennt: Self = "getrennt"

        public static let bekannt: [Self] = [.zusammenlegen, .getrennt]
    }

    public var titel: [String]
    public var entscheidung: Wahl

    public init(titel: [String], entscheidung: Wahl) {
        self.titel = titel
        self.entscheidung = entscheidung
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titel, entscheidung }
}

/// Antwort auf `POST /pruefen/gleiche-filme`.
public struct GleicheFilmeErgebnis: Codable, Sendable, Equatable {
    public var entscheidung: GleicheFilmeEntscheidung.Wahl
    /// Bei `zusammenlegen`: der Titel, der bleibt (mit allen Fassungen).
    public var bleibt: String?
    /// Bei `zusammenlegen`: die weggefallenen Titel (Ereignis `titel.entfernt`).
    public var entfernt: [String]?

    public init(entscheidung: GleicheFilmeEntscheidung.Wahl, bleibt: String? = nil, entfernt: [String]? = nil) {
        self.entscheidung = entscheidung
        self.bleibt = bleibt
        self.entfernt = entfernt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case entscheidung, bleibt, entfernt }
}

/// Inhalt von `<Datei>.mediathek.json` neben der Datei bzw. dem Abbild: portable Zuordnung ohne
/// Server-IDs fuer Quellen und Speicherorte. Eine Sidecar je Datei, darin alle Titel der Datei.
public struct Sidecar: Codable, Sendable, Equatable {
    public static let formatName = "mediathek-sidecar"

    /// Die Datei, neben der die Sidecar liegt.
    public struct SidecarDatei: Codable, Sendable, Equatable {
        public var art: DateiArt
        public var groesse: Int64
        public var sha256: String?
        /// Relativ zur Quelle; Kopien gleichen Inhalts.
        public var pfade: [String]
        /// Fehlt = `original`.
        public var herkunft: Dateiherkunft?
        /// Bei `herkunft: umwandler`: woraus und wie erzeugt.
        public var umwandlung: SidecarUmwandlung?
        /// Technik der Datei, wie der Server sie gelesen hat, wenn die Datei genau eine Fassung ist (Film,
        /// Folge, Ergebnis eines Umwandlers); fehlt bei Abbildern mit mehreren Titeln. Nur zur Auskunft:
        /// der Server liest die Technik selbst aus der Datei.
        public var technik: Technik?

        public init(art: DateiArt, groesse: Int64, sha256: String? = nil, pfade: [String], herkunft: Dateiherkunft? = nil,
                    umwandlung: SidecarUmwandlung? = nil, technik: Technik? = nil) {
            self.art = art
            self.groesse = groesse
            self.sha256 = sha256
            self.pfade = pfade
            self.herkunft = herkunft
            self.umwandlung = umwandlung
            self.technik = technik
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case art, groesse, sha256, pfade, herkunft, umwandlung, technik }
    }

    /// Wie eine Umwandlung entstand, damit sie sich spaeter neu rechnen laesst.
    public struct SidecarUmwandlung: Codable, Sendable, Equatable {
        public var art: AuftragArt
        /// Pfad des Originals relativ zur Quelle.
        public var quelle: String
        public var ziel: [String: JSONWert]?
        public var parameter: [String: JSONWert]?
        /// Name und Version, z. B. `filmhort-umwandler 0.1.0`.
        public var umwandler: String?
        public var erzeugtAm: Zeitpunkt?

        public init(art: AuftragArt, quelle: String, ziel: [String: JSONWert]? = nil, parameter: [String: JSONWert]? = nil,
                    umwandler: String? = nil, erzeugtAm: Zeitpunkt? = nil) {
            self.art = art
            self.quelle = quelle
            self.ziel = ziel
            self.parameter = parameter
            self.umwandler = umwandler
            self.erzeugtAm = erzeugtAm
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case art, quelle, ziel, parameter, umwandler, erzeugtAm = "erzeugt_am" }
    }

    public var format: String
    public var version: Int
    public var datei: SidecarDatei
    /// Alle Titel in dieser Datei (bei Serien-Abbildern mehrere, unterschieden durch `playlist`).
    public var titel: [SidecarTitel]
    public var geschriebenAm: Zeitpunkt

    public init(datei: SidecarDatei, titel: [SidecarTitel], geschriebenAm: Zeitpunkt,
                format: String = Sidecar.formatName, version: Int = 1) {
        self.format = format
        self.version = version
        self.datei = datei
        self.titel = titel
        self.geschriebenAm = geschriebenAm
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case format, version, datei, titel, geschriebenAm = "geschrieben_am"
    }
}

/// Ein Titel in einer Sidecar.
public struct SidecarTitel: Codable, Sendable, Equatable {
    /// ID auf dem Server, der die Datei geschrieben hat.
    public var titelId: String
    public var art: TitelArt
    /// Playlist im Abbild, z. B. `00800.mpls`; fehlt bei einfachen Dateien.
    public var playlist: String?
    public var dauer: Double?
    public var identitaet: Identitaet

    public init(titelId: String, art: TitelArt, playlist: String? = nil, dauer: Double? = nil, identitaet: Identitaet) {
        self.titelId = titelId
        self.art = art
        self.playlist = playlist
        self.dauer = dauer
        self.identitaet = identitaet
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case titelId = "titel_id", art, playlist, dauer, identitaet }
}

/// Eine Genre-Familie (`GET /genres`) oder ein Genre aus Wikidata (in `genres` einer Familie) mit
/// der Zahl der Titel.
public struct Genre: Codable, Sendable, Equatable {
    /// Familie (`drama`, `science-fiction`, `sonstiges`, `GenreFamilien.alle`) oder Wikidata-ID der
    /// Genres darin, z. B. `Q471839`.
    public var id: String
    /// Name in der Sprache der Abfrage (bei Genres ohne Bezeichnung dort in der anderen).
    public var name: String
    public var anzahl: Int
    /// Nur bei Familien: die Genres aus Wikidata darin, haeufigste zuerst.
    public var genres: [Genre]?

    public init(id: String, name: String, anzahl: Int, genres: [Genre]? = nil) {
        self.id = id
        self.name = name
        self.anzahl = anzahl
        self.genres = genres
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, name, anzahl, genres }
}

/// Familie eines Titels in `metadaten.familien`.
public struct GenreFamilieKurz: Codable, Sendable, Equatable {
    /// `drama`, `science-fiction`, ... oder `sonstiges`.
    public var id: String
    /// Name in `textsprache`.
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, name }
}

/// Antwort von `GET /genres`: Genre-Familien, haeufigste zuerst, `sonstiges` zuletzt.
public struct GenreListe: Codable, Sendable, Equatable {
    public var eintraege: [Genre]
    /// Sprache der Namen, ISO 639-2/B.
    public var sprache: String

    public init(eintraege: [Genre], sprache: String) {
        self.eintraege = eintraege
        self.sprache = sprache
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case eintraege, sprache }
}

/// `GET /export` (Schema `Katalogexport`), aus Sicht eines Clients: Kopf lesen, Rest weiterreichen.
/// Den Inhalt von `titel` und `zugang` legt der Server fest (Sources/filmhort-server/Katalog/Katalog+Export.swift).
public struct Exportdatei: Codable, Sendable, Equatable {
    public var format: String
    public var version: Int
    public var erstellt: Zeitpunkt
    public var programm: String
    public var titel: [JSONWert]
    public var getrennt: [[Int]]
    /// Ab Version 2
    public var profile: [JSONWert]?
    public var zugang: JSONWert?
    /// Ab Version 3
    public var auftraege: [JSONWert]?
    /// Ab Version 4: Teilexport nur dieser Quelle (`GET /export?quelle=`)
    public var quelle: String?
    /// Ab Version 4: Abgleich je Serie
    public var serienabgleich: [JSONWert]?

    public init(format: String = "filmhort-export", version: Int = 4, erstellt: Zeitpunkt, programm: String, titel: [JSONWert] = [],
                getrennt: [[Int]] = [], profile: [JSONWert]? = nil, zugang: JSONWert? = nil, auftraege: [JSONWert]? = nil,
                quelle: String? = nil, serienabgleich: [JSONWert]? = nil) {
        self.format = format
        self.version = version
        self.erstellt = erstellt
        self.programm = programm
        self.titel = titel
        self.getrennt = getrennt
        self.profile = profile
        self.zugang = zugang
        self.auftraege = auftraege
        self.quelle = quelle
        self.serienabgleich = serienabgleich
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case format, version, erstellt, programm, titel, getrennt, profile, zugang, auftraege, quelle, serienabgleich }
}

/// Herkunft eines Bildes fuer die Anzeige (Server-Sitzung 60): Bilder aus Wikimedia Commons stehen meist unter einer
/// freien Lizenz, die einen Hinweis auf Urheber und Lizenz verlangt.
public struct BildNachweis: Codable, Sendable, Equatable {
    /// `commons`, `tmdb` oder `umwandler` (Bild aus dem Film). Offene Werteliste.
    public var quelle: String
    /// Seite des Bildes (Commons-Dateiseite) mit allen Angaben.
    public var seite: String?
    /// Kurzname der Lizenz, wie Commons ihn nennt (`CC BY-SA 4.0`, `Public domain`).
    public var lizenz: String?
    public var lizenzUrl: String?
    /// Urheber als Klartext (ohne HTML).
    public var urheber: String?
    /// Satz, den die Quelle beim Zeigen verlangt (Server-Sitzung 65): bei `tmdb` `tmdbNennung`. Clients zeigen ihn wie er ist.
    public var nennung: String?

    public init(quelle: String, seite: String? = nil, lizenz: String? = nil, lizenzUrl: String? = nil, urheber: String? = nil,
                nennung: String? = nil) {
        self.nennung = nennung
        self.quelle = quelle
        self.seite = seite
        self.lizenz = lizenz
        self.lizenzUrl = lizenzUrl
        self.urheber = urheber
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case quelle, seite, lizenz, lizenzUrl = "lizenz_url", urheber, nennung }

    /// Nennung, die die TMDB-Bedingungen fuer jede Anwendung mit der TMDB-API verlangen (wortgleich, englisch).
    public static let tmdbNennung = "This product uses the TMDB API but is not endorsed or certified by TMDB."
    /// Bilder von TMDB (Poster, Hintergrund): Quelle, Seite und Nennung.
    public static let tmdb = BildNachweis(quelle: "tmdb", seite: "https://www.themoviedb.org/", nennung: tmdbNennung)
}
