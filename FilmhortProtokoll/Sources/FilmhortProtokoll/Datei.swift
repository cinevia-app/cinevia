// Dateien, Speicherorte, Technik, Untertitel, Kapitel und Quellen (Tags `dateien` und `quellen`).

/// Eine abspielbare Fassung eines Titels. Bei einem Abbild mit mehreren Titeln (Serien-Disc) ist
/// jede Folge eine eigene Datei mit eigenem `technik.playlist`.
public struct Datei: Codable, Sendable, Equatable {
    public var id: String
    public var titelId: String
    public var art: DateiArt
    public var rolle: DateiRolle
    /// Bei Umwandlungen die Original-Datei.
    public var abgeleitetVon: String?
    /// `umwandler`: vom Umwandler erzeugt; fehlt = `original`.
    public var herkunft: Dateiherkunft?
    public var bezeichnung: String?
    /// Byte.
    public var groesse: Int64?
    public var sha256: String?
    public var speicherorte: [Speicherort]
    public var technik: Technik

    public init(id: String, titelId: String, art: DateiArt, rolle: DateiRolle = .original, abgeleitetVon: String? = nil,
                herkunft: Dateiherkunft? = nil, bezeichnung: String? = nil, groesse: Int64? = nil, sha256: String? = nil,
                speicherorte: [Speicherort], technik: Technik) {
        self.id = id
        self.titelId = titelId
        self.art = art
        self.rolle = rolle
        self.abgeleitetVon = abgeleitetVon
        self.herkunft = herkunft
        self.bezeichnung = bezeichnung
        self.groesse = groesse
        self.sha256 = sha256
        self.speicherorte = speicherorte
        self.technik = technik
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, titelId = "titel_id", art, rolle, abgeleitetVon = "abgeleitet_von", herkunft, bezeichnung, groesse, sha256
        case speicherorte, technik
    }
}

public struct Speicherort: Codable, Sendable, Equatable {
    public var id: String
    public var quelleId: String
    /// Relativ zur Quelle.
    public var pfad: String
    public var groesse: Int64?
    public var sha256: String?
    public var zuletztGesehen: Zeitpunkt?
    public var erreichbar: Bool

    public init(id: String, quelleId: String, pfad: String, groesse: Int64? = nil, sha256: String? = nil,
                zuletztGesehen: Zeitpunkt? = nil, erreichbar: Bool) {
        self.id = id
        self.quelleId = quelleId
        self.pfad = pfad
        self.groesse = groesse
        self.sha256 = sha256
        self.zuletztGesehen = zuletztGesehen
        self.erreichbar = erreichbar
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, quelleId = "quelle_id", pfad, groesse, sha256, zuletztGesehen = "zuletzt_gesehen", erreichbar
    }
}

/// Ergebnis des Scans: nur Container gelesen, nichts dekodiert.
public struct Technik: Codable, Sendable, Equatable {
    /// Hauptplaylist (Blu-ray) bzw. PGC (DVD).
    public struct Playlist: Codable, Sendable, Equatable {
        public var nummer: Int
        /// z. B. `00800.mpls`
        public var name: String
        /// Weitere Playlists ueber 20 Minuten.
        public var weitere: Int?
        /// Zahl der Winkel (Blu-ray: hoechste eines PlayItems, DVD: des Titels); fehlt bei einem.
        /// `?winkel=` an Titelstrom, Kapiteln, Untertiteln und HLS waehlt einen davon.
        public var winkel: Int?

        public init(nummer: Int, name: String, weitere: Int? = nil, winkel: Int? = nil) {
            self.nummer = nummer
            self.name = name
            self.weitere = weitere
            self.winkel = winkel
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case nummer, name, weitere, winkel }
    }

    public struct Video: Codable, Sendable, Equatable {
        public var codec: VideoCodec
        /// z. B. `main10`, `high`
        public var profil: String?
        public var breite: Int
        public var hoehe: Int
        public var bildrate: Double?
        public var zeilensprung: Bool?
        /// Bildrate des Films bei weichem Pulldown (3:2): `bildrate` nennt das Signal (29.97), hier steht
        /// die gespeicherte Rate (23.976). Fehlt ohne Pulldown oder wenn der Strom es nicht sagt.
        public var filmBildrate: Double?
        /// Alle vorhandenen HDR-Formate, z. B. `[hdr10, dv7]`.
        public var hdr: [HDR]
        /// Groesse in quadratischen Pixeln, wie das Bild angezeigt wird (DVD PAL 16:9: 1024x576 bei 720x576
        /// gespeichert). Fehlt, wenn der Container es nicht sagt.
        public var anzeigeBreite: Int?
        public var anzeigeHoehe: Int?
        /// Seitenverhaeltnis der Anzeige, z. B. `16:9`, `4:3` oder `2.39:1`.
        public var seitenverhaeltnis: String?

