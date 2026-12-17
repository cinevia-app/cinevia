#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll
import Logging
import NIOConcurrencyHelpers

/// Katalog in SQLite (docs/analyse.md 4.1, docs/server.md "Katalog"):
///
/// - `datei`: jede Datei der Quellen, eine Zeile je Pfad (im Protokoll ein `Speicherort`, `ort-<n>`).
/// - `titel`: Film oder Folge mit `Identitaet` (JSON), `tit-<n>`.
/// - `fassung`: abspielbare Fassung eines Titels an einem Ort, bei Abbildern mit Playlist
///   (im Protokoll eine `Datei`, `dat-<n>`), mit `Technik` (JSON) aus dem Kopf der Datei.
/// - `auftrag`: Umwandlungen (Katalog+Auftraege.swift).
final class Katalog: @unchecked Sendable {
    struct Quelle: Sendable, Equatable {
        /// Kurzname fuer die API (letzter Pfadteil, bei Gleichstand mit Nummer).
        var name: String
        var pfad: String
        var id: String { "qu-" + name }
    }

    /// Eine Datei auf der Platte.
    struct Ort: Sendable, Equatable {
        var id: Int64
        var quelle: String
        var pfad: String
        var groesse: UInt64
        var geaendert: Int64
        var vollerPfad: String
        /// Ordner der Quelle; fehlt er, ist die Quelle nicht erreichbar (Mount weg), nicht die Datei.
        var quellpfad: String
        var name: String { pfad.split(separator: "/").last.map(String.init) ?? pfad }
    }

    struct Einlesen: Sendable, Equatable {
        var neu = 0, geaendert = 0, entfernt = 0, gesamt = 0
        var titelNeu = 0, titelEntfernt = 0
        /// Dateien, deren Technik dieser Lauf gelesen hat (neu, geaendert oder einmalig neu zu lesen)
        var technikGelesen = 0
        /// Dateien, die in diesem Lauf zum Doppel einer anderen wurden (Hardlink, Symlink).
        var doppel = 0
        /// Titel, die in einem anderen aufgingen (gleicher Film, Katalog+Zusammenfuehren).
        var zusammengefuehrt = 0
        /// Dateien, die beim Einlesen noch wuchsen (Kopie laeuft); ihre Technik kommt beim naechsten Lauf.
        var nochGeschrieben = 0
        /// Dateien, die dieser Lauf neu vermisst, deren Sidecar aber noch daliegt (bleiben mit `fehlt`),
        /// und vermisste, die wieder da sind (Server-Sitzung 20).
        var fehlt = 0, wiederDa = 0
        /// Dateien, die an einen anderen Pfad oder in eine andere Quelle umgezogen sind (Server-Sitzung 21)
        var umgezogen = 0
        /// Dateien, von denen fremde Fassungen zurueck an ihre fehlende Datei gingen (Katalog+Doppel, Reparatur)
        var doppelRepariert = 0
        /// Dateien, bei deren Technik die Lesebremse warten liess (Stream lief).
        var gebremst = 0

        /// Laeufe ueber mehrere Quellen zusammenzaehlen (`gesamt` dann: Dateien dieser Quellen). Vorher
        /// meldete das Log nach "Aenderung in mediathek, archiv" nur die Zahlen der letzten Quelle
        /// (neunzehnter Lauf am Pi).
        static func + (a: Einlesen, b: Einlesen) -> Einlesen {
            var r = a
            r.neu += b.neu; r.geaendert += b.geaendert; r.entfernt += b.entfernt; r.gesamt += b.gesamt
            r.titelNeu += b.titelNeu; r.titelEntfernt += b.titelEntfernt; r.technikGelesen += b.technikGelesen
            r.doppel += b.doppel; r.zusammengefuehrt += b.zusammengefuehrt; r.nochGeschrieben += b.nochGeschrieben
            r.fehlt += b.fehlt; r.wiederDa += b.wiederDa; r.umgezogen += b.umgezogen; r.gebremst += b.gebremst
            r.doppelRepariert += b.doppelRepariert
            return r
        }
    }

    static let schemaVersion = 4
    let db: Datenbank
    private(set) var quellen: [Quelle] = []
    var letzterLauf: Int64 = 0
    var logger = Logger(label: "katalog")
    /// Fuer SSE; ohne laeuft der Katalog genauso (Befehle, Tests).
    var ereignisse: Ereignisse?
    /// Audit fuer Aenderungen ohne Aufrufer (Umzug beim Einlesen); ohne laeuft der Katalog genauso.
    var audit: Audit?
    /// Letzte Abholung je Umwandler-Token, nur im Speicher (`Auftragsuebersicht.umwandler`, `/gesundheit`).
    let umwandlermeldungen = Umwandlermeldungen()
    /// Empfangsbestaetigung vergebener Auftraege (Server-Sitzung 52).
    let empfang = Empfangsbestaetigung()
    /// Kurzformen aller Titel fuer Liste und Suche; nil nach jeder Aenderung.
    var titelSpeicher: [TitelZeile]? { didSet { fskSpeicher = nil } }
    /// FSK je Titel aus `titelSpeicher` fuer die Mediensperre (je Anfrage, bei HLS je Segment); faellt mit
    /// jeder Aenderung des Speichers (Liste 15 Punkt 3). Wert `nil`: Titel ohne FSK-Angabe.
    var fskSpeicher: [Int64: Int?]?
    /// Profile (wenige), nil nach jeder Aenderung (Katalog+Profile.swift).
    var profilSpeicher: [ProfilZeile]?
    /// Konfiguration `umwandlungNachtfenster` und `umwandlungReihenfolge` (Katalog+Videoauftrag.swift).
    var umwandlungNachtfenster: Nachtfenster?
    var umwandlungReihenfolge = "weiterschauen"
    /// Hoechstens so viele `video_umwandeln` laufen gleichzeitig bzw. beginnen je Tag (Server-Sitzung 19,
    /// `GET/PATCH /einstellungen`); nil = ohne Grenze.
    var umwandlungGleichzeitig: Int?
    var umwandlungenJeTag: Int?
    /// Untertitel nachts von selbst erkennen (Server-Sitzung 59, Katalog+Untertitelplan.swift): an/aus, Auftraege je Nacht
    /// (nil = ohne Grenze) und die Sprachen (ISO 639-2/B) der Spuren, die in Frage kommen.
    var untertitelAutomatisch = true
    var untertitelJeTag: Int? = Katalog.untertitelJeTagStandard
    var untertitelSprachen = Katalog.untertitelSprachenStandard
    /// Standbilder erst nach Freigabe zeigen (Einstellung `standbild_freigabe`, Server-Sitzung 73, Auftrag 68).
    var standbildFreigabe = true
    /// Begleitton (Auftrag Server 70, Katalog+Begleittonplan.swift): automatische Schlange an/aus (Vorgabe aus), warum
    /// sie steht, Fassungen, deren Vorbereitung scheiterte (seit dem Start), und ob gerade ein Stream laeuft (selbst
    /// angelegte Auftraege beginnen dann nicht).
    var begleittonAutomatisch = false
    var begleittonAngehalten: String?
    var begleittonUnmoeglich = Set<Int64>()
    var wiedergabeLaeuft: (@Sendable () -> Bool)?
    /// Je Quellpfad: Dateien (relativ), von denen nur die Sidecar da ist (letztes Einlesen). Fuer
    /// `uebersprungen` beim Einreihen: DVD-Abbilder, die verschoben oder geloescht wurden.
    var verwaisteSidecars: [String: [String]] = [:]
    /// Import auf einen zweiten Server: Fassungen aus dem Export je voller Pfad und die schon angelegten
    /// Titel je Titelnummer des Exports (Katalog+Export.swift, `vorgabenSetzen`).
    var vorgaben: [String: [Vorgabe]] = [:]
    /// Dateien (`datei.id`), die beim letzten Einlesen noch wuchsen: ihre Titel sind `wird_kopiert`.
    var wirdKopiert = Set<Int64>()
    /// Dateien, deren Kopf beim letzten Versuch nicht lesbar war, mit dem Stand (`groesse-geaendert`) dieses
    /// Versuchs. Gleicher Stand: kein neuer Versuch bis zum naechsten Start (Soak Server-Sitzung 37: sonst las
    /// jedes Einlesen, auch das des Beobachters fuer eine einzige neue Datei, alle defekten Dateien aller Quellen
    /// erneut, waehrend eines Streams je Datei mit Sprungkosten der Lesebremse).
    var technikFehlversuch: [Int64: String] = [:]
    var vorgabeTitel: [Int64: Int64] = [:]
    /// `bestand.csv` fuer Vorschlaege (Konfiguration `bestandsliste`), sonst nil.
    var bestand: Zuordnung.Bestand?
    /// Sidecars neben die Dateien schreiben (Konfiguration `sidecars`); aus bei nur lesbaren Quellen
    /// oder einer zweiten Instanz auf denselben Quellen.
    var sidecarsAn = true
    /// Einmalige Reparatur falscher Doppel beim Einlesen (Konfiguration `doppelReparatur`, Katalog+Doppel); Standard aus
    var doppelReparaturAn = false
    /// Trockenlauf der Reparatur: einmal je Start nur ins Log (Konfiguration `doppelReparaturProbe`)
    var doppelReparaturProbe = false
    /// Links aus den Quellen heraus verfolgen (Konfiguration `linksNachAussen`, Linkregel.swift); Standard an
    var linksNachAussen = true
    /// Ordner ohne Links, in die nie ein Link fuehren darf: das Datenverzeichnis (setzt der Start)
    var linkGesperrt: [String] = []
    /// Je Quellpfad die Links des letzten Einlesens (Katalog+Links.swift); auch in `meta` (`verlinkt`), damit die Ziele
    /// nach einem Neustart schon vor dem ersten Einlesen ausgeliefert werden.
    var verlinkt: [String: [Verlinkt]] = [:]
    /// Titel, deren Sidecar zuletzt nicht geschrieben werden konnte (Katalog+Nachholen.swift); auch in `meta`
    /// (`sidecar_offen`), damit ein Neustart sie nicht vergisst. nil = noch nicht aus `meta` gelesen.
    var sidecarOffen: Set<Int64>?
    /// Je Quellpfad die vorhandenen Dateien, die der Server nicht lesen darf (Rechte), vom letzten vollen Einlesen.
    var nichtLesbar: [String: [String]] = [:]
    /// Ordner je Quelle, die der Beobachter nicht beobachten kann (meist Rechte), vom letzten Angleichen
    /// (Server-Sitzung 71); `nicht_lesbar_ordner` in `GET /quellen`.
    var nichtBeobachtbar: [String: [String]] = [:]
    /// Zweiter Blick vor dem Lesen des Kopfs: Datei, die vor weniger als 60 s geaendert wurde, nach so
    /// vielen Sekunden noch einmal ansehen; hat sich Groesse oder Zeit geaendert, wird sie noch
    /// geschrieben und bleibt bis zum naechsten Lauf ohne Technik. 0 = sofort (Tests); der Server: 2.
    var zweiterBlickSekunden: Double = 0
    /// Bremst Technik, Kopfsummen und Pruefsummen, solange ein Stream laeuft (Lesebremse.swift). nil = nie.
    var lesebremse: Lesebremse?
    /// Beobachter: steht fuer Quelle (Pfad) nach einer Aenderung bei Datei (voller Pfad) ein Einlesen aus, in
    /// wie vielen Sekunden (Katalog+Bewegung.swift). nil = kein Beobachter.
    var ausstehend: (@Sendable (_ quelle: String, _ datei: String) -> Int64?)?
    /// Quellen (Pfade), deren Einlesen der Beobachter angestossen hat, mit Zeitpunkt (monotone Uhr).
    let angestossenStand = NIOLockedValueBox<[String: Double]>([:])
    /// Laeufe von `einlesen` seit dem Start, fuer `GET /metrics` (Server-Sitzung 36).
    struct Einlesestand: Sendable, Equatable {
        var laeufe: UInt64 = 0
        var sekundenGesamt: Double = 0
        var technikGesamt: UInt64 = 0
        /// Letzter fertiger Lauf: Dauer, Dateien mit gelesener Technik, davon gebremst.
        var letzteSekunden: Double?
        var letzteTechnik = 0
        var letzteGebremst = 0
        /// Laeuft gerade ein Lauf, seit wann (monotone Uhr).
        var laeuftSeit: Double?
        /// Dasselbe als Wanduhr (Sekunden seit 1970) fuer `einlesen` in `GET /einstellungen` (Server-Sitzung 45).
        var laeuftSeitWand: Int64?
        /// Schritt des laufenden Laufs: `dateien`, `technik`, `abschluss`.
        var schritt: String?
        /// Schritt `technik`: gelesen und offen in diesem Lauf.
        var laufTechnikFertig = 0
        var laufTechnikOffen = 0
        /// Ende des letzten fertigen Laufs (Wanduhr).
        var zuletztEnde: Int64?
    }
    let einlesestand = NIOLockedValueBox(Einlesestand())

