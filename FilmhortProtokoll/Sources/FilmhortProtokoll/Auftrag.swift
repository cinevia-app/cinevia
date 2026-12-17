// Auftraege und Ereignisse (Tags `auftraege` und `ereignisse`).

/// Ziel einer Umwandlung, Glaettung (`bildrate`) oder Tonumwandlung (`audio`, `spuren`).
public struct Umwandlungsziel: Codable, Sendable, Equatable {
    public var container: Container?
    public var video: VideoCodec?
    /// Audio-Codec des Ergebnisses; bei `ton_umwandeln` Pflicht.
    public var audio: AudioCodec?
    /// Bei `glaetten` Pflicht: Zielbildrate in Bildern/s.
    public var bildrate: Double?
    /// Bei `ton_umwandeln`: Quellspuren (`spur` aus `technik.audio`).
    public var spuren: [Int]?
    public var maxBitrate: Int?
    public var maxAufloesung: Aufloesung?

    public init(container: Container? = nil, video: VideoCodec? = nil, audio: AudioCodec? = nil, bildrate: Double? = nil,
                spuren: [Int]? = nil, maxBitrate: Int? = nil, maxAufloesung: Aufloesung? = nil) {
        self.container = container
        self.video = video
        self.audio = audio
        self.bildrate = bildrate
        self.spuren = spuren
        self.maxBitrate = maxBitrate
        self.maxAufloesung = maxAufloesung
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case container, video, audio, bildrate, spuren, maxBitrate = "max_bitrate", maxAufloesung = "max_aufloesung"
    }
}

/// `POST /auftraege`.
public struct AuftragAnlage: Codable, Sendable, Equatable {
    public var art: AuftragArt
    public var titelId: String?
    public var dateiId: String?
    public var quelleId: String?
    /// Bei `umwandlung`.
    public var ziel: Umwandlungsziel?
    /// Artspezifisch, z. B. bei `import` `format` (bestand_csv, nfo, jellyfin) und `pfad`.
    public var parameter: [String: JSONWert]?

    public init(art: AuftragArt, titelId: String? = nil, dateiId: String? = nil, quelleId: String? = nil,
                ziel: Umwandlungsziel? = nil, parameter: [String: JSONWert]? = nil) {
        self.art = art
        self.titelId = titelId
        self.dateiId = dateiId
        self.quelleId = quelleId
        self.ziel = ziel
        self.parameter = parameter
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case art, titelId = "titel_id", dateiId = "datei_id", quelleId = "quelle_id", ziel, parameter
    }
}

/// `POST /auftraege/stapel` (Server-Sitzung 16): ein Auftrag je Titel, fuer eine Liste von Titeln
/// (`titel_ids`) oder die Folgen einer Serie, wahlweise einer Staffel (`serie_id`, `staffel`).
public struct AuftragsStapel: Codable, Sendable, Equatable {
    public var art: AuftragArt
    public var titelIds: [String]?
    /// `id` aus `GET /serien` (`ser-1408`).
    public var serieId: String?
    public var staffel: Int?
    public var ziel: Umwandlungsziel?
    public var parameter: [String: JSONWert]?

    public init(art: AuftragArt, titelIds: [String]? = nil, serieId: String? = nil, staffel: Int? = nil,
                ziel: Umwandlungsziel? = nil, parameter: [String: JSONWert]? = nil) {
        self.art = art
        self.titelIds = titelIds
        self.serieId = serieId
        self.staffel = staffel
        self.ziel = ziel
        self.parameter = parameter
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case art, titelIds = "titel_ids", serieId = "serie_id", staffel, ziel, parameter
    }
}

/// Antwort auf `POST /auftraege/stapel`: die Auftraege in der Reihenfolge der Titel (neu angelegt oder
/// schon offen), wie viele davon neu sind, und die Titel, fuer die es keinen gibt, mit Grund.
public struct StapelErgebnis: Codable, Sendable, Equatable {
    public var eintraege: [Auftrag]
    public var neu: Int
    public var abgelehnt: [Ablehnung]

