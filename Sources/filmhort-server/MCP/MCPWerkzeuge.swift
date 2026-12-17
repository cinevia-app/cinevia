import FilmhortMCP
import FilmhortProtokoll
import Logging
import NIOPosix

/// Wer gerade ein Werkzeug aufruft. Gesetzt von der Anbindung (`MCPAnbindung`) fuer die Dauer einer
/// MCP-Anfrage, damit die Werkzeuge die Rechte des Tokens pruefen koennen wie REST.
enum MCPAufrufer {
    @TaskLocal static var token: Zugang.Token?
    /// Accept-Language der HTTP-Anfrage (Sprache von zustand, Prompts und Hilfe, Auftrag 87).
    @TaskLocal static var acceptLanguage: String?
}

/// Die Werkzeuge aus protokoll/mcp.md gegen den echten Katalog. Schemas wie im Beispielkatalog
/// (FilmhortMCP), Ein- und Ausgaben die Typen aus `Werkzeugdaten`. Ohne Geraete gibt es
/// `wiedergabe_starten` und `wiedergabe_steuern` noch nicht; `auftrag_anlegen` kennt die Arten des
/// Servers (`glaetten`, `ton_umwandeln`).
struct MCPWerkzeuge: Sendable {
    typealias W = Werkzeugdaten

    let katalog: Katalog
    let pool: NIOThreadPool
    /// Fuer das aktive Profil des Tokens; ohne Zugang (Tests) gilt das Standardprofil.
    var zugang: Zugang? = nil
    /// `einstellungen_lesen`/`_setzen`; nil = Werkzeugfehler.
    var einstellungen: Einstellungsablage? = nil
    /// Aenderungen der Einstellungen ins Audit und Log (wie PATCH /einstellungen).
    var audit: Audit? = nil
    var logger: Logger? = nil
    /// `aktualisierung_pruefen` und `_einspielen`; nil = Kanal aus.
    var aktualisierer: Aktualisierer? = nil
    /// `diagnose` und `bericht_erstellen` (Auftrag 77): Lage des laufenden Servers; nil = Werkzeugfehler.
    var diagnoseLage: (@Sendable () async -> Diagnose.Lage)? = nil
    /// `kopplungen_wartend` (Weg A): nil = aus (Vorgabe, konfiguration.json `mcpKopplung`).
    var kopplungen: Kopplungen? = nil
    var fingerabdruck: String? = nil

    /// Wie `GET /pairing`; jedes Lesen steht im Audit (der Code reicht, um ein Geraet zu koppeln).
    func kopplungenWartend(von t: Zugang.Token) throws -> Liste<PairingWartend> {
        guard let k = kopplungen else {
            throw WerkzeugFehler("Kopplungen per MCP sind an diesem Server aus. Einschalten: in konfiguration.json \"mcpKopplung\": true setzen und den Server neu starten. Sonst zeigt sudo \(Produkt.kennung)-server kopplung den Code am Server.")
        }
        let l = k.wartend(jetzt: Posix.jetzt).map { v in
            PairingWartend(id: v.id, gueltigBis: Zeitformat.iso(v.gueltigBis), geraetName: v.geraetName,
                           geraetArt: GeraetArt(rawValue: v.geraetArt), plattform: v.plattform, code: v.code,
                           fingerabdruck: fingerabdruck, kennung: v.kennung, freigegeben: v.freigegeben ? true : nil)
        }
        audit?.schreiben("kopplungen_gelesen_mcp", von: t.id, "\(l.count) wartend" + (l.isEmpty ? "" : ": " + l.map { "\($0.geraetName ?? "-") (\($0.kennung ?? "-"))" }.joined(separator: ", ")))
        if !l.isEmpty { logger?.notice("MCP: \(t.name) (\(t.id)) liest \(l.count) wartende Kopplung(en) mit Code") }
        return Liste(l)
    }

    func diagnose() async throws -> Diagnose.Ergebnis {
        guard let l = diagnoseLage else { throw WerkzeugFehler("Diagnose ist in diesem Server nicht eingerichtet.") }
        let lage = await l()
        return try await imPool { Diagnose.erheben(lage) }
    }

    func aktualisierungPruefen(_ jetzt: Bool) async throws -> Aktualisierung {
        guard let a = aktualisierer else { return AnfrageHandler.ohneAktualisierer }
        return jetzt ? await a.pruefen() : a.stand
    }

    /// Wie `POST /aktualisierung/einspielen`.
    func aktualisierungEinspielen(_ version: String?, von: String, trotzStream: Bool = false) throws -> Aktualisierung {
        guard let a = aktualisierer else { throw WerkzeugFehler(Meldung("aktualisierung_kanal_aus").text) }
        do { return try a.einspielen(version: version, von: "mcp:" + von, trotzStream: trotzStream).0 } catch {
            switch error {
            case .streamLaeuft: throw WerkzeugFehler(Meldung("stream_laeuft", ["minuten": .ganz(Int(max(1, a.umgebung.wartenHoechstens / 60)))]).text)
            case .laeuft: throw WerkzeugFehler(Meldung("aktualisierung_laeuft", ["schritt": .text(a.stand.schritt ?? "laeuft")]).text)
            case .kanalAus: throw WerkzeugFehler(Meldung("aktualisierung_kanal_aus").text)
            case .keine: throw WerkzeugFehler(Meldung("keine_aktualisierung", ["version": .text(version ?? a.stand.verfuegbar?.version ?? "-")]).text)
            }
        }
    }

    /// Aktives Profil des aufrufenden Tokens (Merkliste, Versatz, Fortschritt).
    func profil(_ t: Zugang.Token?) async throws -> ProfilZeile {
        let k = katalog, z = zugang
        return try await imPool { try k.wirksamesProfil(try t.flatMap { try z?.profilNummer($0) }) }
    }