    /// `einlesen` in `GET /einstellungen` (Server-Sitzung 45): laufender Lauf mit Schritt, Technik und Bremse, sonst der letzte.
    func einlesenStand() -> EinlesenStand {
        let s = einlesestand.withLockedValue { $0 }
        var e = EinlesenStand(zuletzt: s.zuletztEnde.map(Zeitformat.iso), zuletztSekunden: s.letzteSekunden.map { ($0 * 10).rounded() / 10 },
                              zuletztTechnik: s.zuletztEnde == nil ? nil : s.letzteTechnik)
        guard let seit = s.laeuftSeitWand else { return e }
        e.laeuftSeit = Zeitformat.iso(seit)
        e.schritt = s.schritt
        if s.schritt == "technik" { e.technikFertig = s.laufTechnikFertig; e.technikGesamt = s.laufTechnikOffen }
        if let l = lesebremse?.lage() {
            e.bremse = l.stream ? (l.last ? "stream_und_last" : "stream") : (l.last ? "last" : nil)
        }
        return e
    }
    /// Wiedergabestaende, die noch nicht in der Datenbank stehen (Katalog+Fortschritt.swift); nur unter `db.mitSperre`.
    var fortschrittOffen = FortschrittOffen()
    /// So viele Sekunden sammelt der Katalog Wiedergabestaende, bevor er sie schreibt; 0 = jeden sofort
    /// (Konfiguration `fortschrittSichernSekunden`; Tests und Befehle ohne Server: sofort).
    var fortschrittSichernSekunden: Double = 0
    /// Je Quelle (Pfad) die Zeit des letzten vollen Einlesens, das nichts zu aendern fand und darum nichts schrieb
    /// (`einlesenUnveraendert`); `zuletzt_gesehen` nennt dann diese Zeit. Nur unter `db.mitSperre`, nur im Speicher.
    var letzterBlick: [String: Int64] = [:]
    /// Laeufe des Einlesens, die nichts schrieben, seit dem Start.
    var einlesenOhneSchreiben = 0
    /// Pruefsummen ausserhalb des Nachtfensters: so oft (Sekunden) schaut der Scan nach (Tests kuerzer).
    var pruefWarteTakt: Double = 5
    /// Laeufe von `einlesen` nacheinander (Zeitplan, MCP `quelle_scannen`).
    private let reihe = Reihe()