    public struct Ablehnung: Codable, Sendable, Equatable {
        public var titelId: String
        public var grund: String
        public var grundCode: String?
        public var grundWerte: [String: JSONWert]?

        public init(titelId: String, grund: String, grundCode: String? = nil, grundWerte: [String: JSONWert]? = nil) {
            self.titelId = titelId
            self.grund = grund
            self.grundCode = grundCode
            self.grundWerte = grundWerte
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", grund, grundCode = "grund_code", grundWerte = "grund_werte"
        }
    }

    public init(eintraege: [Auftrag], neu: Int, abgelehnt: [Ablehnung]) {
        self.eintraege = eintraege
        self.neu = neu
        self.abgelehnt = abgelehnt
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case eintraege, neu, abgelehnt
    }
}

/// `POST /auftraege/einreihen` und MCP `dvds_einreihen` (Server-Sitzung 18): `video_umwandeln` fuer alle
/// Titel mit `umwandlung: moeglich`, hoechstens `grenze` je Aufruf. `probe`: nur zaehlen und die Reihenfolge
/// zeigen, nichts anlegen (REST: `?probe=1`).
public struct Einreihen: Codable, Sendable, Equatable {
    public var grenze: Int?
    public var parameter: [String: JSONWert]?
    public var probe: Bool?
    /// Zusaetzlich `vorschaubild` fuer alle DVD-Titel ohne Poster und ohne Vorschaubild (unabhaengig von
    /// `grenze` und Nachtfenster; Server-Sitzung 22).
    public var vorschaubilder: Bool?

    public init(grenze: Int? = nil, parameter: [String: JSONWert]? = nil, probe: Bool? = nil, vorschaubilder: Bool? = nil) {
        self.grenze = grenze
        self.parameter = parameter
        self.probe = probe
        self.vorschaubilder = vorschaubilder
    }

    /// Ohne `grenze` so viele, hoechstens so viele.
    public static let grenzeStandard = 100
    public static let grenzeHoechstens = 500

    enum CodingKeys: String, CodingKey, CaseIterable {
        case grenze, parameter, probe, vorschaubilder
    }
}

/// Antwort auf `POST /auftraege/einreihen`: die Titel dieses Aufrufs in der Reihenfolge des Einreihens
/// (Filme zuerst, angefangene vor den anderen, dann nach Jahr; danach Serien staffelweise), wie viele
/// neu sind und wie viele danach noch moeglich bleiben.
public struct Einreihung: Codable, Sendable, Equatable {
    public var probe: Bool
    /// DVD-Titel mit `umwandlung: moeglich` vor dem Aufruf.
    public var moeglich: Int
    /// Neu angelegte Auftraege (bei `probe`: so viele wuerden angelegt).
    public var neu: Int
    /// Danach noch `moeglich` (ueber der Grenze; naechster Aufruf).
    public var uebrig: Int
    public var filme: Int
    public var folgen: Int
    /// Summe der Laufzeiten der Titel dieses Aufrufs in Sekunden (fuer eine Schaetzung der Rechenzeit).
    public var dauer: Double
    public var titel: [Eintrag]
    public var abgelehnt: [StapelErgebnis.Ablehnung]
    /// `umwandlungNachtfenster` des Servers ("01:00-06:00"); nur darin werden die Auftraege abgeholt.
    public var nachtfenster: String?
    public var nachtfensterOffen: Bool?
    /// DVD-Titel und DVD-Abbilder, die nicht `moeglich` sind, mit Grund (Server-Sitzung 19): schon
    /// umgewandelt, Auftrag offen, MPEG-2 ausserhalb eines Abbilds, gleiche Datei wie eine andere, Abbild
    /// nicht gelesen, Abbild fehlt (nur die Sidecar ist da). Erklaert, warum `moeglich` kleiner ist als
    /// die Zahl der DVDs, die man im Regal hat.
    public var uebersprungen: [Uebersprungen]?
    /// Mit `vorschaubilder: true`: so viele `vorschaubild` neu angelegt (bei `probe` moeglich).
    public var vorschaubilder: Int?
    public var meldung: String
    public var meldungCode: String?
    public var meldungWerte: [String: JSONWert]?