    func einstellungenLesen() throws -> Einstellungen {
        guard let e = einstellungen else { throw WerkzeugFehler("Dieser Server hat keine Einstellungen zur Laufzeit.") }
        return e.lesen()
    }

    /// Der TMDB-Schluessel ist ein Geheimnis des Kunden und soll nicht durch ein Gespraech mit einem Modell gehen
    /// (Server-Sitzung 65): ueber MCP nur lesbar, ob einer gesetzt ist.
    static let tmdbNurOhneMCP = "tmdb_schluessel nicht ueber MCP: den eigenen TMDB-Schluessel im Web-Client unter Einstellungen oder mit PATCH /einstellungen setzen"

    /// `einstellungen_setzen`: wie `PATCH /einstellungen` (ohne `tmdb_schluessel`).
    func einstellungenSetzen(_ a: EinstellungenAenderung, von: Zugang.Token) throws -> (Einstellungen, [String]) {
        guard let e = einstellungen else { throw WerkzeugFehler("Dieser Server hat keine Einstellungen zur Laufzeit.") }
        if a.tmdbSchluessel != .bleibt { throw WerkzeugFehler(MCPWerkzeuge.tmdbNurOhneMCP) }
        do {
            let geaendert = try e.aendern(a)
            let neu = e.lesen()
            if !geaendert.isEmpty {
                let text = AnfrageHandler.einstellungenText(neu, geaendert)
                logger?.notice("Einstellungen (MCP): \(text)")
                audit?.schreiben("einstellungen", von: von.id, text)
            }
            return (neu, geaendert)
        } catch let Einstellungsablage.Fehler.ungueltig(feld, m) {
            throw WerkzeugFehler("\(feld): \(m.text)")
        }
    }

    // MARK: Hilfen

    /// Arbeit an SQLite und Dateisystem im Thread-Pool, nicht auf dem kooperativen Pool.
    func imPool<T: Sendable>(_ arbeit: @escaping @Sendable () throws -> T) async throws -> T {
        try await pool.runIfActive(arbeit)
    }

    /// Token mit dem Recht, sonst ein Werkzeugfehler, den das Modell lesen kann.
    static func recht(_ r: Recht, fuer werkzeug: String) throws -> Zugang.Token {
        guard let t = MCPAufrufer.token else { throw WerkzeugFehler("Nicht angemeldet.") }
        guard t.darf(r) else {
            throw WerkzeugFehler("\(werkzeug) braucht das Recht '\(r.rawValue)'; das Token \(t.name) hat \(t.rechte.map(\.rawValue).joined(separator: ", ")).")
        }
        return t
    }

    static func titelNummer(_ id: String) throws -> Int64 {
        guard let n = Zugang.nummer(id, praefix: "tit-") else { throw WerkzeugFehler("Titel \(id) gibt es nicht (IDs wie tit-12 aus titel_suchen).") }
        return n
    }

    static func lies<T: Decodable>(_ a: JSONWert, _ typ: T.Type) throws -> T {
        do { return try a.als(T.self) } catch {
            throw WerkzeugFehler("Argumente passen nicht: \(JSON.meldung(error))")
        }
    }

    static func ergebnis<T: Encodable>(_ wert: T, _ text: String) throws -> WerkzeugErgebnis {
        WerkzeugErgebnis(struktur: try JSONWert.aus(wert), text: text)
    }

    /// Wer in `gesperrt_von` steht (mcp.md 2): `MCP (<clientInfo.name>)`, sonst der Token-Name.
    static func von(_ ktx: AufrufKontext, _ t: Zugang.Token) -> String {
        "MCP (\(ktx.clientName ?? t.name))"
    }

    static func unpassend(_ i: Identitaet) -> [Beleg] { i.belege.filter { $0.passt == false } }

    // MARK: Lesen

    func suchen(_ e: W.TitelSuchenEingabe, profil p: ProfilZeile? = nil) async throws -> W.TitelSuchenAusgabe {
        let k = katalog
        let f = try Self.filter(e)
        return try await imPool {
            try k.titelSuchen(suche: e.suche.flatMap { $0.ohneRand(" ").isEmpty ? nil : $0 }, status: e.status ?? [], art: e.art,
                              serie: nil, filter: f, profil: p, limit: min(max(e.limit ?? 20, 1), 100), ab: try e.erster(), erreichbar: k.erreichbarkeit())
        }
    }

    /// Filter wie `GET /titel`; ungueltige Werte als Werkzeugfehler.
    static func filter(_ e: W.TitelSuchenEingabe) throws -> TitelFilter {
        var f = TitelFilter()
        f.genre = e.genre.flatMap { $0.ohneRand(" ").isEmpty ? nil : $0.ohneRand(" ") }
        f.jahrVon = e.jahrVon
        f.jahrBis = e.jahrBis
        if let v = e.jahrVon, let b = e.jahrBis, v > b { throw WerkzeugFehler("jahr_von (\(v)) liegt nach jahr_bis (\(b)).") }
        if let n = e.fsk {
            guard [0, 6, 12, 16, 18].contains(n) else { throw WerkzeugFehler("fsk: 0, 6, 12, 16 oder 18, nicht \(n).") }
            f.fsk = n
        }
        if let w = e.sortierung {
            guard let o = TitelFilter.Sortierung(rawValue: w) else {
                throw WerkzeugFehler("sortierung: \(TitelFilter.Sortierung.allCases.map(\.rawValue).joined(separator: ", ")), nicht \(w).")
            }
            f.sortierung = o
        }
        f.absteigend = e.absteigend ?? false
        f.umwandlung = e.umwandlung ?? []
        for u in f.umwandlung where !Umwandlungsstand.bekannt.contains(u) {
            throw WerkzeugFehler("umwandlung: \(Umwandlungsstand.bekannt.map(\.rawValue).joined(separator: ", ")), nicht \(u.rawValue).")
        }
        f.sprache = try sprache(e.sprache)
        f.verfuegbar = e.verfuegbar
        f.format = e.format ?? []
        for w in f.format where !TitelKurz.formatWerte.contains(w) {
            throw WerkzeugFehler("format: \(TitelKurz.formatWerte.joined(separator: ", ")), nicht \(w).")
        }
        f.hdr = e.hdr
        return f
    }