        public init(codec: VideoCodec, profil: String? = nil, breite: Int, hoehe: Int, bildrate: Double? = nil,
                    zeilensprung: Bool? = nil, filmBildrate: Double? = nil, hdr: [HDR] = [.sdr],
                    anzeigeBreite: Int? = nil, anzeigeHoehe: Int? = nil, seitenverhaeltnis: String? = nil) {
            self.codec = codec
            self.profil = profil
            self.breite = breite
            self.hoehe = hoehe
            self.bildrate = bildrate
            self.zeilensprung = zeilensprung
            self.filmBildrate = filmBildrate
            self.hdr = hdr
            self.anzeigeBreite = anzeigeBreite
            self.anzeigeHoehe = anzeigeHoehe
            self.seitenverhaeltnis = seitenverhaeltnis
        }

        /// Anzeige aus Breite und Hoehe in quadratischen Pixeln; Seitenverhaeltnis als gaengiger Name
        /// (Abweichung unter 1 %) oder `x.xx:1`.
        public mutating func anzeige(breite b: Int, hoehe h: Int) {
            guard b > 0, h > 0 else { return }
            anzeigeBreite = b
            anzeigeHoehe = h
            let r = Double(b) / Double(h)
            let namen: [(String, Double)] = [("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("1.85:1", 1.85), ("2.35:1", 2.35), ("2.39:1", 2.39), ("2.40:1", 2.4), ("1:1", 1)]
            if let n = namen.min(by: { abs($0.1 - r) < abs($1.1 - r) }), abs(n.1 - r) / n.1 < 0.01 { seitenverhaeltnis = n.0 }
            else { seitenverhaeltnis = String(Double(Int((r * 100).rounded())) / 100) + ":1" }
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case codec, profil, breite, hoehe, bildrate, zeilensprung, filmBildrate = "film_bildrate", hdr
            case anzeigeBreite = "anzeige_breite", anzeigeHoehe = "anzeige_hoehe", seitenverhaeltnis
        }
    }

    /// Sekunden.
    public var dauer: Double?
    /// Mittlere Gesamtbitrate in Bit/s.
    public var bitrate: Int?
    public var bitrateSpitze: Int?
    public var container: Container
    public var playlist: Playlist?
    public var video: Video?
    public var audio: [AudioSpur]
    public var untertitel: [UntertitelSpur]
    public var kapitelAnzahl: Int?

    public init(dauer: Double? = nil, bitrate: Int? = nil, bitrateSpitze: Int? = nil, container: Container,
                playlist: Playlist? = nil, video: Video? = nil, audio: [AudioSpur] = [], untertitel: [UntertitelSpur] = [],
                kapitelAnzahl: Int? = nil) {
        self.dauer = dauer
        self.bitrate = bitrate
        self.bitrateSpitze = bitrateSpitze
        self.container = container
        self.playlist = playlist
        self.video = video
        self.audio = audio
        self.untertitel = untertitel
        self.kapitelAnzahl = kapitelAnzahl
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case dauer, bitrate, bitrateSpitze = "bitrate_spitze", container, playlist, video, audio, untertitel
        case kapitelAnzahl = "kapitel_anzahl"
    }
}

public struct AudioSpur: Codable, Sendable, Equatable {
    public var spur: Int
    public var codec: AudioCodec
    /// Enthaltener Kern, z. B. `dts` bei `dtshd`, `ac3` bei `truehd`.
    public var kern: AudioCodec?
    public var kanaele: Int?
    public var atmos: Bool?
    /// ISO 639-2/B (`ger`, `eng`); Eingaben jeder Form normalisiert `Sprachcode.normalisiere`.
    public var sprache: String?
    public var bezeichnung: String?
    public var standard: Bool?
    /// Begleitton (Auftrag Server 70, Erweiterung `begleitton`): die Spur liegt nicht in dieser Datei, sondern in der
    /// Tondatei `datei_id` (Matroska, nur Ton, `rolle: begleitton`), dort als `spur - ersteBegleitSpur + 1`-te Tonspur.
    /// Zeit 0 der Tondatei ist Zeit 0 dieser Fassung (bei Abbildern der Playlist: je PlayItem IN bis OUT hintereinander,
    /// wie `/titelstrom`, `/kapitel` und HLS); die Tondatei hat keine Encoder-Verzoegerung (kein `CodecDelay`), das erste
    /// Sample des ersten Blocks liegt bei 0. Fehlt bei Spuren der Datei selbst.
    public var dateiId: String?
    /// Begleitton: Nummer der Spur dieser Fassung, aus der die Spur gerechnet ist (meist DTS oder DTS-HD derselben Sprache).
    public var abgeleitetVon: Int?