    public struct Uebersprungen: Codable, Sendable, Equatable {
        /// Bei Titeln im Katalog.
        public var titelId: String?
        /// Bei Dateien ohne eigenen Titel (gleiche Datei, nicht gelesen, fehlt): Quelle und Pfad darin.
        public var quelleId: String?
        public var pfad: String?
        /// Folgen auf diesem Abbild (aus der Sidecar), wenn bekannt.
        public var folgen: Int?
        public var grund: String
        public var grundCode: String?
        public var grundWerte: [String: JSONWert]?

        public init(titelId: String? = nil, quelleId: String? = nil, pfad: String? = nil, folgen: Int? = nil, grund: Meldung) {
            self.titelId = titelId
            self.quelleId = quelleId
            self.pfad = pfad
            self.folgen = folgen
            self.grund = grund.text
            self.grundCode = grund.code
            self.grundWerte = grund.werteOderNil
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", quelleId = "quelle_id", pfad, folgen, grund, grundCode = "grund_code", grundWerte = "grund_werte"
        }
    }

    public struct Eintrag: Codable, Sendable, Equatable {
        public var titelId: String
        public var titel: String
        public var jahr: Int?
        public var serieId: String?
        public var staffel: Int?
        public var folge: Int?
        public var dauer: Double?
        /// Nicht bei `probe`.
        public var auftragId: String?
        public var platz: Int?

        public init(titelId: String, titel: String, jahr: Int? = nil, serieId: String? = nil, staffel: Int? = nil, folge: Int? = nil,
                    dauer: Double? = nil, auftragId: String? = nil, platz: Int? = nil) {
            self.titelId = titelId
            self.titel = titel
            self.jahr = jahr
            self.serieId = serieId
            self.staffel = staffel
            self.folge = folge
            self.dauer = dauer
            self.auftragId = auftragId
            self.platz = platz
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case titelId = "titel_id", titel, jahr, serieId = "serie_id", staffel, folge, dauer, auftragId = "auftrag_id", platz
        }
    }

    public init(probe: Bool, moeglich: Int, neu: Int, uebrig: Int, filme: Int, folgen: Int, dauer: Double, titel: [Eintrag],
                abgelehnt: [StapelErgebnis.Ablehnung], nachtfenster: String? = nil, nachtfensterOffen: Bool? = nil,
                uebersprungen: [Uebersprungen]? = nil, vorschaubilder: Int? = nil, meldung: Meldung) {
        self.uebersprungen = uebersprungen
        self.vorschaubilder = vorschaubilder
        self.probe = probe
        self.moeglich = moeglich
        self.neu = neu
        self.uebrig = uebrig
        self.filme = filme
        self.folgen = folgen
        self.dauer = dauer
        self.titel = titel
        self.abgelehnt = abgelehnt
        self.nachtfenster = nachtfenster
        self.nachtfensterOffen = nachtfensterOffen
        self.meldung = meldung.text
        self.meldungCode = meldung.code
        self.meldungWerte = meldung.werteOderNil
    }

    /// Zusammenfassung: `einreihung` bzw. `einreihung_probe` mit `neu`, `filme`, `folgen`, `uebrig`, `stunden`.
    public static func zusammenfassung(probe: Bool, neu: Int, filme: Int, folgen: Int, uebrig: Int, dauer: Double) -> Meldung {
        Meldung(probe ? "einreihung_probe" : "einreihung", ["neu": .ganz(neu), "filme": .ganz(filme), "folgen": .ganz(folgen),
                                                           "uebrig": .ganz(uebrig), "stunden": .zahl((dauer / 360).rounded() / 10)])
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case probe, moeglich, neu, uebrig, filme, folgen, dauer, titel, abgelehnt, nachtfenster, nachtfensterOffen = "nachtfenster_offen"
        case uebersprungen, vorschaubilder, meldung, meldungCode = "meldung_code", meldungWerte = "meldung_werte"
    }
}

