import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public typealias W = Werkzeugdaten

/// In-Memory-Katalog. Alle Aenderungen laufen ueber diesen Actor; `beobachte` meldet die
/// betroffenen Ressourcen-URIs (fuer notifications/resources/updated). Ein- und Ausgaben sind die
/// Typen aus FilmhortProtokoll.
public actor Katalog {
    /// Gespeicherter Titel: Fassungen nur als IDs (die Dateien liegen in `dateien`).
    public struct Eintrag: Sendable {
        public var id: String
        public var art: TitelArt
        public var identitaet: Identitaet
        public var fassungen: [String]
        /// Angereicherte Angaben in de (Beispieldaten: Demo-Metadaten, Demo-Katalog: aus katalog.json).
        public var metadaten: Titel.Metadaten? = nil
        /// Dieselben Angaben in en (`sprache=en`); fehlt sie, gilt die deutsche.
        public var metadatenEn: Titel.Metadaten? = nil

        public init(id: String, art: TitelArt, identitaet: Identitaet, fassungen: [String], metadaten: Titel.Metadaten? = nil,
                    metadatenEn: Titel.Metadaten? = nil) {
            self.id = id
            self.art = art
            self.identitaet = identitaet
            self.fassungen = fassungen
            self.metadaten = metadaten
            self.metadatenEn = metadatenEn
        }
    }

    var bestand: [String: Eintrag]
    var reihenfolge: [String]
    var dateien: [String: Datei]
    var quellen: [Quelle]
    /// Verwaiste Sidecars je Quelle (Server-Sitzung 20): im Beispiel eine DVD ohne Abbild, deren Titel
    /// nicht mehr im Katalog steht; `aufraeumen` nimmt sie weg (ohne Dateien, nur im Speicher).
    /// Titel, deren Datei gerade kopiert wird (`verfuegbar_grund: wird_kopiert`); in den Beispieldaten leer.
    public var wirdKopiert = Set<String>()
    var verwaist: [String: [VerwaisteSidecar]] = ["qu-raid-zuhause": [VerwaisteSidecar(
        pfad: "dvd/Alte Aufnahme (1999).iso", art: .iso, groesse: 7_400_000_000,
        titel: [.init(id: "tit-9001", titel: "Alte Aufnahme", jahr: 1999, imKatalog: false)])]]
    var geraete: [Geraet]
    var fortschritte: [String: Fortschritt]
    /// Ton- und Untertitel-Versatz je Datei (`/dateien/{id}/versatz`, Versatz.swift)
    var versaetze: [String: Versatz] = [:]
    var auftraege: [Auftrag]
    /// `GET/PATCH /einstellungen` im Speicher (Einstellungen.swift); ohne Nachtfenster und Grenzen in der Vergabe.
    var einstellungenWerte = Einstellungen(herkunft: Katalog.einstellungenStandard, tmdbSchluesselGesetzt: false)
    /// Ende des "Einlesens" beim Start, fuer `einlesen` in `GET /einstellungen` (Server-Sitzung 48): der Beispielserver
    /// liest nichts ein, er meldet einen fertigen Lauf ohne Technik wie ein Server nach dem Start ohne Aenderungen.
    let gestartet = jetzt()
    /// Simulierter Umwandler fuer `untertitel_erkennen` (Erkennen.swift); nil = keiner (Standard).
    var umwandlerDemo: UmwandlerDemo?
    /// Erkannte Untertiteldateien je Datei (Ergebnis von `untertitel_erkennen`, nur im Speicher).
    var erkannt: [String: [Untertiteldateien.Eintrag]] = [:]
    /// Startet ueber den IDs der Beispieldaten (auf-0001, auf-0002).
    var zaehler = 10
    // Ereignisse (Ereignisse.swift)
    var ereignisLog: [Ereignis] = []
    var ereignisNummer = 18_000
    var abonnenten: [Int: @Sendable (Ereignis) -> Void] = [:]
    var abonnentNummer = 0
    var verbindungen: [String: Int] = [:]
    /// Version je Titel fuer ETag und If-Match.
    var versionen: [String: Int] = [:]
    /// Vergebene Auftraege: Bearbeiter und Ablauf der Frist.
    var vergaben: [String: (bearbeiter: String, frist: Date)] = [:]
    /// Empfangsbestaetigung (Server-Sitzung 52): Auftrag -> Zeitpunkt, bis zu dem die erste Meldung des Umwandlers mit
    /// `empfang_bestaetigen` kommen muss; Auftrag -> Bearbeiter, dem er mangels Bestaetigung entzogen wurde.
    var bestaetigenBis: [String: Date] = [:]
    var entzogen: [String: String] = [:]
    /// Sekunden fuer die Bestaetigung (wie der Server: 5); Tests setzen kuerzere.
    public var empfangFrist: Double = 5
    public func empfangFristSetzen(_ s: Double) { empfangFrist = s }
    /// Auftrag -> angenommenes Ergebnis aus `PUT /auftraege/{id}/ergebnis`.
    var ergebnisse: [String: String] = [:]
    /// Pruefberichte je Titel (Pruefberichte.swift).
    var berichte: [String: [Pruefbericht]] = Beispieldaten.pruefberichte
    var beobachter: [@Sendable ([String]) -> Void] = []
    /// Pause je Scan-Schritt (Tests setzen 0).
    let scanSchritt: Duration
    /// Testmedien (Testmedien.swift): Datei-ID -> Pfad auf der Platte und Kapitel aus dem Soll.
    var lokal: [String: String] = [:]
    var testKapitel: [String: [Kapitel]] = [:]
    /// Demo-Katalog: Ordner mit `<titel-id>.png` fuer `GET /titel/{id}/bilder/poster`.
    var posterOrdner: String?
    /// Kandidaten je Titel fuer die Pruefliste (Demo-Katalog)
    var kandidaten: [String: [PruefEintrag.Kandidat]] = [:]
    /// Bildnachweis je Kandidat-Kennung (Demo-Katalog, `bild_nachweis`)
    var bildNachweise: [String: BildNachweis] = [:]
    /// Demo: `poster_grund` je Titel ohne Poster (`"poster_grund": "bild_foto"` in `katalog.json`).
    var posterGruende: [String: String] = [:]
    /// Demo: Nachweis des Hintergrunds je Titel (`"hintergrund_nachweis"` in `katalog.json`).
    var hintergrundNachweise: [String: BildNachweis] = [:]
    /// Gruppen gleicher Filme fuer `gleiche_filme` der Pruefliste (Demo-Katalog); entschiedene fallen weg
    var gleicheGruppen: [Demo.Gleiche] = []
    /// Normalisierte Suchfelder je Titel (Lasttest offen.md 56: ohne Speicher 1,3 s je Suche bei 10.000 Titeln)
    var suchSpeicher: [String: (schluessel: String, daten: Suchdaten)] = [:]
    /// Listen je Konto ("liste|konto" -> Titel -> Zeitpunkt), nur im Speicher (`Listen.swift`).
    var listen: [String: [String: Zeitpunkt]] = [:]
    /// Rechte neu gekoppelter Geraete (Demo: `kopplung_rechte`); sonst lesen, abspielen, steuern
    public var kopplungRechte: [Recht]?
    /// Name in `GET /server` (Demo-Katalog: `"name"` in katalog.json)
    public var servername = "Beispielserver"

    /// `testmedien`: Titel aus `pruefen/testmedien/` zusaetzlich zu den Beispieldaten (Testmedien.lade).
    /// `zusaetzlich`: weitere Titel hinten an (Lasttest, Synthetisch.swift).
    public init(scanSchritt: Duration = .milliseconds(400), testmedien: [Testmedium] = [], zusaetzlich: [Eintrag] = []) {
        bestand = Dictionary(uniqueKeysWithValues: (Beispieldaten.titel + testmedien.map(\.titel) + zusaetzlich).map { ($0.id, $0) })
        reihenfolge = Beispieldaten.titel.map(\.id) + testmedien.map(\.titel.id) + zusaetzlich.map(\.id)
        dateien = Dictionary(uniqueKeysWithValues: (Beispieldaten.dateien + testmedien.map(\.datei)).map { ($0.id, $0) })
        quellen = Beispieldaten.quellen
        if let ordner = testmedien.first.map({ Pfad.ordner($0.pfad) }) {
            quellen.append(Testmedien.quelle(ordner, anzahl: testmedien.count))
        }
        geraete = Beispieldaten.geraete
        fortschritte = Dictionary(uniqueKeysWithValues: Beispieldaten.fortschritte.map { ($0.titelId, $0) })
        auftraege = Beispieldaten.auftraege
        self.scanSchritt = scanSchritt
        for m in testmedien {
            lokal[m.datei.id] = m.pfad
            testKapitel[m.datei.id] = m.kapitel
        }
    }

    /// Nur der Demo-Katalog (Demo.swift): keine Beispieldaten, keine Auftraege, eine Quelle.
    public init(scanSchritt: Duration = .milliseconds(400), demo: Demo) {
        bestand = Dictionary(uniqueKeysWithValues: demo.titel.map { ($0.id, $0) })
        reihenfolge = demo.titel.map(\.id)
        dateien = Dictionary(uniqueKeysWithValues: demo.dateien.map { ($0.id, $0) })
        quellen = [demo.quelle]
        geraete = []
        fortschritte = Dictionary(demo.fortschritte.map { ($0.titelId, $0) }, uniquingKeysWith: { a, _ in a })
        auftraege = []
        berichte = [:]
        self.scanSchritt = scanSchritt
        lokal = demo.lokal
        testKapitel = demo.kapitel
        posterOrdner = demo.posterOrdner
        kandidaten = demo.kandidaten
        bildNachweise = demo.bildNachweise
        posterGruende = demo.posterGruende
        hintergrundNachweise = demo.hintergrundNachweise
        gleicheGruppen = demo.gleiche
        kopplungRechte = demo.kopplungRechte
        servername = demo.name
    }

    /// PNG des Posters, wenn der Demo-Katalog eines hat; sonst wie am Server das Bild des zugeordneten Kandidaten.
    public func poster(_ id: String) -> Data? {
        guard let o = posterOrdner, bestand[id] != nil else { return nil }
        return FileManager.default.contents(atPath: Pfad.dazu(o, "\(id).png"))
            ?? vorschaubildPfad(id).flatMap { FileManager.default.contents(atPath: $0) }
            ?? posterKandidat(id).flatMap { FileManager.default.contents(atPath: $0.pfad) }
    }

    /// Demo-Katalog: Bild aus dem Film (am Server vom Umwandler, Auftrag `vorschaubild`) aus
    /// `<ordner>/vorschaubild/<titel-id>.png` (neben `poster/`, Querformat). Steht wie am Server nach dem Plakat und vor
    /// dem Kandidatenbild fuer das Poster, `bilder.poster_herkunft` ist dann `vorschaubild` (Server-Sitzung 64, Befund 19
    /// der App: ohne einen solchen Titel liess sich "Bild aus dem Film" im Client nicht pruefen).
    private func vorschaubildPfad(_ id: String) -> String? {
        guard let o = posterOrdner, bestand[id] != nil else { return nil }
        return Pfad.dazu(Pfad.dazu(Pfad.ordner(o), "vorschaubild"), "\(id).png")
    }

    /// Kandidat, dessen Bild fuer ein fehlendes Plakat steht (Regel des Servers seit Sitzung 60): nur bei `vorschlag`
    /// und `bestaetigt`, nur der Kandidat der Zuordnung (gleiche Wikidata-ID, ohne sie gleiche TMDB-ID), nur mit Bild.
    func posterKandidat(_ id: String) -> (kennung: String, pfad: String)? {
        guard let i = bestand[id]?.identitaet, i.status == .vorschlag || i.status == .bestaetigt else { return nil }
        let k = kandidaten[id]?.first { k in
            if let w = i.wikidataId { return k.wikidataId == w }
            if let t = i.tmdbId { return k.tmdbId == t }
            return false
        }
        guard let k, let kennung = Self.kandidatKennung(k), let p = kandidatBildPfad(kennung), FileManager.default.fileExists(atPath: p) else { return nil }
        return (kennung, p)
    }

    /// Demo-Katalog: Querformat-Bild aus `<ordner>/hintergrund/<titel-id>.png` (neben `poster/`).
    public func hintergrund(_ id: String) -> Data? {
        guard let p = hintergrundPfad(id) else { return nil }
        return FileManager.default.contents(atPath: p)
    }

    /// Demo-Katalog: <ordner>/logo/<titel-id>.png (Server-Sitzung 73, wie `GET /titel/{id}/bilder/logo` am Server).
    public func logo(_ id: String) -> Data? {
        guard let p = logoPfad(id) else { return nil }
        return FileManager.default.contents(atPath: p)
    }

    private func logoPfad(_ id: String) -> String? {
        guard let o = posterOrdner, bestand[id] != nil else { return nil }
        return Pfad.dazu(Pfad.dazu(Pfad.ordner(o), "logo"), "\(id).png")
    }

    private func hintergrundPfad(_ id: String) -> String? {
        guard let o = posterOrdner, bestand[id] != nil else { return nil }
        return Pfad.dazu(Pfad.dazu(Pfad.ordner(o), "hintergrund"), "\(id).png")
    }

    /// Kennung eines Kandidaten im Pfad wie am Server: die Wikidata-ID, sonst `tmdb-<id>`.
    static func kandidatKennung(_ k: PruefEintrag.Kandidat) -> String? { k.wikidataId ?? k.tmdbId.map { "tmdb-\($0)" } }

    /// Demo-Katalog: Bild eines Kandidaten aus `<ordner>/kandidaten/<kandidat>.png` (neben `poster/`).
    private func kandidatBildPfad(_ kennung: String) -> String? {
        guard let o = posterOrdner, !kennung.contains("/"), !kennung.hasPrefix(".") else { return nil }
        return Pfad.dazu(Pfad.dazu(Pfad.ordner(o), "kandidaten"), "\(kennung).png")
    }

    public enum KandidatBild: Sendable { case unbekannt, ohne, png(Data) }

    /// `GET /titel/{id}/kandidaten/{kandidat}/bild` (Server-Sitzung 54): nur Kandidaten des Titels.
    public func kandidatBild(_ titelID: String, _ kennung: String) -> KandidatBild {
        guard bestand[titelID] != nil, kandidaten[titelID]?.contains(where: { Self.kandidatKennung($0) == kennung }) == true else { return .unbekannt }
        return kandidatBildPfad(kennung).flatMap { FileManager.default.contents(atPath: $0) }.map(KandidatBild.png) ?? .ohne
    }

    /// Kandidaten mit `bild`, wenn die Demo eins hat und `katalog.json` keins nennt (wie am Server nur, wenn es eins gibt).
    func kandidatenMitBild(_ titelID: String) -> [PruefEintrag.Kandidat]? {
        kandidaten[titelID]?.map { k in
            var k = k
            if k.bild == nil, let kennung = Self.kandidatKennung(k), let p = kandidatBildPfad(kennung), FileManager.default.fileExists(atPath: p) {
                k.bild = "/api/v1/titel/\(titelID)/kandidaten/\(kennung)/bild"
            }
            return k
        }
    }

    /// Nur Bilder nennen, die es gibt (App-Sitzung: Poster ohne Demo-Ordner gab 404).
    func bilder(_ id: String) -> Titel.Bilder? {
        func da(_ p: String?) -> Bool { p.map { FileManager.default.fileExists(atPath: $0) } ?? false }
        let poster = posterOrdner.map { Pfad.dazu($0, "\(id).png") }
        var b = Titel.Bilder(hintergrund: da(hintergrundPfad(id)) ? "/api/v1/titel/\(id)/bilder/hintergrund" : nil)
        if b.hintergrund != nil { b.hintergrundNachweis = hintergrundNachweise[id]; b.hintergrundHerkunft = "abgleich" }
        if da(logoPfad(id)) { b.logo = "/api/v1/titel/\(id)/bilder/logo" }
        // Herkunft nur mit Poster; der Nachweis gehoert zum Kandidatenbild (das Plakat der Demo ist selbst gemalt)
        if da(poster) {
            b.poster = "/api/v1/titel/\(id)/bilder/poster"
            b.posterHerkunft = "abgleich"
        } else if da(vorschaubildPfad(id)) {
            b.poster = "/api/v1/titel/\(id)/bilder/poster"
            b.posterHerkunft = "vorschaubild"
            b.posterNachweis = BildNachweis(quelle: "umwandler")
        } else if let k = posterKandidat(id) {
            b.poster = "/api/v1/titel/\(id)/bilder/poster"
            b.posterHerkunft = "kandidat"
            b.posterNachweis = bildNachweise[k.kennung]
        } else if let g = posterGruende[id] {
            // wie am Server seit Sitzung 64: das Bild des Kandidaten taugt nicht als Poster
            b.posterGrund = g
        }
        return b.poster == nil && b.hintergrund == nil && b.posterGrund == nil && b.logo == nil ? nil : b
    }

    // MARK: Fortschritt (REST /fortschritt/{titel})

    public enum FortschrittErgebnis: Sendable {
        case gespeichert(Fortschritt), veraltet(Fortschritt), titelUnbekannt
    }

    public func fortschritt(_ titel: String) -> Fortschritt? { fortschritte[titel] }

    /// F3: Ein gespeicherter Stand mit juengerem `geaendert_am` gewinnt (409 mit `aktuell`).
    public func setzeFortschritt(_ titel: String, _ m: FortschrittMeldung, geraet: String?) -> FortschrittErgebnis {
        guard bestand[titel] != nil else { return .titelUnbekannt }
        if let alt = fortschritte[titel], alt.geaendertAm > m.geaendertAm { return .veraltet(alt) }
        let dauer = m.dauer ?? fortschritte[titel]?.dauer
        let f = Fortschritt(titelId: titel, dateiId: m.dateiId, position: max(0, m.position), dauer: dauer,
                            gesehen: m.gesehen ?? dauer.map { m.position >= 0.92 * $0 } ?? false, geaendertAm: m.geaendertAm, geraetId: geraet)
        fortschritte[titel] = f
        return .gespeichert(f)
    }

    public func loescheFortschritt(_ titel: String) { fortschritte[titel] = nil }

    /// Alle Staende, zuletzt geaendert zuerst (ISO-8601-Zeitpunkte sortieren als Text richtig)
    public func alleFortschritte() -> [Fortschritt] {
        fortschritte.values.sorted { ($0.geaendertAm, $0.titelId) > ($1.geaendertAm, $1.titelId) }
    }

    /// Pfad auf der Platte, wenn die Datei ein Testmedium ist; sonst liefert der Server ein festes Bytemuster.
    public func lokalerPfad(_ id: String) -> String? { lokal[id] }

    /// Kapitel: beim Testmedium aus dem Soll, sonst gleichmaessig ueber die Dauer (wie der Befehl `kapitel`).
    public func kapitel(_ id: String) -> [Kapitel]? {
        if let k = testKapitel[id] { return k }
        guard let d = dateien[id] else { return nil }
        let n = d.technik.kapitelAnzahl ?? 0, dauer = d.technik.dauer ?? 0
        return (0..<n).map { Kapitel(nummer: $0 + 1, start: (dauer / Double(n) * Double($0)).rounded(), titel: "Kapitel \($0 + 1)") }
    }

    public func beobachte(_ f: @escaping @Sendable ([String]) -> Void) { beobachter.append(f) }

    func geaendert(_ uris: [String]) { for b in beobachter { b(uris) } }

    func neueID(_ praefix: String) -> String {
        zaehler += 1
        return "\(praefix)-\(Self.ziffern(zaehler, 4))"
    }

    static func ziffern(_ n: Int, _ stellen: Int) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, stellen - s.count)) + s
    }

    // MARK: Lesen

    public var alleTitel: [Eintrag] { reihenfolge.compactMap { bestand[$0] } }

    func eintrag(_ id: String) throws -> Eintrag {
        guard let t = bestand[id] else { throw WerkzeugFehler("Titel \(id) gibt es nicht. Mit titel_suchen die ID ermitteln.") }
        return t
    }

    func fassungen(_ t: Eintrag) -> [Datei] { t.fassungen.compactMap { dateien[$0] } }

    func verfuegbar(_ t: Eintrag) -> Bool {
        !wirdKopiert.contains(t.id)
            && fassungen(t).contains { d in d.speicherorte.contains { so in so.erreichbar && quelle(so.quelleId)?.erreichbar == true } }
    }

    func quelle(_ id: String) -> Quelle? { quellen.first { $0.id == id } }

    func kurz(_ t: Eintrag, relevanz: Double? = nil, sprache: String = "de") -> TitelKurz {
        let i = t.identitaet
        var k = TitelKurz(id: t.id, art: t.art, titel: i.titel, originaltitel: i.originaltitel, jahr: jahr(t), status: i.status,
                          serie: i.serie, laufzeitSoll: i.laufzeitSoll, poster: bilder(t.id)?.poster,
                          tmdbId: i.tmdbId, relevanz: relevanz, verfuegbar: verfuegbar(t),
                          genres: genreAnzeige(t, sprache: sprache), laufzeit: laufzeit(t))
        let b = bilder(t.id)
        k.posterHerkunft = k.poster == nil ? nil : b?.posterHerkunft
        // wie am Server seit Sitzung 73: Querformat und Schriftzug fuer die Startseite
        k.hintergrund = b?.hintergrund
        k.hintergrundHerkunft = b?.hintergrundHerkunft
        k.logo = b?.logo
        k.umwandlung = umwandlung(t)
        if !k.verfuegbar { k.verfuegbarGrund = verfuegbarGrund(t) }
        return k
    }

    /// Wie beim Server: `wird_kopiert` (Titel in `wirdKopiert`), `quelle_nicht_erreichbar` (keine Quelle
    /// eines Speicherorts erreichbar), sonst `abbild_fehlt` (Quelle da, Speicherort nicht).
    func verfuegbarGrund(_ t: Eintrag) -> String {
        if wirdKopiert.contains(t.id) { return "wird_kopiert" }
        let orte = fassungen(t).flatMap(\.speicherorte)
        return orte.contains { quelle($0.quelleId)?.erreichbar == true } ? "abbild_fehlt" : "quelle_nicht_erreichbar"
    }

    /// Wie beim Server: DVD-Original (`iso`/`img` mit MPEG-2), umgewandelte Fassung (H.264) oder offener
    /// Auftrag `video_umwandeln` dieses Titels; nil ohne DVD-Fassung.
    func umwandlung(_ t: Eintrag) -> Umwandlungsstand? {
        let f = fassungen(t)
        if f.contains(where: { $0.rolle == .umwandlung && $0.technik.video?.codec == .h264 }) { return .fertig }
        let offen = auftraege.filter { $0.art == .videoUmwandeln && $0.titelId == t.id && [.wartet, .laeuft].contains($0.status) }
        if offen.contains(where: { $0.status == .laeuft }) { return .laeuft }
        if !offen.isEmpty { return .wartet }
        let dvd = f.contains { (d: Datei) -> Bool in
            guard d.rolle == .original, d.art == .iso || d.art == .img else { return false }
            return d.technik.video?.codec == .mpeg2
        }
        return dvd ? .moeglich : nil
    }

    func voll(_ t: Eintrag, sprache: String = "de") -> Titel {
        Titel(id: t.id, art: t.art, identitaet: t.identitaet, fassungen: fassungen(t),
              bilder: bilder(t.id), metadaten: metadaten(t, sprache: sprache), letztePruefung: letztePruefung(t.id))
    }

    // MARK: Suche

    static func normalisiere(_ s: String) -> String {
        ohneAkzente(s.lowercased())
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    /// Grundbuchstaben ohne Akzente fuer lateinische Schrift (statt `folding`, das es in
    /// FoundationEssentials nicht gibt). ß wird ss, kombinierende Zeichen (NFD) fallen weg.
    static let grundbuchstaben: [Character: String] = {
        let gruppen = ["a": "àáâãäåāăą", "c": "çćĉċč", "d": "ďđ", "e": "èéêëēĕėęě", "g": "ĝğġģ", "h": "ĥħ",
                       "i": "ìíîïĩīĭįı", "j": "ĵ", "k": "ķ", "l": "ĺļľŀł", "n": "ñńņňŉ", "o": "òóôõöøōŏő",
                       "r": "ŕŗř", "s": "śŝşšș", "t": "ţťŧț", "u": "ùúûüũūŭůűų", "w": "ŵ", "y": "ýÿŷ", "z": "źżž", "ss": "ß"]
        var t: [Character: String] = [:]
        for (grund, varianten) in gruppen { for v in varianten { t[v] = grund } }
        return t
    }()

    static func ohneAkzente(_ s: String) -> String {
        var ergebnis = ""
        for z in s {
            if let g = grundbuchstaben[z] { ergebnis += g; continue }
            // zerlegte Form: Grundbuchstabe plus kombinierende Zeichen U+0300...U+036F
            let skalare = z.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }
            ergebnis.unicodeScalars.append(contentsOf: skalare)
        }
        return ergebnis
    }

    /// Normalform eines Titels fuer die Suche (gemeinsam mit dem Server: `Titelsuche`, Server-Sitzung 30)
    /// und der Name fuer die Sortierung.
    struct Suchdaten: Sendable {
        var form: Titelsuche.Suchform
        var name: String
    }

    func suchdaten(_ t: Eintrag) -> Suchdaten {
        let i = t.identitaet
        let m = [t.metadaten, t.metadatenEn].compactMap { $0 }
        let schluessel = [i.titel, i.originaltitel ?? "", i.serie?.titel ?? "", i.serie?.folgentitel ?? "", jahr(t).map(String.init) ?? "",
                          i.serie.map { "\($0.staffel)/\($0.folge)" } ?? ""].joined(separator: "\u{1}")
        if let c = suchSpeicher[t.id], c.schluessel == schluessel { return c.daten }
        let folgentitel = ([i.serie?.folgentitel] + m.map(\.folgentitel)).compactMap { $0 }
        let d = Suchdaten(form: Titelsuche.Suchform(
            titel: i.titel, originaltitel: i.originaltitel, serie: i.serie?.titel,
            folgentitel: folgentitel.isEmpty ? nil : folgentitel.joined(separator: " "),
            staffel: i.serie?.staffel, folge: i.serie?.folge, jahr: jahr(t),
            besetzung: m.flatMap { $0.besetzung ?? [] }, regie: m.flatMap { $0.regie ?? [] },
            inhalt: m.flatMap { [$0.beschreibung, $0.inhalt].compactMap { $0 } }), name: Self.normalisiere(i.titel))
        suchSpeicher[t.id] = (schluessel, d)
        return d
    }

    /// `titel_suchen`: wie `GET /titel` mit Filtern, Seite ueber `nach` (alt `ab`) und `limit`.
    public func suche(_ e: W.TitelSuchenEingabe) throws -> W.TitelSuchenAusgabe {
        let f = try Self.filter(e)
        let alle = liste(suche: e.suche, status: e.status, art: e.art, filter: f)
        let ab = try e.erster(), limit = min(max(e.limit ?? 20, 1), 100)
        let seite = Array(alle.eintraege.dropFirst(ab).prefix(limit))
        return Suchergebnis(eintraege: seite, weiter: ab + limit < alle.eintraege.count ? "o\(ab + limit)" : nil, gesamt: alle.gesamt)
    }

    /// Filter aus den Werkzeug-Argumenten; ungueltige Werte als Werkzeugfehler.
    static func filter(_ e: W.TitelSuchenEingabe) throws -> TitelFilter {
        var f = TitelFilter(genre: e.genre, jahrVon: e.jahrVon, jahrBis: e.jahrBis, fsk: e.fsk, absteigend: e.absteigend ?? false)
        f.verfuegbar = e.verfuegbar
        if let s = e.sortierung {
            guard let o = TitelFilter.Sortierung(rawValue: s) else {
                throw WerkzeugFehler("sortierung: \(TitelFilter.Sortierung.allCases.map(\.rawValue).joined(separator: ", ")), nicht \(s).")
            }
            f.sortierung = o
        }
        if let v = e.jahrVon, let b = e.jahrBis, v > b { throw WerkzeugFehler("jahr_von (\(v)) liegt nach jahr_bis (\(b)).") }
        if let k = e.fsk, ![0, 6, 12, 16, 18].contains(k) { throw WerkzeugFehler("fsk: 0, 6, 12, 16 oder 18, nicht \(k).") }
        f.sprache = try sprache(e.sprache)
        return f
    }

    static func sprache(_ s: String?) throws -> String {
        guard let s else { return "de" }
        guard let k = TitelFilter.textsprache(s, acceptLanguage: nil) else { throw WerkzeugFehler("sprache: de oder en, nicht \(s).") }
        return k
    }

    // MARK: Pruefen

    public func pruefe(_ e: W.TitelPruefenEingabe) throws -> W.TitelPruefenAusgabe {
        let t = try eintrag(e.titelId)
        let i = t.identitaet
        let passend = i.belege.filter { $0.passt == true }.count
        let unpassend = i.belege.filter { $0.passt == false }.count
        let ohne = i.belege.filter { $0.passt == nil }.count
        var hinweise: [String] = []
        switch i.status {
        case .bestaetigt:
            hinweise.append(i.gesperrt ? "Bestaetigt und gesperrt (\(i.gesperrtVon ?? "?"), \(i.gesperrtAm ?? "?")). Scans aendern nichts mehr." : "Bestaetigt, aber nicht gesperrt.")
        case .vorschlag:
            hinweise.append(unpassend == 0 ? "Vorschlag, alle Belege passen: mit zuordnung_bestaetigen uebernehmen." : "Vorschlag mit \(unpassend) unpassenden Belegen: erst pruefen.")
        default:
            hinweise.append("Keine belastbare Identitaet. Mit zuordnung_setzen (tmdb_id oder titel/jahr) einen Vorschlag anlegen.")
        }
        for b in i.belege where b.passt == false {
            hinweise.append("Beleg \(b.feld) passt nicht: \(b.quelle) \(b.wert.jsonText()) gegen \(b.vergleichQuelle?.rawValue ?? "?") \(b.vergleichWert?.jsonText() ?? "?")")
        }
        if let soll = i.laufzeitSoll, let ist = fassungen(t).first?.technik.dauer, abs(soll - ist) > 180 {
            hinweise.append("Laufzeit weicht \(Int(abs(soll - ist) / 60)) min ab (Datei \(Int(ist / 60)) min, Soll \(Int(soll / 60)) min).")
        }
        for d in fassungen(t) {
            if let p = d.technik.playlist, let weitere = p.weitere, weitere > 0, t.art == .film {
                hinweise.append("\(d.id): \(weitere) weitere Playlists ueber 20 min; Hauptplaylist \(p.name) pruefen.")
            }
        }
        if !verfuegbar(t) { hinweise.append("Gerade keine Fassung erreichbar.") }
        var titel = try voll(t, sprache: try Self.sprache(e.sprache))
        // Wie GET /dateien/{id}/untertitel: Untertiteldateien als Spuren ab 10001
        for i in titel.fassungen.indices { titel.fassungen[i].technik.untertitel += untertitelDateien(titel.fassungen[i].id) }
        return W.TitelPruefenAusgabe(
            titel: titel, fortschritt: fortschritte[t.id],
            bewertung: W.Bewertung(status: i.status, passendeBelege: passend, unpassendeBelege: unpassend,
                                   belegeOhneVergleich: ohne, hinweise: hinweise))
    }

    public func offene(_ e: W.OffeneZuordnungenEingabe) -> W.OffeneZuordnungenAusgabe {
        let status = e.status ?? [.offen, .vorschlag]
        let liste = alleTitel.filter { status.contains($0.identitaet.status) }
            .sorted { a, b in
                let ra = a.identitaet.status == .offen ? 0 : 1, rb = b.identitaet.status == .offen ? 0 : 1
                if ra != rb { return ra < rb }
                return a.identitaet.belege.filter { $0.passt == false }.count > b.identitaet.belege.filter { $0.passt == false }.count
            }
        let eintraege = liste.prefix(e.limit ?? 50).map { t in
            PruefEintrag(titel: kurz(t), grund: grund(t), unpassendeBelege: t.identitaet.belege.filter { $0.passt == false }.count,
                         kandidaten: kandidatenMitBild(t.id), grundCode: grundMeldung(t).code, grundWerte: grundMeldung(t).werteOderNil)
        }
        let gleiche = gleicheFilme()
        return Pruefliste(eintraege: Array(eintraege), gesamt: liste.count, jeStatus: .init(
            offen: alleTitel.filter { $0.identitaet.status == .offen }.count,
            vorschlag: alleTitel.filter { $0.identitaet.status == .vorschlag }.count),
            gleicheFilme: gleiche.isEmpty ? nil : gleiche)
    }

    func grund(_ t: Eintrag) -> String { grundMeldung(t).text }

    /// Grund in der Pruefliste mit denselben Codes wie am Server (`grund_code`, Server-Sitzung 48); ohne Vertrauen,
    /// das rechnet nur die Zuordnung des Servers.
    func grundMeldung(_ t: Eintrag) -> Meldung {
        let i = t.identitaet
        switch i.status {
        case .offen:
            return Meldung(i.herkunft == .dateiname ? (i.jahr == nil ? "nur_dateiname_ohne_jahr" : "nur_dateiname") : "keine_identitaet")
        case .vorschlag:
            let u = i.belege.filter { $0.passt == false }.count
            return u > 0 ? Meldung("vorschlag_unpassend", ["anzahl": .ganz(u)])
                : Meldung("vorschlag_unbestaetigt", ["herkunft": .text(i.herkunft?.rawValue ?? "?")])
        default:
            return Meldung(i.status.rawValue)
        }
    }

    // MARK: Zuordnung

    /// `ereignis: false`: der Aufrufer zaehlt die Version selbst hoch (PUT mit weiteren Feldern, ein Ereignis).
    public func setzeZuordnung(_ a: W.ZuordnungSetzenEingabe, von: String, ereignis: Bool = true) throws -> W.ZuordnungAusgabe {
        let id = a.titelId
        var t = try eintrag(id)
        var i = t.identitaet
        if i.gesperrt && a.entsperren != true {
            throw WerkzeugFehler("Titel \(id) (\(i.titel)) ist bestaetigt und gesperrt (\(i.gesperrtVon ?? "?"), \(i.gesperrtAm ?? "?")). Zum Aendern entsperren: true mitsenden.")
        }
        guard a.tmdbId != nil || a.wikidataId != nil || a.titel != nil || a.jahr != nil || a.serie != nil else {
            throw WerkzeugFehler("Nichts zu setzen: tmdb_id, wikidata_id, titel, jahr oder serie angeben.")
        }
        var belege: [Beleg] = []
        if let tid = a.tmdbId {
            i.tmdbId = tid
            if let e = Beispieldaten.tmdb[tid] {
                if e.istSerie {
                    let s = a.serie ?? i.serie
                    guard let s else {
                        throw WerkzeugFehler("TMDB \(tid) ist eine Serie (\(e.titel)). Fuer eine Folge serie mit staffel und folge angeben.")
                    }
                    i.serie = SerienBezug(tmdbId: tid, wikidataId: s.wikidataId, titel: e.titel, staffel: s.staffel, folge: s.folge, folgentitel: s.folgentitel)
                    i.titel = a.titel ?? s.folgentitel ?? i.titel
                    t.art = .folge
                } else {
                    i.titel = a.titel ?? e.titel
                    i.originaltitel = e.originaltitel
                    i.jahr = a.jahr ?? e.jahr
                    i.laufzeitSoll = e.laufzeit
                    i.serie = nil
                    t.art = .film
                }
                let vergleich = e.istSerie ? (i.serie?.folgentitel ?? i.titel) : e.titel
                belege.append(Beleg(feld: .titel, quelle: .nutzer, wert: .text(i.titel), vergleichQuelle: .tmdb, vergleichWert: .text(vergleich),
                                    passt: Self.normalisiere(i.titel) == Self.normalisiere(vergleich)))
                if !e.istSerie {
                    belege.append(Beleg(feld: .jahr, quelle: .nutzer, wert: i.jahr.map { .ganz($0) } ?? .null, vergleichQuelle: .tmdb,
                                        vergleichWert: .ganz(e.jahr), passt: i.jahr == e.jahr))
                }
            } else {
                belege.append(Beleg(feld: .titel, quelle: .nutzer, wert: .text(a.titel ?? i.titel), vergleichQuelle: .tmdb,
                                    vergleichWert: .text("TMDB \(tid) nicht nachgeschlagen (Beispielserver ohne TMDB-Zugang)"), passt: nil))
            }
        }
        if let w = a.wikidataId { i.wikidataId = w }
        if a.tmdbId == nil {
            if let s = a.serie { i.serie = s; t.art = .folge }
            if let neu = a.titel { i.titel = neu }
            if let j = a.jahr { i.jahr = j }
            belege.append(Beleg(feld: .titel, quelle: .nutzer, wert: .text(i.titel), passt: nil))
        }
        if let ot = a.originaltitel { i.originaltitel = ot }
        // Laufzeit der Hauptfassung gegen Soll
        if let ist = fassungen(t).first?.technik.dauer {
            if let soll = i.laufzeitSoll {
                belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(ist), vergleichQuelle: .tmdb, vergleichWert: .zahl(soll),
                                    toleranz: 180, passt: abs(ist - soll) <= 180))
            } else {
                belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(ist), passt: nil))
            }
        }
        if let n = a.notiz { belege.append(Beleg(feld: .notiz, quelle: .nutzer, wert: .text(n), passt: nil)) }
        i.belege = belege
        i.status = .vorschlag
        i.herkunft = .nutzer
        i.gesperrt = false
        i.gesperrtAm = nil
        i.gesperrtVon = nil
        t.identitaet = i
        bestand[id] = t
        if ereignis {
            geaendert(uris(id))
            neueVersion(id)
        }
        return W.ZuordnungAusgabe(titelId: id, identitaet: i, hinweis: "Status ist vorschlag. Belege pruefen, dann zuordnung_bestaetigen.")
    }

    public func bestaetige(_ e: W.ZuordnungBestaetigenEingabe, von: String) throws -> W.ZuordnungAusgabe {
        let id = e.titelId
        let sperren = e.sperren ?? true
        var t = try eintrag(id)
        var i = t.identitaet
        if i.status == .offen {
            throw WerkzeugFehler("Titel \(id) (\(i.titel)) hat keine Identitaet zum Bestaetigen (Status offen). Erst zuordnung_setzen.")
        }
        let unpassend = i.belege.filter { $0.passt == false }
        if !unpassend.isEmpty && e.trotzWiderspruch != true {
            let liste = unpassend.map { "\($0.feld): \($0.wert.jsonText()) gegen \($0.vergleichWert?.jsonText() ?? "?")" }.joined(separator: "; ")
            throw WerkzeugFehler("\(unpassend.count) Belege passen nicht (\(liste)). Nur mit trotz_widerspruch: true bestaetigen.")
        }
        i.status = .bestaetigt
        i.gesperrt = sperren
        i.gesperrtAm = sperren ? jetzt() : nil
        i.gesperrtVon = sperren ? von : nil
        t.identitaet = i
        bestand[id] = t
        geaendert(uris(id))
        neueVersion(id)
        return W.ZuordnungAusgabe(titelId: id, identitaet: i)
    }

    func uris(_ id: String) -> [String] {
        let sidecars = (bestand[id]?.fassungen ?? []).map { "mediathek://dateien/\($0)/sidecar" }
        return ["mediathek://katalog", "mediathek://pruefliste", "mediathek://titel/\(id)"] + sidecars
    }

    // MARK: Quellen, Auftraege

    public func quellenListe() -> Liste<Quelle> { Liste(quellen) }

    /// `GET /quellen/{id}`: die Quelle mit `verwaiste_sidecars`.
    public func quelleEinzeln(_ id: String) -> Quelle? {
        guard var q = quellen.first(where: { $0.id == id }) else { return nil }
        q.verwaisteSidecars = verwaist[id] ?? []
        return q
    }

    /// `POST /quellen/{id}/aufraeumen` und MCP `quelle_aufraeumen`; nil: Quelle unbekannt. Im Beispiel
    /// haengt an keinem Titel Fortschritt (die verwaisten stehen nicht im Katalog).
    public func aufraeumen(_ id: String, probe: Bool) -> Aufraeumen? {
        guard quellen.contains(where: { $0.id == id }) else { return nil }
        let pfade = (verwaist[id] ?? []).map(\.pfad)
        if !probe { verwaist[id] = [] }
        let werte: [String: JSONWert] = ["verschoben": .ganz(pfade.count), "ziel": .text(".verwaist"), "titel": .ganz(0), "bleibt": .ganz(0)]
        return Aufraeumen(probe: probe, quelleId: id, ziel: ".verwaist", verschoben: pfade, titelEntfernt: [], bleibt: [],
                          meldung: Meldung(probe ? "aufraeumen_probe" : "aufraeumen", werte))
    }

    /// `GET /quellen/{id}/inhalt` und MCP `quelle_inhalt`: im Beispiel die Speicherorte der Quelle (mit
    /// Sidecar) und ihre verwaisten Sidecars, nach Pfad; nil: Quelle unbekannt. Cursor `s<n>` wie der Server.
    public func quelleInhalt(_ e: W.QuelleInhaltEingabe) -> Quelleninhalt? {
        guard let q = quelle(e.quelleId) else { return nil }
        var alle: [Quelleneintrag] = []
        for d in dateien.values {
            for o in d.speicherorte where o.quelleId == q.id {
                let art: Medienart = [.iso, .img, .bdmvOrdner, .videoTsOrdner].contains(d.art) ? .abbild : .video
                alle.append(Quelleneintrag(pfad: o.pfad, groesse: o.groesse ?? d.groesse ?? 0, geaendertAm: o.zuletztGesehen ?? jetzt(),
                                           medienart: art, dateiIds: [d.id], sidecar: "vorhanden"))
            }
        }
        for v in verwaist[q.id] ?? [] {
            alle.append(Quelleneintrag(pfad: v.pfad + ".mediathek.json", groesse: 0, geaendertAm: v.fehltSeit ?? jetzt(), medienart: .sonstige,
                                       sidecar: "verwaist", verfuegbarGrund: v.titel.contains(where: \.imKatalog) ? "abbild_fehlt" : nil))
        }
        // Mehrere Folgen in einem Abbild: ein Eintrag mit allen Fassungen
        var zusammen: [String: Quelleneintrag] = [:]
        for x in alle {
            if var da = zusammen[x.pfad] { da.dateiIds = (da.dateiIds ?? []) + (x.dateiIds ?? []); zusammen[x.pfad] = da } else { zusammen[x.pfad] = x }
        }
        let p = e.pfad.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let gefiltert = zusammen.values.sorted { $0.pfad < $1.pfad }.filter { x in
            (p == nil || x.pfad.hasPrefix(p!)) && (e.medienart?.contains(x.medienart) ?? true) && (e.sidecar == nil || x.sidecar == e.sidecar)
        }
        let ab = e.nach.flatMap { $0.first == "s" ? Int($0.dropFirst()) : nil } ?? 0
        let limit = e.limit ?? 50
        let seite = Array(gefiltert.dropFirst(ab).prefix(limit))
        return Liste(seite, weiter: ab + limit < gefiltert.count ? "s\(ab + limit)" : nil)
    }

    /// MCP `quelle_befunde` (wie `GET /quellen/{id}/befunde`): je verwaiste Sidecar ein Befund; Kandidaten sind
    /// Speicherorte aller Quellen mit gleichem Namen oder gleicher Groesse (ab 1 MiB), Regeln wie im Server.
    /// nil: Quelle unbekannt.
    public func befunde(_ id: String) -> Quellenbefunde? {
        guard quelle(id) != nil else { return nil }
        func name(_ p: String) -> String { p.split(separator: "/").last.map(String.init) ?? p }
        var orte: [(quelle: String, pfad: String, groesse: Int64, datei: String)] = []
        for d in dateien.values.sorted(by: { $0.id < $1.id }) {
            for o in d.speicherorte { orte.append((o.quelleId, o.pfad, o.groesse ?? d.groesse ?? 0, d.id)) }
        }
        let befunde = (verwaist[id] ?? []).map { v -> Quellenbefund in
            var treffer: [(Int, String, String, Int64, String, String)] = []
            for o in orte {
                if name(o.pfad) == name(v.pfad) {
                    let gleich = o.groesse == v.groesse
                    treffer.append((gleich ? 0 : 1, o.quelle, o.pfad, o.groesse, o.datei, gleich ? "name_und_groesse" : "name"))
                } else if let g = v.groesse, g >= 1 << 20, o.groesse == g {
                    treffer.append((2, o.quelle, o.pfad, o.groesse, o.datei, "groesse"))
                }
            }
            treffer.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
            let k = treffer.first.map { Quellenbefund.Kandidat(quelleId: $0.1, pfad: $0.2, groesse: $0.3, passt: $0.5, dateiIds: [$0.4]) }
            let haengen = v.titel.filter { !($0.haengt ?? []).isEmpty }
            let vorschlag: String, m: Meldung
            if let k {
                let wo: JSONWert = .text(k.quelleId + ":" + k.pfad)
                (vorschlag, m) = k.passt == "name_und_groesse"
                    ? ("verschieben", Meldung("befund_verschieben", ["kandidat": wo, "pfad": .text(v.pfad)]))
                    : ("neu_rechnen", Meldung("befund_neu_rechnen", ["kandidat": wo, "passt": .text(k.passt)]))
            } else if !haengen.isEmpty {
                (vorschlag, m) = ("behalten", Meldung("befund_behalten", ["titel_ids": .text(haengen.map(\.id).joined(separator: ", ")),
                                                                         "haengt": .text(Set(haengen.flatMap { $0.haengt ?? [] }).sorted().joined(separator: ", "))]))
            } else {
                (vorschlag, m) = ("sidecar_verwaisen", Meldung("befund_sidecar_verwaisen", ["ziel": .text(".verwaist")]))
            }
            return Quellenbefund(pfad: v.pfad, grund: v.titel.contains(where: \.imKatalog) ? "abbild_fehlt" : "sidecar_verwaist", art: v.art,
                                 groesse: v.groesse, fehltSeit: v.fehltSeit, titel: v.titel, kandidat: k, kandidaten: treffer.count,
                                 vorschlag: vorschlag, meldung: m)
        }
        return Quellenbefunde(quelleId: id, gelesenAm: jetzt(), befunde: befunde.sorted { $0.pfad < $1.pfad })
    }

    public func legeScanAn(_ e: W.QuelleScannenEingabe) throws -> Auftrag {
        guard let q = quelle(e.quelleId) else {
            throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht. Vorhanden: \(quellen.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
        }
        guard q.erreichbar else { throw WerkzeugFehler("Quelle \(q.name) ist nicht erreichbar.") }
        if let laufend = auftraege.first(where: { $0.quelleId == e.quelleId && $0.art == .scan && ($0.status == .laeuft || $0.status == .wartet) }) {
            throw WerkzeugFehler("Fuer \(q.name) laeuft schon ein Scan (\(laufend.id)).")
        }
        let a = Auftrag(id: neueID("auf"), art: .scan, status: .laeuft, quelleId: e.quelleId,
                        parameter: e.pfad.map { ["pfad": .text($0)] }, fortschritt: 0, meldung: "Scan begonnen",
                        angelegtAm: jetzt(), begonnenAm: jetzt())
        auftraege.insert(a, at: 0)
        return a
    }

    func aktualisiere(_ id: String, _ f: (inout Auftrag) -> Void) -> Auftrag? {
        guard let i = auftraege.firstIndex(where: { $0.id == id }) else { return nil }
        f(&auftraege[i])
        return auftraege[i]
    }

    /// Simulierter Scan: geht die Dateien der Quelle durch, meldet Fortschritt.
    public func scanne(_ auftragID: String, melde: FortschrittMelder?) async -> Auftrag? {
        guard let a = auftraege.first(where: { $0.id == auftragID }), let qid = a.quelleId else { return nil }
        let pfad = a.parameter?["pfad"]?.text
        let betroffen = dateien.values.filter { d in d.speicherorte.contains { $0.quelleId == qid && (pfad == nil || $0.pfad.hasPrefix(pfad!)) } }
            .sorted { $0.id < $1.id }
        let gesamt = Double(max(betroffen.count, 1))
        for (n, d) in betroffen.enumerated() {
            await melde?(Double(n), gesamt, "Lese \(d.speicherorte.first?.pfad ?? d.id)")
            if scanSchritt > .zero { try? await Task.sleep(for: scanSchritt) }
            _ = aktualisiere(auftragID) { $0.fortschritt = Double(n + 1) / gesamt }
        }
        await melde?(gesamt, gesamt, "fertig")
        let jetztZeit = jetzt()
        if let i = quellen.firstIndex(where: { $0.id == qid }) { quellen[i].zuletztGescannt = jetztZeit }
        let fertig = aktualisiere(auftragID) {
            $0.status = .fertig
            $0.fortschritt = 1
            $0.beendetAm = jetztZeit
            $0.meldung = "\(betroffen.count) Dateien geprueft, 0 neu, 0 geaendert, 0 entfernt"
        }
        geaendert(["mediathek://quellen", "mediathek://auftraege"])
        return fertig
    }

    public func legeAuftragAn(_ e: W.AuftragAnlegenEingabe) throws -> Auftrag { try legeAuftragAnOderVorhanden(e).auftrag }

    /// Wie `POST /auftraege`: `neu` false, wenn ein gleicher offen ist (dann `200` mit ihm statt `201`).
    public func legeAuftragAnOderVorhanden(_ e: W.AuftragAnlegenEingabe) throws -> (auftrag: Auftrag, neu: Bool) {
        var datei = e.dateiId
        var parameter = e.parameter
        switch e.art {
        case .umwandlung:
            if datei == nil, let tid = e.titelId {
                datei = fassungen(try eintrag(tid)).first(where: { $0.rolle == .original })?.id
            }
            guard let d = datei, dateien[d] != nil else { throw WerkzeugFehler("Fuer eine Umwandlung titel_id oder datei_id angeben.") }
        case .import:
            guard e.parameter?["format"]?.text != nil, e.parameter?["pfad"]?.text != nil else {
                throw WerkzeugFehler("Import braucht parameter.format (bestand_csv, nfo, jellyfin) und parameter.pfad.")
            }
        case .anreicherung, .pruefsumme:
            if let tid = e.titelId { _ = try eintrag(tid) }
        case .untertitelErkennen:
            // wie am Server nur mit datei_id einer Datei, die selbst die Fassung ist
            guard let d = e.dateiId.flatMap({ dateien[$0] }) else {
                throw e.dateiId == nil ? ungueltig("datei_id", Meldung("datei_oder_titel"))
                    : ungueltig("datei_id", Meldung("gibt_es_nicht", ["id": .text(e.dateiId!)]))
            }
            parameter = try erkennenParameter(d, e.parameter)
            if let offen = offenesErkennen(d.id, spur: parameter?["spur"]?.ganz) { return (offen, false) }
        case .glaetten, .tonUmwandeln, .videoUmwandeln:
            if datei == nil, let tid = e.titelId {
                datei = fassungen(try eintrag(tid)).first(where: { $0.rolle == .original })?.id
            }
            guard let d = datei.flatMap({ dateien[$0] }) else {
                throw datei == nil && e.titelId == nil ? ungueltig("datei_id", Meldung("datei_oder_titel"))
                    : ungueltig(e.dateiId != nil ? "datei_id" : "titel_id", Meldung("gibt_es_nicht", ["id": .text(datei ?? e.titelId ?? "")]))
            }
            if e.art == .glaetten {
                try pruefeGlaetten(d, e.ziel, erneuern: e.parameter?["erneuern"]?.bool == true)
            } else if e.art == .videoUmwandeln {
                parameter = try videoParameter(d, e.parameter)
            } else {
                try pruefeTon(d, e.ziel)
            }
        default:
            throw WerkzeugFehler("Auftragsart \(e.art) geht hier nicht (Scans ueber quelle_scannen).")
        }
        var ziel = e.ziel
        switch e.art {
        case .umwandlung: ziel = e.ziel ?? Umwandlungsziel(container: .mp4, video: .hevc, audio: .eac3)
        case .glaetten:
            if var z = ziel {
                z.container = z.container ?? .mp4
                z.video = z.video ?? .hevc
                ziel = z
            }
        case .videoUmwandeln: ziel = Umwandlungsziel(container: .mkv, video: .h264)
        default: break
        }
        let umwandler: Set<AuftragArt> = [.umwandlung, .glaetten, .tonUmwandeln, .videoUmwandeln, .untertitelErkennen]
        // Wartemeldung mit Code wie am Server (wartet_auf_umwandler)
        let warten = Meldung("wartet_auf_umwandler")
        var a = Auftrag(id: neueID("auf"), art: e.art, status: .wartet, titelId: e.titelId ?? datei.flatMap { dateien[$0]?.titelId },
                        dateiId: datei, ziel: ziel, parameter: parameter, fortschritt: 0,
                        meldung: umwandler.contains(e.art) ? warten.text : "Wartet",
                        angelegtAm: jetzt())
        if umwandler.contains(e.art) { a.meldungCode = warten.code }
        auftraege.insert(a, at: 0)
        geaendert(["mediathek://auftraege"])
        melde(.auftragGeaendert, ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue)])
        if a.art == .untertitelErkennen, umwandlerDemo?.tesseract == true {
            let id = a.id
            Task { await self.erkenneSimuliert(id) }
        }
        return (a, true)
    }

    /// `auftraege_anlegen` wie am Server (`POST /auftraege/stapel`): je Titel oder je Folge einer Serie
    /// (Spielreihenfolge) ein Auftrag; offene gleiche Auftraege nicht doppelt, bei `video_umwandeln`
    /// Titel mit umgewandelter Fassung oder ohne DVD in `abgelehnt`.
    public func stapelAnlegen(_ s: AuftragsStapel) throws -> StapelErgebnis {
        let arten: [AuftragArt] = [.glaetten, .tonUmwandeln, .videoUmwandeln]
        guard arten.contains(s.art) else {
            throw ungueltig("art", Meldung("auftrag_art_server", ["arten": .liste(arten.map { .text($0.rawValue) })]))
        }
        let liste = s.titelIds ?? []
        guard liste.isEmpty != (s.serieId == nil) else { throw ungueltig("titel_ids", Meldung("stapel_titel_oder_serie")) }
        if s.staffel != nil, s.serieId == nil { throw ungueltig("staffel", Meldung("staffel_ohne_serie")) }
        guard liste.count <= 500 else { throw ungueltig("titel_ids", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])) }
        var titel = liste
        if let serie = s.serieId {
            guard let f = serienFolgen(serie) else { throw fehler(404, .nichtGefunden, Meldung("serie_unbekannt", ["serie_id": .text(serie)])) }
            titel = f.filter { s.staffel == nil || $0.serie?.staffel == s.staffel }.map(\.id)
        }
        var r = StapelErgebnis(eintraege: [], neu: 0, abgelehnt: [])
        var gesehen = Set<String>()
        func ablehnen(_ id: String, _ m: Meldung) {
            r.abgelehnt.append(.init(titelId: id, grund: m.text, grundCode: m.code, grundWerte: m.werteOderNil))
        }
        for id in titel where gesehen.insert(id).inserted {
            guard let t = bestand[id] else { ablehnen(id, Meldung("titel_unbekannt", ["titel_id": .text(id)])); continue }
            if s.art == .videoUmwandeln {
                switch umwandlung(t) {
                case .fertig: ablehnen(id, Meldung("schon_umgewandelt", ["titel_id": .text(id)])); continue
                case nil: ablehnen(id, Meldung("video_umwandeln_nur_dvd")); continue
                default: break
                }
            }
            if let offen = auftraege.first(where: { $0.art == s.art && $0.titelId == id && [.wartet, .laeuft].contains($0.status) }) {
                r.eintraege.append(offen); continue
            }
            do {
                r.eintraege.append(try legeAuftragAn(W.AuftragAnlegenEingabe(art: s.art, titelId: id, ziel: s.ziel, parameter: s.parameter)))
                r.neu += 1
            } catch let f as WerkzeugFehler {
                r.abgelehnt.append(.init(titelId: id, grund: f.meldung))
            }
        }
        return r
    }

    /// `dvds_einreihen` wie am Server (`POST /auftraege/einreihen`): Filme nach Jahr (neuere zuerst), dann
    /// Serien nach Name Staffel fuer Staffel; eine Staffel wird an der Grenze nicht geteilt. Der Beispielserver
    /// kennt keinen Fortschritt je Profil fuer die Reihenfolge und hat kein Nachtfenster.
    public func einreihen(_ e: Einreihen) throws -> Einreihung {
        let grenze = e.grenze ?? Einreihen.grenzeStandard
        guard (1...Einreihen.grenzeHoechstens).contains(grenze) else {
            throw ungueltig("grenze", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(Einreihen.grenzeHoechstens)]))
        }
        let moeglich = bestand.values.filter { umwandlung($0) == .moeglich }
        let filme = moeglich.filter { $0.identitaet.serie == nil }.sorted {
            ($0.identitaet.jahr ?? Int.min, $1.identitaet.titel, $1.id) > ($1.identitaet.jahr ?? Int.min, $0.identitaet.titel, $0.id)
        }
        let folgen = moeglich.filter { $0.identitaet.serie != nil }.sorted {
            let a = $0.identitaet.serie!, b = $1.identitaet.serie!
            return (a.titel.lowercased(), a.staffel, a.folge, $0.id) < (b.titel.lowercased(), b.staffel, b.folge, $1.id)
        }
        var auswahl = Array(filme.prefix(grenze))
        var i = 0
        while i < folgen.count, auswahl.count < grenze {
            let s = folgen[i].identitaet.serie!
            let block = folgen[i...].prefix { $0.identitaet.serie!.titel == s.titel && $0.identitaet.serie!.staffel == s.staffel }
            if block.count <= grenze - auswahl.count { auswahl += block } else {
                if auswahl.isEmpty { auswahl += block.prefix(grenze) }
                break
            }
            i += block.count
        }
        let probe = e.probe == true
        var eintraege = auswahl.map { t in
            Einreihung.Eintrag(titelId: t.id, titel: t.identitaet.titel, jahr: t.identitaet.jahr, serieId: t.identitaet.serie?.id,
                               staffel: t.identitaet.serie?.staffel, folge: t.identitaet.serie?.folge,
                               dauer: fassungen(t).first { $0.rolle == .original }?.technik.dauer)
        }
        var neu = auswahl.count, abgelehnt: [StapelErgebnis.Ablehnung] = []
        if !probe, !auswahl.isEmpty {
            let r = try stapelAnlegen(AuftragsStapel(art: .videoUmwandeln, titelIds: eintraege.map(\.titelId), parameter: e.parameter))
            for k in eintraege.indices {
                let a = r.eintraege.first { $0.titelId == eintraege[k].titelId }
                eintraege[k].auftragId = a?.id
                eintraege[k].platz = a.map(mitPlatz)?.platz
            }
            neu = r.neu
            abgelehnt = r.abgelehnt
            eintraege.removeAll { t in abgelehnt.contains { $0.titelId == t.titelId } }
        }
        let anzahlFilme = eintraege.filter { $0.serieId == nil }.count
        let dauer = eintraege.compactMap(\.dauer).reduce(0, +)
        let uebrig = moeglich.count - neu
        // Wie der Server: DVD-Titel ohne umwandlung moeglich mit Grund (der Beispielkatalog hat keine
        // verschobenen Abbilder und keine Hardlinks)
        var uebersprungen: [Einreihung.Uebersprungen] = []
        for t in bestand.values.sorted(by: { $0.id < $1.id }) {
            let dvd = fassungen(t).contains { $0.rolle == .original && ($0.art == .iso || $0.art == .img) }
            switch umwandlung(t) {
            case .fertig? where dvd: uebersprungen.append(.init(titelId: t.id, grund: Meldung("schon_umgewandelt", ["titel_id": .text(t.id)])))
            case let s? where dvd && (s == .wartet || s == .laeuft):
                if let a = auftraege.first(where: { $0.art == .videoUmwandeln && $0.titelId == t.id && $0.status.rawValue == s.rawValue }) {
                    uebersprungen.append(.init(titelId: t.id, grund: Meldung("uebersprungen_auftrag_offen", ["auftrag_id": .text(a.id), "status": .text(s.rawValue)])))
                }
            default: break
            }
        }
        return Einreihung(probe: probe, moeglich: moeglich.count, neu: neu, uebrig: uebrig, filme: anzahlFilme, folgen: eintraege.count - anzahlFilme,
                          dauer: dauer, titel: eintraege, abgelehnt: abgelehnt, uebersprungen: uebersprungen.isEmpty ? nil : uebersprungen,
                          meldung: Einreihung.zusammenfassung(probe: probe, neu: neu, filme: anzahlFilme, folgen: eintraege.count - anzahlFilme,
                                                              uebrig: uebrig, dauer: dauer))
    }

    public func auftragsListe() -> Liste<Auftrag> { Liste(auftraege) }

    // MARK: Geraete und Wiedergabe

    public func geraeteListe() -> Liste<Geraet> { Liste(geraete) }

    func geraetIndex(_ bezeichner: String) throws -> Int {
        let b = Self.normalisiere(bezeichner)
        if let i = geraete.firstIndex(where: { $0.id == bezeichner || Self.normalisiere($0.name) == b }) { return i }
        throw WerkzeugFehler("Geraet \"\(bezeichner)\" unbekannt. Vorhanden: \(geraete.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")).")
    }

    /// Aushandeln mit den gespeicherten Faehigkeiten eines Geraets (Sprachen de, en).
    public func handleAus(titelID: String, geraetID: String) throws -> AushandelnAntwort {
        let g = geraete[try geraetIndex(geraetID)]
        guard let f = g.faehigkeiten else { throw WerkzeugFehler("\(g.name) hat keine Faehigkeiten gemeldet.") }
        return try handleAus(titelID: titelID, faehigkeiten: f, sprachen: ["ger", "eng"])
    }

    /// Faehigkeitsabgleich nach openapi.yaml /wiedergabe/aushandeln, mit `faehigkeiten.regeln`.
    /// `bildrate`: gewuenschte Bildrate (sonst bei `bildrate_glaettung: vorab` `bildrate_max`).
    public func handleAus(titelID: String, faehigkeiten f: Faehigkeiten, sprachen: [String], nurDatei: String? = nil,
                          bildrate: Double? = nil) throws -> AushandelnAntwort {
        // Sprachcodes in jeder Form (de, deu, de-DE) auf ISO 639-2/B wie in den Spuren.
        var sprachen = sprachen.compactMap(Sprachcode.normalisiere)
        sprachen = sprachen.enumerated().filter { i, s in !sprachen[..<i].contains(s) }.map(\.1)
        let t = try eintrag(titelID)
        var angebote: [(Int, Angebot)] = []
        var abgelehnt: [AushandelnAntwort.Ablehnung] = []
        // Tondateien aus ton_umwandeln sind keine Fassung, nur Spurquelle (siehe fremdeSpuren).
        for d in fassungen(t) where (nurDatei == nil || d.id == nurDatei) && !Self.istTondatei(d) {
            var gruende: [Grund] = []
            var einschraenkungen: [Grund] = []
            let tech = d.technik
            let erreichbar = d.speicherorte.first { so in so.erreichbar && quelle(so.quelleId)?.erreichbar == true }
            if erreichbar == nil { gruende.append(Grund(code: .quelleOffline, text: "Kein Speicherort erreichbar")) }

            // Container -> Art des Angebots
            var art: AngebotArt = .original
            var weg: Abspielweg = .range
            var container = tech.container
            let codec = tech.video?.codec
            if d.art == .bdmvOrdner || d.art == .videoTsOrdner {
                // Disc-Ordner (Testmedien): immer ueber /inhalt, eine Datei als Ganzes gibt es nicht.
                guard f.container.contains(tech.container) else {
                    gruende.append(Grund(code: .container, text: "Disc-Ordner mit \(tech.container) kann das Geraet nicht lesen"))
                    abgelehnt.append(.init(dateiId: d.id, gruende: gruende))
                    continue
                }
                art = .abbildInhalt
            } else if !f.container.contains(tech.container) {
                let innen: Container = tech.container == .iso ? .mpegPs : .m2ts
                if (tech.container == .img || tech.container == .iso) && f.container.contains(innen) {
                    art = .abbildInhalt
                    container = innen
                } else if f.container.contains(.hls) && codec != .mpeg2 && codec != .vc1 {
                    art = .remux
                    weg = .hls
                    container = .hls
                } else {
                    gruende.append(Grund(code: .container, text: "Container \(tech.container) kann das Geraet nicht lesen"))
                }
            }
            // Regeln fuer dieses Angebot (Container nach Art, Video und Aufloesung der Fassung)
            let w = f.wirksam(fuer: Angebotsmerkmale(container: container, video: codec,
                                                     breite: tech.video?.breite, hoehe: tech.video?.hoehe))
            let e = w.faehigkeiten
            let eHDR = e.hdr ?? [], eUntertitel = e.untertitel ?? []
            if let codec, !e.video.contains(codec) {
                gruende.append(w.grund(.videoCodec, "\(Self.codecName(codec.rawValue)) kann dieses Geraet nicht dekodieren",
                                       regel: w.regel(video: codec)))
            }
            if let max = e.maxAufloesung, let v = tech.video, v.breite > max.breite || v.hoehe > max.hoehe {
                gruende.append(Grund(code: .aufloesung, text: "\(v.breite)x\(v.hoehe) ueber \(max.breite)x\(max.hoehe)"))
            }
            // HDR: bestes Format der Fassung, das das Angebot zeigen kann
            let hdr = tech.video?.hdr ?? [.sdr]
            let vorrang: [HDR] = [.dv5, .dv7, .dv8, .hdr10plus, .hdr10, .hlg, .sdr]
            var hdrEffektiv: HDR = .sdr
            if let passend = vorrang.first(where: { hdr.contains($0) && (eHDR.contains($0) || $0 == .sdr) }) {
                hdrEffektiv = passend
                // besseres Format in der Datei, das hier nicht geht: Rueckfall melden
                if let besser = vorrang.prefix(while: { $0 != passend }).first(where: hdr.contains) {
                    einschraenkungen.append(w.grund(.hdrRueckfall, "\(Self.hdrName(besser)) wird als \(Self.hdrName(passend)) gezeigt",
                                                    regel: w.regel(hdr: besser)))
                }
            } else {
                let regel = hdr.lazy.compactMap { w.regel(hdr: $0) }.first
                gruende.append(w.grund(.hdr, "HDR-Format \(hdr.map(\.rawValue).joined(separator: "/")) nicht darstellbar", regel: regel))
            }
            // Geglaettete Fassung: Dolby Vision des Originals ist verloren, wenn der Client es koennte
            if d.herkunft == .umwandler, let o = d.abgeleitetVon.flatMap({ dateien[$0] }),
               let dv = (o.technik.video?.hdr ?? []).first(where: { $0.rawValue.hasPrefix("dv") && eHDR.contains($0) }) {
                einschraenkungen.append(Grund(code: .hdrRueckfall, text: "\(Self.hdrName(dv)) nur im Original"))
            }
            // Bildrate ueber dem, was das Geraet ausgibt
            if let fb = tech.video?.bildrate, let bmax = f.bildrateMax, fb > bmax + 0.01 {
                gruende.append(Grund(code: .bildrate, text: "\(Self.zahl(fb)) Bilder/s ueber \(Self.zahl(bmax)) (bildrate_max)"))
            }
            // Audio
            let alle = e.audio + (e.audioDurchreichen ?? [])
            var audio: [Angebot.Audio] = []
            for s in tech.audio {
                if alle.contains(s.codec) {
                    audio.append(.init(spur: s.spur, codec: s.codec, sprache: s.sprache, ueberKern: false))
                } else if let k = s.kern, alle.contains(k) {
                    audio.append(.init(spur: s.spur, codec: k, sprache: s.sprache, ueberKern: true))
                    einschraenkungen.append(w.grund(.audioNurKern, "Spur \(s.spur) (\(Self.codecName(s.codec.rawValue)), \(s.sprache ?? "?")) nur als \(Self.codecName(k.rawValue))-Kern",
                                                    regel: w.regel(audio: s.codec)))
                } else {
                    einschraenkungen.append(w.grund(.audioCodec, "Spur \(s.spur) (\(Self.codecName(s.codec.rawValue)), \(s.sprache ?? "?")) nicht abspielbar",
                                                    regel: w.regel(audio: s.codec)))
                }
            }
            // Fehlende Sprachen aus dem Original oder einer Tondatei (gleiche Zeitbasis)
            audio += fremdeSpuren(d, vorhanden: audio, sprachen: sprachen, codecs: alle)
            if audio.isEmpty {
                // Hat eine Regel Spuren ausgeschlossen, nennt der Ablehnungsgrund sie (Grund.regel).
                let regel = tech.audio.lazy.compactMap { w.regel(audio: $0.codec) }.first
                gruende.append(w.grund(.audioCodec, "Keine Audiospur abspielbar", regel: regel))
            }
            if !sprachen.isEmpty, !audio.contains(where: { sprachen.contains($0.sprache ?? "") }) {
                einschraenkungen.append(Grund(code: .sprache, text: "Keine Tonspur in \(sprachen.joined(separator: "/")) abspielbar"))
            }
            // Bitrate: Client-Grenze (nach Regeln) und gemessene Leitung zur Quelle
            if let so = erreichbar, let bitrate = tech.bitrate {
                let leitung = quelle(so.quelleId)?.bandbreite?.first?.bitProS ?? Int.max
                let grenze = min(e.maxBitrate ?? Int.max, leitung)
                if bitrate > grenze {
                    let wo = leitung < (e.maxBitrate ?? Int.max) ? "Leitung zu \(quelle(so.quelleId)?.name ?? so.quelleId)" : "Geraet"
                    gruende.append(w.grund(.bitrate, "Bitrate \(bitrate / 1_000_000) Mbit/s ueber \(grenze / 1_000_000) Mbit/s (\(wo))",
                                           regel: wo == "Geraet" ? w.regelBitrate() : nil))
                }
            }
            // Untertitel: eingebettet, wenn das Angebot das Format kann, sonst Bild-Zeitplan oder WebVTT
            var uts: [Angebot.Untertitel] = []
            for u in tech.untertitel {
                if eUntertitel.contains(u.format) {
                    uts.append(.init(spur: u.spur, sprache: u.sprache, weg: .eingebettet))
                    continue
                }
                if u.angeboten?.contains(.bilder) == true { uts.append(.init(spur: u.spur, sprache: u.sprache, weg: .bilder)) }
                else if u.angeboten?.contains(.webvtt) == true { uts.append(.init(spur: u.spur, sprache: u.sprache, weg: .webvtt)) }
                if let r = w.regel(untertitel: u.format) {
                    einschraenkungen.append(w.grund(.untertitel, "Untertitel Spur \(u.spur) (\(u.format)) nicht eingebettet", regel: r))
                }
            }
            // Untertiteldateien neben dem Film (ab 10001): im HLS und bei WebVTT als WebVTT, sonst im Original, wenn der
            // Client das Format kann; ohne beides fehlen sie ohne Einschraenkung (wie am Server)
            for u in untertitelDateien(d.id) {
                let weg: UntertitelWeg? = art == .remux || eUntertitel.contains(.webvtt) ? .webvtt : eUntertitel.contains(u.format) ? .datei : nil
                if let weg {
                    uts.append(.init(spur: u.spur, sprache: u.sprache, weg: weg, erzwungen: u.erzwungen == true ? true : nil,
                                     sdh: u.sdh == true ? true : nil, datei: u.datei))
                }
            }

            if !gruende.isEmpty {
                abgelehnt.append(.init(dateiId: d.id, gruende: gruende))
                continue
            }
            let url: String
            switch art {
            case .abbildInhalt where d.art == .videoTsOrdner: url = "/api/v1/dateien/\(d.id)/inhalt/VIDEO_TS%2FVTS_01_1.VOB?zugang=z1_beispiel"
            case .abbildInhalt: url = "/api/v1/dateien/\(d.id)/inhalt/BDMV%2FSTREAM%2F\(Self.ziffern(tech.playlist?.nummer ?? 0, 5)).m2ts?zugang=z1_beispiel"
            case .remux: url = "/api/v1/dateien/\(d.id)/hls/master.m3u8?zugang=z1_beispiel"
            default: url = "/api/v1/dateien/\(d.id)/stream?zugang=z1_beispiel"
            }
            let endArt: AngebotArt = d.rolle == .umwandlung ? .umwandlung : art
            let rangArt: [AngebotArt: Int] = [.original: 0, .abbildInhalt: 1, .remux: 2, .umwandlung: 3]
            let gewicht = (rangArt[endArt] ?? 9) * 10 + (einschraenkungen.isEmpty ? 0 : 1)
            angebote.append((gewicht, Angebot(
                rang: 0, art: endArt, dateiId: d.id, speicherortId: erreichbar!.id, url: url, protokoll: weg,
                container: container, videoCodec: codec, hdrEffektiv: hdrEffektiv, audio: audio, untertitel: uts,
                bitrate: tech.bitrate, bildrate: tech.video?.bildrate, eignung: einschraenkungen.isEmpty ? .voll : .eingeschraenkt,
                einschraenkungen: einschraenkungen, playlist: tech.playlist?.nummer)))
        }
        // Glaettung vorab: passendste geglaettete Fassung (hoechste Bildrate bis zum Wunsch) vor das Original
        let wunsch = bildrate ?? (f.bildrateGlaettung == .vorab ? f.bildrateMax : nil)
        var geglaettet: String?
        if f.bildrateGlaettung == .vorab, let wunsch {
            let kandidaten = angebote.indices.filter { i in
                let a = angebote[i].1
                return dateien[a.dateiId]?.herkunft == .umwandler && (a.bildrate ?? 0) <= wunsch + 0.01 && (a.bildrate ?? 0) > 30
            }
            if let beste = kandidaten.max(by: { (angebote[$0].1.bildrate ?? 0) < (angebote[$1].1.bildrate ?? 0) }) {
                angebote[beste].0 = -10 + (angebote[beste].1.einschraenkungen?.isEmpty == false ? 1 : 0)
                geglaettet = angebote[beste].1.dateiId
            }
        }
        angebote.sort { $0.0 < $1.0 }
        let liste = angebote.enumerated().map { n, a in
            var x = a.1
            x.rang = n + 1
            return x
        }
        var antwort = AushandelnAntwort(titelId: titelID, angebote: liste, abgelehnt: abgelehnt)
        if f.bildrateGlaettung == .vorab, geglaettet == nil, nurDatei == nil,
           let o = liste.first(where: { $0.art == .original || $0.art == .abbildInhalt }).flatMap({ dateien[$0.dateiId] }),
           Self.glaettbar(o), let quellrate = o.technik.video?.bildrate, quellrate < (wunsch ?? 59.94) - 0.5 {
            let ziel = Self.zielBildrate(quelle: quellrate, hoechstens: wunsch ?? 59.94)
            antwort.vorschlag = .init(aktion: .glaettenAnfordern,
                                      text: "Keine geglaettete Fassung. Vorab auf \(Self.zahl(ziel)) Bilder/s glaetten lassen (auftrag_anlegen, art glaetten)?",
                                      auftrag: AuftragAnlage(art: .glaetten, titelId: titelID, dateiId: o.id,
                                                             ziel: Umwandlungsziel(container: .mp4, video: .hevc, bildrate: ziel)))
        }
        if liste.isEmpty, let erste = fassungen(t).first(where: { !Self.istTondatei($0) }) {
            let ziel = f.video.contains(.hevc)
                ? Umwandlungsziel(container: .mp4, video: .hevc, audio: .eac3, maxBitrate: min(f.maxBitrate ?? 30_000_000, 30_000_000))
                : Umwandlungsziel(container: .mp4, video: .h264, audio: .aac)
            let gruende = abgelehnt.flatMap(\.gruende).map(\.text)
            antwort.vorschlag = .init(aktion: .umwandlungAnfordern,
                                      text: "\(gruende.first ?? "Nichts abspielbar"). Umwandlung anfordern (auftrag_anlegen)?",
                                      auftrag: AuftragAnlage(art: .umwandlung, dateiId: erste.id, ziel: ziel))
        }
        return antwort
    }

    static func istTondatei(_ d: Datei) -> Bool { d.technik.video == nil }

    /// Laesst sich die Datei glaetten (docs/umwandler.md 4.1): MKV oder MP4 mit HEVC oder H.264.
    static func glaettbar(_ d: Datei) -> Bool {
        (d.art == .mkv || d.art == .mp4) && [VideoCodec.hevc, .h264].contains(d.technik.video?.codec ?? "")
    }

    /// 23,976 -> 59,94, 25 -> 50, 29,97 -> 59,94: das Doppelte oder 2,5-fache, hoechstens `hoechstens`.
    static func zielBildrate(quelle: Double, hoechstens: Double) -> Double {
        let ntsc = abs(quelle * 1.001 - quelle.rounded()) < 0.01
        let kandidaten: [Double] = ntsc ? [119.88, 59.94, 47.952] : [120, 100, 60, 50, 48]
        return kandidaten.first { $0 <= hoechstens + 0.01 && $0 > quelle } ?? hoechstens
    }

    static func zahl(_ x: Double) -> String {
        x == x.rounded() ? "\(Int(x))" : String("\(x)".map { $0 == "." ? "," : $0 })
    }

    /// Spuren in fehlenden Sprachen aus dem Original (bei einer Umwandlung) und aus Tondateien.
    func fremdeSpuren(_ d: Datei, vorhanden: [Angebot.Audio], sprachen: [String], codecs: [AudioCodec]) -> [Angebot.Audio] {
        let original = d.abgeleitetVon ?? d.id
        var quellen: [Datei] = []
        if let o = dateien[original], o.id != d.id { quellen.append(o) }
        quellen += dateien.values.filter { Self.istTondatei($0) && $0.abgeleitetVon == original }.sorted { $0.id < $1.id }
        var dazu: [Angebot.Audio] = []
        let gewuenscht = sprachen.isEmpty ? [nil] : sprachen.map { Optional($0) }
        for sprache in gewuenscht {
            if (vorhanden + dazu).contains(where: { sprache == nil || $0.sprache == sprache }) { continue }
            for q in quellen where q.speicherorte.contains(where: \.erreichbar) {
                guard let s = q.technik.audio.first(where: { (sprache == nil || $0.sprache == sprache) && codecs.contains($0.codec) }) else { continue }
                dazu.append(.init(spur: s.spur, codec: s.codec, sprache: s.sprache, ueberKern: false, dateiId: q.id,
                                  url: "/api/v1/dateien/\(q.id)/stream?zugang=z1_beispiel"))
                break
            }
        }
        return dazu
    }

    static func hdrName(_ h: HDR) -> String {
        ["dv5": "Dolby Vision Profil 5", "dv7": "Dolby Vision Profil 7", "dv8": "Dolby Vision Profil 8",
         "hdr10plus": "HDR10+", "hdr10": "HDR10", "hlg": "HLG", "sdr": "SDR"][h.rawValue] ?? h.rawValue
    }

    static func codecName(_ c: String) -> String {
        ["mpeg2": "MPEG-2 Video", "vc1": "VC-1", "hevc": "HEVC", "h264": "H.264", "dts": "DTS", "dtshd": "DTS-HD MA",
         "truehd": "TrueHD", "ac3": "AC-3", "eac3": "E-AC-3", "pcm": "LPCM", "aac": "AAC"][c] ?? c
    }

    public func starteWiedergabe(_ e: W.WiedergabeStartenEingabe) throws -> W.WiedergabeStartenAusgabe {
        let gi = try geraetIndex(e.geraet)
        let g = geraete[gi]
        let t = try eintrag(e.titelId)
        guard g.verbunden else {
            throw WerkzeugFehler("\(g.name) ist nicht erreichbar (zuletzt verbunden \(g.zuletztVerbunden ?? "nie")). Die App muss am Geraet laufen.")
        }
        guard let faehigkeiten = g.faehigkeiten else { throw WerkzeugFehler("\(g.name) hat keine Faehigkeiten gemeldet.") }
        let sprachen = [e.audioSprache].compactMap { $0 } + ["ger", "eng"]
        let aushandlung = try handleAus(titelID: e.titelId, faehigkeiten: faehigkeiten, sprachen: sprachen, nurDatei: e.dateiId)
        guard let angebot = aushandlung.angebote.first else {
            throw WerkzeugFehler("Auf \(g.name) ist \(t.identitaet.titel) nicht abspielbar. " + (aushandlung.vorschlag?.text ?? ""),
                                 daten: try? JSONWert.aus(aushandlung))
        }
        let tech = dateien[angebot.dateiId]?.technik
        let gespeichert = fortschritte[e.titelId]
        let start = e.position ?? ((gespeichert?.gesehen == false) ? gespeichert?.position ?? 0 : 0)
        let audioListe = angebot.audio ?? []
        let audioSpur = audioListe.first { Sprachcode.gleich($0.sprache, e.audioSprache ?? "ger") }?.spur ?? audioListe.first?.spur
        let utSpur = e.untertitelSprache.flatMap { s in tech?.untertitel.first { Sprachcode.gleich($0.sprache, s) && $0.erzwungen != true }?.spur }
        let zustand = Wiedergabezustand(status: .spielt, titelId: e.titelId, dateiId: angebot.dateiId, position: start, dauer: tech?.dauer,
                                        audioSpur: audioSpur, untertitelSpur: utSpur, lautstaerke: g.zustand?.lautstaerke ?? 0.6, zeit: jetzt())
        geraete[gi].zustand = zustand
        geaendert(["mediathek://geraete"])
        return W.WiedergabeStartenAusgabe(befehlId: neueID("bef"), geraetId: g.id, titel: t.identitaet.titel, angebot: angebot, zustand: zustand)
    }

    public func steuere(_ e: W.WiedergabeSteuernEingabe) throws -> W.WiedergabeSteuernAusgabe {
        let gi = try geraetIndex(e.geraet)
        let g = geraete[gi]
        let befehl = e.befehl
        guard g.verbunden else { throw WerkzeugFehler("\(g.name) ist nicht erreichbar.") }
        guard var z = g.zustand, z.titelId != nil, z.status != .leer, z.status != .beendet else {
            throw WerkzeugFehler("Auf \(g.name) laeuft nichts. Erst wiedergabe_starten.")
        }
        let tech = z.dateiId.flatMap { dateien[$0]?.technik }
        let dauer = z.dauer ?? .greatestFiniteMagnitude
        func noetig<T>(_ wert: T?, _ name: String) throws -> T {
            guard let wert else { throw WerkzeugFehler("Befehl \(befehl) braucht \(name).") }
            return wert
        }
        switch befehl {
        case .pause: z.status = .pausiert
        case .weiter: z.status = .spielt
        case .stopp:
            z.status = .beendet
            if let tid = z.titelId, let p = z.position {
                fortschritte[tid] = Fortschritt(titelId: tid, dateiId: z.dateiId, position: p, dauer: z.dauer,
                                                gesehen: z.dauer.map { p >= 0.92 * $0 } ?? false, geaendertAm: jetzt(), geraetId: g.id)
            }
        case .springen: z.position = min(max(0, try noetig(e.position, "position")), dauer)
        case .relativ: z.position = min(max(0, (z.position ?? 0) + (try noetig(e.sekunden, "sekunden"))), dauer)
        case .kapitel:
            let k = try noetig(e.kapitel, "kapitel")
            let anzahl = tech?.kapitelAnzahl ?? 0
            guard k >= 1, k <= anzahl else { throw WerkzeugFehler("Kapitel \(k) gibt es nicht (1 bis \(anzahl)).") }
            z.position = ((z.dauer ?? 0) / Double(anzahl) * Double(k - 1)).rounded()
        case .audioSpur:
            let s = try noetig(e.spur, "spur")
            guard tech?.audio.contains(where: { $0.spur == s }) == true else {
                throw WerkzeugFehler("Audiospur \(s) gibt es nicht. Vorhanden: \(tech?.audio.map { "\($0.spur) (\($0.codec), \($0.sprache ?? "?"))" }.joined(separator: ", ") ?? "-").")
            }
            z.audioSpur = s
        case .untertitel:
            if let s = e.spur {
                guard tech?.untertitel.contains(where: { $0.spur == s }) == true else {
                    throw WerkzeugFehler("Untertitelspur \(s) gibt es nicht. Vorhanden: \(tech?.untertitel.map { "\($0.spur) (\($0.sprache ?? "?")\($0.erzwungen == true ? ", erzwungen" : ""))" }.joined(separator: ", ") ?? "-").")
                }
                z.untertitelSpur = s
            } else {
                z.untertitelSpur = nil
            }
        case .lautstaerke: z.lautstaerke = try noetig(e.wert, "wert")
        default: throw WerkzeugFehler("Unbekannter Befehl \(befehl).")
        }
        z.zeit = jetzt()
        geraete[gi].zustand = z
        geaendert(["mediathek://geraete"])
        return W.WiedergabeSteuernAusgabe(befehlId: neueID("bef"), geraetId: g.id, zustand: z)
    }

    // MARK: Ressourcen

    public func katalog() -> W.Katalog { W.Katalog(stand: jetzt(), titel: alleTitel.map { kurz($0) }) }

    public func titel(_ id: String, sprache: String = "de") -> Titel? { bestand[id].map { voll($0, sprache: sprache) } }

    public func datei(_ id: String) -> Datei? { dateien[id] }

    /// FSK der Titel, zu denen die Datei gehoert (Mediensperre); leer fuer unbekannte Dateien.
    public func fskZurDatei(_ id: String) -> [Int?] {
        guard let d = dateien[id] else { return [] }
        let mit = bestand.values.filter { $0.fassungen.contains(id) || $0.id == d.titelId }
        return mit.map { ($0.metadaten ?? $0.metadatenEn)?.fsk }
    }

    /// FSK eines Titels (aeusseres nil: Titel unbekannt).
    public func fsk(titel id: String) -> Int?? { bestand[id].map { ($0.metadaten ?? $0.metadatenEn)?.fsk } }

    /// Inhalt von `<Datei>.mediathek.json` fuer die Datei, in der die Fassung `dateiID` liegt: alle
    /// Fassungen an diesem Pfad (bei Serien-Abbildern eine je Folge) mit ihren Titeln.
    public func sidecar(datei dateiID: String) -> Sidecar? {
        guard let d = dateien[dateiID], let pfad = d.speicherorte.first?.pfad else { return nil }
        let gleich = dateien.values.filter { $0.speicherorte.contains { $0.pfad == pfad } }.sorted { $0.id < $1.id }
        let titel = gleich.compactMap { f -> SidecarTitel? in
            guard let t = bestand[f.titelId] else { return nil }
            return SidecarTitel(titelId: t.id, art: t.art, playlist: f.technik.playlist?.name, dauer: f.technik.dauer,
                                identitaet: t.identitaet)
        }
        let pfade = Array(Set(gleich.flatMap { $0.speicherorte.map(\.pfad) })).sorted()
        // Herkunft fuer den Scanner: eine Umwandlung soll beim Neueinlesen nicht als neues Original zaehlen
        var umwandlung: Sidecar.SidecarUmwandlung?
        if d.herkunft == .umwandler, let a = auftraege.first(where: { $0.ergebnisDateiId == d.id }),
           let quelle = a.dateiId.flatMap({ dateien[$0]?.speicherorte.first?.pfad }) {
            var ziel: [String: JSONWert]?
            if case .objekt(let o)? = a.ziel.flatMap({ try? JSONWert.aus($0) }) { ziel = o }
            umwandlung = .init(art: a.art, quelle: quelle, ziel: ziel, parameter: a.parameter, umwandler: a.bearbeiter,
                               erzeugtAm: a.beendetAm)
        }
        return Sidecar(datei: .init(art: d.art, groesse: d.groesse ?? 0, sha256: d.sha256, pfade: pfade,
                                    herkunft: d.herkunft, umwandlung: umwandlung),
                       titel: titel, geschriebenAm: jetzt())
    }

    /// Je Datei auf dem Datentraeger eine Fassung (die erste), fuer `resources/list`.
    public var sidecarDateien: [(id: String, pfad: String)] {
        var gesehen = Set<String>()
        return dateien.values.sorted { $0.id < $1.id }.compactMap { d in
            guard let p = d.speicherorte.first?.pfad, gesehen.insert(p).inserted else { return nil }
            return (d.id, p)
        }
    }
}

func jetzt() -> Zeitpunkt {
    Date().formatted(.iso8601)
}