    /// Erste Spurnummer des Begleittons; die k-te Tonspur der Tondatei hat `ersteBegleitSpur + k - 1`, wie `a<spur>` im HLS.
    public static let ersteBegleitSpur = 20001

    public init(spur: Int, codec: AudioCodec, kern: AudioCodec? = nil, kanaele: Int? = nil, atmos: Bool? = nil,
                sprache: String? = nil, bezeichnung: String? = nil, standard: Bool? = nil, dateiId: String? = nil,
                abgeleitetVon: Int? = nil) {
        self.spur = spur
        self.codec = codec
        self.kern = kern
        self.kanaele = kanaele
        self.atmos = atmos
        self.sprache = sprache
        self.bezeichnung = bezeichnung
        self.standard = standard
        self.dateiId = dateiId
        self.abgeleitetVon = abgeleitetVon
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case spur, codec, kern, kanaele, atmos, sprache, bezeichnung, standard, dateiId = "datei_id", abgeleitetVon = "abgeleitet_von"
    }
}

public struct UntertitelSpur: Codable, Sendable, Equatable {
    public var spur: Int
    public var format: UntertitelFormat
    public var sprache: String?
    public var erzwungen: Bool?
    public var standard: Bool?
    /// Formate, die `/untertitel/{spur}` dafuer liefert.
    public var angeboten: [UntertitelAusgabe]?
    /// Fuer Hoergeschaedigte (SDH): beschreibt auch Geraeusche und Musik. Bisher nur bei Untertiteldateien.
    public var sdh: Bool?
    /// Name der Untertiteldatei neben dem Film (`Film (2001).de.srt`); fehlt bei Spuren im Container.
    /// Solche Spuren haben Nummern ab `ersteDateiSpur` (Server-Sitzung 40).
    public var datei: String?
    /// Nur `true` (seit Server-Sitzung 64): die Untertiteldatei hat der Umwandler aus einer Bildspur erkannt
    /// (`untertitel_erkennen`, `Film (2001).de.ocr.vtt`): ein Entwurf mit moeglichen Lesefehlern, im HLS "(erkannt)".
    public var erkannt: Bool?

    /// Erste Spurnummer der Untertiteldateien; die n-te Datei (nach Namen) hat `ersteDateiSpur + n - 1`, wie `s<n>` im HLS.
    public static let ersteDateiSpur = 10001

    public init(spur: Int, format: UntertitelFormat, sprache: String? = nil, erzwungen: Bool? = nil, standard: Bool? = nil,
                angeboten: [UntertitelAusgabe]? = nil, sdh: Bool? = nil, datei: String? = nil, erkannt: Bool? = nil) {
        self.spur = spur
        self.format = format
        self.sprache = sprache
        self.erzwungen = erzwungen
        self.standard = standard
        self.angeboten = angeboten
        self.sdh = sdh
        self.datei = datei
        self.erkannt = erkannt
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case spur, format, sprache, erzwungen, standard, angeboten, sdh, datei, erkannt }
}

/// Bitmap-Untertitel als Zeitplan mit Verweisen auf PNG-Bilder.
public struct UntertitelBilder: Codable, Sendable, Equatable {
    public struct Eintrag: Codable, Sendable, Equatable {
        public var nummer: Int
        public var start: Double
        public var ende: Double
        /// Relativer Pfad zum PNG.
        public var bild: String
        public var x: Int
        public var y: Int
        public var breite: Int
        public var hoehe: Int
        public var erzwungen: Bool?

        public init(nummer: Int, start: Double, ende: Double, bild: String, x: Int, y: Int, breite: Int, hoehe: Int,
                    erzwungen: Bool? = nil) {
            self.nummer = nummer
            self.start = start
            self.ende = ende
            self.bild = bild
            self.x = x
            self.y = y
            self.breite = breite
            self.hoehe = hoehe
            self.erzwungen = erzwungen
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case nummer, start, ende, bild, x, y, breite, hoehe, erzwungen }
    }

