import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
// open/pread/close: FoundationEssentials (Linux) hat weder FileHandle noch ObjCBool
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// REST-Schicht nach openapi.yaml fuer den Beispielkatalog. Stufe A: `/server`, Pairing, Suche,
/// Titel, Dateien, Aushandeln, Range-Stream, Ereignisstrom. Stufe B: Geraete, Befehle ueber den
/// Ereignisstrom (nur an das Zielgeraet), Zustand, `Last-Event-ID` und `strom.luecke`. Stufe C:
/// Identitaet mit `ETag`/`If-Match`, Pruefliste. Gegen sie laeuft die Konformitaetspruefung
/// (`pruefen/`), solange der echte Server diese Endpunkte noch nicht hat.
///
/// Die Dateien sind synthetisch: jede liefert so viele Bytes, wie `groesse` sagt, berechnet aus dem
/// Versatz (`Beispielrest.byte(_:)`), damit Range-Anfragen ohne echte Medien pruefbar sind.
public actor Beispielrest {
    public static let praefix = "/api/v1"
    public static let codeLaenge = 6
    static let hoechstensWartend = 8
    static let geaendert = "Sun, 08 Nov 2026 03:00:00 GMT"

    struct Kopplung {
        var vorgang: PairingVorgang
        var anfrage: PairingAnfrage
        var code: String
        var fehlversuche = 0
        var ablauf: Date
    }

    /// Was ein Token darf und wem es gehoert. `geraetId`: Geraete-Token aus dem Pairing.
    struct Zugang: Sendable {
        var tokenId: String
        var name: String
        var rechte: [Recht]
        var geraetId: String?
    }

    let katalog: Katalog
    let protokoll: @Sendable (String) -> Void
    /// Start, fuer `laufzeit_sekunden` in `/gesundheit`.
    let gestartet = Date()
    var tokens: [String: Zugang] = [:]
    var kopplungen: [String: Kopplung] = [:]
    var zaehler = 0
    var profilbestand = Profilbestand.demo
    /// Anfragegrenze je Token wie am Server (openapi, Konventionen): (je Sekunde, Spitze); nil = aus.
    public var anfragegrenze: (jeSekunde: Double, spitze: Double)?
    var eimer: [String: (marken: Double, stand: Double)] = [:]

    public func grenzeSetzen(jeSekunde: Int, spitze: Int) {
        anfragegrenze = jeSekunde > 0 ? (Double(jeSekunde), Double(max(spitze, jeSekunde))) : nil
    }

    /// `429 zu_viele_anfragen` mit `Retry-After`, wenn der Eimer des Tokens leer ist; nil = frei.
    func begrenzt(_ tokenId: String, limit: Int?) -> HTTPAntwort? {
        guard let (je, spitze) = anfragegrenze else { return nil }
        let jetzt = ProcessInfo.processInfo.systemUptime
        var e = eimer[tokenId] ?? (spitze, jetzt)
        e.marken = min(spitze, e.marken + (jetzt - e.stand) * je)
        e.stand = jetzt
        let gewicht = min(spitze, Double(max(1, ((limit ?? 1) + 49) / 50)))
        defer { eimer[tokenId] = e }
        if e.marken >= gewicht { e.marken -= gewicht; return nil }
        let warten = max(1, Int(((gewicht - e.marken) / je).rounded(.up)))
        protokoll("Anfragegrenze: \(tokenId) ueber \(Int(je)) je Sekunde")
        return Self.problem(429, .zuVieleAnfragen, "Zu viele Anfragen (hoechstens \(Int(je)) je Sekunde); in \(warten) Sekunden wieder versuchen.",
                            kopf: [("Retry-After", String(warten))], detailCode: "anfragegrenze",
                            detailWerte: ["je_sekunde": .ganz(Int(je)), "sekunden": .ganz(warten)])
    }

    /// `token`: festes Token mit allen Rechten (wie `--token` beim MCP-Teil); ohne Token nur ueber Pairing.
    public init(katalog: Katalog, token: String?, protokoll: @escaping @Sendable (String) -> Void = { _ in }) {
        self.katalog = katalog
        self.protokoll = protokoll
        if let token {
            tokens[token] = Zugang(tokenId: "tok-fest", name: "Beispiel-Token", rechte: [.lesen, .abspielen, .steuern, .pflegen, .umwandeln, .verwalten])
        }
    }

    /// Byte an Versatz `i` jeder synthetischen Datei.
    public static func byte(_ i: Int64) -> UInt8 {
        UInt8(truncatingIfNeeded: (UInt64(bitPattern: i) &* 0x9E37_79B9_7F4A_7C15) >> 56)
    }

    public static func zustaendig(_ a: HTTPAnfrage) -> Bool {
        a.pfad == praefix || a.pfad.hasPrefix(praefix + "/")
    }

    // MARK: Antworten

    static func json<T: Encodable>(_ status: Int, _ wert: T, kopf: [(String, String)] = []) -> HTTPAntwort {
        let daten = (try? JSONWert.aus(wert).daten()) ?? Data("{}".utf8)
        return HTTPAntwort(status: status, kopf: [("Content-Type", "application/json"), ("Cache-Control", "no-store")] + kopf,
                           inhalt: .daten(daten))
    }

    static func problem(_ status: Int, _ code: Fehlercode, _ detail: String, aktuell: JSONWert? = nil,
                        kopf: [(String, String)] = [], detailCode: String? = nil, detailWerte: [String: JSONWert]? = nil) -> HTTPAntwort {
        var f = Fehler(status: status, code: code, detail: detail, aktuell: aktuell)
        if let detailCode { f.detailCode = detailCode; f.detailWerte = detailWerte }
        let daten = (try? JSONWert.aus(f).daten()) ?? Data()
        return HTTPAntwort(status: status, kopf: [("Content-Type", "application/problem+json")] + kopf, inhalt: .daten(daten))
    }

    /// Dasselbe mit Meldungscode wie am Server (`detail_code`, `detail_werte`; Server-Sitzung 48).
    static func problem(_ status: Int, _ code: Fehlercode, _ m: Meldung, aktuell: JSONWert? = nil, kopf: [(String, String)] = []) -> HTTPAntwort {
        problem(status, code, m.text, aktuell: aktuell, kopf: kopf, detailCode: m.code, detailWerte: m.werteOderNil)
    }

    /// `400 ungueltige_anfrage` mit `feld_ungueltig` wie am Server.
    static func ungueltigesFeld(_ feld: String, _ grund: Meldung) -> HTTPAntwort {
        problem(400, .ungueltigeAnfrage, Meldung("feld_ungueltig", ["feld": .text(feld)]).mitTeil("meldung", grund))
    }

    static func lies<T: Decodable>(_ typ: T.Type, _ a: HTTPAnfrage) -> T? {
        try? JSONWert.lies(a.koerper).als(typ)
    }

    // MARK: Verteilung

    enum Ziel {
        case server, gesundheit, metrics, pairing, pairingVorgang(String), pairingBestaetigen(String)
        case titel, genres, titelEins(String), poster(String), hintergrund(String), logo(String), kandidatBild(String, String), fortschrittListe, serien, serienFolgen(String), datei(String), stream(String), inhalt(String, String), kapitel(String), untertitel(String), untertitelSpur(String, String), aushandeln, ereignisse
        case token(String), ich, geraete, geraet(String), geraetWiedergabe(String), geraetBefehle(String), geraetZustand(String)
        case identitaet(String), pruefberichte(String), pruefen, gleicheFilme, fortschritt(String), versatz(String)
        case liste(String), listenEintrag(String, String)
        case profile, profil(String)
        case quellen, quelle(String), quelleAufraeumen(String), quelleBefunde(String)
        case auftraege, auftrag(String), auftraegeStapel, auftraegeEinreihen, auftragWiederholen(String)
        case einstellungen, auftraegeUebersicht
        case einrichtung, einrichtungLaufwerke
        case aktualisierung, aktualisierungPruefen, aktualisierungEinspielen

        /// Wie am Server: Medien, Bilder und der Ereignisstrom zaehlen nicht zur Anfragegrenze.
        var ohneAnfragegrenze: Bool {
            switch self {
            case .stream, .inhalt, .kapitel, .untertitel, .untertitelSpur, .poster, .hintergrund, .logo, .kandidatBild, .ereignisse: true
            default: false
            }
        }

        init?(_ teile: [String]) {
            switch teile.count {
            case 1 where teile[0] == "server": self = .server
            case 1 where teile[0] == "gesundheit": self = .gesundheit
            case 1 where teile[0] == "metrics": self = .metrics
            case 1 where teile[0] == "pairing": self = .pairing
            case 1 where teile[0] == "einrichtung": self = .einrichtung
            case 2 where teile[0] == "einrichtung" && teile[1] == "laufwerke": self = .einrichtungLaufwerke
            case 1 where teile[0] == "aktualisierung": self = .aktualisierung
            case 2 where teile == ["aktualisierung", "pruefen"]: self = .aktualisierungPruefen
            case 2 where teile == ["aktualisierung", "einspielen"]: self = .aktualisierungEinspielen
            case 2 where teile[0] == "pairing": self = .pairingVorgang(teile[1])
            case 3 where teile[0] == "pairing" && teile[2] == "bestaetigen": self = .pairingBestaetigen(teile[1])
            case 1 where teile[0] == "titel": self = .titel
            case 2 where teile[0] == "listen": self = .liste(teile[1])
            case 3 where teile[0] == "listen": self = .listenEintrag(teile[1], teile[2])
            case 1 where teile[0] == "genres": self = .genres
            case 1 where teile[0] == "quellen": self = .quellen
            case 1 where teile[0] == "auftraege": self = .auftraege
            case 2 where teile == ["auftraege", "stapel"]: self = .auftraegeStapel
            case 2 where teile == ["auftraege", "einreihen"]: self = .auftraegeEinreihen
            case 2 where teile == ["auftraege", "uebersicht"]: self = .auftraegeUebersicht
            case 1 where teile[0] == "einstellungen": self = .einstellungen
            case 2 where teile[0] == "auftraege" && teile[1] != "abholen": self = .auftrag(teile[1])
            case 3 where teile[0] == "auftraege" && teile[2] == "wiederholen": self = .auftragWiederholen(teile[1])
            case 2 where teile[0] == "quellen": self = .quelle(teile[1])
            case 3 where teile[0] == "quellen" && teile[2] == "aufraeumen": self = .quelleAufraeumen(teile[1])
            case 3 where teile[0] == "quellen" && teile[2] == "befunde": self = .quelleBefunde(teile[1])
            case 1 where teile[0] == "serien": self = .serien
            case 3 where teile[0] == "serien" && teile[2] == "folgen": self = .serienFolgen(teile[1])
            case 2 where teile[0] == "titel": self = .titelEins(teile[1])
            case 2 where teile[0] == "dateien": self = .datei(teile[1])
            case 3 where teile[0] == "dateien" && teile[2] == "stream": self = .stream(teile[1])
            case 3 where teile[0] == "dateien" && teile[2] == "kapitel": self = .kapitel(teile[1])
            case 3 where teile[0] == "dateien" && teile[2] == "untertitel": self = .untertitel(teile[1])
            case 4 where teile[0] == "dateien" && teile[2] == "untertitel": self = .untertitelSpur(teile[1], teile[3])
            case 3 where teile[0] == "dateien" && teile[2] == "versatz": self = .versatz(teile[1])
            case 4... where teile[0] == "dateien" && teile[2] == "inhalt": self = .inhalt(teile[1], teile[3...].joined(separator: "/"))
            case 2 where teile == ["wiedergabe", "aushandeln"]: self = .aushandeln
            case 1 where teile[0] == "ereignisse": self = .ereignisse
            case 2 where teile[0] == "tokens": self = .token(teile[1])
            case 1 where teile[0] == "geraete": self = .geraete
            case 2 where teile[0] == "geraete": self = .geraet(teile[1])
            case 3 where teile[0] == "geraete" && teile[2] == "wiedergabe": self = .geraetWiedergabe(teile[1])
            case 3 where teile[0] == "geraete" && teile[2] == "befehle": self = .geraetBefehle(teile[1])
            case 3 where teile[0] == "geraete" && teile[2] == "zustand": self = .geraetZustand(teile[1])
            case 3 where teile[0] == "titel" && teile[2] == "identitaet": self = .identitaet(teile[1])
            case 4 where teile[0] == "titel" && teile[2] == "bilder" && teile[3] == "poster": self = .poster(teile[1])
            case 4 where teile[0] == "titel" && teile[2] == "bilder" && teile[3] == "hintergrund": self = .hintergrund(teile[1])
            case 4 where teile[0] == "titel" && teile[2] == "bilder" && teile[3] == "logo": self = .logo(teile[1])
            case 5 where teile[0] == "titel" && teile[2] == "kandidaten" && teile[4] == "bild": self = .kandidatBild(teile[1], teile[3])
            case 3 where teile[0] == "titel" && teile[2] == "pruefberichte": self = .pruefberichte(teile[1])
            case 1 where teile[0] == "pruefen": self = .pruefen
            case 1 where teile[0] == "ich": self = .ich
            case 1 where teile[0] == "profile": self = .profile
            case 2 where teile[0] == "profile": self = .profil(teile[1])
            case 2 where teile[0] == "pruefen" && teile[1] == "gleiche-filme": self = .gleicheFilme
            case 1 where teile[0] == "fortschritt": self = .fortschrittListe
            case 2 where teile[0] == "fortschritt": self = .fortschritt(teile[1])
            default: return nil
            }
        }

        var methoden: [String] {
            switch self {
            case .server, .gesundheit, .metrics, .datei, .stream, .inhalt, .untertitelSpur: ["GET", "HEAD"]
            case .pairingBestaetigen, .aushandeln, .geraetWiedergabe, .geraetBefehle, .gleicheFilme, .auftraegeStapel, .auftraegeEinreihen, .quelleAufraeumen, .auftragWiederholen, .einrichtung: ["POST"]
            case .pairing, .quellen: ["GET", "POST"]
            case .quelle: ["GET", "DELETE"]
            case .einrichtungLaufwerke, .aktualisierung, .quelleBefunde: ["GET"]
            case .aktualisierungPruefen, .aktualisierungEinspielen: ["POST"]
            case .pairingVorgang, .titel, .genres, .titelEins, .poster, .hintergrund, .logo, .kandidatBild, .fortschrittListe, .serien, .serienFolgen, .ereignisse, .geraete, .pruefen, .kapitel, .untertitel: ["GET"]
            case .ich, .einstellungen: ["GET", "PATCH"]
            case .auftraegeUebersicht: ["GET"]
            case .auftraege: ["GET", "POST"]
            case .auftrag: ["GET", "DELETE"]
            case .profile: ["GET", "POST"]
            case .profil: ["GET", "PATCH", "DELETE"]
            case .token: ["DELETE"]
            case .geraet: ["GET", "PATCH", "DELETE"]
            case .geraetZustand: ["PUT"]
            case .identitaet, .pruefberichte: ["GET", "PUT"]
            case .fortschritt, .listenEintrag: ["GET", "PUT", "DELETE"]
            case .liste: ["GET"]
            case .versatz: ["GET", "PUT"]
            }
        }

        /// nil: ohne Anmeldung. Eigenes Geraet und eigenes Token prueft der Endpunkt selbst.
        func recht(_ methode: String) -> Recht? {
            switch self {
            case .server, .gesundheit, .pairingVorgang, .pairingBestaetigen, .einrichtung: nil
            case .pairing: methode == "POST" ? nil : .verwalten
            case .einrichtungLaufwerke, .aktualisierung, .aktualisierungPruefen, .aktualisierungEinspielen, .quelleBefunde: .verwalten
            case .quellen, .quelle: methode == "GET" ? .lesen : .verwalten
            case .metrics: .messen
            case .titel, .genres, .titelEins, .poster, .hintergrund, .logo, .kandidatBild, .fortschrittListe, .serien, .serienFolgen, .datei, .kapitel, .ereignisse, .geraete, .geraet, .geraetZustand, .pruefen, .token: .lesen
            case .ich: methode == "PATCH" ? .steuern : .lesen
            case .profile, .profil: methode == "GET" ? .lesen : .pflegen
            case .identitaet, .pruefberichte: methode == "PUT" ? .pflegen : .lesen
            case .gleicheFilme, .auftraegeStapel, .auftraegeEinreihen, .quelleAufraeumen, .auftragWiederholen: .pflegen
            case .einstellungen: .verwalten
            case .auftraegeUebersicht: .lesen
            case .auftraege, .auftrag: methode == "GET" ? .lesen : .pflegen
            case .stream, .inhalt, .aushandeln, .untertitel, .untertitelSpur: .abspielen
            case .fortschritt, .versatz, .listenEintrag: methode == "GET" ? .lesen : .abspielen
            case .liste: .lesen
            case .geraetWiedergabe, .geraetBefehle: .steuern
            }
        }
    }

    public func bearbeite(_ a: HTTPAnfrage) async -> HTTPAntwort {
        let (pfad, abfrage) = Self.zerlege(a.pfad)
        let teile = pfad.dropFirst(Self.praefix.count).split(separator: "/").map { Self.entschluessele(String($0)) }
        // detail_code wie beim Server: Pruefpunkte erkennen daran eine Operation, die es hier nicht gibt
        guard let ziel = Ziel(teile) else {
            return Self.problem(404, .nichtGefunden, "Unbekannter Pfad \(pfad)", detailCode: "pfad_unbekannt", detailWerte: ["pfad": .text(pfad)])
        }
        guard ziel.methoden.contains(a.methode) else {
            return Self.problem(405, .methodeNichtErlaubt, "\(a.methode) ist hier nicht erlaubt",
                                kopf: [("Allow", ziel.methoden.joined(separator: ", "))])
        }
        var zugang: Zugang?
        if let recht = ziel.recht(a.methode) {
            let bearer = Self.bearer(a.kopf["authorization"])
            // Kurzlebiger Zugang fuer Player ohne Kopfzeilen (Angebot.url); im Beispiel fest.
            let perZugang = {
                switch ziel {
                case .stream, .inhalt, .untertitelSpur: return abfrage["zugang"]?.first == "z1_beispiel"
                default: return false
                }
            }()
            if !perZugang {
                guard let bearer else {
                    return Self.problem(401, .nichtAngemeldet, "Token fehlt (Authorization: Bearer ...)", kopf: [("WWW-Authenticate", "Bearer")])
                }
                guard let z = tokens[bearer] else {
                    return Self.problem(401, .nichtAngemeldet, "Token unbekannt oder widerrufen", kopf: [("WWW-Authenticate", "Bearer")])
                }
                zugang = z
                guard z.rechte.contains(recht) else {
                    return Self.problem(403, .rechtFehlt, Meldung("recht_noetig", ["recht": .text(recht.rawValue)]))
                }
            }
        }
        if let z = zugang, !ziel.ohneAnfragegrenze, let g = begrenzt(z.tokenId, limit: abfrage["limit"]?.first.flatMap { Int($0) }) { return g }
        if let g = await medienGesperrt(ziel, zugang) { return g }
        switch ziel {
        case .server: return await server()
        case .gesundheit:
            return Self.json(200, Gesundheit(version: Beispielserver.version, laufzeitSekunden: Int(Date().timeIntervalSince(gestartet)), katalogBereit: true, einrichtung: .fertig))
        case .metrics:
            // minimal: Version, Laufzeit, Titel (der echte Server nennt mehr, openapi `/metrics`)
            let text = """
                # HELP filmhort_info Version der Server-Software.
                # TYPE filmhort_info gauge
                filmhort_info{version="\(Beispielserver.version)"} 1
                # HELP filmhort_laufzeit_sekunden Sekunden seit dem Start.
                # TYPE filmhort_laufzeit_sekunden gauge
                filmhort_laufzeit_sekunden \(Int(Date().timeIntervalSince(gestartet)))
                # HELP filmhort_katalog_titel Titel im Katalog.
                # TYPE filmhort_katalog_titel gauge
                filmhort_katalog_titel \(await katalog.alleTitel.count)

                """
            return HTTPAntwort(status: 200, kopf: [("content-type", "text/plain; version=0.0.4; charset=utf-8")], inhalt: .daten(Data(text.utf8)))
        case .pairing: return a.methode == "POST" ? pairing(a) : pairingWartend()
        case .einrichtung:
            // Das Beispiel ist von Anfang an eingerichtet (feste Tokens).
            return Self.problem(409, .schonEingerichtet, "Der Server ist schon eingerichtet; ein Token gibt es ueber die Kopplung.")
        case .einrichtungLaufwerke:
            // Das Beispiel hat keine Platten, nur seinen Katalog im Speicher.
            return Self.json(200, Laufwerke(eintraege: []))
        case .aktualisierung, .aktualisierungPruefen:
            // Das Beispiel hat keinen Aktualisierungskanal.
            return Self.json(200, Beispielserver.aktualisierung)
        case .aktualisierungEinspielen:
            // `trotz_stream` kennt auch das Beispiel (Erweiterung neustart_ankuendigung): falscher Typ 400
            if !a.koerper.isEmpty, Self.lies(AktualisierungEinspielen.self, a) == nil {
                return Self.problem(400, .ungueltigeAnfrage, "version als Text, trotz_stream als Wahrheitswert")
            }
            return Self.problem(409, .keineAktualisierung, "Kein Aktualisierungskanal eingestellt.", detailCode: "aktualisierung_kanal_aus")
        case .quellen where a.methode == "POST":
            guard let anlage = Self.lies(QuelleAnlage.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "pfad ist noetig")
            }
            // Kein Dateisystem im Beispiel: kein Pfad ist ein Ordner.
            return Self.problem(400, .ungueltigeAnfrage, "\(anlage.pfad) ist kein Ordner auf diesem Server.",
                                detailCode: "kein_ordner", detailWerte: ["pfad": .text(anlage.pfad)])
        case .quelle(let id) where a.methode == "DELETE":
            guard await katalog.quellenListe().eintraege.contains(where: { $0.id == id }) else {
                return Self.problem(404, .nichtGefunden, "Quelle \(id) gibt es nicht.", detailCode: "quelle_unbekannt", detailWerte: ["quelle_id": .text(id)])
            }
            return Self.problem(409, .quelleFest, "Quelle \(id) steht in der Konfiguration und laesst sich ueber die API nicht entfernen.")
        case .pairingVorgang(let id): return pairingStatus(id)
        case .pairingBestaetigen(let id): return await bestaetigen(id, a)
        case .titel: return await suche(abfrage, acceptLanguage: a.kopf["accept-language"], konto: zugang.map(konto), profil: aktivesProfil(zugang))
        case .quellen, .quelle:
            // wie der Server: wurzel nur mit pflegen oder verwalten
            let mitWurzel = zugang.map { $0.rechte.contains(.pflegen) || $0.rechte.contains(.verwalten) } ?? false
            let alle = await katalog.quellenListe().eintraege.map { q in var q = q; if !mitWurzel { q.wurzel = nil }; return q }
            guard case let .quelle(id) = ziel else { return Self.json(200, Liste(alle)) }
            guard var q = alle.first(where: { $0.id == id }) else {
                return Self.problem(404, .nichtGefunden, "Quelle \(id) gibt es nicht.", detailCode: "quelle_unbekannt", detailWerte: ["quelle_id": .text(id)])
            }
            q.verwaisteSidecars = await katalog.quelleEinzeln(id)?.verwaisteSidecars
            return Self.json(200, q)
        case .quelleAufraeumen(let id):
            let p = abfrage["probe"]?.first
            if let p, !["1", "0", "true", "false"].contains(p) { return Self.problem(400, .ungueltigeAnfrage, "probe: 1 oder 0") }
            guard let r = await katalog.aufraeumen(id, probe: p == "1" || p == "true") else {
                return Self.problem(404, .nichtGefunden, "Quelle \(id) gibt es nicht.", detailCode: "quelle_unbekannt", detailWerte: ["quelle_id": .text(id)])
            }
            return Self.json(200, r)
        case .quelleBefunde(let id):
            guard let r = await katalog.befunde(id) else {
                return Self.problem(404, .nichtGefunden, "Quelle \(id) gibt es nicht.", detailCode: "quelle_unbekannt", detailWerte: ["quelle_id": .text(id)])
            }
            return Self.json(200, r)
        case .genres:
            guard let s = TitelFilter.textsprache(abfrage["sprache"]?.first, acceptLanguage: a.kopf["accept-language"]) else {
                return Self.ungueltigesFeld("sprache", Meldung("textsprache"))
            }
            return Self.json(200, await katalog.genres(sprache: s))
        case .serien:
            var l = await katalog.serien()
            if let p = aktivesProfil(zugang) {   // nur Serien mit sichtbarer Folge
                var sichtbar: [Serie] = []
                for s in l where !(await sichtbareFolgen(s.id, p) ?? []).isEmpty { sichtbar.append(s) }
                l = sichtbar
            }
            return Self.json(200, Serienliste(eintraege: l, gesamt: l.count))
        case .serienFolgen(let id):
            guard var f = await katalog.serienFolgen(id) else { return Self.problem(404, .nichtGefunden, Meldung("serie_unbekannt", ["serie_id": .text(id)])) }
            // Altersfreigabe wie beim Server: nur sichtbare Folgen; keine sichtbar: 403
            if let p = aktivesProfil(zugang) {
                let sichtbar = await sichtbareFolgen(id, p) ?? []
                if sichtbar.isEmpty, !f.isEmpty {
                    return Self.problem(403, .altersfreigabe, "Serie \(id) ist fuer dieses Profil gesperrt (Altersfreigabe).",
                                        detailCode: "altersfreigabe", detailWerte: ["profil": .text(p.name)])
                }
                f = sichtbar
            }
            if let st = abfrage["staffel"]?.first.flatMap(Int.init) { f = f.filter { $0.serie?.staffel == st } }
            return Self.json(200, Suchergebnis(eintraege: f, gesamt: f.count))
        case .titelEins(let id):
            guard let s = TitelFilter.textsprache(abfrage["sprache"]?.first, acceptLanguage: a.kopf["accept-language"]) else {
                return Self.ungueltigesFeld("sprache", Meldung("textsprache"))
            }
            guard var t = await katalog.titel(id, sprache: s) else { return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            if let g = gesperrt(t, zugang) { return g }
            // Mit Token: gemerkt fuer das Konto, ETag mit .g wie beim Server
            var etag = await katalog.etag(id)
            if let z = zugang {
                let g = await katalog.listenEintrag(Listen.merkliste, konto: konto(z), titel: id) != nil
                t.gemerkt = g
                if g { etag = String(etag.dropLast()) + ".g\"" }
            }
            return Self.json(200, t, kopf: [("ETag", etag), ("Vary", "Accept-Language")])
        case .fortschrittListe:
            // Weiterschauen (openapi.yaml GET /fortschritt): zuletzt geaendert zuerst, Filter gesehen, Seiten mit o<n>
            let limit = abfrage["limit"]?.first.flatMap(Int.init) ?? 50
            guard (1...500).contains(limit) else { return Self.ungueltigesFeld("limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])) }
            var alle = await katalog.alleFortschritte()
            if let g = abfrage["gesehen"]?.first { alle = alle.filter { $0.gesehen == (g == "true") } }
            let start = abfrage["nach"]?.first.flatMap { Int($0.dropFirst()) } ?? 0
            let seite = Array(alle.dropFirst(start).prefix(limit))
            return Self.json(200, FortschrittListe(eintraege: seite, weiter: start + limit < alle.count ? "o\(start + limit)" : nil))
        case .poster(let id):
            // Nur im Demo-Katalog (--demo); sonst wie bisher kein Bild
            guard let png = await katalog.poster(id) else { return Self.problem(404, .nichtGefunden, Meldung("kein_bild", ["art": .text("poster"), "titel_id": .text(id)])) }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], inhalt: .daten(png))
        case .hintergrund(let id):
            // Demo-Katalog: <ordner>/hintergrund/<titel-id>.png (FilmhortMCP/scripts/demo-hintergrund.py)
            guard let png = await katalog.hintergrund(id) else { return Self.problem(404, .nichtGefunden, Meldung("kein_bild", ["art": .text("hintergrund"), "titel_id": .text(id)])) }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], inhalt: .daten(png))
        case .logo(let id):
            // Demo-Katalog: <ordner>/logo/<titel-id>.png; sonst wie der Server ohne TMDB-Schluessel 404 kein_bild
            guard let png = await katalog.logo(id) else { return Self.problem(404, .nichtGefunden, Meldung("kein_bild", ["art": .text("logo"), "titel_id": .text(id)])) }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], inhalt: .daten(png))
        case .kandidatBild(let id, let kandidat):
            // Wie der Server: unbekannter Kandidat 404 kandidat_unbekannt, ohne Bild 404 kein_bild
            switch await katalog.kandidatBild(id, kandidat) {
            case .unbekannt:
                return Self.problem(404, .nichtGefunden, Meldung("kandidat_unbekannt", ["titel_id": .text(id), "kandidat": .text(kandidat)]))
            case .ohne:
                return Self.problem(404, .nichtGefunden, Meldung("kein_bild", ["art": .text("poster"), "titel_id": .text(id)]))
            case .png(let png):
                return HTTPAntwort(status: 200, kopf: [("Content-Type", "image/png"), ("Cache-Control", "max-age=3600")], inhalt: .daten(png))
            }
        case .datei(let id):
            guard let d = await katalog.datei(id) else { return Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            return Self.json(200, d)
        case .stream(let id): return await stream(id, a)
        case .inhalt(let id, let innen): return await stream(id, a, innen: innen)
        case .kapitel(let id):
            guard let k = await katalog.kapitel(id) else { return Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            return Self.json(200, ["eintraege": k])
        case .untertitel(let id):
            guard let u = await katalog.untertitel(id) else { return Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            return Self.json(200, ["eintraege": u])
        case .untertitelSpur(let id, let spur):
            let format = abfrage["format"]?.first ?? "webvtt"
            guard ["webvtt", "roh", "bilder"].contains(format) else {
                return Self.problem(400, .ungueltigeAnfrage, "format: webvtt, roh oder bilder")
            }
            guard let nummer = Int(spur), let liste = await katalog.untertitel(id), liste.contains(where: { $0.spur == nummer }) else {
                return Self.problem(404, .nichtGefunden, "Untertitelspur \(spur) von \(id) gibt es nicht.")
            }
            // Spuren der Technik liefert der Beispielserver nicht aus (keine Medien); Dateien nur als WebVTT und Original
            guard format != "bilder", let t = await katalog.untertitelText(id, spur: nummer, format: format) else {
                return Self.problem(406, .formatNichtVerfuegbar, "Format \(format) fuer Spur \(spur) nicht verfuegbar.")
            }
            let kopf = [("Content-Type", t.typ), ("Content-Disposition", "inline; filename=\"\(t.name)\""), ("Cache-Control", "private, max-age=3600")]
            return HTTPAntwort(status: 200, kopf: kopf, inhalt: .daten(a.methode == "HEAD" ? Data() : Data(t.text.utf8)))
        case .aushandeln: return await aushandeln(a)
        case .ereignisse: return ereignisse(a, zugang, abfrage)
        case .token(let id): return await widerrufe(id, zugang!)
        case .geraete: return Self.json(200, await katalog.geraeteListe())
        case .geraet(let id): return await geraet(id, a, zugang!)
        case .geraetWiedergabe(let id): return await starte(id, a)
        case .geraetBefehle(let id): return await befehl(id, a)
        case .geraetZustand(let id): return await zustand(id, a, zugang!)
        case .identitaet(let id): return await identitaet(id, a, zugang!)
        case .pruefberichte(let id): return await pruefberichte(id, a, abfrage)
        case .pruefen: return await pruefliste(abfrage)
        case .ich: return a.methode == "PATCH" ? ichAendern(a, zugang!) : Self.json(200, ich(zugang!))
        case .profile: return profileAnfrage(a)
        case .profil(let id): return profilAnfrage(id, a)
        case .gleicheFilme:
            guard let e = Self.lies(GleicheFilmeEntscheidung.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Rumpf: {\"titel\": [\"tit-…\", \"tit-…\"], \"entscheidung\": \"zusammenlegen\" | \"getrennt\"}")
            }
            do { return Self.json(200, try await katalog.entscheideGleiche(e)) } catch { return Self.antwort(error) }
        case .auftraege:
            if a.methode == "GET" {
                let status = abfrage["status"]?.first, art = abfrage["art"]?.first
                let l = await katalog.auftragsListe().eintraege.filter { (status == nil || $0.status.rawValue == status) && (art == nil || $0.art.rawValue == art) }
                var m: [Auftrag] = []
                for x in l { m.append(await katalog.mitPlatz(x)) }
                return Self.json(200, Liste(m))
            }
            guard let x = Self.lies(AuftragAnlage.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Rumpf: {\"art\": \"video_umwandeln\", \"titel_id\": \"tit-…\"} oder mit datei_id")
            }
            do {
                let e = W.AuftragAnlegenEingabe(art: x.art, titelId: x.titelId, dateiId: x.dateiId, ziel: x.ziel, parameter: x.parameter)
                let (auftrag, neu) = try await katalog.legeAuftragAnOderVorhanden(e)
                return Self.json(neu ? 201 : 200, await katalog.mitPlatz(auftrag))
            } catch { return Self.antwort(error) }
        case .auftrag(let id):
            await katalog.empfangNachlese()
            if a.methode == "DELETE" {
                do { return Self.json(200, try await katalog.brichAb(id)) } catch { return Self.antwort(error) }
            }
            guard let x = await katalog.auftrag(id) else { return Self.problem(404, .nichtGefunden, Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)])) }
            return Self.json(200, await katalog.mitPlatz(x))
        case .auftragWiederholen(let id):
            do {
                let (x, neu) = try await katalog.wiederhole(id)
                return Self.json(neu ? 201 : 200, await katalog.mitPlatz(x))
            } catch { return Self.antwort(error) }
        case .einstellungen:
            guard a.methode == "PATCH" else { return Self.json(200, await katalog.einstellungen()) }
            guard let x = Self.lies(EinstellungenAenderung.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Rumpf: {\"umwandlung_nachtfenster\": \"23:00-06:30\", \"umwandlung_gleichzeitig\": 1}")
            }
            // Alter Name statt des neuen (Veraltet, bis Protokoll 1.0.0): Kopf Deprecation wie der Server
            var kopf: [(String, String)] = []
            if case let .objekt(o)? = try? JSONWert.lies(a.koerper),
               Veraltet.alteFelder(in: o.keys).contains(where: { o[Veraltet.felder[$0] ?? ""] == nil }) {
                kopf.append(("Deprecation", Veraltet.kopf))
            }
            do { return Self.json(200, try await katalog.einstellungenAendern(x).0, kopf: kopf) } catch { return Self.antwort(error) }
        case .auftraegeUebersicht:
            return Self.json(200, await katalog.auftragsuebersicht())
        case .auftraegeEinreihen:
            var e = Einreihen()
            if !a.koerper.isEmpty {
                guard let x = Self.lies(Einreihen.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Rumpf: {\"grenze\": 100, \"parameter\": {...}}") }
                e = x
            }
            if let p = abfrage["probe"]?.first { e.probe = p == "1" || p == "true" }
            do {
                let r = try await katalog.einreihen(e)
                return Self.json(!r.probe && r.neu > 0 ? 201 : 200, r)
            } catch { return Self.antwort(error) }
        case .auftraegeStapel:
            // wie am Server (openapi POST /auftraege/stapel): 201 mit mindestens einem neuen Auftrag, sonst 200
            guard let s = Self.lies(AuftragsStapel.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Rumpf: {\"art\": \"video_umwandeln\", \"titel_ids\": [\"tit-…\"]} oder {\"art\": …, \"serie_id\": \"ser-…\", \"staffel\": 1}")
            }
            do {
                let r = try await katalog.stapelAnlegen(s)
                return Self.json(r.neu > 0 ? 201 : 200, r)
            } catch { return Self.antwort(error) }
        case .fortschritt(let id): return await fortschritt(id, a, zugang)
        case .liste(let name): return await liste(name, abfrage, a, zugang!)
        case .listenEintrag(let name, let id): return await listenEintrag(name, id, a, zugang!)
        case .versatz(let id): return await versatz(id, a, zugang)
        }
    }

    static func zerlege(_ ziel: String) -> (String, [String: [String]]) {
        guard let q = ziel.firstIndex(of: "?") else { return (ziel, [:]) }
        var abfrage: [String: [String]] = [:]
        for teil in ziel[ziel.index(after: q)...].split(separator: "&") {
            let kv = teil.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let schluessel = entschluessele(String(kv[0]))
            let wert = kv.count > 1 ? entschluessele(String(kv[1]), plusIstLeer: true) : ""
            abfrage[schluessel, default: []].append(wert)
        }
        return (String(ziel[..<q]), abfrage)
    }

    /// Prozent-Kodierung aufloesen (FoundationEssentials hat kein `removingPercentEncoding`).
    /// Ungueltige Folgen bleiben stehen.
    public static func entschluessele(_ s: String, plusIstLeer: Bool = false) -> String {
        var aus = [UInt8]()
        var b = Array(s.utf8)[...]
        func ziffer(_ z: UInt8) -> UInt8? {
            switch z {
            case 0x30...0x39: z - 0x30
            case 0x41...0x46: z - 0x37
            case 0x61...0x66: z - 0x57
            default: nil
            }
        }
        while let z = b.first {
            b = b.dropFirst()
            if z == 0x25, b.count >= 2, let h = ziffer(b[b.startIndex]), let l = ziffer(b[b.startIndex + 1]) {
                aus.append(h << 4 | l)
                b = b.dropFirst(2)
            } else {
                aus.append(plusIstLeer && z == 0x2B ? 0x20 : z)
            }
        }
        return String(decoding: aus, as: UTF8.self)
    }

    static func bearer(_ wert: String?) -> String? {
        guard let t = wert?.getrimmtLeer, t.count > 7, t.prefix(7).lowercased() == "bearer " else { return nil }
        let g = t.dropFirst(7).getrimmtLeer
        return g.isEmpty ? nil : g
    }

    // MARK: Server und Pairing

    func server() async -> HTTPAntwort {
        Self.json(200, ServerAuskunft(name: await katalog.servername, serverId: "srv-beispiel",
                                      software: Programm(name: "mcp-beispielserver", version: Beispielserver.version),
                                      erweiterungen: ["mcp", .befunde, .aktualisierung, .quellenLaufzeit, .einrichtung, .gesundheit, .metriken, .pairingWartend, .neustartAnkuendigung],
                                      mcpPfad: "/mcp", pairingOffen: true, einrichtung: .fertig))
    }

    func aufraeumen() {
        let jetzt = Date()
        for (id, k) in kopplungen where k.vorgang.status == .wartet && k.ablauf < jetzt {
            kopplungen[id]?.vorgang.status = .abgelaufen
        }
    }

    func pairingWartend() -> HTTPAntwort {
        aufraeumen()
        let w = kopplungen.values.filter { $0.vorgang.status == .wartet }.sorted { $0.ablauf > $1.ablauf }.map { k in
            PairingWartend(id: k.vorgang.id, codeLaenge: k.vorgang.codeLaenge, gueltigBis: k.vorgang.gueltigBis,
                           geraetName: k.anfrage.geraetName, geraetArt: k.anfrage.geraetArt, plattform: k.anfrage.plattform, code: k.code)
        }
        return Self.json(200, Liste(w))
    }

    func pairing(_ a: HTTPAnfrage) -> HTTPAntwort {
        guard let anfrage = Self.lies(PairingAnfrage.self, a), !anfrage.geraetName.isEmpty, !anfrage.plattform.isEmpty else {
            return Self.problem(400, .ungueltigeAnfrage, "geraet_name, geraet_art und plattform sind noetig")
        }
        aufraeumen()
        guard kopplungen.values.filter({ $0.vorgang.status == .wartet }).count < Self.hoechstensWartend else {
            return Self.problem(429, .zuVieleAnfragen, "Es warten schon \(Self.hoechstensWartend) Kopplungen.", kopf: [("Retry-After", "60")])
        }
        zaehler += 1
        let id = "pair-" + hex((0..<4).map { _ in UInt8.random(in: 0...255) })
        let code = Katalog.ziffern(Int.random(in: 0..<1_000_000), 6)
        let ablauf = Date().addingTimeInterval(300)
        let v = PairingVorgang(id: id, status: .wartet, codeLaenge: Self.codeLaenge,
                               gueltigBis: ablauf.formatted(.iso8601), geraetName: anfrage.geraetName)
        kopplungen[id] = Kopplung(vorgang: v, anfrage: anfrage, code: code, ablauf: ablauf)
        // Gleiche Zeile wie der echte Server, damit `pruefen --pairing-log` beide liest.
        protokoll("Kopplung \(id): Geraet \"\(anfrage.geraetName)\" (\(anfrage.geraetArt.rawValue), \(anfrage.plattform)) meldet sich. Code \(code), gueltig bis \(v.gueltigBis)")
        return Self.json(201, v, kopf: [("Location", "\(Self.praefix)/pairing/\(id)")])
    }

    func pairingStatus(_ id: String) -> HTTPAntwort {
        aufraeumen()
        guard let k = kopplungen[id] else { return Self.problem(404, .nichtGefunden, Meldung("kopplung_unbekannt", ["kopplung_id": .text(id)])) }
        return Self.json(200, k.vorgang)
    }

    func bestaetigen(_ id: String, _ a: HTTPAnfrage) async -> HTTPAntwort {
        aufraeumen()
        guard let b = Self.lies(PairingBestaetigung.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Feld code fehlt") }
        guard var k = kopplungen[id] else { return Self.problem(404, .nichtGefunden, Meldung("kopplung_unbekannt", ["kopplung_id": .text(id)])) }
        guard k.vorgang.status == .wartet else {
            return Self.problem(410, .pairingAbgelaufen, "Kopplung \(id) ist \(k.vorgang.status.rawValue). Neu anfragen.")
        }
        guard b.code == k.code else {
            k.fehlversuche += 1
            if k.fehlversuche >= 5 { k.vorgang.status = .verworfen }
            kopplungen[id] = k
            return Self.problem(400, .codeFalsch, "Code falsch, noch \(max(0, 5 - k.fehlversuche)) Versuche.")
        }
        k.vorgang.status = .gekoppelt
        kopplungen[id] = k
        let token = "mh1_beispiel_" + hex((0..<16).map { _ in UInt8.random(in: 0...255) })
        let rechte: [Recht] = await katalog.kopplungRechte ?? [.lesen, .abspielen, .steuern]
        let g = await katalog.registriere(name: k.anfrage.geraetName, art: k.anfrage.geraetArt, plattform: k.anfrage.plattform,
                                          faehigkeiten: k.anfrage.faehigkeiten)
        let tokenId = "tok-\(Katalog.ziffern(zaehler, 4))"
        tokens[token] = Zugang(tokenId: tokenId, name: k.anfrage.geraetName, rechte: rechte, geraetId: g.id)
        protokoll("Kopplung \(id): gekoppelt als \(g.id) mit \(rechte.map(\.rawValue).joined(separator: ","))")
        return Self.json(200, PairingErgebnis(geraetId: g.id, token: token, tokenId: tokenId, rechte: rechte))
    }

    // MARK: Titel

    /// If-Match aus einer Detailantwort mit `.g` (gemerkt) gilt wie ohne.
    static func ohneGemerkt(_ etag: String) -> String { etag.hasSuffix(".g\"") ? String(etag.dropLast(3)) + "\"" : etag }

    /// Folgen einer Serie, die das Profil sieht (Altersfreigabe); nil, wenn es die Serie nicht gibt.
    func sichtbareFolgen(_ serie: String, _ p: Profil) async -> [TitelKurz]? {
        guard let f = await katalog.serienFolgen(serie) else { return nil }
        var r: [TitelKurz] = []
        for t in f where p.sieht(fsk: await katalog.titel(t.id)?.metadaten?.fsk) { r.append(t) }
        return r
    }

    func suche(_ q: [String: [String]], acceptLanguage: String? = nil, konto: String? = nil, profil: Profil? = nil) async -> HTTPAntwort {
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 20
        // openapi.yaml: Limit 1 bis 500 (vorher hier 100; die App fragt die Mediathek mit 200 ab)
        guard (1...500).contains(limit) else { return Self.ungueltigesFeld("limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])) }
        let start: Int
        if q["nach"] == nil, q["weiter"] != nil {
            return Self.problem(400, .ungueltigeAnfrage, "weiter: die Fortsetzung heisst nach (Wert aus weiter der vorigen Seite)")
        }
        if let nach = q["nach"]?.first {
            guard nach.hasPrefix("o"), let n = Int(nach.dropFirst()), n >= 0 else {
                return Self.ungueltigesFeld("nach", Meldung("cursor"))
            }
            start = n
        } else { start = 0 }
        let status = q["status"].map { $0.map { Zuordnungsstatus(rawValue: $0) } }
        let art = q["art"]?.first.map { TitelArt(rawValue: $0) }
        var filter: TitelFilter
        switch TitelFilter.aus(q, acceptLanguage: acceptLanguage) {
        case .success(let f): filter = f
        case .failure(let u): return Self.problem(400, .ungueltigeAnfrage, u.text)
        }
        // Altersfreigabe des Profils wie der Filter fsk (Titel ohne Angabe fallen weg)
        if let grenze = profil?.fsk { filter.fsk = min(filter.fsk ?? grenze, grenze) }
        let alle = await katalog.liste(suche: q["suche"]?.first, status: status, art: art, filter: filter)
        var seite = Array(alle.eintraege.dropFirst(start).prefix(limit))
        if let konto {
            let gemerkt = await katalog.listenTitel(Listen.merkliste, konto: konto)
            for i in seite.indices { seite[i].gemerkt = gemerkt.contains(seite[i].id) }
        }
        let weiter = start + limit < alle.eintraege.count ? "o\(start + limit)" : nil
        return Self.json(200, Suchergebnis(eintraege: seite, weiter: weiter, gesamt: alle.gesamt))
    }

    func aushandeln(_ a: HTTPAnfrage) async -> HTTPAntwort {
        guard let anfrage = Self.lies(AushandelnAnfrage.self, a) else {
            return Self.problem(400, .ungueltigeAnfrage, "titel_id und faehigkeiten sind noetig")
        }
        guard await katalog.titel(anfrage.titelId) != nil else {
            return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(anfrage.titelId)]))
        }
        do {
            let antwort = try await katalog.handleAus(titelID: anfrage.titelId, faehigkeiten: anfrage.faehigkeiten,
                                                      sprachen: anfrage.sprachen ?? ["ger", "eng"])
            return Self.json(200, antwort)
        } catch {
            return Self.problem(400, .ungueltigeAnfrage, "\(error)")
        }
    }

    // MARK: Stream

    enum Bereich: Equatable {
        case ganz
        case teil(Int64, Int64)
        case unerfuellbar
    }

    /// Ein Bereich nach RFC 9110 14.1.2; mehrere Bereiche oder unlesbare Angaben: ganze Datei.
    public static func bereich(_ wert: String?, groesse: Int64) -> (Int64, Int64)?? {
        switch bereichIntern(wert, groesse: groesse) {
        case .ganz: return .some(nil)
        case .teil(let a, let b): return .some((a, b))
        case .unerfuellbar: return nil
        }
    }

    static func bereichIntern(_ wert: String?, groesse: Int64) -> Bereich {
        guard let wert, wert.hasPrefix("bytes="), !wert.contains(",") else { return .ganz }
        let spec = wert.dropFirst(6).getrimmtLeer
        guard let strich = spec.firstIndex(of: "-") else { return .ganz }
        let links = spec[..<strich], rechts = spec[spec.index(after: strich)...]
        if links.isEmpty {
            guard let n = Int64(rechts), n >= 0 else { return .ganz }
            if n == 0 || groesse == 0 { return .unerfuellbar }
            return .teil(max(0, groesse - n), groesse - 1)
        }
        guard let a = Int64(links), a >= 0 else { return .ganz }
        if a >= groesse { return .unerfuellbar }
        if rechts.isEmpty { return .teil(a, groesse - 1) }
        guard let b = Int64(rechts), b >= a else { return .ganz }
        return .teil(a, min(b, groesse - 1))
    }

    /// `/stream` und `/inhalt/{innen}`. Testmedien kommen von der Platte, alle anderen Dateien sind ein
    /// festes Bytemuster (`byte`) in der Groesse aus dem Katalog.
    func stream(_ id: String, _ a: HTTPAnfrage, innen: String? = nil) async -> HTTPAntwort {
        guard var d = await katalog.datei(id) else { return Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
        var platte: String?
        if let wurzel = await katalog.lokalerPfad(id) {
            let ordner = (try? FileManager.default.contentsOfDirectory(atPath: wurzel)) != nil
            if let innen {
                let teile = innen.split(separator: "/")
                guard ordner, !teile.isEmpty, !teile.contains(where: { $0 == ".." || $0 == "." }) else {
                    return Self.problem(404, .nichtGefunden, "\(innen) gibt es in \(id) nicht.")
                }
                platte = Pfad.dazu(wurzel, teile.joined(separator: "/"))
            } else {
                guard !ordner else {
                    return Self.problem(404, .nichtGefunden, "\(id) ist ein Disc-Ordner; einzelne Dateien ueber /dateien/\(id)/inhalt/{pfad}.")
                }
                platte = wurzel
            }
            guard let p = platte, let n = (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? nil else {
                return Self.problem(404, .nichtGefunden, "\(innen ?? id) gibt es nicht.")
            }
            d.groesse = n
            if innen != nil { d.art = DateiArt(rawValue: Pfad.endung(p).lowercased()) }
        } else if innen != nil {
            return Self.problem(404, .nichtGefunden, "Datei \(id): innere Dateien gibt es im Beispiel nur bei Testmedien.")
        }
        guard let ort = d.speicherorte.first else { return Self.problem(404, .nichtGefunden, "Datei \(id) hat keinen Speicherort.") }
        let quelle = await katalog.quellenListe().eintraege.first { $0.id == ort.quelleId }
        if quelle?.erreichbar == false {
            return Self.problem(503, .quelleNichtErreichbar, Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(ort.quelleId)]), kopf: [("Retry-After", "30")])
        }
        let groesse = platte != nil ? (d.groesse ?? 0) : (d.groesse ?? ort.groesse ?? 0)
        let etag = "\"\(id)-\(innen.map { $0.replacingOccurrences(of: "/", with: "_") + "-" } ?? "")\(groesse)\""
        var kopf: [(String, String)] = [
            ("Accept-Ranges", "bytes"), ("ETag", etag), ("Last-Modified", Self.geaendert),
            ("Content-Type", Self.inhaltstyp(d.art.rawValue)),
        ]
        var bereich = Self.bereichIntern(a.kopf["range"], groesse: groesse)
        if let ifRange = a.kopf["if-range"], ifRange != etag, ifRange != Self.geaendert { bereich = .ganz }
        let status: Int, von: Int64, bis: Int64
        switch bereich {
        case .unerfuellbar:
            return Self.problem(416, .bereichUnerfuellbar, "Bereich ausserhalb von \(groesse) Bytes",
                                kopf: [("Content-Range", "bytes */\(groesse)")])
        case .ganz: (status, von, bis) = (200, 0, groesse - 1)
        case .teil(let x, let y):
            (status, von, bis) = (206, x, y)
            kopf.append(("Content-Range", "bytes \(x)-\(y)/\(groesse)"))
        }
        kopf.append(("Content-Length", String(bis - von + 1)))
        if a.methode == "HEAD" { return HTTPAntwort(status: status, kopf: kopf, inhalt: .daten(Data())) }
        if let p = platte {
            return HTTPAntwort(status: status, kopf: kopf, inhalt: .strom { schreiber in
                let fd = open(p, O_RDONLY)
                guard fd >= 0 else { return }
                defer { close(fd) }
                var puffer = [UInt8](repeating: 0, count: 65_536)
                var pos = von
                while pos <= bis {
                    let soll = Int(min(bis - pos + 1, 65_536))
                    let n = puffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, soll, off_t(pos)) }
                    guard n > 0, schreiber.schreibe(Data(puffer[0..<n])) else { return }
                    pos += Int64(n)
                }
            })
        }
        return HTTPAntwort(status: status, kopf: kopf, inhalt: .strom { schreiber in
            var pos = von
            while pos <= bis {
                let ende = min(bis, pos + 65_535)
                let stueck = Data((pos...ende).map(Self.byte))
                guard schreiber.schreibe(stueck) else { return }
                pos = ende + 1
            }
        })
    }

    func fortschritt(_ titel: String, _ a: HTTPAnfrage, _ zugang: Zugang?) async -> HTTPAntwort {
        switch a.methode {
        case "GET":
            guard let f = await katalog.fortschritt(titel) else { return Self.problem(404, .nichtGefunden, "Kein Fortschritt fuer \(titel).") }
            return Self.json(200, f)
        case "DELETE":
            await katalog.loescheFortschritt(titel)
            return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
        default:
            guard let m = Self.lies(FortschrittMeldung.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "FortschrittMeldung erwartet: position, geaendert_am")
            }
            switch await katalog.setzeFortschritt(titel, m, geraet: zugang?.geraetId) {
            case .gespeichert(let f): return Self.json(200, f)
            case .veraltet(let f):
                return Self.problem(409, .fortschrittVeraltet, "Gespeicherter Stand ist juenger (\(f.geaendertAm)).", aktuell: try? JSONWert.aus(f))
            case .titelUnbekannt: return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titel)]))
            }
        }
    }

    func versatz(_ datei: String, _ a: HTTPAnfrage, _ zugang: Zugang?) async -> HTTPAntwort {
        let unbekannt = { Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(datei)])) }
        guard a.methode == "PUT" else { return await katalog.versatz(datei).map { Self.json(200, $0) } ?? unbekannt() }
        guard let m = Self.lies(VersatzMeldung.self, a) else {
            return Self.problem(400, .ungueltigeAnfrage, "VersatzMeldung erwartet: ton_ms, untertitel_ms (ganze Millisekunden)")
        }
        let g = Versatz.grenzeMs
        for (feld, w) in [("ton_ms", m.tonMs), ("untertitel_ms", m.untertitelMs)] {
            if let w, !(-g...g).contains(w) {
                let grund = Meldung("bereich", ["von": .ganz(-g), "bis": .ganz(g)])
                let mel = Meldung("feld_ungueltig", ["feld": .text(feld)]).mitTeil("meldung", grund)
                var f = Fehler(status: 400, code: .ungueltigeAnfrage, detail: mel.text)
                f.detailCode = mel.code
                f.detailWerte = mel.werteOderNil
                let daten = (try? JSONWert.aus(f).daten()) ?? Data()
                return HTTPAntwort(status: 400, kopf: [("Content-Type", "application/problem+json")], inhalt: .daten(daten))
            }
        }
        return await katalog.setzeVersatz(datei, m, geraet: zugang?.geraetId).map { Self.json(200, $0) } ?? unbekannt()
    }

    static func inhaltstyp(_ art: String) -> String {
        switch art {
        case "mkv": "video/x-matroska"
        case "mp4": "video/mp4"
        case "m2ts": "video/mp2t"
        case "iso": "application/x-iso9660-image"
        case "vob": "video/mpeg"
        default: "application/octet-stream"
        }
    }
}

extension StringProtocol {
    var getrimmtLeer: String {
        var t = Substring(self)
        while let f = t.first, f == " " || f == "\t" { t.removeFirst() }
        while let l = t.last, l == " " || l == "\t" { t.removeLast() }
        return String(t)
    }
}

/// Antwort von `GET /fortschritt`
struct FortschrittListe: Encodable {
    var eintraege: [Fortschritt]
    var weiter: String?
}