/// Scan, Import, Anreicherung, Umwandlung oder Pruefsumme.
public struct Auftrag: Codable, Sendable, Equatable {
    public var id: String
    public var art: AuftragArt
    public var status: AuftragStatus
    public var titelId: String?
    public var dateiId: String?
    public var quelleId: String?
    public var ziel: Umwandlungsziel?
    public var parameter: [String: JSONWert]?
    /// 0...1
    public var fortschritt: Double?
    public var meldung: String?
    /// Code und Werte zu `meldung`, wenn der Server sie geschrieben hat (Meldung.swift).
    public var meldungCode: String?
    public var meldungWerte: [String: JSONWert]?
    public var angelegtAm: Zeitpunkt
    public var begonnenAm: Zeitpunkt?
    public var beendetAm: Zeitpunkt?
    /// z. B. Name des Umwandlers.
    public var bearbeiter: String?
    public var ergebnisDateiId: String?
    /// Geschaetzte Restzeit in Sekunden, wie der Umwandler sie meldet (nur bei `laeuft`).
    public var restzeit: Int?
    /// Platz in der Warteschlange (ab 1, nur bei `wartet`): in dieser Reihenfolge vergibt der Server.
    public var platz: Int?
    /// Was der Server mit dem Ergebnis gemacht hat (Server-Sitzung 71, additiv): bei `untertitel_erkennen` nach dem
    /// Abschluss, ob er die Datei als erzwungen abgelegt hat. Fehlt bei aelteren Auftraegen und anderen Arten.
    public var ergebnis: Ergebnis?

    /// `ergebnis` eines Auftrags.
    public struct Ergebnis: Codable, Sendable, Equatable {
        /// `untertitel_erkennen`: weniger als 4 Eintraege je zwei Minuten Laufzeit, abgelegt als
        /// `<film>.<sprache>.forced.ocr.vtt` (nur Einblendungen, keine volle Spur).
        public var erzwungen: Bool?
        /// `untertitel_erkennen`: Zahl der Eintraege (Cues) der abgelegten Datei.
        public var eintraege: Int?
        /// `ton_umwandeln` mit `parameter.begleitton` (Auftrag Server 70): Zusammenfassung der Selbstpruefung des
        /// Umwandlers je Spur (Versatz in Abtastwerten, Fehlerabstand unter 2 kHz und Pegel in dB, Spitze, Dauer); die
        /// Einzelwerte je Stelle stehen in `<Tondatei>.pruefung.json` neben der Tondatei.
        public var pruefung: [String: JSONWert]?

        public init(erzwungen: Bool? = nil, eintraege: Int? = nil, pruefung: [String: JSONWert]? = nil) {
            self.erzwungen = erzwungen
            self.eintraege = eintraege
            self.pruefung = pruefung
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case erzwungen, eintraege, pruefung
        }
    }

    public init(id: String, art: AuftragArt, status: AuftragStatus, titelId: String? = nil, dateiId: String? = nil,
                quelleId: String? = nil, ziel: Umwandlungsziel? = nil, parameter: [String: JSONWert]? = nil,
                fortschritt: Double? = nil, meldung: String? = nil, angelegtAm: Zeitpunkt, begonnenAm: Zeitpunkt? = nil,
                beendetAm: Zeitpunkt? = nil, bearbeiter: String? = nil, ergebnisDateiId: String? = nil) {
        self.id = id
        self.art = art
        self.status = status
        self.titelId = titelId
        self.dateiId = dateiId
        self.quelleId = quelleId
        self.ziel = ziel
        self.parameter = parameter
        self.fortschritt = fortschritt
        self.meldung = meldung
        self.angelegtAm = angelegtAm
        self.begonnenAm = begonnenAm
        self.beendetAm = beendetAm
        self.bearbeiter = bearbeiter
        self.ergebnisDateiId = ergebnisDateiId
    }