    public var spur: Int
    /// Bezugsgroesse der Bilder (Videoflaeche).
    public var aufloesung: Aufloesung
    public var eintraege: [Eintrag]

    public init(spur: Int, aufloesung: Aufloesung, eintraege: [Eintrag]) {
        self.spur = spur
        self.aufloesung = aufloesung
        self.eintraege = eintraege
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case spur, aufloesung, eintraege }
}

public struct Kapitel: Codable, Sendable, Equatable {
    public var nummer: Int
    /// Sekunden.
    public var start: Double
    public var titel: String?
    /// Pfad zu einem Vorschaubild.
    public var vorschau: String?

    public init(nummer: Int, start: Double, titel: String? = nil, vorschau: String? = nil) {
        self.nummer = nummer
        self.start = start
        self.titel = titel
        self.vorschau = vorschau
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case nummer, start, titel, vorschau }
}

/// Ein Speicherort-Stamm: lokal, Mount oder foederierter Server.
public struct Quelle: Codable, Sendable, Equatable {
    /// Gemessene Bandbreite je Client-Standort.
    public struct Bandbreite: Codable, Sendable, Equatable {
        public var standort: String
        public var bitProS: Int
        public var gemessenAm: Zeitpunkt?

        public init(standort: String, bitProS: Int, gemessenAm: Zeitpunkt? = nil) {
            self.standort = standort
            self.bitProS = bitProS
            self.gemessenAm = gemessenAm
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case standort, bitProS = "bit_pro_s", gemessenAm = "gemessen_am" }
    }

    public var id: String
    public var name: String
    public var art: QuellenArt
    /// Pfad oder URL des foederierten Servers.
    public var wurzel: String?
    public var erreichbar: Bool
    public var zuletztGescannt: Zeitpunkt?
    public var dateien: Int?
    public var bandbreite: [Bandbreite]?
    /// Nur bei `GET /quellen/{id}`: Sidecars ohne ihre Datei (verschoben oder geloescht), mit den Titeln
    /// darin (Server-Sitzung 20). Leer, wenn es keine gibt.
    public var verwaisteSidecars: [VerwaisteSidecar]?
    /// Aufgenommen mit `POST /quellen`, also mit `DELETE /quellen/{id}` zu entfernen (Server-Sitzung 31).
    public var entfernbar: Bool?
    /// Symbolische Links in der Quelle beim letzten Einlesen (Server-Sitzung 62): Ordner-Links immer, Datei-Links
    /// nur, wenn sie aus den Quellen herausfuehren oder nicht verfolgt wurden. Fehlt, wenn es keine gibt.
    public var links: [Quellenlink]?
    /// Vorhandene Dateien, die der Server nicht lesen darf (Rechte), beim letzten vollen Einlesen (Server-Sitzung 65).
    /// Fehlt, wenn alle lesbar sind. Stream und HLS dieser Dateien scheitern mit `datei_nicht_lesbar`.
    public var nichtLesbar: Int?
    /// Ordner in der Quelle, die der Server nicht beobachten kann (meist fehlt ihm r oder x), beim letzten Angleichen
    /// (Server-Sitzung 71, additiv). Fehlt, wenn es keine gibt. Dort liest er nur nach Zeitplan; das Log nennt die Pfade.
    public var nichtLesbarOrdner: Int?

    public init(id: String, name: String, art: QuellenArt, wurzel: String? = nil, erreichbar: Bool,
                zuletztGescannt: Zeitpunkt? = nil, dateien: Int? = nil, bandbreite: [Bandbreite]? = nil, entfernbar: Bool? = nil) {
        self.id = id
        self.name = name
        self.art = art
        self.wurzel = wurzel
        self.erreichbar = erreichbar
        self.zuletztGescannt = zuletztGescannt
        self.dateien = dateien
        self.bandbreite = bandbreite
        self.entfernbar = entfernbar
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, art, wurzel, erreichbar, zuletztGescannt = "zuletzt_gescannt", dateien, bandbreite
        case verwaisteSidecars = "verwaiste_sidecars", entfernbar, links, nichtLesbar = "nicht_lesbar", nichtLesbarOrdner = "nicht_lesbar_ordner"
    }
}

/// Ein symbolischer Link in einer Quelle (`Quelle.links`, Server-Sitzung 62). Der Server folgt Links auf Ordner und
/// Dateien, wenn das Ziel in einer Quelle liegt, sonst nur nach seinen Regeln (docs/server.md, "Links in Quellen").
public struct Quellenlink: Codable, Sendable, Equatable {
    /// Pfad des Links relativ zur Quelle.
    public var pfad: String
    /// Wohin er zeigt (ohne Links aufgeloest; bei `ziel_fehlt` der Text des Links). Wie `wurzel` nur mit `pflegen`
    /// oder `verwalten`.
    public var ziel: String?
    public var art: QuellenlinkArt
    /// Der Server liest hinter dem Link ein und liefert von dort aus.
    public var verfolgt: Bool
    /// Warum nicht: `ausserhalb`, `gesperrt`, `fremder_eigentuemer`, `schleife`, `ziel_fehlt` (dann bleiben die
    /// Dateien dahinter im Katalog, bis das Ziel wieder da ist). Fehlt bei `verfolgt`.
    public var grund: QuellenlinkGrund?