    init(pfad: String) throws {
        db = try Datenbank(pfad: pfad)
        // Wer die Tabelle der Wiedergabestaende liest oder aendert, sieht vorher die ausstehenden darin
        db.vorarbeit = .init(muster: ["FROM fortschritt", "INTO fortschritt", "JOIN fortschritt", "UPDATE fortschritt"]) { [unowned self] in
            try self.fortschrittSichernInSperre()
        }
        try db.mitSperre {
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS datei (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    quelle TEXT NOT NULL,
                    pfad TEXT NOT NULL,
                    groesse INTEGER NOT NULL,
                    geaendert INTEGER NOT NULL,
                    gesehen INTEGER NOT NULL,
                    UNIQUE (quelle, pfad)
                );
                CREATE TABLE IF NOT EXISTS titel (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    art TEXT NOT NULL,
                    identitaet TEXT NOT NULL,
                    version INTEGER NOT NULL DEFAULT 1,
                    angelegt INTEGER NOT NULL,
                    geaendert INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS fassung (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    titel INTEGER NOT NULL,
                    ort INTEGER NOT NULL,
                    playlist TEXT NOT NULL DEFAULT '',
                    rolle TEXT NOT NULL,
                    abgeleitet_von INTEGER,
                    bezeichnung TEXT,
                    art TEXT NOT NULL,
                    technik TEXT NOT NULL,
                    UNIQUE (ort, playlist)
                );
                CREATE INDEX IF NOT EXISTS fassung_titel ON fassung (titel);
                CREATE TABLE IF NOT EXISTS auftrag (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    art TEXT NOT NULL,
                    status TEXT NOT NULL,
                    titel INTEGER,
                    fassung INTEGER,
                    anlage TEXT NOT NULL,
                    fortschritt REAL,
                    meldung TEXT,
                    angelegt INTEGER NOT NULL,
                    begonnen INTEGER,
                    beendet INTEGER,
                    bearbeiter TEXT,
                    bearbeiter_token INTEGER,
                    frist INTEGER,
                    frist_bis INTEGER,
                    ergebnis INTEGER
                );
                CREATE TABLE IF NOT EXISTS fortschritt (
                    titel INTEGER PRIMARY KEY,
                    fassung INTEGER,
                    position REAL NOT NULL,
                    dauer REAL,
                    gesehen INTEGER NOT NULL,
                    geaendert INTEGER NOT NULL,
                    geraet INTEGER
                );
                CREATE TABLE IF NOT EXISTS liste_eintrag (
                    liste TEXT NOT NULL,
                    konto TEXT NOT NULL,
                    titel INTEGER NOT NULL,
                    hinzugefuegt INTEGER NOT NULL,
                    PRIMARY KEY (liste, konto, titel)
                );
                CREATE INDEX IF NOT EXISTS liste_eintrag_titel ON liste_eintrag (titel);
                CREATE INDEX IF NOT EXISTS liste_eintrag_konto ON liste_eintrag (konto);
                CREATE TABLE IF NOT EXISTS versatz (
                    fassung INTEGER PRIMARY KEY,
                    ton_ms INTEGER NOT NULL,
                    untertitel_ms INTEGER NOT NULL,
                    geaendert INTEGER NOT NULL,
                    geraet INTEGER
                );
                CREATE TABLE IF NOT EXISTS abgleich (
                    titel INTEGER PRIMARY KEY,
                    stand TEXT NOT NULL,
                    kandidaten TEXT NOT NULL,
                    poster TEXT,
                    geprueft INTEGER NOT NULL,
                    hintergrund TEXT
                );
                CREATE TABLE IF NOT EXISTS serienabgleich (
                    serie TEXT PRIMARY KEY,
                    stand TEXT NOT NULL,
                    kandidat TEXT,
                    poster TEXT,
                    geprueft INTEGER NOT NULL,
                    hintergrund TEXT
                );
                CREATE TABLE IF NOT EXISTS getrennt (
                    a INTEGER NOT NULL,
                    b INTEGER NOT NULL,
                    PRIMARY KEY (a, b)
                );
                INSERT OR IGNORE INTO meta VALUES ('schema', '\(Self.schemaVersion)');
                """)
            try pruefberichtTabelle()
            try metadatenTabelle()
            try profileTabelle()
            try ablageTabellen()
            try sprachcodesUmschreiben()
            // Schema 1 -> 2: Stand der Technik je Datei
            if try !spalteDa("datei", "technik_stand") {
                try db.ausfuehren("ALTER TABLE datei ADD COLUMN technik_stand TEXT")
            }
            // Hardlinks und Symlinks auf dieselbe Datei: eine Datei mit mehreren Speicherorten (Nachtrag e)
            if try !spalteDa("datei", "knoten") {
                try db.ausfuehren("ALTER TABLE datei ADD COLUMN knoten TEXT; ALTER TABLE datei ADD COLUMN doppel_von INTEGER")
            }
            // Datei fehlt, ihre Sidecar liegt noch da (Server-Sitzung 20): seit wann, sonst NULL
            if try !spalteDa("datei", "fehlt") { try db.ausfuehren("ALTER TABLE datei ADD COLUMN fehlt INTEGER") }
            // Kopfsumme fuer den Umzug (Server-Sitzung 21): SHA-256 ueber Groesse, erstes und letztes MiB
            if try !spalteDa("datei", "kopf") { try db.ausfuehren("ALTER TABLE datei ADD COLUMN kopf TEXT") }
            // SHA-256 der ganzen Datei (Server-Sitzung 27): nur aus einem Scan mit `pruefsummen`
            if try !spalteDa("datei", "sha256") { try db.ausfuehren("ALTER TABLE datei ADD COLUMN sha256 TEXT") }
            // Lauf, in dem die Datei zuerst gesehen wurde (Server-Sitzung 80): ein Doppel muss schon da gewesen sein, als die
            // weggefallene Datei zuletzt gesehen wurde. NULL bei Zeilen von vorher.
            if try !spalteDa("datei", "erstmals") { try db.ausfuehren("ALTER TABLE datei ADD COLUMN erstmals INTEGER") }
            try db.ausfuehren("CREATE INDEX IF NOT EXISTS datei_groesse ON datei (groesse)")
            // Vorschaubild je Titel (Server-Sitzung 22, Auftrag `vorschaubild`): Poster-Rueckfall fuer DVD-Titel
            // ohne Bild aus Wikidata/TMDB. Im Katalog, damit Sicherung und Wiederherstellen es mitnehmen.
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS vorschaubild (
                    titel INTEGER PRIMARY KEY,
                    bild BLOB NOT NULL,
                    breite INTEGER,
                    hoehe INTEGER,
                    sekunde REAL,
                    auftrag INTEGER,
                    angelegt INTEGER NOT NULL
                )
                """)
            // Standbild aus der eigenen Fassung je Titel (Server-Sitzung 73, Auftrag `hintergrundbild`): Hintergrund-Rueckfall
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS hintergrundbild (
                    titel INTEGER PRIMARY KEY,
                    bild BLOB NOT NULL,
                    breite INTEGER,
                    hoehe INTEGER,
                    sekunde REAL,
                    auftrag INTEGER,
                    fassung INTEGER,
                    angelegt INTEGER NOT NULL
                )
                """)
            // Freigabe der Standbilder (Server-Sitzung 73, Auftrag 68): `ungeprueft` bis jemand mit `verwalten` freigibt;
            // verworfene Stellen je Titel, damit der naechste Auftrag sie meidet
            if try !spalteDa("hintergrundbild", "freigabe") {
                try db.ausfuehren("ALTER TABLE hintergrundbild ADD COLUMN freigabe TEXT NOT NULL DEFAULT 'ungeprueft'; ALTER TABLE hintergrundbild ADD COLUMN geprueft INTEGER")
            }
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS hintergrund_verworfen (
                    titel INTEGER NOT NULL,
                    sekunde REAL,
                    auftrag INTEGER,
                    verworfen INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS hintergrund_verworfen_titel ON hintergrund_verworfen(titel)
                """)
            // Logo je TMDB-Eintrag (Server-Sitzung 73, Bildart `logo`): Adresse oder NULL (geprueft, keins)
            try db.ausfuehren("""
                CREATE TABLE IF NOT EXISTS logo (
                    art TEXT NOT NULL,
                    tmdb INTEGER NOT NULL,
                    adresse TEXT,
                    sprache TEXT,
                    geprueft INTEGER NOT NULL,
                    PRIMARY KEY (art, tmdb)
                )
                """)
            // Begleitton (Auftrag Server 70): Tondateien je Fassung, eigene Kennungen (Katalog+Begleitton.swift)
            try begleittonTabelle()
            // Restzeit je Auftrag (Server-Sitzung 15, video_umwandeln)
            if try !spalteDa("auftrag", "restzeit") { try db.ausfuehren("ALTER TABLE auftrag ADD COLUMN restzeit INTEGER") }
            // Code und Werte der Meldung des Umwandlers (Server-Sitzung 18, Selbstpruefung)
            if try !spalteDa("auftrag", "meldung_code") {
                try db.ausfuehren("ALTER TABLE auftrag ADD COLUMN meldung_code TEXT; ALTER TABLE auftrag ADD COLUMN meldung_werte TEXT")
            }
            // Ziel eines Ergebnisses vor dem Umbenennen von `.teil` (Server-Sitzung 41): faellt der Server zwischen
            // Umbenennen und Eintragen aus, traegt der naechste Start die Datei als Ergebnis ein (Katalog+Neustart.swift)
            if try !spalteDa("auftrag", "ergebnis_ziel") { try db.ausfuehren("ALTER TABLE auftrag ADD COLUMN ergebnis_ziel TEXT") }
            // Was der Server mit dem Ergebnis gemacht hat (Server-Sitzung 71): `Auftrag.ergebnis` als JSON, z. B.
            // `{"erzwungen": true, "eintraege": 7}` bei `untertitel_erkennen`
            if try !spalteDa("auftrag", "ergebnis_info") { try db.ausfuehren("ALTER TABLE auftrag ADD COLUMN ergebnis_info TEXT") }
            // Hintergrundbilder (Server-Sitzung 12): Adresse je Titel und Serie, Stand 6 bzw. 2 holt sie nach
            for t in ["abgleich", "serienabgleich"] where try !spalteDa(t, "hintergrund") {
                try db.ausfuehren("ALTER TABLE \(t) ADD COLUMN hintergrund TEXT")
            }
            // Lasttest (offen.md 56): Speicherorte einer Datei (jeder Stream), Doppel beim Einlesen,
            // Auftrag zu einer umgewandelten Fassung. Teilindizes, die Spalten sind meist NULL.
            try db.ausfuehren("""
                CREATE INDEX IF NOT EXISTS datei_doppel ON datei (doppel_von) WHERE doppel_von IS NOT NULL;
                CREATE INDEX IF NOT EXISTS datei_knoten ON datei (knoten) WHERE knoten IS NOT NULL;
                CREATE INDEX IF NOT EXISTS auftrag_ergebnis ON auftrag (ergebnis) WHERE ergebnis IS NOT NULL;
                CREATE INDEX IF NOT EXISTS fassung_rolle ON fassung (rolle);
                """)
            // Schema < 4: Abbilder neu lesen (DVD-Technik aus den IFO-Dateien)
            let alt = try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "schema").first.flatMap { Int($0) } ?? 0
            if alt < 4 {
                try db.ausfuehren("UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img'")
            }
            try hauptplaylistNeuWaehlen()
            // Kanalzahl der Blu-ray-Tonspuren aus dem Strom (offen.md 44): Blu-ray-Abbilder einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "bd_kanaele").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL
                    WHERE id IN (SELECT ort FROM fassung WHERE lower(playlist) LIKE '%.mpls');
                    INSERT OR REPLACE INTO meta VALUES ('bd_kanaele', '1')
                    """)
            }
            // AC-3-Kern in E-AC-3 auf Blu-ray (offen.md 51): Fassungen mit E-AC-3 in Abbildern und M2TS einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "eac3_kern").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE id IN (SELECT ort FROM fassung WHERE technik LIKE '%"eac3"%')
                      AND (lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img' OR lower(pfad) LIKE '%.m2ts' OR lower(pfad) LIKE '%.mts' OR lower(pfad) LIKE '%.ts');
                    INSERT OR REPLACE INTO meta VALUES ('eac3_kern', '1')
                    """)
            }
            // Zahl der Winkel in technik.playlist (Server-Sitzung 29): Abbilder einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "winkel_anzahl").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img';
                    INSERT OR REPLACE INTO meta VALUES ('winkel_anzahl', '1')
                    """)
            }
            // Technik loser Stroeme (offen.md 40): bis Sitzung 4 nur der Container, einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "strom_technik").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.m2ts' OR lower(pfad) LIKE '%.mts'
                      OR lower(pfad) LIKE '%.ts' OR lower(pfad) LIKE '%.vob' OR lower(pfad) LIKE '%.mpg' OR lower(pfad) LIKE '%.mpeg';
                    INSERT OR REPLACE INTO meta VALUES ('strom_technik', '1')
                    """)
            }
            // Pulldown und Zeilensprung aus dem Strom (offen.md 44): lose Stroeme und DVD-Abbilder einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "pulldown").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.vob' OR lower(pfad) LIKE '%.mpg'
                      OR lower(pfad) LIKE '%.mpeg' OR lower(pfad) LIKE '%.ts' OR lower(pfad) LIKE '%.m2ts' OR lower(pfad) LIKE '%.mts'
                      OR ((lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img')
                          AND id NOT IN (SELECT ort FROM fassung WHERE lower(playlist) LIKE '%.mpls'));
                    INSERT OR REPLACE INTO meta VALUES ('pulldown', '1')
                    """)
            }
            // Anzeige und Seitenverhaeltnis (Server-Sitzung 16): Matroska und DVD-Abbilder einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "anzeige").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.mkv' OR lower(pfad) LIKE '%.mka' OR lower(pfad) LIKE '%.webm'
                      OR ((lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img')
                          AND id NOT IN (SELECT ort FROM fassung WHERE lower(playlist) LIKE '%.mpls'));
                    INSERT OR REPLACE INTO meta VALUES ('anzeige', '1')
                    """)
            }
            // Anzeige fuer Transportstroeme und Blu-ray (Server-Sitzung 17): lose Stroeme und Blu-ray-Abbilder einmal neu lesen
            if try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "anzeige_ts").first != "1" {
                try db.ausfuehren("""
                    UPDATE datei SET technik_stand = NULL WHERE lower(pfad) LIKE '%.ts' OR lower(pfad) LIKE '%.m2ts' OR lower(pfad) LIKE '%.mts'
                      OR lower(pfad) LIKE '%.mpg' OR lower(pfad) LIKE '%.mpeg'
                      OR id IN (SELECT ort FROM fassung WHERE lower(playlist) LIKE '%.mpls');
                    INSERT OR REPLACE INTO meta VALUES ('anzeige_ts', '1')
                    """)
            }
            // Schema 2 -> 3: IDs nach dem Loeschen nicht neu vergeben
            try db.transaktion { for t in ["datei", "titel", "fassung", "auftrag"] { try db.mitAutoincrement(t) } }
            try db.ausfuehren("UPDATE meta SET wert = '\(Self.schemaVersion)' WHERE schluessel = 'schema'")
            let s = try db.anweisung("SELECT coalesce(max(gesehen), 0) FROM datei")
            if try s.zeile() { letzterLauf = s.zahl(0) }
        }
        verlinktLaden()
    }

    func spalteDa(_ tabelle: String, _ spalte: String) throws -> Bool {
        let s = try db.anweisung("SELECT count(*) FROM pragma_table_info('\(tabelle)') WHERE name = ?")
        s.binde(1, spalte)
        return try s.zeile() && s.zahl(0) > 0
    }

    /// `pfad` ist `ordner` oder liegt darin (beides relativ zur Quelle).
    static func liegtUnter(_ pfad: String, _ ordner: String) -> Bool {
        pfad == ordner || pfad.hasPrefix(ordner + "/")
    }

    static func quellen(aus pfade: [String]) -> [Quelle] {
        var gesehen: [String: Int] = [:]
        return pfade.map { p in
            let basis = p.split(separator: "/").last.map(String.init) ?? "quelle"
            let n = gesehen[basis, default: 0]
            gesehen[basis] = n + 1
            return Quelle(name: n == 0 ? basis : "\(basis)-\(n + 1)", pfad: p)
        }
    }

    func quelle(pfad: String) -> Quelle? { quellen.first { $0.pfad == pfad } }

    /// Ordner der Quellen (fuer `ist_quelle` in `GET /einrichtung/laufwerke`).
    func quellenPfade() -> [String] { db.mitSperre { quellen.map(\.pfad) } }

    /// Quellen setzen, ohne einzulesen (Start: der Server lauscht vor dem ersten Einlesen).
    func quellenSetzen(_ q: [Quelle]) { db.mitSperre { quellen = q } }

    /// Dateien im Katalog (Start: leer = vor dem Lauschen einlesen).
    func dateienAnzahl() throws -> Int {
        try db.mitSperre {
            let s = try db.anweisung("SELECT count(*) FROM datei")
            return try s.zeile() ? Int(s.zahl(0)) : 0
        }
    }

    // MARK: Einlesen

    /// Liest alle Quellen neu ein, dann Technik und Titel fuer neue und geaenderte Dateien. Dateien
    /// behalten ihre Kennung, solange Quelle und Pfad gleich bleiben. Ist der Ordner einer Quelle
    /// nicht da (Mount weg), bleiben ihre Dateien und Titel stehen.
    /// Mit `nur` liest der Lauf nur diese Quelle; die uebrigen bleiben unberuehrt. Mit `unterordner`
    /// (relativ zu `nur`, `POST /quellen/{id}/scannen` mit `pfad`) nur diesen Ordner der Quelle: Dateien
    /// ausserhalb gelten als gesehen und bleiben, wie sie sind.
    @discardableResult
    func einlesen(_ quellen: [Quelle], nur: Quelle? = nil, unterordner: String? = nil, begonnen: (@Sendable () -> Void)? = nil) async throws -> Einlesen {
        await reihe.betreten()
        begonnen?()
        let start = Anfragegrenze.uhr()
        einlesestand.withLockedValue { s in
            s.laeuftSeit = start; s.laeuftSeitWand = Posix.jetzt; s.schritt = "dateien"; s.laufTechnikFertig = 0; s.laufTechnikOffen = 0
        }
        func fertig(_ e: Einlesen?) {
            let d = Anfragegrenze.uhr() - start
            angestossenErledigt(quellen, nur: nur, start: start)
            einlesestand.withLockedValue { s in
                s.laeuftSeit = nil
                s.laeuftSeitWand = nil
                s.schritt = nil
                s.zuletztEnde = Posix.jetzt
                s.laeufe &+= 1
                s.sekundenGesamt += d
                s.letzteSekunden = d
                s.technikGesamt &+= UInt64(e?.technikGelesen ?? 0)
                s.letzteTechnik = e?.technikGelesen ?? 0
                s.letzteGebremst = e?.gebremst ?? 0
            }
        }
        do {
            let e = try await einlesenInnen(quellen, nur: nur, unterordner: nur == nil ? nil : unterordner)
            fertig(e)
            await reihe.verlassen()
            return e
        } catch {
            fertig(nil)
            await reihe.verlassen()
            throw error
        }
    }

    private func einlesenInnen(_ quellen: [Quelle], nur: Quelle?, unterordner: String?) async throws -> Einlesen {
        let (dateien, umzuege) = try einlesenDateien(quellen, nur: nur, unterordner: unterordner)
        var e = dateien
        let offen = try db.mitSperre { try technikOffen().filter { technikFehlversuch[$0.id] != Self.stand($0) } }
        einlesestand.withLockedValue { $0.schritt = "technik"; $0.laufTechnikOffen = offen.count; $0.laufTechnikFertig = 0 }
        var geschrieben: [String] = []
        var kopiert = Set<Int64>()
        // Waehrend eines Streams dem Player den Vortritt lassen (Befund am Pi: Knacken im Ton beim Einlesen unter
        // iowait): die Technik liest durch die Lesebremse (`nachziehen`)
        let gewartetVorher = lesebremse?.momentaufnahme().gewartet ?? 0
        var gedrosselt = 0
        for o in offen {
            if await wirdGeschrieben(o) {
                geschrieben.append(o.pfad); kopiert.insert(o.id)
                einlesestand.withLockedValue { $0.laufTechnikFertig += 1 }
                continue
            }
            let vorher = lesebremse?.momentaufnahme().gewartet ?? 0
            do { e.titelNeu += try await nachziehen(o) } catch { logger.warning("Technik \(o.vollerPfad): \(error)") }
            e.technikGelesen += 1
            einlesestand.withLockedValue { $0.laufTechnikFertig += 1 }
            if (lesebremse?.momentaufnahme().gewartet ?? 0) > vorher { gedrosselt += 1 }
        }
        einlesestand.withLockedValue { $0.schritt = "abschluss" }
        e.gebremst = gedrosselt
        e.nochGeschrieben = geschrieben.count
        // Alle Quellen: `technikOffen` sieht jede Datei mit veraltetem Stand, auch bei `nur`
        db.mitSperre { if kopiert != wirdKopiert { wirdKopiert = kopiert; titelSpeicher = nil } }
        if !geschrieben.isEmpty {
            logger.info("\(geschrieben.count) Dateien werden noch geschrieben, Technik beim naechsten Einlesen: \(geschrieben.prefix(5).joined(separator: ", "))\(geschrieben.count > 5 ? ", ..." : "")")
        }
        if gedrosselt > 0 {
            let s = (lesebremse?.momentaufnahme().gewartet ?? 0) - gewartetVorher
            logger.info("Einlesen gedrosselt (Stream laeuft): \(gedrosselt) Dateien mit Pause, \(Int(s.rounded())) s gewartet")
        }
        _ = try await kopfsummenNachtragen()
        // Umbenannte Dateien: unberuehrte Titel aus dem neuen Namen neu vorschlagen (Katalog+Zuordnung)
        do { try await zuordnungNachUmzug(umzuege) } catch { logger.warning("Zuordnung nach Umzug: \(error)") }
        // Gleiche Filme (MKV und Abbild) zu einem Titel (Katalog+Zusammenfuehren)
        let (weg, bleibt) = try gleicheFilmeZusammenfuehren()
        e.titelEntfernt += weg.count
        e.zusammengefuehrt = weg.count
        for t in weg { ereignisse?.senden(.titelEntfernt, ["titel_id": .text(Self.titelKennung(t))]) }
        for t in bleibt { sidecarsSchreiben(titel: t) }
        // Neue Doppel (und einmal alle bestehenden): Sidecar auch neben die Links, alte dort ersetzen
        let doppelStand = try db.meta("sidecar_doppel")
        if e.doppel > 0 || doppelStand != "1" {
            let titel = try db.mitSperre { () throws -> [Int64] in
                var r: [Int64] = []
                let s = try db.anweisung("SELECT DISTINCT f.titel FROM fassung f WHERE f.ort IN (SELECT doppel_von FROM datei WHERE doppel_von IS NOT NULL) ORDER BY f.titel")
                while try s.zeile() { r.append(s.zahl(0)) }
                return r
            }
            var n = 0
            for t in titel { n += sidecarsSchreiben(titel: t) }
            if sidecarsAn { try db.mitSperre { try db.ausfuehren("INSERT OR REPLACE INTO meta VALUES ('sidecar_doppel', '1')") } }
            if !titel.isEmpty { logger.info("Sidecars neben Hardlinks und Links: \(n) geschrieben (\(titel.count) Titel)") }
        }
        if nur == nil {
            lesbarkeitPruefen(quellen)
            sidecarsNachholen()
        }
        return e
    }

    private func einlesenDateien(_ quellen: [Quelle], nur: Quelle?, unterordner: String?) throws -> (Einlesen, [Umzug]) {
        // Links auf Ordner und Dateien nach der Linkregel (Linkregel.swift, SECURITY.md "Files"): Ziele in einer Quelle
        // immer; Ziele ausserhalb nur, wenn eingeschaltet, nie ins Datenverzeichnis oder einen Systemordner, und nur
        // Links von root, vom Benutzer des Servers oder vom Eigentuemer des Quellordners.
        let regel = Linkregel(wurzeln: quellen.compactMap { Posix.echterPfad($0.pfad) }, gesperrt: linkGesperrt, nachAussen: linksNachAussen)
        typealias Fund = (dateien: [(pfad: String, info: Posix.Dateiinfo)], verwaist: [String], links: [Verlinkt])
        let gelesen = (nur.map { [$0] } ?? quellen).map { q -> (Quelle, Fund?) in
            guard Posix.info(q.pfad)?.istVerzeichnis == true else { return (q, nil) }
            guard let u = unterordner else { return (q, Posix.durchlauf(unter: q.pfad, regel: regel, quelle: q.pfad)) }
            // Nur der Unterordner: Pfade wieder relativ zur Quelle
            let g = Posix.durchlauf(unter: q.pfad + "/" + u, regel: regel, quelle: q.pfad)
            return (q, (g.dateien.map { (u + "/" + $0.pfad, $0.info) }, g.verwaist.map { u + "/" + $0 },
                        g.links.map { var l = $0; l.pfad = u + "/" + l.pfad; return l }))
        }
        // Verlinkte Ordner, deren Ziel fehlt (Platte nicht eingehaengt): ihre Dateien bleiben im Katalog, wie bei einer
        // Quelle, die nicht erreichbar ist
        let ohneZiel = Dictionary(gelesen.map { ($0.0.pfad, ($0.1?.links ?? []).filter { $0.grund == .zielFehlt }.map(\.pfad)) }, uniquingKeysWith: { a, _ in a })
        try linksMerken(gelesen.map { ($0.0, $0.1?.links) }, unterordner: unterordner, alle: nur == nil ? quellen : nil)
        let funde = gelesen.map { ($0.0, $0.1?.dateien) }
        let umzuege = try umzuegeSuchen(funde, quellen: quellen)
        // Einmal, nur bei einem vollen Lauf ueber erreichbare Quellen und nur, wenn eingeschaltet (Katalog+Doppel)
        var reparaturFaellig = doppelReparaturAn && nur == nil && gelesen.allSatisfy { $0.1 != nil }
        if reparaturFaellig { reparaturFaellig = try db.meta(Self.doppelReparaturMeta) != Self.doppelReparaturStand }
        let faellig = reparaturFaellig
        let reparaturen = faellig ? falscheDoppelVorbereiten(try falscheDoppelSuchen(gelesen.map { ($0.0, $0.1?.verwaist ?? []) })) : []
        if !faellig, doppelReparaturProbe, nur == nil, gelesen.allSatisfy({ $0.1 != nil }) {
            doppelReparaturProbe = false
            falscheDoppelProbe(try falscheDoppelSuchen(gelesen.map { ($0.0, $0.1?.verwaist ?? []) }))
        }
        let (e, entfernt) = try db.mitSperre { () throws -> (Einlesen, [Int64]) in
            self.quellen = quellen
            let verwaisteVorher = verwaisteSidecars
            for (q, g) in gelesen {
                if let u = unterordner, let g {
                    verwaisteSidecars[q.pfad] = (verwaisteSidecars[q.pfad] ?? []).filter { !Self.liegtUnter($0, u) } + g.verwaist
                } else { verwaisteSidecars[q.pfad] = g?.verwaist }
                // Ordner hinter einem Link ohne Ziel: die bekannten verwaisten Sidecars darin gelten weiter
                if let alt = verwaisteVorher[q.pfad], let weg = ohneZiel[q.pfad], !weg.isEmpty {
                    let bleibt = alt.filter { v in weg.contains { Self.liegtUnter(v, $0) && v != $0 } }
                    verwaisteSidecars[q.pfad] = Array(Set((verwaisteSidecars[q.pfad] ?? []) + bleibt)).sorted()
                }
            }
            // Schonung der Karte (Server-Sitzung 42): der Lauf merkt sich sonst an jeder Datei, dass er sie gesehen
            // hat, und schreibt damit alle zehn Minuten die ganze Tabelle neu. Aendert er sonst nichts, schreibt er nichts.
            if umzuege.isEmpty, reparaturen.isEmpty, let gesamt = try einlesenUnveraendert(gelesen.map { ($0.0, $0.1.map { ($0.dateien, $0.verwaist) }) }, nur: nur, unterordner: unterordner, ohneZiel: ohneZiel) {
                if faellig { try db.ausfuehren("INSERT OR REPLACE INTO meta VALUES ('\(Self.doppelReparaturMeta)', '\(Self.doppelReparaturStand)')") }
                let jetzt = Posix.jetzt
                for (q, g) in gelesen {
                    if g == nil { logger.warning("Quelle \(q.name) (\(q.pfad)) nicht erreichbar, Dateien bleiben im Katalog") }
                    else if unterordner == nil { letzterBlick[q.pfad] = jetzt }
                }
                einlesenOhneSchreiben += 1
                var e = Einlesen()
                e.gesamt = gesamt
                return (e, [])
            }
            var e = Einlesen()
            // Streng steigend, auch bei zwei Laeufen in derselben Sekunde.
            let lauf = max(Posix.jetzt, letzterLauf + 1)
            letzterLauf = lauf
            let entfernt = try db.transaktion { () throws -> [Int64] in
                let suche = try db.anweisung("SELECT id, groesse, geaendert, fehlt FROM datei WHERE quelle = ? AND pfad = ?")
                let neu = try db.anweisung("INSERT INTO datei (quelle, pfad, groesse, geaendert, gesehen, knoten, erstmals) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?5)")
                let akt = try db.anweisung("""
                    UPDATE datei SET kopf = CASE WHEN groesse = ?1 AND geaendert = ?2 THEN kopf END,
                        sha256 = CASE WHEN groesse = ?1 AND geaendert = ?2 THEN sha256 END,
                        groesse = ?1, geaendert = ?2, gesehen = ?3, knoten = ?4, fehlt = NULL WHERE id = ?5
                    """)
                let behalten = try db.anweisung("UPDATE datei SET gesehen = ? WHERE quelle = ?")
                try umzuegeAnwenden(umzuege)
                e.umgezogen = umzuege.filter { !$0.nurSidecar }.count
                for (q, dateien) in funde {
                    guard let dateien else {
                        behalten.zuruecksetzen(); behalten.binde(1, lauf); behalten.binde(2, q.pfad)
                        try behalten.fertig()
                        logger.warning("Quelle \(q.name) (\(q.pfad)) nicht erreichbar, Dateien bleiben im Katalog")
                        continue
                    }
                    for d in dateien {
                        suche.zuruecksetzen()
                        suche.binde(1, q.pfad); suche.binde(2, d.pfad)
                        if try suche.zeile() {
                            let id = suche.zahl(0)
                            if suche.zahlOderNil(3) != nil { e.wiederDa += 1 }
                            if UInt64(suche.zahl(1)) != d.info.groesse || suche.zahl(2) != d.info.geaendert {
                                e.geaendert += 1
                            }
                            akt.zuruecksetzen()
                            akt.binde(1, Int64(d.info.groesse)); akt.binde(2, d.info.geaendert)
                            akt.binde(3, lauf); akt.binde(4, d.info.knoten); akt.binde(5, id)
                            try akt.fertig()
                        } else {
                            neu.zuruecksetzen()
                            neu.binde(1, q.pfad); neu.binde(2, d.pfad)
                            neu.binde(3, Int64(d.info.groesse)); neu.binde(4, d.info.geaendert); neu.binde(5, lauf); neu.binde(6, d.info.knoten)
                            try neu.fertig()
                            e.neu += 1
                        }
                        e.gesamt += 1
                    }
                }
                // Was in diesem Lauf nicht gesehen wurde oder zu keiner Quelle mehr gehoert, faellt weg,
                // mit seinen Fassungen; Titel ohne Fassung auch.
                // Nur ein Unterordner: alles ausserhalb gilt als gesehen
                if let u = unterordner, let nur {
                    let aussen = try db.anweisung("UPDATE datei SET gesehen = ?1 WHERE quelle = ?2 AND gesehen <> ?1 AND pfad <> ?3 AND substr(pfad, 1, length(?3) + 1) <> ?3 || '/'")
                    aussen.binde(1, lauf); aussen.binde(2, nur.pfad); aussen.binde(3, u)
                    try aussen.fertig()
                }
                // Dateien hinter einem Link ohne Ziel gelten als gesehen (bleiben, wie sie sind)
                let hinterLink = try db.anweisung("UPDATE datei SET gesehen = ?1 WHERE quelle = ?2 AND gesehen <> ?1 AND substr(pfad, 1, length(?3) + 1) = ?3 || '/'")
                for (q, pfade) in ohneZiel {
                    for p in pfade {
                        hinterLink.zuruecksetzen(); hinterLink.binde(1, lauf); hinterLink.binde(2, q); hinterLink.binde(3, p)
                        try hinterLink.fertig()
                    }
                }
                e.doppelRepariert = try falscheDoppelAnwenden(reparaturen, lauf: lauf)
                if faellig { try db.ausfuehren("INSERT OR REPLACE INTO meta VALUES ('\(Self.doppelReparaturMeta)', '\(Self.doppelReparaturStand)')") }
                // Faellt eine Datei weg, deren Doppel bleibt, ziehen ihre Fassungen dorthin um
                try doppelUmziehen(lauf: lauf, quelle: nur?.pfad)
                e.fehlt = try fehlendeFesthalten(gelesen.map { ($0.0, $0.1?.verwaist) }, lauf: lauf)
                let weg = try db.anweisung(nur == nil ? "DELETE FROM datei WHERE gesehen <> ?" : "DELETE FROM datei WHERE gesehen <> ? AND quelle = ?")
                weg.binde(1, lauf)
                if let nur { weg.binde(2, nur.pfad) }
                try weg.fertig()
                e.entfernt = db.geaenderteZeilen
                e.doppel = try doppelZusammenlegen()
                if e.fehlt > 0 || e.wiederDa > 0 || e.umgezogen > 0 || e.doppelRepariert > 0 { titelSpeicher = nil }
                guard e.entfernt > 0 || e.doppel > 0 else { return [] }
                return try nachDateienAbraeumen()
            }
            if e.entfernt > 0 || e.doppel > 0 { titelSpeicher = nil }
            return (e, entfernt)
        }
        var r = e
        r.titelEntfernt = entfernt.count
        umzuegeAbschliessen(umzuege)
        if r.doppelRepariert > 0 { falscheDoppelAbschliessen(reparaturen) }
        for t in entfernt { ereignisse?.senden(.titelEntfernt, ["titel_id": .text(Self.titelKennung(t))]) }
        return (r, umzuege)
    }

    /// Ohne Sperre. Wuerde ein Lauf mit diesen Funden an der Tabelle `datei` nichts aendern ausser der Marke
    /// `gesehen`? Dann die Zahl der gefundenen Dateien, sonst nil (im Zweifel nil: dann laeuft das Einlesen wie
    /// immer). Nichts aendert sich, wenn jede gefundene Datei mit Groesse, Zeit und Knoten schon so im Katalog steht
    /// und nicht als fehlend gilt, wenn jede Zeile ohne Datei schon als fehlend gilt und so bleibt (Sidecar noch
    /// da, eigene Fassung, kein Doppel), und wenn keine Zeile zu einer Quelle gehoert, die es nicht mehr gibt.
    func einlesenUnveraendert(_ gelesen: [(Quelle, (dateien: [(pfad: String, info: Posix.Dateiinfo)], verwaist: [String])?)],
                              nur: Quelle?, unterordner: String?, ohneZiel: [String: [String]] = [:]) throws -> Int? {
        struct Zeile { var groesse: Int64; var geaendert: Int64; var knoten: String; var fehlt: Bool; var bleibtFehlend: Bool }
        var zeilen: [String: [String: Zeile]] = [:]
        let s = try db.anweisung("""
            SELECT quelle, pfad, groesse, geaendert, knoten, fehlt,
                   doppel_von IS NULL AND EXISTS (SELECT 1 FROM fassung f WHERE f.ort = datei.id)
            FROM datei
            """)
        while try s.zeile() {
            zeilen[s.text(0), default: [:]][s.text(1)] = Zeile(groesse: s.zahl(2), geaendert: s.zahl(3), knoten: s.textOderNil(4) ?? "",
                                                              fehlt: s.zahlOderNil(5) != nil, bleibtFehlend: s.zahl(6) != 0)
        }
        // Voller Lauf: Zeilen einer Quelle, die es nicht mehr gibt, fielen weg
        if nur == nil, !Set(zeilen.keys).isSubset(of: Set(gelesen.map(\.0.pfad))) { return nil }
        var gesamt = 0
        for (q, g) in gelesen {
            guard let g else { continue }   // nicht erreichbar: ihre Zeilen bleiben, wie sie sind
            var bekannt = zeilen[q.pfad] ?? [:]
            if let u = unterordner { bekannt = bekannt.filter { Self.liegtUnter($0.key, u) } }
            guard g.dateien.count <= bekannt.count else { return nil }
            var da = Set<String>()
            for d in g.dateien {
                guard let z = bekannt[d.pfad], !z.fehlt, UInt64(z.groesse) == d.info.groesse, z.geaendert == d.info.geaendert,
                      z.knoten == d.info.knoten, da.insert(d.pfad).inserted else { return nil }
            }
            if da.count < bekannt.count {
                let waisen = Set(g.verwaist)
                let hinterLink = ohneZiel[q.pfad] ?? []
                for (p, z) in bekannt where !da.contains(p) {
                    // hinter einem Link ohne Ziel: bleibt, wie sie ist
                    if hinterLink.contains(where: { p != $0 && Self.liegtUnter(p, $0) }) { continue }
                    guard z.fehlt, z.bleibtFehlend, waisen.contains(p) else { return nil }
                }
            }
            gesamt += g.dateien.count
        }
        return gesamt
    }

    /// Ohne Sperre, in einer Transaktion: nach dem Loeschen von Dateien ihre Fassungen, dann Titel ohne
    /// Fassung samt Fortschritt, Listen, Abgleich und Metadaten. Liefert die entfernten Titel.
    func nachDateienAbraeumen() throws -> [Int64] {
        try db.ausfuehren("DELETE FROM fassung WHERE ort NOT IN (SELECT id FROM datei WHERE doppel_von IS NULL)")
        try db.ausfuehren("DELETE FROM versatz WHERE fassung NOT IN (SELECT id FROM fassung)")
        let leer = try db.anweisung("SELECT id FROM titel WHERE id NOT IN (SELECT titel FROM fassung)")
        var ids: [Int64] = []
        while try leer.zeile() { ids.append(leer.zahl(0)) }
        // Kennung, Fortschritt und Merkliste in die Ablage: kommt die Datei mit ihrer Sidecar wieder, auch der Titel (Katalog+Ablage)
        if !ids.isEmpty { try titelAblegen() }
        try db.ausfuehren("DELETE FROM titel WHERE id NOT IN (SELECT titel FROM fassung)")
        try db.ausfuehren("DELETE FROM fortschritt WHERE titel NOT IN (SELECT id FROM titel)")
        try db.ausfuehren("DELETE FROM liste_eintrag WHERE titel NOT IN (SELECT id FROM titel)")
        try db.ausfuehren("DELETE FROM abgleich WHERE titel NOT IN (SELECT id FROM titel)")
        try db.ausfuehren("DELETE FROM metadaten WHERE titel NOT IN (SELECT id FROM titel)")
        return ids
    }

    /// Ohne Sperre, in der Transaktion des Einlesens (Server-Sitzung 20). Eine Datei, die dieser Lauf
    /// nicht gesehen hat, deren Sidecar aber noch am alten Ort liegt, bleibt mit `fehlt` im Katalog: mit
    /// Fassungen, Titeln, Fortschritt und Merkliste, die Titel `verfuegbar: false`. So verliert ein
    /// Umraeumen nichts; wer sie nicht mehr will, nimmt `POST /quellen/{id}/aufraeumen`. Nur Dateien
    /// mit eigenen Fassungen (ein Doppel hat seine schon an den anderen Speicherort abgegeben).
    /// Liefert die Zahl der neu vermissten.
    func fehlendeFesthalten(_ funde: [(Quelle, [String]?)], lauf: Int64) throws -> Int {
        let s = try db.anweisung("""
            SELECT id, fehlt FROM datei WHERE quelle = ? AND pfad = ? AND gesehen <> ? AND doppel_von IS NULL
              AND EXISTS (SELECT 1 FROM fassung f WHERE f.ort = datei.id)
            """)
        let u = try db.anweisung("UPDATE datei SET gesehen = ?, fehlt = coalesce(fehlt, ?) WHERE id = ?")
        var neu = 0
        let jetzt = Posix.jetzt
        for (q, verwaist) in funde {
            for p in verwaist ?? [] {
                s.zuruecksetzen(); s.binde(1, q.pfad); s.binde(2, p); s.binde(3, lauf)
                guard try s.zeile() else { continue }
                if s.zahlOderNil(1) == nil {
                    neu += 1
                    logger.notice("\(q.name)/\(p) fehlt, die Sidecar ist noch da: Titel bleiben, nicht verfuegbar (aufraeumen: POST /quellen/\(q.id)/aufraeumen)")
                }
                u.zuruecksetzen(); u.binde(1, lauf); u.binde(2, jetzt); u.binde(3, s.zahl(0))
                try u.fertig()
            }
        }
        return neu
    }

    /// Stand einer Datei wie `datei.technik_stand`.
    static func stand(_ o: Ort) -> String { "\(o.groesse)-\(o.geaendert)" }

    /// Videos und Abbilder, deren Technik fehlt oder aelter ist als die Datei.
    private func technikOffen() throws -> [Ort] {
        try orte("""
            SELECT id, quelle, pfad, groesse, geaendert FROM datei
            WHERE coalesce(technik_stand, '') <> (groesse || '-' || geaendert) AND doppel_von IS NULL AND fehlt IS NULL ORDER BY quelle, pfad
            """, nil).filter { ["video", "abbild"].contains(Medienart.art($0.pfad)) && !$0.pfad.hasSuffix(".teil") }
    }

    /// Waechst die Datei noch? Groesse oder Zeit anders als beim Auflisten, oder vor weniger als 60 s
    /// geaendert und beim zweiten Blick (`zweiterBlickSekunden`) anders.
    func wirdGeschrieben(_ o: Ort) async -> Bool {
        guard let jetzt = Posix.info(o.vollerPfad) else { return false }
        if jetzt.groesse != o.groesse || jetzt.geaendert != o.geaendert { return true }
        guard Posix.jetzt - jetzt.geaendert < 60 else { return false }
        if zweiterBlickSekunden > 0 { try? await Task.sleep(for: .seconds(zweiterBlickSekunden)) }
        guard let spaeter = Posix.info(o.vollerPfad) else { return true }
        return spaeter.groesse != jetzt.groesse || spaeter.geaendert != jetzt.geaendert
    }

    /// Technik lesen und Fassungen anlegen oder erneuern. Liefert die Zahl neuer Titel.
    private func nachziehen(_ o: Ort) async throws -> Int {
        if let neue = try ausVorgabe(o) {
            for t in neue { ereignisse?.senden(.titelNeu, ["titel_id": .text(Self.titelKennung(t))]) }
            return neue.count
        }
        var sidecar: SidecarJeDatei?
        sidecarZurueckholen(o)   // Datei wieder da, ihre Sidecar war aufgeraeumt (Server-Sitzung 20)
        do { sidecar = try SidecarJeDatei.lesen(zu: o.vollerPfad) } catch { logger.warning("\(error)") }
        // Eine Sidecar anderer Groesse beschreibt eine andere Datei (Server-Sitzung 56: die Sidecar einer geloeschten
        // DVD-ISO war ueber eine neu vergebene Inode-Nummer an ein Blu-ray-Abbild geraten); ihre Titel nicht uebernehmen.
        if let s = sidecar, s.datei.groesse > 0, UInt64(s.datei.groesse) != o.groesse {
            logger.notice("\(o.pfad): Sidecar beschreibt eine Datei mit \(s.datei.groesse) Bytes, diese hat \(o.groesse); Titel daraus nicht uebernommen")
            sidecar = nil
        }
        // Nennt die Sidecar Titel, die an einer fehlenden Datei anderer Groesse haengen, beschreibt sie diese (Server-
        // Sitzung 58: nach der Reparatur falscher Doppel lag neben der fremden Datei eine Sidecar gleicher Groesse mit
        // dem fremden Titel; blieb sie liegen, nahm das Neulesen ihn wieder auf). Eine Kopie hat dieselbe Groesse.
        if let s = sidecar, case let fremd = try db.mitSperre({ try titelAnFehlenderDatei(s.titel.map(\.titelId), andereGroesseAls: o.groesse) }),
           !fremd.isEmpty {
            logger.notice("\(o.pfad): Sidecar nennt \(fremd.joined(separator: ", ")), die an einer fehlenden Datei anderer Groesse haengen; Titel daraus nicht uebernommen")
            sidecar = nil
        }
        let vorhanden = try db.mitSperre { try fassungenAmOrt(o.id) }
        var gesucht: [String?] = vorhanden.isEmpty ? (sidecar?.titel.map(\.playlist) ?? [nil]) : vorhanden.map { $0.playlist.isEmpty ? nil : $0.playlist }
        if gesucht.isEmpty { gesucht = [nil] }
        var technik: [String?: Technikleser.Ergebnis] = [:]
        var vollstaendig = true
        for p in Set(gesucht.map { $0 ?? "" }) {
            let schluessel: String? = p.isEmpty ? nil : p
            do {
                technik[schluessel] = try await Technikleser.lies(pfad: o.vollerPfad, groesse: o.groesse, playlist: schluessel,
                                                                  oeffnen: technikOeffnen)
            } catch {
                // Halb kopiert oder defekt: Fassung mit Container anlegen, beim naechsten Lauf erneut lesen.
                vollstaendig = false
                logger.info("Kopf von \(o.pfad) nicht lesbar (\(error)), naechster Versuch beim naechsten Einlesen")
                let art = Technikleser.dateiArt(o.pfad)
                technik[schluessel] = Technikleser.Ergebnis(technik: Technik(container: Technikleser.container(art)), art: art,
                                                            playlist: schluessel)
            }
        }
        // Alte Wahl der Hauptplaylist (laengste Spielzeit, auch bei Verwirr-Playlists) durch die neue ersetzen
        var umgestellt: [Int64] = []
        var neuePlaylist: [Int64: String] = [:]
        if vorhanden.count == 1, let f = vorhanden.first, let erg = technik[f.playlist], let haupt = Self.alteHauptwahl(f.playlist, erg.disc) {
            do {
                technik[haupt] = try await Technikleser.lies(pfad: o.vollerPfad, groesse: o.groesse, playlist: haupt)
                neuePlaylist[f.id] = haupt
                logger.notice("\(o.pfad): Hauptplaylist \(f.playlist) -> \(haupt) (Verwirr- oder Bonus-Playlist)")
            } catch { logger.warning("\(o.pfad): \(haupt) nicht lesbar (\(error)), Playlist bleibt \(f.playlist)") }
        }
        let rolle: DateiRolle = o.pfad.hasPrefix(Posix.umwandlungsordner + "/") ? .umwandlung : .original
        var vorschlag: Zuordnung.Vorschlag?
        if vorhanden.isEmpty, sidecar?.titel.isEmpty ?? true, let haupt = technik[nil] {
            let v = Zuordnung.vorschlag(hinweise(o, haupt))
            if rolle == .original { await folgenTechnik(v, o, &technik) }
            vorschlag = rolle == .original ? v : Zuordnung.Vorschlag(art: .film, identitaet: Self.identitaet(ausDateiname: o.name))
        }
        let jetzt = Posix.jetzt
        let (neue, geaendert) = try db.mitSperre { () throws -> ([Int64], [Int64]) in
            let r = try db.transaktion { () throws -> ([Int64], [Int64]) in
                var neue: [Int64] = [], geaendert: [Int64] = []
                if vorhanden.isEmpty {
                    if let sc = sidecar, !sc.titel.isEmpty {
                        for t in sc.titel {
                            let erg = technik[t.playlist] ?? technik[nil]!
                            let (tid, neu) = try titelAusSidecar(t, jetzt: jetzt)
                            if neu { neue.append(tid) } else { geaendert.append(tid) }
                            try fassungAnlegen(titel: tid, ort: o.id, playlist: erg.playlist ?? t.playlist ?? "", rolle: rolle,
                                               art: erg.art, technik: erg.technik)
                        }
                    } else {
                        let v = vorschlag ?? Zuordnung.Vorschlag(art: .film, identitaet: Self.identitaet(ausDateiname: o.name))
                        neue += try titelAusVorschlag(v, ort: o, technik: technik, rolle: rolle, jetzt: jetzt)
                    }
                } else {
                    let s = try db.anweisung("UPDATE fassung SET technik = ?, art = ?, playlist = ? WHERE id = ?")
                    for f in vorhanden {
                        let playlist = neuePlaylist[f.id] ?? f.playlist
                        guard let erg = technik[playlist.isEmpty ? nil : playlist] else { continue }
                        s.zuruecksetzen(); s.binde(1, try Self.json(erg.technik)); s.binde(2, erg.art.rawValue)
                        s.binde(3, playlist); s.binde(4, f.id)
                        try s.fertig()
                        geaendert.append(f.titel)
                        if neuePlaylist[f.id] != nil { umgestellt.append(f.titel) }
                    }
                }
                if vollstaendig {
                    let s = try db.anweisung("UPDATE datei SET technik_stand = (groesse || '-' || geaendert) WHERE id = ?")
                    s.binde(1, o.id)
                    try s.fertig()
                }
                return (neue, geaendert)
            }
            technikFehlversuch[o.id] = vollstaendig ? nil : Self.stand(o)
            vergessenOhneSperre(titel: r.0 + r.1)
            return r
        }
        for t in umgestellt { sidecarsSchreiben(titel: t) }
        for t in neue { ereignisse?.senden(.titelNeu, ["titel_id": .text(Self.titelKennung(t))]) }
        for t in Set(geaendert) { ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(t))]) }
        return neue.count
    }

    struct FassungRoh { var id: Int64; var titel: Int64; var playlist: String }

    private func fassungenAmOrt(_ ort: Int64) throws -> [FassungRoh] {
        let s = try db.anweisung("SELECT id, titel, playlist FROM fassung WHERE ort = ? ORDER BY id")
        s.binde(1, ort)
        var r: [FassungRoh] = []
        while try s.zeile() { r.append(FassungRoh(id: s.zahl(0), titel: s.zahl(1), playlist: s.text(2))) }
        return r
    }

    /// Titel aus der Sidecar: der bestehende, wenn ID und Name passen (derselbe Server); der aus der Ablage mit
    /// derselben Kennung, wenn er mit seiner Datei verschwunden war; sonst neu mit der Identitaet aus der Sidecar
    /// (Status bleibt, Herkunft `sidecar`).
    private func titelAusSidecar(_ t: SidecarJeDatei.TitelTeil, jetzt: Int64) throws -> (Int64, neu: Bool) {
        if let n = Zugang.nummer(t.titelId, praefix: "tit-"), let (vorhanden, _, _) = try titelRoh(n),
           vorhanden.titel == t.identitaet.titel {
            return (n, false)
        }
        var i = t.identitaet
        if i.herkunft == nil { i.herkunft = .sidecar }
        // Der Titel ging mit seiner Datei aus dem Katalog und kommt mit ihr wieder (andere Platte, andere Quelle):
        // dieselbe Kennung, Fortschritt und Merkliste aus der Ablage (Katalog+Ablage)
        if let n = Zugang.nummer(t.titelId, praefix: "tit-"), try titelRoh(n) == nil,
           try titelAusAblage(n, name: t.identitaet.titel, art: t.art, i, jetzt: jetzt) {
            return (n, true)
        }
        return (try titelAnlegen(art: t.art, i, jetzt: jetzt), true)
    }

    func titelAnlegen(art: TitelArt, _ i: Identitaet, jetzt: Int64) throws -> Int64 {
        let s = try db.anweisung("INSERT INTO titel (art, identitaet, angelegt, geaendert) VALUES (?, ?, ?, ?)")
        s.binde(1, art.rawValue); s.binde(2, try Self.json(i)); s.binde(3, jetzt); s.binde(4, jetzt)
        try s.fertig()
        return db.letzteZeile
    }

    @discardableResult
    func fassungAnlegen(titel: Int64, ort: Int64, playlist: String, rolle: DateiRolle, abgeleitetVon: Int64? = nil,
                        bezeichnung: String? = nil, art: DateiArt, technik: Technik) throws -> Int64 {
        let s = try db.anweisung("""
            INSERT INTO fassung (titel, ort, playlist, rolle, abgeleitet_von, bezeichnung, art, technik)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        s.binde(1, titel); s.binde(2, ort); s.binde(3, playlist); s.binde(4, rolle.rawValue); s.binde(5, abgeleitetVon)
        s.binde(6, bezeichnung); s.binde(7, art.rawValue); s.binde(8, try Self.json(technik))
        try s.fertig()
        return db.letzteZeile
    }

    /// "Dune (2021).mkv" -> Titel "Dune", Jahr 2021, Status `offen`. Der Dateiname ist ein Beleg,
    /// keine Zuordnung: ohne Abgleich mit einer Datenbank wird nichts zum Vorschlag.
    static func identitaet(ausDateiname name: String) -> Identitaet {
        var stamm = name
        if let p = stamm.lastIndex(of: "."), p != stamm.startIndex { stamm = String(stamm[..<p]) }
        stamm = stamm.ohneRand(" ")
        var jahr: Int?
        let z = Array(stamm)
        // "(2021)" oder "[2021]" am Ende
        if z.count >= 7, let letztes = z.last, letztes == ")" || letztes == "]",
           z[z.count - 6] == (letztes == ")" ? "(" : "["), let j = Int(String(z[(z.count - 5)..<(z.count - 1)])),
           (1870...2100).contains(j) {
            jahr = j
            stamm = String(z[0..<(z.count - 6)]).ohneRand(" ")
        }
        if stamm.isEmpty { stamm = name }
        var belege = [Beleg(feld: .titel, quelle: .dateiname, wert: .text(stamm), passt: nil)]
        if let jahr { belege.append(Beleg(feld: .jahr, quelle: .dateiname, wert: .ganz(jahr), passt: nil)) }
        return Identitaet(titel: stamm, jahr: jahr, status: .offen, belege: belege, herkunft: .dateiname)
    }

    // MARK: Orte (Dateien auf der Platte)

    /// `GET /quellen` und Ressource `mediathek://quellen`: je Quelle Kennung, Name, Ordner, Erreichbarkeit,
    /// Dateien (Speicherorte) und der letzte Einlese-Lauf. `wurzel` nur mit `mitWurzel` (Recht `pflegen`
    /// oder `verwalten`; Clients zum Abspielen brauchen den Ordner des Servers nicht).
    func quellenAuskunft(mitWurzel: Bool = true) throws -> [FilmhortProtokoll.Quelle] {
        let erreichbar = erreichbarkeit()
        var anzahl: [String: Int] = [:]
        try db.mitSperre {
            let s = try db.anweisung("SELECT quelle, SUM(fehlt IS NULL) FROM datei GROUP BY quelle")
            while try s.zeile() { anzahl[s.text(0)] = Int(s.zahl(1)) }
        }
        let lauf = letzterLauf > 0 ? Zeitformat.iso(letzterLauf) : nil
        return quellen.map { q in
            var a = FilmhortProtokoll.Quelle(id: q.id, name: q.name, art: .lokal, wurzel: mitWurzel ? q.pfad : nil, erreichbar: erreichbar[q.pfad] == true,
                                             zuletztGescannt: lauf, dateien: anzahl[q.pfad] ?? 0)
            a.links = linksAuskunft(q, mitZiel: mitWurzel)
            if let n = nichtLesbar[q.pfad]?.count, n > 0 { a.nichtLesbar = n }
            if let n = nichtBeobachtbar[q.pfad]?.count, n > 0 { a.nichtLesbarOrdner = n }
            return a
        }
    }

    func orte() throws -> [Ort] {
        try db.mitSperre { try orte("SELECT id, quelle, pfad, groesse, geaendert FROM datei ORDER BY quelle, pfad", nil) }
    }

    func ort(id: Int64) throws -> Ort? {
        try db.mitSperre { try orte("SELECT id, quelle, pfad, groesse, geaendert FROM datei WHERE id = ?", id).first }.flatMap(innerhalb)
    }

    /// Die Quellen ohne Links (`realpath`) und die Ziele der Links, denen das letzte Einlesen gefolgt ist
    /// (Linkregel.swift), fuer `Posix.oeffneInnerhalb`: nur was darin liegt, wird ausgeliefert.
    var erlaubteWurzeln: [String] {
        let (q, l) = db.mitSperre { (quellen, verlinkt) }
        return q.compactMap { Posix.echterPfad($0.pfad) } + l.values.flatMap { $0.filter { $0.grund == nil }.map(\.ziel) }
    }

    /// nil, wenn die Datei heute ueber einen Link ausserhalb aller Quellen liegt (nach dem Einlesen getauscht).
    func innerhalb(_ o: Ort) -> Ort? {
        guard let echt = Posix.echterPfad(o.vollerPfad) else { return o }  // fehlt: wie bisher (404, 503)
        if Posix.liegtInnerhalb(echt, erlaubteWurzeln) { return o }
        logger.warning("Datei \(o.quelle)/\(o.pfad) zeigt jetzt auf \(echt) ausserhalb der Quellen und der verfolgten Links, nicht ausgeliefert")
        return nil
    }

    /// Die Datei hinter einer Fassung (fuer Stream, HLS, Inhalt, Kapitel). `speicherort` (`ort-<n>` aus
    /// `Datei.speicherorte`) waehlt genau diesen; ohne den ersten, dessen Quelle da ist (Hardlinks und
    /// Links in anderen Quellen, Katalog+Doppel), sonst den ersten. nil: Fassung oder Speicherort unbekannt.
    func ort(fassung: Int64, speicherort: String? = nil) throws -> Ort? {
        if Self.istBegleitton(fassung) { return try begleittonOrt(fassung) }
        let alle = try db.mitSperre {
            try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", fassung)
                + orte("""
                    SELECT id, quelle, pfad, groesse, geaendert FROM datei
                    WHERE doppel_von = (SELECT ort FROM fassung WHERE id = ?) ORDER BY id
                    """, fassung)
        }
        if let speicherort { return alle.first { Self.ortKennung($0.id) == speicherort }.flatMap(innerhalb) }
        return (alle.first { Posix.info($0.quellpfad)?.istVerzeichnis == true } ?? alle.first).flatMap(innerhalb)
    }

    /// Pfad (relativ zur Quelle) -> `dat-<n>` der ersten Fassung; fuer Tests und Werkzeuge.
    func fassungKennungen() throws -> [String: String] {
        try db.mitSperre {
            let s = try db.anweisung("SELECT d.pfad, min(f.id) FROM fassung f JOIN datei d ON d.id = f.ort GROUP BY d.id")
            var r: [String: String] = [:]
            while try s.zeile() { r[s.text(0)] = Self.dateiKennung(s.zahl(1)) }
            return r
        }
    }

    var anzahl: Int {
        (try? db.mitSperre {
            let s = try db.anweisung("SELECT count(*) FROM datei")
            return try s.zeile() ? Int(s.zahl(0)) : 0
        }) ?? 0
    }

    /// Der Beobachter sah diese Dateien (volle Pfade) zwischen zwei Blicken in der Groesse wachsen oder
    /// schrumpfen: eine Kopie laeuft. Kennt der Katalog sie (und fehlen sie nicht), sind ihre Titel bis zum
    /// naechsten Einlesen `wird_kopiert`, auch wenn das Einlesen erst nach der Ruhezeit kommt (Server-Sitzung
    /// 22, Liste 22 Punkt 4). Liefert die Kennungen der neu markierten Dateien.
    @discardableResult
    func wachsendGemeldet(_ pfade: Set<String>) throws -> [Int64] {
        let neu: [(Int64, String)] = try db.mitSperre {
            let s = try db.anweisung("SELECT id, groesse FROM datei WHERE quelle = ? AND pfad = ? AND fehlt IS NULL AND doppel_von IS NULL")
            var r: [(Int64, String)] = []
            for p in pfade.sorted() {
                guard let q = quellen.filter({ p.hasPrefix($0.pfad + "/") }).max(by: { $0.pfad.count < $1.pfad.count }) else { continue }
                s.zuruecksetzen()
                s.binde(1, q.pfad); s.binde(2, String(p.dropFirst(q.pfad.count + 1)))
                guard try s.zeile(), !wirdKopiert.contains(s.zahl(0)) else { continue }
                // gleiche Groesse wie im Katalog: nichts gewachsen (etwa nur die Zeit beruehrt)
                if let i = Posix.info(p), Int64(i.groesse) == s.zahl(1) { continue }
                r.append((s.zahl(0), q.name + "/" + String(p.dropFirst(q.pfad.count + 1))))
            }
            if !r.isEmpty { wirdKopiert.formUnion(r.map(\.0)); titelSpeicher = nil }
            return r
        }
        guard !neu.isEmpty else { return [] }
        logger.info("\(neu.count) Dateien aendern ihre Groesse (Kopie laeuft), Titel bis zum naechsten Einlesen nicht verfuegbar: \(neu.prefix(5).map(\.1).joined(separator: ", "))\(neu.count > 5 ? ", ..." : "")")
        for t in try titelZuDateien(neu.map(\.0)) { ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(t))]) }
        return neu.map(\.0)
    }

    /// Titel mit einer Fassung auf diesen Dateien.
    func titelZuDateien(_ dateien: [Int64]) throws -> [Int64] {
        try db.mitSperre {
            let s = try db.anweisung("SELECT DISTINCT titel FROM fassung WHERE ort = ?")
            var r = Set<Int64>()
            for d in dateien { s.zuruecksetzen(); s.binde(1, d); while try s.zeile() { r.insert(s.zahl(0)) } }
            return r.sorted()
        }
    }

    func orte(_ sql: String, _ id: Int64?) throws -> [Ort] {
        let s = try db.anweisung(sql)
        if let id { s.binde(1, id) }
        let namen = Dictionary(quellen.map { ($0.pfad, $0.name) }, uniquingKeysWith: { a, _ in a })
        var r: [Ort] = []
        while try s.zeile() {
            let q = s.text(1), p = s.text(2)
            r.append(Ort(id: s.zahl(0), quelle: namen[q] ?? q, pfad: p,
                         groesse: UInt64(s.zahl(3)), geaendert: s.zahl(4), vollerPfad: q + "/" + p, quellpfad: q))
        }
        return r
    }

    // MARK: Kennungen und JSON

    static func titelKennung(_ n: Int64) -> String { "tit-\(n)" }
    static func dateiKennung(_ n: Int64) -> String { "dat-\(n)" }
    static func ortKennung(_ n: Int64) -> String { "ort-\(n)" }

    static func json<T: Encodable>(_ wert: T) throws -> String {
        String(decoding: try Protokoll.encoder.encode(wert), as: UTF8.self)
    }

    static func ausJSON<T: Decodable>(_ typ: T.Type, _ text: String) throws -> T {
        try Protokoll.decoder.decode(typ, from: Data(text.utf8))
    }

    func vergessen() { db.mitSperre { titelSpeicher = nil } }

    /// Nur diese Titel in der Titelliste neu lesen (nimmt die Sperre); bei einem Fehler ganz neu aufbauen.
    func vergessen<S: Sequence>(titel: S) where S.Element == Int64 {
        db.mitSperre { vergessenOhneSperre(titel: titel) }
    }

    /// Wie `vergessen(titel:)`, der Aufrufer haelt die Sperre.
    func vergessenOhneSperre<S: Sequence>(titel: S) where S.Element == Int64 {
        do { try zeilenErneuern(titel) } catch { titelSpeicher = nil }
    }
}

enum KatalogFehler: Error, CustomStringConvertible {
    case sqlite(String)
    var description: String { switch self { case let .sqlite(m): "SQLite: \(m)" } }
}

/// Einfache Warteschlange fuer async-Laeufe: einer nach dem anderen, in Ankunftsreihenfolge.
actor Reihe {
    private var belegt = false
    private var wartend: [CheckedContinuation<Void, Never>] = []

    func betreten() async {
        guard belegt else { belegt = true; return }
        await withCheckedContinuation { wartend.append($0) }
    }

    func verlassen() {
        if wartend.isEmpty { belegt = false } else { wartend.removeFirst().resume() }
    }
}