    /// Die Anlage-Felder dieses Auftrags.
    public var anlage: AuftragAnlage {
        AuftragAnlage(art: art, titelId: titelId, dateiId: dateiId, quelleId: quelleId, ziel: ziel, parameter: parameter)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, art, status, titelId = "titel_id", dateiId = "datei_id", quelleId = "quelle_id", ziel, parameter
        case fortschritt, meldung, meldungCode = "meldung_code", meldungWerte = "meldung_werte"
        case angelegtAm = "angelegt_am", begonnenAm = "begonnen_am", beendetAm = "beendet_am"
        case bearbeiter, ergebnisDateiId = "ergebnis_datei_id", restzeit, platz, ergebnis
    }
}

/// `POST /auftraege/abholen`: der Umwandler fragt nach Arbeit.
public struct AuftragAbholung: Codable, Sendable, Equatable {
    /// Was der Umwandler erzeugen kann.
    public struct Kann: Codable, Sendable, Equatable {
        /// Auftragsarten; fehlt = alle ausser `glaetten`, `ton_umwandeln`, `video_umwandeln`, `vorschaubild`,
        /// `untertitel_erkennen` und `hintergrundbild`.
        public var arten: [AuftragArt]?
        public var video: [VideoCodec]?
        public var audio: [AudioCodec]?
        public var bildrateMax: Double?
        public var aufloesungMax: Aufloesung?

        public init(arten: [AuftragArt]? = nil, video: [VideoCodec]? = nil, audio: [AudioCodec]? = nil,
                    bildrateMax: Double? = nil, aufloesungMax: Aufloesung? = nil) {
            self.arten = arten
            self.video = video
            self.audio = audio
            self.bildrateMax = bildrateMax
            self.aufloesungMax = aufloesungMax
        }

        /// Arten ohne Angabe von `arten` (ohne die, die ein Umwandler ausdruecklich nennen muss).
        public static let standardArten: [AuftragArt] = AuftragArt.bekannt.filter {
            ![.glaetten, .tonUmwandeln, .videoUmwandeln, .vorschaubild, .untertitelErkennen, .hintergrundbild].contains($0)
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case arten, video, audio, bildrateMax = "bildrate_max", aufloesungMax = "aufloesung_max"
        }
    }

    public var kann: Kann
    /// Name und Version des Umwandlers.
    public var umwandler: Programm?
    /// Sekunden, Standard 300.
    public var frist: Int?
    /// Werkzeuge, die dem Umwandler fehlen (`ffmpeg`), Server-Sitzung 33. Ein Umwandler ohne Werkzeug meldet
    /// sich mit `kann.arten: []` und `fehlt`; der Server antwortet sofort `204` und zeigt ihn in
    /// `GET /auftraege/uebersicht` (`umwandler`) und als Grund `umwandler_ohne_werkzeug` in `GET /gesundheit`.
    public var fehlt: [String]?
    /// Der Umwandler bestaetigt den Empfang eines vergebenen Auftrags mit seiner ersten Meldung an
    /// `PUT /auftraege/{id}/fortschritt` innerhalb von 5 s (Server-Sitzung 52). Bleibt sie aus, stellt der Server den
    /// Auftrag sofort wieder auf `wartet`; spaetere Meldungen dieses Umwandlers ergeben `409 auftrag_neu_vergeben`.
    /// Fehlt das Feld (aeltere Umwandler), haelt der Server den Auftrag bis zum Ende der Frist wie bisher.
    public var empfangBestaetigen: Bool?

    public init(kann: Kann, umwandler: Programm? = nil, frist: Int? = nil, fehlt: [String]? = nil, empfangBestaetigen: Bool? = nil) {
        self.kann = kann
        self.umwandler = umwandler
        self.frist = frist
        self.fehlt = fehlt
        self.empfangBestaetigen = empfangBestaetigen
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case kann, umwandler, frist, fehlt, empfangBestaetigen = "empfang_bestaetigen" }
}