    public init(pfad: String, ziel: String? = nil, art: QuellenlinkArt, verfolgt: Bool, grund: QuellenlinkGrund? = nil) {
        self.pfad = pfad
        self.ziel = ziel
        self.art = art
        self.verfolgt = verfolgt
        self.grund = grund
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad, ziel, art, verfolgt, grund }
}

/// Sidecar, deren Datei fehlt (`GET /quellen/{id}`, Server-Sitzung 20).
public struct VerwaisteSidecar: Codable, Sendable, Equatable {
    /// Ein Titel laut Sidecar. Steht er noch im Katalog, ist er dort `verfuegbar: false` mit
    /// `verfuegbar_grund: abbild_fehlt`.
    public struct Eintrag: Codable, Sendable, Equatable {
        /// Kennung im Katalog, sonst die aus der Sidecar.
        public var id: String
        public var titel: String
        public var jahr: Int?
        public var serie: SerienBezug?
        /// Der Titel steht noch im Katalog (die Datei fehlt seit `fehlt_seit`).
        public var imKatalog: Bool
        /// Warum der Titel beim Aufraeumen bleibt: `fortschritt`, `merkliste`.
        public var haengt: [String]?
        /// Werte von `haengt`.
        public static let haengtWerte = ["fortschritt", "merkliste"]

        public init(id: String, titel: String, jahr: Int? = nil, serie: SerienBezug? = nil, imKatalog: Bool, haengt: [String]? = nil) {
            self.id = id
            self.titel = titel
            self.jahr = jahr
            self.serie = serie
            self.imKatalog = imKatalog
            self.haengt = haengt
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case id, titel, jahr, serie, imKatalog = "im_katalog", haengt }
    }

    /// Pfad der fehlenden Datei relativ zur Quelle (die Sidecar liegt daneben mit `.filmhort.json`).
    public var pfad: String
    public var art: DateiArt?
    public var groesse: Int64?
    /// Seit wann der Katalog die Datei vermisst; nil, wenn sie vor Server-Sitzung 20 verschwand
    /// (dann steht keiner ihrer Titel mehr im Katalog).
    public var fehltSeit: Zeitpunkt?
    public var titel: [Eintrag]

    public init(pfad: String, art: DateiArt? = nil, groesse: Int64? = nil, fehltSeit: Zeitpunkt? = nil, titel: [Eintrag]) {
        self.pfad = pfad
        self.art = art
        self.groesse = groesse
        self.fehltSeit = fehltSeit
        self.titel = titel
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad, art, groesse, fehltSeit = "fehlt_seit", titel }
}

/// Ein Befund in `GET /quellen/{id}/befunde` (Server-Sitzung 34): eine verwaiste Sidecar mit ihren Titeln, einem
/// Kandidaten fuer die fehlende Datei und einem Vorschlag. Nur Auskunft; der Server aendert dabei nichts.
public struct Quellenbefund: Codable, Sendable, Equatable {
    /// Eine Datei in einer der Quellen, die die fehlende sein koennte (aus dem Katalog, nicht fehlend).
    public struct Kandidat: Codable, Sendable, Equatable {
        public var quelleId: String
        /// Relativ zur Quelle `quelle_id`.
        public var pfad: String
        public var groesse: Int64
        /// Woran er passt: `name_und_groesse`, `name` (andere Groesse), `groesse` (anderer Name).
        public var passt: String
        /// Fassungen des Kandidaten im Katalog.
        public var dateiIds: [String]?

        /// Werte von `passt`.
        public static let passtWerte = ["name_und_groesse", "name", "groesse"]

        public init(quelleId: String, pfad: String, groesse: Int64, passt: String, dateiIds: [String]? = nil) {
            self.quelleId = quelleId
            self.pfad = pfad
            self.groesse = groesse
            self.passt = passt
            self.dateiIds = dateiIds
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case quelleId = "quelle_id", pfad, groesse, passt, dateiIds = "datei_ids"
        }
    }