    /// `de` oder `en` (auch ger, eng, de-DE ...).
    static func sprache(_ s: String?) throws -> String {
        guard let s else { return "de" }
        let k = Katalog.textsprache(parameter: s, acceptLanguage: nil)
        guard Sprachcode.normalisiere(s.ohneRand(" ")) == (k == "de" ? "ger" : "eng") else { throw WerkzeugFehler("sprache: de oder en, nicht \(s).") }
        return k
    }

    func genres(_ e: W.GenresEingabe) async throws -> W.GenresAusgabe {
        let sprache = try Self.sprache(e.sprache), k = katalog
        return try await imPool { try k.genres(sprache: sprache) }
    }

    func serien(_ e: W.SerienEingabe, profil p: ProfilZeile? = nil) async throws -> W.SerienAusgabe {
        let k = katalog
        return try await imPool { try k.serien(limit: min(max(e.limit ?? 20, 1), 100), ab: try e.erster(), erreichbar: k.erreichbarkeit(), profil: p) }
    }

    func folgen(_ e: W.SerieFolgenEingabe, profil p: ProfilZeile? = nil) async throws -> W.SerieFolgenAusgabe {
        if let s = e.staffel, s < 0 { throw WerkzeugFehler("staffel: 0 oder groesser.") }
        let k = katalog
        guard let r = try await imPool({
            try k.serienFolgen(e.serieId, staffel: e.staffel, limit: min(max(e.limit ?? 20, 1), 100), ab: try e.erster(), erreichbar: k.erreichbarkeit(), profil: p)
        }) else { throw WerkzeugFehler("Serie \(e.serieId) gibt es nicht (IDs aus serien_auflisten).") }
        return r
    }

    func merklisteLesen(_ e: W.MerklisteLesenEingabe, profil p: ProfilZeile) async throws -> W.MerklisteLesenAusgabe {
        let sprache = try Self.sprache(e.sprache), k = katalog
        let limit = min(max(e.limit ?? 20, 1), 100), ab = try e.erster()
        let (l, gesamt) = try await imPool { try k.listenEintraege(Listen.merkliste, konto: p.konto, ohne: try k.gesperrteTitel(p), limit: limit, ab: ab, erreichbar: k.erreichbarkeit(), sprache: sprache) }
        return Liste(l, weiter: ab + limit < gesamt ? "s\(ab + limit)" : nil)
    }

    func merklisteSetzen(_ e: W.MerklisteSetzenEingabe, konto: String) async throws -> W.MerklisteSetzenAusgabe {
        let n = try Self.titelNummer(e.titelId), k = katalog
        guard e.gemerkt else {
            _ = try await imPool { try k.listeEntfernen(Listen.merkliste, konto: konto, titel: n) }
            return .init(titelId: e.titelId, gemerkt: false)
        }
        switch try await imPool({ try k.listeAufnehmen(Listen.merkliste, konto: konto, titel: n, jetzt: Posix.jetzt) }) {
        case .titelFehlt: throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht (IDs aus titel_suchen).")
        case let .gespeichert(x, _): return .init(titelId: e.titelId, gemerkt: true, hinzugefuegtAm: x.hinzugefuegtAm)
        }
    }

    static func fassungNummer(_ id: String) throws -> Int64 {
        guard let n = Zugang.nummer(id, praefix: "dat-") else { throw WerkzeugFehler("Fassung \(id) gibt es nicht (IDs wie dat-3 aus titel_pruefen).") }
        return n
    }

    func versatzLesen(_ e: W.VersatzLesenEingabe, profil: ProfilZeile) async throws -> W.VersatzAusgabe {
        let n = try Self.fassungNummer(e.dateiId), k = katalog
        guard let v = try await imPool({ try k.versatz(fassung: n, profil: profil.nummer) }) else { throw WerkzeugFehler("Fassung \(e.dateiId) gibt es nicht (IDs aus titel_pruefen).") }
        return v
    }

    func versatzSetzen(_ e: W.VersatzSetzenEingabe, geraet: Int64?, profil: ProfilZeile) async throws -> W.VersatzAusgabe {
        try Werkzeugtexte.pruefeVersatz(e)
        let n = try Self.fassungNummer(e.dateiId), k = katalog
        let m = VersatzMeldung(tonMs: e.tonMs, untertitelMs: e.untertitelMs)
        guard let v = try await imPool({ try k.versatzSetzen(fassung: n, profil: profil.nummer, m, jetzt: Posix.jetzt, geraet: geraet) }) else {
            throw WerkzeugFehler("Fassung \(e.dateiId) gibt es nicht (IDs aus titel_pruefen).")
        }
        return v
    }

    func gleicheEntscheiden(_ e: W.GleicheFilmeEingabe) async throws -> W.GleicheFilmeAusgabe {
        guard e.entscheidung == .zusammenlegen || e.entscheidung == .getrennt else {
            throw WerkzeugFehler("entscheidung: zusammenlegen oder getrennt, nicht \(e.entscheidung.rawValue).")
        }
        var nummern: [Int64] = []
        for id in e.titelIds {
            let n = try Self.titelNummer(id)
            if !nummern.contains(n) { nummern.append(n) }
        }
        guard nummern.count >= 2 else { throw WerkzeugFehler("titel_ids braucht mindestens zwei verschiedene Titel.") }
        let k = katalog, titel = nummern, zusammen = e.entscheidung == .zusammenlegen
        switch try await imPool({ try k.gleicheFilmeEntscheiden(titel, zusammenlegen: zusammen) }) {
        case let .nichtGefunden(n): throw WerkzeugFehler("Titel \(Katalog.titelKennung(n)) gibt es nicht.")
        case let .nichtVertraeglich(m): throw WerkzeugFehler(m.text)
        case .getrennt: return GleicheFilmeErgebnis(entscheidung: .getrennt)
        case let .zusammengelegt(bleibt, weg):
            return GleicheFilmeErgebnis(entscheidung: .zusammenlegen, bleibt: Katalog.titelKennung(bleibt), entfernt: weg.map(Katalog.titelKennung))
        }
    }