/// Ein Umwandler, der sich zuletzt mit `POST /auftraege/abholen` gemeldet hat (`Auftragsuebersicht.umwandler`,
/// Server-Sitzung 33). Der Server merkt sich je Token die letzte Abholung im Speicher, 15 Minuten lang.
public struct Umwandlerstand: Codable, Sendable, Equatable {
    /// Name des Tokens, mit dem der Umwandler abholt.
    public var name: String
    public var umwandler: Programm?
    /// Letzte Abholung (ISO 8601).
    public var zuletzt: Zeitpunkt
    /// Was er kann (`kann.arten`); leer, wenn ihm ein Werkzeug fehlt.
    public var arten: [AuftragArt]
    /// Fehlende Werkzeuge (`ffmpeg`); fehlt, wenn ihm nichts fehlt.
    public var fehlt: [String]?

    public init(name: String, umwandler: Programm? = nil, zuletzt: Zeitpunkt, arten: [AuftragArt], fehlt: [String]? = nil) {
        self.name = name
        self.umwandler = umwandler
        self.zuletzt = zuletzt
        self.arten = arten
        self.fehlt = fehlt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case name, umwandler, zuletzt, arten, fehlt }
}

/// `PUT /auftraege/{id}/ergebnis` mit `application/json`: das Ergebnis liegt schon als `<pfad>.teil`
/// in der Quelle (Umwandler mit eingehaengter Quelle).
public struct ErgebnisVerweis: Codable, Sendable, Equatable {
    /// Relativ zur Quelle des Originals.
    public var pfad: String
    public init(pfad: String) { self.pfad = pfad }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad }
}

/// `PUT /auftraege/{id}/fortschritt`: der Umwandler meldet.
public struct AuftragMeldung: Codable, Sendable, Equatable {
    public var status: AuftragStatus
    public var fortschritt: Double?
    public var meldung: String?
    /// Bei `fertig`: Pfad des Ergebnisses relativ zur Quelle des Originals; der Server liest es ein.
    public var ergebnisPfad: String?
    public var ergebnisDateiId: String?
    /// Geschaetzte Restzeit in Sekunden (bei `laeuft`).
    public var restzeit: Int?
    /// Code und Werte zu `meldung` (Meldung.swift), z. B. `ergebnis_unstimmig` bei `fehler`; der Server
    /// gibt sie im Auftrag als `meldung_code` und `meldung_werte` wieder.
    public var meldungCode: String?
    public var meldungWerte: [String: JSONWert]?

    public init(status: AuftragStatus, fortschritt: Double? = nil, meldung: String? = nil, ergebnisPfad: String? = nil,
                ergebnisDateiId: String? = nil, restzeit: Int? = nil, meldungCode: String? = nil, meldungWerte: [String: JSONWert]? = nil) {
        self.restzeit = restzeit
        self.meldungCode = meldungCode
        self.meldungWerte = meldungWerte
        self.status = status
        self.fortschritt = fortschritt
        self.meldung = meldung
        self.ergebnisPfad = ergebnisPfad
        self.ergebnisDateiId = ergebnisDateiId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case status, fortschritt, meldung, ergebnisPfad = "ergebnis_pfad", ergebnisDateiId = "ergebnis_datei_id", restzeit
        case meldungCode = "meldung_code", meldungWerte = "meldung_werte"
    }
}

/// Ein Ereignis aus `GET /ereignisse` (SSE, je `data` ein Ereignis).
public struct Ereignis: Codable, Sendable, Equatable {
    public var id: String
    public var typ: Ereignistyp
    public var zeit: Zeitpunkt
    /// Je Typ verschieden, siehe openapi.yaml. Mit `daten(als:)` in einen Typ wandeln.
    public var daten: [String: JSONWert]

    public init(id: String, typ: Ereignistyp, zeit: Zeitpunkt, daten: [String: JSONWert]) {
        self.id = id
        self.typ = typ
        self.zeit = zeit
        self.daten = daten
    }

    /// `daten` als Typ, z. B. `Fortschritt` bei `fortschritt.geaendert`.
    public func daten<T: Decodable>(als typ: T.Type) throws -> T { try JSONWert.objekt(daten).als(typ) }

    enum CodingKeys: String, CodingKey, CaseIterable { case id, typ, zeit, daten }
}