    /// Erwarteter Pfad der fehlenden Datei, relativ zur Quelle (die Sidecar liegt daneben).
    public var pfad: String
    /// `abbild_fehlt`: der Katalog haelt Titel der Datei fest (`verfuegbar_grund: abbild_fehlt`);
    /// `sidecar_verwaist`: nur die Sidecar ist da, keiner ihrer Titel steht im Katalog;
    /// `begleitton_verwaist` (Auftrag Server 70): eine Tondatei, die nicht mehr zu ihrem Original passt (`pfad` ist die
    /// Tondatei selbst, sie liegt noch da; der Server loescht sie nie, Vorschlag `behalten`).
    public var grund: String
    public var art: DateiArt?
    /// Groesse laut Sidecar.
    public var groesse: Int64?
    public var fehltSeit: Zeitpunkt?
    public var titel: [VerwaisteSidecar.Eintrag]
    /// Bester Kandidat (gleicher Name und gleiche Groesse vor gleichem Namen vor gleicher Groesse); fehlt ohne.
    public var kandidat: Kandidat?
    /// Wie viele Dateien passen (0 ohne Kandidat).
    public var kandidaten: Int
    /// `verschieben` (Datei gleichen Namens und gleicher Groesse liegt anderswo: an den erwarteten Pfad
    /// zurueck), `neu_rechnen` (nur Name oder nur Groesse passt: Kandidat mit Pruefsumme vergleichen, dann
    /// entscheiden), `behalten` (kein Kandidat, an einem Titel haengt Fortschritt oder Merkliste),
    /// `sidecar_verwaisen` (kein Kandidat: Sidecar nach `.verwaist/`, `POST /quellen/{id}/aufraeumen`).
    public var vorschlag: String
    public var vorschlagText: String
    public var vorschlagCode: String?
    public var vorschlagWerte: [String: JSONWert]?

    /// Werte von `grund` und `vorschlag`.
    public static let grundWerte = ["abbild_fehlt", "sidecar_verwaist", "begleitton_verwaist"]
    public static let vorschlagWerte = ["verschieben", "neu_rechnen", "behalten", "sidecar_verwaisen"]

    public init(pfad: String, grund: String, art: DateiArt? = nil, groesse: Int64? = nil, fehltSeit: Zeitpunkt? = nil,
                titel: [VerwaisteSidecar.Eintrag], kandidat: Kandidat? = nil, kandidaten: Int = 0, vorschlag: String, meldung: Meldung) {
        self.pfad = pfad
        self.grund = grund
        self.art = art
        self.groesse = groesse
        self.fehltSeit = fehltSeit
        self.titel = titel
        self.kandidat = kandidat
        self.kandidaten = kandidaten
        self.vorschlag = vorschlag
        self.vorschlagText = meldung.text
        self.vorschlagCode = meldung.code
        self.vorschlagWerte = meldung.werteOderNil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pfad, grund, art, groesse, fehltSeit = "fehlt_seit", titel, kandidat, kandidaten, vorschlag
        case vorschlagText = "vorschlag_text", vorschlagCode = "vorschlag_code", vorschlagWerte = "vorschlag_werte"
    }
}

/// `GET /quellen/{id}/befunde` (Server-Sitzung 34): alle verwaisten Sidecars einer Quelle als Befunde.
public struct Quellenbefunde: Codable, Sendable, Equatable {
    public var quelleId: String
    public var gelesenAm: Zeitpunkt
    /// Befunde mit `grund: abbild_fehlt` und `sidecar_verwaist`.
    public var abbildFehlt: Int
    public var sidecarVerwaist: Int
    /// Befunde mit `grund: begleitton_verwaist` (Auftrag Server 70); fehlt ohne.
    public var begleittonVerwaist: Int?
    /// Titel im Katalog, die an diesen Sidecars haengen (`verfuegbar_grund: abbild_fehlt`).
    public var titelImKatalog: Int
    public var mitKandidat: Int
    /// Anzahl je Vorschlag (nur Vorschlaege, die vorkommen).
    public var vorschlaege: [String: Int]
    /// Nach `pfad` sortiert.
    public var befunde: [Quellenbefund]