    func pruefberichteLesen(_ e: W.PruefberichtLesenEingabe) async throws -> W.PruefberichtLesenAusgabe {
        let n = try Self.titelNummer(e.titelId)
        let k = katalog
        guard let b = try await imPool({ try k.pruefberichte(n, modell: e.modell, dateiId: e.dateiId) }) else {
            throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht. Mit titel_suchen die ID ermitteln.")
        }
        let letzte = try await imPool { try k.pruefberichte(n)?.first?.kurz }
        return W.PruefberichtLesenAusgabe(titelId: e.titelId, berichte: b, letztePruefung: letzte)
    }

    func titel(_ id: String, sprache: String = "de") async throws -> Titel? {
        let n = try Self.titelNummer(id)
        let k = katalog
        return try await imPool { try k.titel(n, erreichbar: k.erreichbarkeit(), sprache: sprache)?.0 }
    }

    func pruefen(_ e: W.TitelPruefenEingabe, profil: ProfilZeile) async throws -> W.TitelPruefenAusgabe {
        guard var t = try await titel(e.titelId, sprache: try Self.sprache(e.sprache)) else { throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht.") }
        let n = try Self.titelNummer(e.titelId), k = katalog
        guard try await imPool({ try k.sieht(profil, titel: n) }) else {
            throw WerkzeugFehler("Titel \(e.titelId) ist fuer das Profil \(profil.name) gesperrt (Altersfreigabe).")
        }
        // Wie GET /dateien/{id}/untertitel: Untertiteldateien neben der Fassung als Spuren ab 10001 (mit `datei`)
        let fassungen = t.fassungen
        t.fassungen = try await imPool {
            try fassungen.map { d in
                guard d.speicherorte.contains(where: \.erreichbar), let nr = Zugang.nummer(d.id, praefix: "dat-"),
                      let ort = try k.ort(fassung: nr) else { return d }
                var d = d
                d.technik.untertitel += Untertiteldateien.spuren(Untertiteldateien.finden(video: ort.vollerPfad))
                return d
            }
        }
        let f = try await imPool { try k.fortschritt(titel: n, profil: profil.nummer) }
        return W.TitelPruefenAusgabe(titel: t, fortschritt: f, bewertung: Self.bewertung(t))
    }

    static func bewertung(_ t: Titel) -> W.Bewertung {
        let i = t.identitaet
        let passend = i.belege.filter { $0.passt == true }.count
        let unpassend = unpassend(i)
        let ohne = i.belege.filter { $0.passt == nil }.count
        var hinweise: [String] = []
        switch i.status {
        case .bestaetigt:
            hinweise.append(i.gesperrt ? "Bestaetigt und gesperrt (\(i.gesperrtVon ?? "?"), \(i.gesperrtAm ?? "?")). Scans aendern nichts mehr." : "Bestaetigt, aber nicht gesperrt.")
        case .vorschlag:
            hinweise.append(unpassend.isEmpty ? "Vorschlag ohne widersprechende Belege: nach Rueckfrage mit zuordnung_bestaetigen uebernehmen." : "Vorschlag mit \(unpassend.count) unpassenden Belegen: erst pruefen.")
        default:
            hinweise.append(i.herkunft == .dateiname
                ? "Nur der Dateiname ist bekannt. Mit zuordnung_setzen (tmdb_id, oder titel und jahr) einen Vorschlag anlegen."
                : "Keine belastbare Identitaet. Mit zuordnung_setzen einen Vorschlag anlegen.")
        }
        for b in unpassend {
            hinweise.append("Beleg \(b.feld) passt nicht: \(b.quelle) \(b.wert.jsonText()) gegen \(b.vergleichQuelle?.rawValue ?? "?") \(b.vergleichWert?.jsonText() ?? "?")")
        }
        if i.status != .bestaetigt {
            hinweise.append("Vertrauen \(Int((Zuordnung.vertrauen(i) * 100).rounded())) % aus den Belegen (ab 50 % Vorschlag).")
        }
        if i.tmdbId != nil || i.wikidataId != nil, i.status != .bestaetigt, !i.belege.contains(where: { $0.quelle == .wikidata || $0.quelle == .tmdb }) {
            hinweise.append("Abgleich mit Wikidata/TMDB fuer diese Kennung steht noch aus (laeuft nach jedem Einlesen).")
        }
        let original = t.fassungen.first { $0.rolle == .original } ?? t.fassungen.first
        if let soll = i.laufzeitSoll, let ist = original?.technik.dauer, abs(soll - ist) > 180 {
            hinweise.append("Laufzeit weicht \(Int(abs(soll - ist) / 60)) min ab (Datei \(Int(ist / 60)) min, Soll \(Int(soll / 60)) min).")
        }
        for d in t.fassungen {
            if let p = d.technik.playlist, let weitere = p.weitere, weitere > 0, t.art == .film {
                hinweise.append("\(d.id): \(weitere) weitere Playlists ueber 20 min; Hauptplaylist \(p.name) pruefen.")
            }
            if let n = d.technik.playlist?.winkel, n > 1 {
                hinweise.append("\(d.id): \(n) Winkel; ohne Wahl spielt der erste (winkel an Titelstrom, Kapiteln, Untertiteln und HLS).")
            }
        }
        if t.fassungen.isEmpty {
            hinweise.append("Keine Fassung.")
        } else if !t.fassungen.contains(where: { $0.speicherorte.contains { $0.erreichbar } }) {
            hinweise.append("Gerade keine Fassung erreichbar (Quelle nicht eingehaengt).")
        }
        return W.Bewertung(status: i.status, passendeBelege: passend, unpassendeBelege: unpassend.count,
                           belegeOhneVergleich: ohne, hinweise: hinweise)
    }

    func offene(_ e: W.OffeneZuordnungenEingabe) async throws -> W.OffeneZuordnungenAusgabe {
        let status = (e.status ?? [.offen, .vorschlag]).filter { $0 != .bestaetigt }
        let limit = min(max(e.limit ?? 50, 1), 500)
        let k = katalog
        let (liste, offen, vorschlag) = try await imPool { () throws -> ([TitelKurz], Int, Int) in
            let erreichbar = k.erreichbarkeit()
            let alle = try k.titelSuchen(suche: nil, status: [.offen, .vorschlag], art: nil, serie: nil, limit: Int.max, ab: 0, erreichbar: erreichbar).eintraege
            return (alle.filter { status.contains($0.status) }, alle.filter { $0.status == .offen }.count, alle.filter { $0.status == .vorschlag }.count)
        }
        // Fuer Grund und unpassende Belege braucht es die Identitaet; nur fuer die Seite.
        let sortiert = liste.sorted { ($0.status == .offen ? 0 : 1) < ($1.status == .offen ? 0 : 1) }
        var eintraege: [PruefEintrag] = []
        for t in sortiert.prefix(limit) {
            let n = try Self.titelNummer(t.id)
            let i = try await imPool { try k.identitaet(n)?.0 }
            let u = i.map { Self.unpassend($0).count } ?? 0
            let kandidaten = try await imPool { try k.pruefKandidaten(n) }
            eintraege.append(Self.pruefEintrag(t, i, unpassend: u, kandidaten: kandidaten))
        }
        eintraege.sort { a, b in
            let ra = a.titel.status == .offen ? 0 : 1, rb = b.titel.status == .offen ? 0 : 1
            return ra != rb ? ra < rb : (a.unpassendeBelege ?? 0) > (b.unpassendeBelege ?? 0)
        }
        let gleiche = try await imPool { try k.gleicheFilmeListe() }
        return Pruefliste(eintraege: eintraege, gesamt: liste.count, jeStatus: .init(offen: offen, vorschlag: vorschlag),
                          gleicheFilme: gleiche.isEmpty ? nil : gleiche)
    }

    static func grund(_ i: Identitaet) -> String {
        let (m, vertrauen) = grundMeldung(i)
        return m.text + (vertrauen.map { ", Vertrauen \($0) %" } ?? "")
    }

    /// Grund in der Pruefliste als Meldung; das Vertrauen (Prozent) steht zusaetzlich in den Werten.
    static func grundMeldung(_ i: Identitaet) -> (Meldung, Int?) {
        let vertrauen = i.status == .bestaetigt ? nil : Int((Zuordnung.vertrauen(i) * 100).rounded())
        var m: Meldung
        switch i.status {
        case .offen:
            m = Meldung(i.herkunft == .dateiname ? (i.jahr == nil ? "nur_dateiname_ohne_jahr" : "nur_dateiname") : "keine_identitaet")
        case .vorschlag:
            let u = unpassend(i).count
            m = u > 0 ? Meldung("vorschlag_unpassend", ["anzahl": .ganz(u)])
                : Meldung("vorschlag_unbestaetigt", ["herkunft": .text(i.herkunft?.rawValue ?? "?")])
        default:
            m = Meldung(i.status.rawValue)
        }
        if let vertrauen { m.werte["vertrauen"] = .ganz(vertrauen) }
        return (m, vertrauen)
    }

    /// `PruefEintrag` mit Grund, Code und Werten.
    static func pruefEintrag(_ t: TitelKurz, _ i: Identitaet?, unpassend: Int?, kandidaten: [PruefEintrag.Kandidat]?) -> PruefEintrag {
        guard let i else { return PruefEintrag(titel: t, grund: t.status.rawValue, unpassendeBelege: unpassend, kandidaten: kandidaten, grundCode: t.status.rawValue) }
        let (m, _) = grundMeldung(i)
        return PruefEintrag(titel: t, grund: grund(i), unpassendeBelege: unpassend, kandidaten: kandidaten, grundCode: m.code, grundWerte: m.werteOderNil)
    }

    // MARK: Zuordnung

    /// `zuordnung_setzen`: wie `PUT /titel/{id}/identitaet`, aber immer mit Status `vorschlag`.
    func setzen(_ a: W.ZuordnungSetzenEingabe, von: String) async throws -> W.ZuordnungAusgabe {
        let n = try Self.titelNummer(a.titelId)
        guard a.tmdbId != nil || a.wikidataId != nil || a.titel != nil || a.originaltitel != nil || a.jahr != nil || a.serie != nil else {
            throw WerkzeugFehler("Nichts zu setzen: tmdb_id, wikidata_id, titel, originaltitel, jahr oder serie angeben.")
        }
        var aenderung = IdentitaetAenderung(status: .vorschlag)
        if let t = a.tmdbId { aenderung.tmdbId = .setzen(t) }
        if let w = a.wikidataId { aenderung.wikidataId = .setzen(w) }
        aenderung.titel = a.titel
        if let o = a.originaltitel { aenderung.originaltitel = .setzen(o) }
        if let j = a.jahr { aenderung.jahr = .setzen(j) }
        if let s = a.serie { aenderung.serie = .setzen(s); aenderung.art = .folge }
        if a.entsperren == true { aenderung.gesperrt = false }
        aenderung.notiz = a.notiz
        let i = try await aendern(n, aenderung, von: von)
        return W.ZuordnungAusgabe(titelId: a.titelId, identitaet: i,
                                  hinweis: "Status ist vorschlag. Belege pruefen (titel_pruefen), dann nach Rueckfrage zuordnung_bestaetigen.")
    }

    /// `zuordnung_bestaetigen`: setzt `bestaetigt`, sperrt standardmaessig; lehnt `offen` und
    /// widersprechende Belege ab (ausser `trotz_widerspruch`).
    func bestaetigen(_ e: W.ZuordnungBestaetigenEingabe, von: String) async throws -> W.ZuordnungAusgabe {
        let n = try Self.titelNummer(e.titelId)
        let sperren = e.sperren ?? true
        let k = katalog
        guard let (i, _) = try await imPool({ try k.identitaet(n) }) else { throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht.") }
        if i.status == .offen {
            throw WerkzeugFehler("Titel \(e.titelId) (\(i.titel)) hat keine Identitaet zum Bestaetigen (Status offen). Erst zuordnung_setzen.")
        }
        if i.status == .bestaetigt, i.gesperrt == sperren {
            return W.ZuordnungAusgabe(titelId: e.titelId, identitaet: i, hinweis: "War schon bestaetigt\(sperren ? " und gesperrt" : "").")
        }
        let u = Self.unpassend(i)
        if !u.isEmpty, e.trotzWiderspruch != true {
            let liste = u.map { "\($0.feld): \($0.wert.jsonText()) gegen \($0.vergleichWert?.jsonText() ?? "?")" }.joined(separator: "; ")
            throw WerkzeugFehler("\(u.count) Belege passen nicht (\(liste)). Nur mit trotz_widerspruch: true bestaetigen, nach Rueckfrage beim Nutzer.")
        }
        // status bestaetigt sperrt (Regel von PUT /identitaet); sperren=false sendet gesperrt=false
        // und entsperrt damit auch einen schon gesperrten Titel.
        let j = try await aendern(n, IdentitaetAenderung(status: .bestaetigt, gesperrt: sperren ? nil : false), von: von)
        return W.ZuordnungAusgabe(titelId: e.titelId, identitaet: j)
    }

    private func aendern(_ n: Int64, _ a: IdentitaetAenderung, von: String) async throws -> Identitaet {
        let k = katalog
        let r = try await imPool { () throws -> IdentitaetsErgebnis in
            let r = try k.identitaetAendern(n, a, wennGleich: nil, von: von, jetzt: Posix.jetzt)
            if case .geaendert = r { k.sidecarsSchreiben(titel: n) }
            return r
        }
        switch r {
        case .nichtGefunden: throw WerkzeugFehler("Titel \(Katalog.titelKennung(n)) gibt es nicht.")
        case let .gesperrt(i):
            throw WerkzeugFehler("Titel \(Katalog.titelKennung(n)) (\(i.titel)) ist bestaetigt und gesperrt (\(i.gesperrtVon ?? "?"), \(i.gesperrtAm ?? "?")). Zum Aendern entsperren: true mitsenden, nach Rueckfrage beim Nutzer.")
        case let .ungueltig(feld, meldung): throw WerkzeugFehler("\(feld): \(meldung)")
        case .veraltet: throw WerkzeugFehler("Titel wurde gleichzeitig geaendert; erneut versuchen.")
        case let .geaendert(i, _): return i
        }
    }

    // MARK: Quellen und Auftraege

    func quellen() async throws -> [Quelle] {
        let k = katalog
        return try await imPool { try k.quellenAuskunft() }
    }

    /// `quelle_scannen`: legt einen Scan an wie `POST /quellen/{id}/scannen` und wartet auf sein Ende
    /// (Server-Sitzung 26: ein echter Auftrag, `GET /auftraege/{id}` kennt ihn).
    func scannen(_ e: W.QuelleScannenEingabe, melde: FortschrittMelder?) async throws -> Auftrag {
        guard let q = katalog.quellen.first(where: { $0.id == e.quelleId || $0.name == e.quelleId }) else {
            throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht. Vorhanden: \(katalog.quellen.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.pfad)?.istVerzeichnis == true else { throw WerkzeugFehler("Quelle \(q.id) ist nicht erreichbar (\(q.pfad) fehlt).") }
        let u: String?
        do { u = try Katalog.unterordner(q, e.pfad, gefolgt: katalog.gefolgteOrdner) } catch ScanFehler.ordnerFehlt(let p) {
            throw WerkzeugFehler(Meldung("ordner_unbekannt", ["pfad": .text(p), "quelle_id": .text(q.id)]).text)
        } catch { throw WerkzeugFehler("pfad: " + Meldung("unterordner").text) }
        let k = katalog
        let a: Auftrag
        do { a = try await imPool { try k.scanAnlegen(q, unterordner: u, pruefsummen: e.pruefsummen == true, jetzt: Posix.jetzt) } } catch ScanFehler.laeuftSchon(let x) {
            throw WerkzeugFehler(Meldung("scan_laeuft_schon", ["quelle_id": .text(q.id), "auftrag_id": .text(x.id)]).text + " Stand: Ressource mediathek://auftraege.")
        }
        await melde?(0, 1, "Lese \(q.id)\(u.map { "/" + $0 } ?? "")")
        let r: Auftrag
        if e.pruefsummen == true, let n = Zugang.nummer(a.id, praefix: "auf-") {
            // SHA-256 dauert Stunden: nur bis zum Ende des Einlesens warten, die Summen laufen weiter
            Task.detached { await k.scanAusfuehren(a, q) }
            var x = a
            while true {
                try await Task.sleep(for: .milliseconds(200))
                guard let y = try await imPool({ try k.auftrag(n) }) else { break }
                x = y
                if ![.wartet, .laeuft].contains(y.status) || y.meldungCode?.hasPrefix("scan_pruefsummen") == true { break }
            }
            r = x
        } else {
            r = await k.scanAusfuehren(a, q)
        }
        await melde?(1, 1, r.meldung ?? "fertig")
        if r.status == .fehler { throw WerkzeugFehler("Scan \(r.id) von \(q.id) fehlgeschlagen: \(r.meldung ?? "?")") }
        return r
    }

    /// `quelle_inhalt` wie `GET /quellen/{id}/inhalt` (Recht `verwalten`).
    func quelleInhalt(_ e: W.QuelleInhaltEingabe) async throws -> Quelleninhalt {
        guard let q = katalog.quelle(e.quelleId) else {
            throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht. Vorhanden: \(katalog.quellen.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.pfad)?.istVerzeichnis == true else { throw WerkzeugFehler("Quelle \(q.id) ist nicht erreichbar (\(q.pfad) fehlt).") }
        let u: String?
        do { u = try Katalog.unterordner(q, e.pfad, gefolgt: katalog.gefolgteOrdner) } catch ScanFehler.ordnerFehlt(let p) {
            throw WerkzeugFehler(Meldung("ordner_unbekannt", ["pfad": .text(p), "quelle_id": .text(q.id)]).text)
        } catch { throw WerkzeugFehler("pfad: " + Meldung("unterordner").text) }
        if let s = e.sidecar, !Quelleneintrag.sidecarWerte.contains(s) { throw WerkzeugFehler("sidecar: vorhanden, fehlt oder verwaist.") }
        let limit = min(max(e.limit ?? 50, 1), 500)
        var ab = 0
        if let c = e.nach, !c.isEmpty {
            guard c.first == "s", let n = Int(c.dropFirst()), n >= 0 else { throw WerkzeugFehler("nach: der Wert weiter der vorigen Antwort.") }
            ab = n
        }
        let k = katalog
        let arten = Set((e.medienart ?? []).map(\.rawValue)), start = ab
        return try await imPool { try k.quelleInhalt(q, unterordner: u, medienarten: arten, sidecar: e.sidecar, limit: limit, ab: start) }
    }

    /// `standbilder_offen` wie `GET /standbilder` (Recht `verwalten`, Server-Sitzung 73).
    func standbilderOffen(_ e: StandbilderOffenEingabe) async throws -> StandbildListe {
        let k = katalog, alle = e.alle ?? false
        return try await imPool { try k.standbilder(alle: alle) }
    }

    /// `standbild_freigeben` wie `POST /standbilder/{id}/freigeben`.
    func standbildFreigeben(_ e: StandbildEingabe, von: Zugang.Token) async throws -> Standbild {
        let n = try Self.titelNummer(e.titelId), k = katalog, jetzt = Posix.jetzt
        guard let (s, geaendert) = try await imPool({ try k.standbildFreigeben(n, jetzt: jetzt) }) else {
            throw WerkzeugFehler("Zu \(e.titelId) gibt es kein Standbild (standbilder_offen).")
        }
        if geaendert {
            logger?.notice("Standbild \(e.titelId) freigegeben (MCP)")
            audit?.schreiben("standbild_freigegeben", von: von.id, "\(e.titelId) (\(s.titel))")
        }
        return s
    }

    /// `standbild_verwerfen` wie `POST /standbilder/{id}/verwerfen`.
    func standbildVerwerfen(_ e: StandbildEingabe, von: Zugang.Token) async throws -> StandbildVerworfen {
        let n = try Self.titelNummer(e.titelId)
        guard let r = try await katalog.standbildVerwerfen(n, jetzt: Posix.jetzt) else {
            throw WerkzeugFehler("Zu \(e.titelId) gibt es kein Standbild (standbilder_offen).")
        }
        let weiter = r.auftrag.map { "neuer Auftrag \($0.id)" } ?? "kein neuer Auftrag: \(r.grund ?? "?")"
        logger?.notice("Standbild \(e.titelId) verworfen (MCP), \(weiter)")
        audit?.schreiben("standbild_verworfen", von: von.id, "\(e.titelId): \(weiter)")
        return r
    }

    /// `quelle_befunde` wie `GET /quellen/{id}/befunde` (Recht `verwalten`, nur lesend).
    func quelleBefunde(_ e: QuelleBefundeEingabe) async throws -> Quellenbefunde {
        guard let q = katalog.quelle(e.quelleId) else {
            throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht. Vorhanden: \(katalog.quellen.map(\.id).joined(separator: ", ")).")
        }
        guard Posix.info(q.pfad)?.istVerzeichnis == true else { throw WerkzeugFehler("Quelle \(q.id) ist nicht erreichbar (\(q.pfad) fehlt).") }
        let k = katalog
        return try await imPool { try k.befunde(q) }
    }

    func auftragAnlegen(_ e: W.AuftragAnlegenEingabe) async throws -> (Auftrag, neu: Bool) {
        guard AuftragArt.fuerUmwandler.contains(e.art) else {
            throw WerkzeugFehler("Art \(e.art.rawValue) nimmt der Server nicht an; moeglich sind glaetten, ton_umwandeln, video_umwandeln und untertitel_erkennen. Scans ueber quelle_scannen.")
        }
        guard e.titelId != nil || e.dateiId != nil else { throw WerkzeugFehler("titel_id oder datei_id angeben.") }
        let anlage = AuftragAnlage(art: e.art, titelId: e.titelId, dateiId: e.dateiId, ziel: e.ziel, parameter: e.parameter)
        let k = katalog
        do {
            let v = try await k.auftragVorbereiten(anlage)
            return try await imPool { try k.auftragAnlegen(v, jetzt: Posix.jetzt) }
        } catch let f as AuftragsFehler {
            switch f {
            case .nichtGefunden: throw WerkzeugFehler("Titel oder Fassung gibt es nicht.")
            case let .ungueltig(feld, meldung): throw WerkzeugFehler("\(feld): \(meldung.text)")
            case let .nichtZugeteilt(m): throw WerkzeugFehler(m.text)
            case let .schonBeendet(a): throw WerkzeugFehler("Auftrag \(a.id) ist schon \(a.status.rawValue).")
            case let .nichtWiederholbar(a): throw WerkzeugFehler("Auftrag \(a.id) ist \(a.status.rawValue).")
            }
        }
    }

    /// `dvds_einreihen`: wie `POST /auftraege/einreihen`.
    func einreihen(_ e: Einreihen) async throws -> Einreihung {
        if let g = e.grenze, !(1...Einreihen.grenzeHoechstens).contains(g) {
            throw WerkzeugFehler("grenze muss zwischen 1 und \(Einreihen.grenzeHoechstens) liegen.")
        }
        return try await katalog.einreihen(e, jetzt: Posix.jetzt)
    }

    /// `quelle_aufraeumen`: wie `POST /quellen/{id}/aufraeumen`.
    func aufraeumen(_ e: QuelleAufraeumenEingabe) async throws -> Aufraeumen {
        let k = katalog
        guard let q = k.quelle(e.quelleId) else { throw WerkzeugFehler("Quelle \(e.quelleId) gibt es nicht (GET /quellen).") }
        let r = try await imPool { try k.aufraeumen(q, probe: e.probe ?? false) }
        if !r.probe { k.logger.notice("Aufraeumen \(q.name) (MCP): \(r.meldung)") }
        return r
    }

    /// `auftraege_anlegen`: wie `POST /auftraege/stapel`.
    func stapelAnlegen(_ s: AuftragsStapel) async throws -> StapelErgebnis {
        guard AuftragArt.fuerUmwandler.contains(s.art) else {
            throw WerkzeugFehler("Art \(s.art.rawValue) nimmt der Server nicht an; moeglich sind glaetten, ton_umwandeln und video_umwandeln.")
        }
        let liste = s.titelIds ?? []
        guard liste.isEmpty != (s.serieId == nil) else { throw WerkzeugFehler("titel_ids oder serie_id angeben, nicht beides.") }
        if s.staffel != nil, s.serieId == nil { throw WerkzeugFehler("staffel nur mit serie_id.") }
        guard liste.count <= Katalog.stapelHoechstens else { throw WerkzeugFehler("Hoechstens \(Katalog.stapelHoechstens) Titel.") }
        let k = katalog
        var titel = liste
        if let serie = s.serieId {
            guard let f = try await imPool({ try k.serienFolgen(serie, staffel: s.staffel, limit: Katalog.stapelHoechstens, ab: 0, erreichbar: k.erreichbarkeit()) }) else {
                throw WerkzeugFehler("Serie \(serie) gibt es nicht (serie.id einer Folge aus titel_suchen).")
            }
            titel = f.eintraege.map(\.id)
        }
        return try await k.stapelAnlegen(s, titel: titel, jetzt: Posix.jetzt)
    }

    // MARK: auftraege_uebersicht, auftrag_abbrechen, auftrag_wiederholen (wie REST, Server-Sitzung 25)

    func uebersicht() async throws -> Auftragsuebersicht {
        let k = katalog
        return try await imPool { try k.auftragsuebersicht(jetzt: Posix.jetzt) }
    }

    static func auftragsNummer(_ id: String) throws -> Int64 {
        guard let n = Zugang.nummer(id, praefix: "auf-") else { throw WerkzeugFehler("Auftrag \(id) gibt es nicht (IDs wie auf-12, Ressource mediathek://auftraege).") }
        return n
    }

    /// Fehler des Katalogs als Text fuer das Modell (REST: 404/409).
    static func auftragsfehler(_ f: Error, _ id: String) -> Error {
        switch f as? AuftragsFehler {
        case .nichtGefunden?: WerkzeugFehler("Auftrag \(id) gibt es nicht (Ressource mediathek://auftraege).")
        case let .schonBeendet(a)?: WerkzeugFehler("Auftrag \(a.id) ist schon \(a.status.rawValue); abbrechen geht nur bei wartet oder laeuft.")
        case let .nichtWiederholbar(a)?: WerkzeugFehler("Auftrag \(a.id) ist \(a.status.rawValue); wiederholen geht nur nach fehler oder abgebrochen.")
        case let .ungueltig(feld, m)?: WerkzeugFehler("\(feld): \(m.text)")
        case let .nichtZugeteilt(m)?: WerkzeugFehler(m.text)
        case nil: f
        }
    }

    func abbrechen(_ id: String) async throws -> Auftrag {
        let n = try Self.auftragsNummer(id), k = katalog
        do {
            let a = try await imPool { try k.auftragAbbrechen(n, jetzt: Posix.jetzt) }
            logger?.notice("Auftrag \(a.id) abgebrochen (MCP)")
            return a
        } catch { throw Self.auftragsfehler(error, id) }
    }

    func wiederholen(_ id: String, von t: Zugang.Token) async throws -> (Auftrag, Bool) {
        let n = try Self.auftragsNummer(id), k = katalog
        do {
            let alt = try await imPool { try k.auftragZumWiederholen(n) }
            let v = try await k.auftragVorbereiten(alt.anlage)
            let (a, neu) = try await imPool { try k.auftragAnlegen(v, jetzt: Posix.jetzt) }
            if neu { logger?.notice("Auftrag \(id) wiederholt als \(a.id) (MCP)") }
            audit?.schreiben("auftrag_wiederholt", von: t.id, ziel: id, neu ? "neu als \(a.id)" : "schon offen als \(a.id)")
            return (a, neu)
        } catch { throw Self.auftragsfehler(error, id) }
    }

    func auftraege() async throws -> Liste<Auftrag> {
        let k = katalog
        return try await imPool { try k.auftraege(status: [], art: nil, limit: 200, ab: 0, jetzt: Posix.jetzt) }
    }
}