    public init(quelleId: String, gelesenAm: Zeitpunkt, befunde: [Quellenbefund]) {
        self.quelleId = quelleId
        self.gelesenAm = gelesenAm
        self.befunde = befunde
        abbildFehlt = befunde.filter { $0.grund == "abbild_fehlt" }.count
        sidecarVerwaist = befunde.filter { $0.grund == "sidecar_verwaist" }.count
        let tondateien = befunde.filter { $0.grund == "begleitton_verwaist" }.count
        begleittonVerwaist = tondateien == 0 ? nil : tondateien
        titelImKatalog = Set(befunde.flatMap { $0.titel.filter(\.imKatalog).map(\.id) }).count
        mitKandidat = befunde.filter { $0.kandidat != nil }.count
        vorschlaege = Dictionary(befunde.map { ($0.vorschlag, 1) }, uniquingKeysWith: +)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case quelleId = "quelle_id", gelesenAm = "gelesen_am", abbildFehlt = "abbild_fehlt", sidecarVerwaist = "sidecar_verwaist"
        case begleittonVerwaist = "begleitton_verwaist"
        case titelImKatalog = "titel_im_katalog", mitKandidat = "mit_kandidat", vorschlaege, befunde
    }
}

/// Eingabe von MCP `quelle_befunde`.
public struct QuelleBefundeEingabe: Codable, Sendable, Equatable {
    public var quelleId: String
    public init(quelleId: String) { self.quelleId = quelleId }
    enum CodingKeys: String, CodingKey, CaseIterable { case quelleId = "quelle_id" }
}

/// Eingabe von MCP `quelle_aufraeumen`.
public struct QuelleAufraeumenEingabe: Codable, Sendable, Equatable {
    public var quelleId: String
    public var probe: Bool?
    public init(quelleId: String, probe: Bool? = nil) { self.quelleId = quelleId; self.probe = probe }
    enum CodingKeys: String, CodingKey, CaseIterable { case quelleId = "quelle_id", probe }
}

/// `POST /quellen/{id}/aufraeumen` (Server-Sitzung 20): verwaiste Sidecars nach `.verwaist/` der Quelle.
public struct Aufraeumen: Codable, Sendable, Equatable {
    /// Eine Sidecar, die bleibt, weil an einem ihrer Titel Fortschritt oder ein Merklisteneintrag haengt.
    public struct Bleibt: Codable, Sendable, Equatable {
        public var pfad: String
        public var titelIds: [String]
        public var grund: String
        public var grundCode: String?
        public var grundWerte: [String: JSONWert]?

        public init(pfad: String, titelIds: [String], grund: Meldung) {
            self.pfad = pfad
            self.titelIds = titelIds
            self.grund = grund.text
            self.grundCode = grund.code
            self.grundWerte = grund.werteOderNil
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case pfad, titelIds = "titel_ids", grund, grundCode = "grund_code", grundWerte = "grund_werte"
        }
    }

    public var probe: Bool
    public var quelleId: String
    /// Ordner der verschobenen Sidecars, relativ zur Quelle.
    public var ziel: String
    /// Verschobene (bei `probe`: zu verschiebende) Sidecars, Pfade der fehlenden Dateien.
    public var verschoben: [String]
    /// Aus dem Katalog entfernte (bei `probe`: zu entfernende) Titel.
    public var titelEntfernt: [String]
    public var bleibt: [Bleibt]
    /// Sidecars, die sich nicht verschieben liessen (Rechte, Ziel belegt), mit Grund im Log.
    public var fehler: [String]?
    public var meldung: String
    public var meldungCode: String?
    public var meldungWerte: [String: JSONWert]?

    public init(probe: Bool, quelleId: String, ziel: String, verschoben: [String], titelEntfernt: [String], bleibt: [Bleibt],
                fehler: [String]? = nil, meldung: Meldung) {
        self.probe = probe
        self.quelleId = quelleId
        self.ziel = ziel
        self.verschoben = verschoben
        self.titelEntfernt = titelEntfernt
        self.bleibt = bleibt
        self.fehler = fehler
        self.meldung = meldung.text
        self.meldungCode = meldung.code
        self.meldungWerte = meldung.werteOderNil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case probe, quelleId = "quelle_id", ziel, verschoben, titelEntfernt = "titel_entfernt", bleibt, fehler
        case meldung, meldungCode = "meldung_code", meldungWerte = "meldung_werte"
    }
}

/// `POST /quellen/{id}/scannen`.
public struct ScanAnfrage: Codable, Sendable, Equatable {
    /// Nur diesen Unterordner (relativ zur Quelle).
    public var pfad: String?
    /// SHA-256 neu berechnen.
    public var pruefsummen: Bool?

    public init(pfad: String? = nil, pruefsummen: Bool? = nil) {
        self.pfad = pfad
        self.pruefsummen = pruefsummen
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad, pruefsummen }
}

/// Eine Datei in `GET /quellen/{id}/inhalt`, wie sie auf dem Datentraeger liegt.
public struct Quelleneintrag: Codable, Sendable, Equatable {
    /// Relativ zur Wurzel der Quelle.
    public var pfad: String
    public var groesse: Int64
    public var geaendertAm: Zeitpunkt
    public var medienart: Medienart
    /// Fassungen in dieser Datei (bei Abbildern mit mehreren Folgen mehrere); fehlt ohne Zuordnung.
    /// Bei einer verwaisten Sidecar die Fassungen der fehlenden Datei, solange sie im Katalog stehen.
    public var dateiIds: [String]?
    /// Sidecar-Zustand (Server-Sitzung 26): bei Video und Abbild `vorhanden` oder `fehlt` (liegt
    /// `<datei>.mediathek.json` daneben), bei einer Sidecar selbst `verwaist`, wenn ihre Datei fehlt.
    public var sidecar: String?
    /// Warum die Titel dieser Datei nicht abspielbar sind (`wird_kopiert`; bei einer verwaisten Sidecar
    /// `abbild_fehlt`), Werte wie `Titel.verfuegbar_grund`; fehlt, wenn nichts dagegen spricht.
    public var verfuegbarGrund: String?
    /// SHA-256 der ganzen Datei (klein, hex), sobald ein Scan mit `pruefsummen` sie gerechnet hat und die
    /// Datei seitdem gleich geblieben ist (Groesse, Aenderungszeit); sonst fehlt das Feld.
    public var sha256: String?

    /// Werte von `sidecar`.
    public static let sidecarWerte = ["vorhanden", "fehlt", "verwaist"]

    public init(pfad: String, groesse: Int64, geaendertAm: Zeitpunkt, medienart: Medienart, dateiIds: [String]? = nil,
                sidecar: String? = nil, verfuegbarGrund: String? = nil, sha256: String? = nil) {
        self.sha256 = sha256
        self.pfad = pfad
        self.groesse = groesse
        self.geaendertAm = geaendertAm
        self.medienart = medienart
        self.dateiIds = dateiIds
        self.sidecar = sidecar
        self.verfuegbarGrund = verfuegbarGrund
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pfad, groesse, geaendertAm = "geaendert_am", medienart, dateiIds = "datei_ids", sidecar, verfuegbarGrund = "verfuegbar_grund", sha256
    }
}

/// `GET /quellen/{id}/inhalt`.
public typealias Quelleninhalt = Liste<Quelleneintrag>

/// Ein Ordner im Abbild (`GET /dateien/{id}/inhalt/{ordner}/`).
public struct AbbildOrdner: Codable, Sendable, Equatable {
    public struct Eintrag: Codable, Sendable, Equatable {
        public var name: String
        public var verzeichnis: Bool
        /// Bytes, nur bei Dateien.
        public var groesse: UInt64?

        public init(name: String, verzeichnis: Bool, groesse: UInt64? = nil) {
            self.name = name
            self.verzeichnis = verzeichnis
            self.groesse = groesse
        }

        enum CodingKeys: String, CodingKey, CaseIterable { case name, verzeichnis, groesse }
    }

    /// Innerer Pfad mit `/` am Ende, leer fuer die Wurzel.
    public var pfad: String
    public var eintraege: [Eintrag]

    public init(pfad: String, eintraege: [Eintrag]) {
        self.pfad = pfad
        self.eintraege = eintraege
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case pfad, eintraege }
}

/// `GET /ich`: das Token der Anfrage, ohne Geheimnis.
public struct Ich: Codable, Sendable, Equatable {
    public var tokenId: String
    public var name: String
    public var rechte: [Recht]
    public var geraetId: String?
    public var gueltigBis: Zeitpunkt?
    /// Aktives Profil (beim Geraete-Token das des Geraets), ohne Wahl das Standardprofil.
    public var profilId: String?

    public init(tokenId: String, name: String, rechte: [Recht], geraetId: String? = nil, gueltigBis: Zeitpunkt? = nil, profilId: String? = nil) {
        self.tokenId = tokenId
        self.name = name
        self.rechte = rechte
        self.geraetId = geraetId
        self.gueltigBis = gueltigBis
        self.profilId = profilId
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case tokenId = "token_id", name, rechte, geraetId = "geraet_id", gueltigBis = "gueltig_bis", profilId = "profil_id"
    }
}
