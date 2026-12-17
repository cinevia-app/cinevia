import FilmhortProtokoll
import Foundation

public enum Ergebnis: String, Codable, Sendable {
    case bestanden, abweichung, uebersprungen
}

public enum Pflicht: String, Codable, Sendable {
    case muss = "MUSS", soll = "SOLL"
}

/// Stufen aus konformitaet.md 1: was ein Client der Stufe vom Server braucht.
public enum Stufe: String, Codable, Sendable, Comparable, CaseIterable {
    case a = "A", b = "B", c = "C"

    public static func < (l: Stufe, r: Stufe) -> Bool {
        allCases.firstIndex(of: l)! < allCases.firstIndex(of: r)!
    }
}

/// Ein Pruefpunkt aus protokoll/konformitaet.md 3.4.
public struct Pruefpunkt: Codable, Sendable {
    public var id: String
    public var titel: String
    public var pflicht: Pflicht
    /// Stelle in openapi.yaml oder konformitaet.md.
    public var bezug: String
    public var stufe: Stufe
}

public struct Befund: Codable, Sendable {
    public var punkt: Pruefpunkt
    public var ergebnis: Ergebnis
    public var meldungen: [String]
    public var anfragen: [Austausch]
    public var ms: Int
}

public struct Einstellungen: Sendable {
    public var url: URL
    public var token: String?
    /// Datei, in die der Server sein Log schreibt; daraus liest die Pruefung den Pairing-Code.
    public var pairingLog: String?
    /// Code fest vorgegeben (Pruefserver mit festem Code).
    public var pairingCode: String?
    public var unsicher: Bool
    public var pin: String?
    public var sseSekunden: Double
    /// Datei-ID fuer die Range-Pruefung, wenn der Server keine Titel hat.
    public var datei: String?
    /// Nur diese Punkte (IDs), unabhaengig von der Stufe; nil = alle bis `stufe`.
    public var nur: Set<String>?
    /// Bis zu welcher Stufe geprueft wird. B und C brauchen ein Geraete-Token aus dem Pairing,
    /// C ausserdem ein Token mit `pflegen` (S36 aendert einen Titel und stellt ihn wieder her).
    public var stufe: Stufe
    /// Ordner mit den Testmedien und ihren Sollwerten (pruefen/testmedien.sh) fuer S40.
    public var testmedien: String?
    /// S61 liest eine Quelle wirklich ein (`POST /quellen/{id}/scannen`); ohne nur Fehlerfaelle ohne Wirkung.
    public var scannen: Bool
    /// S68: Datei fuer den gemerkten Stand; fehlt sie, schreibt S68 sie, sonst vergleicht er (nach dem Wiederherstellen).
    public var stand: String?
    /// S70: Datei fuer den Stand am Server einer aelteren Fassung; fehlt sie, schreibt S70 sie, sonst vergleicht er
    /// (nach dem Start des heutigen Servers auf demselben Datenverzeichnis).
    public var altStand: String?
    /// S73: Ordner in einer Quelle, in dem die Pruefung einen eigenen Unterordner anlegen, umbenennen und loeschen darf
    /// (nur lokal; nil = S73 uebersprungen).
    public var bewegen: String?
    /// S74 spielt die angebotene Fassung wirklich ein (Warten auf Streams, Ankuendigung, Neustart): nur gegen einen
    /// Wegwerf-Server mit kurzer Frist (scripts/freigabe-probe.sh), nie gegen einen echten.
    public var neustartProbe = false
    /// S76 legt einen Auftrag `untertitel_erkennen` an und bricht ihn wieder ab (nur lokal, nie gegen einen echten
    /// Server: ein Umwandler mit tesseract koennte ihn in der kurzen Zeit abholen).
    public var erkennen = false
    /// S78 legt ein Token mit `umwandeln` und einen Auftrag `glaetten` an, holt ihn ab, ohne den Empfang zu bestaetigen,
    /// und entfernt beides wieder (nur lokal, ohne laufenden Umwandler).
    public var vergabe = false

    public init(url: URL, token: String? = nil, pairingLog: String? = nil, pairingCode: String? = nil, unsicher: Bool = false,
                pin: String? = nil, sseSekunden: Double = 25, datei: String? = nil, nur: Set<String>? = nil, stufe: Stufe = .a,
                testmedien: String? = nil, scannen: Bool = false, stand: String? = nil, altStand: String? = nil, bewegen: String? = nil) {
        self.url = url
        self.token = token
        self.pairingLog = pairingLog
        self.pairingCode = pairingCode
        self.unsicher = unsicher
        self.pin = pin
        self.sseSekunden = sseSekunden
        self.datei = datei
        self.nur = nur
        self.stufe = stufe
        self.testmedien = testmedien
        self.scannen = scannen
        self.stand = stand
        self.altStand = altStand
        self.bewegen = bewegen
    }
}

/// Punkt nicht pruefbar (Voraussetzung fehlt): `uebersprungen` mit Grund.
struct Ueberspringen: Error { var grund: String }
/// Weiter pruefen sinnlos (z. B. Antwort unlesbar): `abweichung`.
struct Abbruch: Error { var grund: String }

/// Stand, den die Punkte nacheinander aufbauen.
final class Kontext: @unchecked Sendable {
    var token: String?
    var tokenQuelle = ""
    var auskunft: ServerAuskunft?
    var pairing: PairingVorgang?
    var pairingErgebnis: PairingErgebnis?
    var titel: [TitelKurz] = []
    /// Stichprobe fuer S15, S17, S45, S47 (`PlanStichprobe.swift`).
    var stichprobe: [TitelKurz]?
    var titelVoll: Titel?
    var angebote: [Angebot] = []
    var dateiId: String?
    var dateiQuelle = ""
    var groesse: Int64?
    var etag: String?
    var anfang: Data?
    var hinweise: [String] = []
    /// Abbild-Fassungen aus S41 (Titel, Datei), fuer S45.
    var abbilder: [(titel: String, datei: Datei)] = []
    /// Was ein Beobachter-Strom in S28 bis S30 sah (fuer Last-Event-ID und Filter).
    var beobachtet: [SSEEreignis] = []
    var pruefliste: Pruefliste?
    /// Titel, fuer die S15 ein Angebot bekam (S17 prueft die Regel an ihnen).
    var angebotTitel: [String] = []
    /// S42 hat das Token aus dem Pairing widerrufen bzw. das Geraet entfernt.
    var pairingWiderrufen = false
    var pairingEntfernt = false
}

/// Fuehrt den Pruefplan (Stufe A, auf Wunsch B und C) gegen einen Server aus.
public final class Pruefung: @unchecked Sendable {
    public let einstellungen: Einstellungen
    public let klient: Klient
    let k = Kontext()
    var meldungen: [String] = []

    public init(_ e: Einstellungen) {
        einstellungen = e
        klient = Klient(url: e.url, unsicher: e.unsicher, pin: e.pin)
        k.token = e.token
        if e.token != nil { k.tokenQuelle = "--token" }
    }

    // MARK: Hilfen fuer die Punkte

    /// Bedingung pruefen; bei false eine Abweichung vermerken.
    @discardableResult
    func pruefe(_ bedingung: Bool, _ meldung: @autoclosure () -> String) -> Bool {
        if !bedingung { meldungen.append(meldung()) }
        return bedingung
    }

    func dekodiere<T: Decodable>(_ typ: T.Type, _ a: Antwort, _ was: String) throws -> T {
        do {
            return try Protokoll.decoder.decode(typ, from: a.daten)
        } catch {
            throw Abbruch(grund: "\(was): Antwort passt nicht zum Schema \(typ) (\(Self.kurz(error)))")
        }
    }

    static func kurz(_ f: Error) -> String {
        switch f as? DecodingError {
        case .keyNotFound(let k, let c)?: return "Feld \((c.codingPath + [k]).map(\.stringValue).joined(separator: ".")) fehlt"
        case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?: return "Feld \(c.codingPath.map(\.stringValue).joined(separator: ".")): falscher Typ"
        case .dataCorrupted(let c)?: return c.codingPath.isEmpty ? "kein JSON" : "Feld \(c.codingPath.map(\.stringValue).joined(separator: ".")): ungueltig"
        default: return "\(f)"
        }
    }

    /// Fehlerantwort nach RFC 9457 mit erwartetem Status und Code.
    func problem(_ a: Antwort, _ status: Int, _ code: String, _ was: String) {
        guard pruefe(a.status == status, "\(was): Status \(a.status) statt \(status)") else {
            if a.status == 404, status != 404 { meldungen.append("\(was): Endpunkt fehlt oder Pfad unbekannt (404)") }
            return
        }
        pruefe(a.inhaltstyp == "application/problem+json", "\(was): Content-Type \(a.inhaltstyp) statt application/problem+json")
        guard let f = try? Protokoll.decoder.decode(Fehler.self, from: a.daten) else {
            meldungen.append("\(was): Koerper ist kein Fehler nach Schema (type, title, status, code)")
            return
        }
        pruefe(f.code.rawValue == code, "\(was): code \(f.code.rawValue) statt \(code)")
        pruefe(f.status == a.status, "\(was): status im Koerper \(f.status), im Kopf \(a.status)")
        pruefe(f.code.istBekannt, "\(was): code \(f.code.rawValue) steht nicht in der Liste der Fehlercodes")
    }

    func json(_ a: Antwort, _ was: String) {
        pruefe(a.inhaltstyp == "application/json", "\(was): Content-Type \(a.inhaltstyp) statt application/json")
    }

    func token() throws -> String {
        guard let t = k.token else { throw Ueberspringen(grund: "kein Token (--token oder Pairing mit Code)") }
        return t
    }

    static func kodiere<T: Encodable>(_ w: T) -> Data { (try? Protokoll.encoder.encode(w)) ?? Data() }

    // MARK: Ablauf

    public func fuehreAus(fortschritt: (Befund) -> Void = { _ in }) async -> Bericht {
        let beginn = Date()
        var befunde: [Befund] = []
        for (punkt, arbeit) in plan {
            if let nur = einstellungen.nur {
                if !nur.contains(punkt.id) { continue }
            } else if punkt.stufe > einstellungen.stufe { continue }
            meldungen = []
            let vorher = klient.aufgezeichnet.count
            let start = Date()
            var ergebnis = Ergebnis.bestanden
            do {
                try await arbeit()
                if !meldungen.isEmpty { ergebnis = .abweichung }
            } catch let u as Ueberspringen {
                ergebnis = meldungen.isEmpty ? .uebersprungen : .abweichung
                meldungen.append("uebersprungen: \(u.grund)")
            } catch let a as Abbruch {
                ergebnis = .abweichung
                meldungen.append(a.grund)
            } catch {
                ergebnis = .abweichung
                meldungen.append("\(error)")
            }
            let b = Befund(punkt: punkt, ergebnis: ergebnis, meldungen: meldungen,
                           anfragen: Array(klient.aufgezeichnet.dropFirst(vorher)), ms: Int(Date().timeIntervalSince(start) * 1000))
            befunde.append(b)
            fortschritt(b)
        }
        await aufraeumen()
        return Bericht(url: klient.basis.absoluteString, stufe: einstellungen.stufe, beginn: beginn.formatted(.iso8601),
                       dauerMs: Int(Date().timeIntervalSince(beginn) * 1000),
                       server: k.auskunft, token: k.tokenQuelle, befunde: befunde, hinweise: k.hinweise)
    }

    /// Geraet und Token aus dem Pairing dieser Pruefung wieder entfernen: erst entkoppeln
    /// (`DELETE /geraete/{id}`, widerruft die Tokens mit), sonst nur das Token widerrufen.
    func aufraeumen() async {
        guard let e = k.pairingErgebnis, !k.pairingEntfernt else { return }
        if k.pairingWiderrufen { return }   // Hinweis steht schon von S42
        if let a = try? await klient.anfrage("DELETE", "/geraete/\(e.geraetId)", token: e.token), a.status == 204 || a.status == 200 {
            k.hinweise.append("Geraet \(e.geraetId) aus dem Pairing dieser Pruefung wieder entkoppelt (Token \(e.tokenId) damit widerrufen).")
            return
        }
        if let a = try? await klient.anfrage("DELETE", "/tokens/\(e.tokenId)", token: e.token) {
            k.hinweise.append(a.status == 204 || a.status == 200
                ? "Token \(e.tokenId) aus dem Pairing dieser Pruefung wieder widerrufen."
                : "Token \(e.tokenId) aus dem Pairing dieser Pruefung konnte nicht widerrufen werden (Status \(a.status)); bitte am Server widerrufen.")
        }
    }

    // MARK: Plan

    static func punkt(_ id: String, _ titel: String, _ pflicht: Pflicht = .muss, _ bezug: String, stufe: Stufe = .a) -> Pruefpunkt {
        Pruefpunkt(id: id, titel: titel, pflicht: pflicht, bezug: bezug, stufe: stufe)
    }

    /// Reihenfolge wie in konformitaet.md 3.4; spaetere Punkte nutzen den Kontext der frueheren.
    var plan: [(Pruefpunkt, () async throws -> Void)] {
        [
            (Self.punkt("S01", "Selbstauskunft ohne Token", .muss, "GET /server"), s01),
            (Self.punkt("S02", "HEAD auf /server", .soll, "GET /server, RFC 9110 9.3.2"), s02),
            (Self.punkt("S03", "Schluessel-Fingerabdruck (SPKI) passt zum Zertifikat", .muss, "ServerAuskunft.schluessel_fingerabdruck, K3"), s03),
            (Self.punkt("S04", "Ohne Token: 401 mit WWW-Authenticate", .muss, "Einleitung Anmeldung, G4"), s04),
            (Self.punkt("S05", "Falsches Token: 401", .muss, "Einleitung Anmeldung, G4"), s05),
            (Self.punkt("S06", "Unbekannter Pfad: 404 nicht_gefunden", .muss, "Fehler, G3"), s06),
            (Self.punkt("S07", "Falsche Methode: 405 mit Allow", .muss, "Einleitung, RFC 9110 15.5.6"), s07),
            (Self.punkt("S08", "Pairing anfragen und Status lesen", .muss, "POST /pairing, GET /pairing/{id}, K2"), s08),
            (Self.punkt("S09", "Pairing mit ungueltiger Anfrage: 400", .muss, "POST /pairing"), s09),
            (Self.punkt("S10", "Pairing mit falschem Code: 400 code_falsch", .muss, "POST /pairing/{id}/bestaetigen, T04"), s10),
            (Self.punkt("S11", "Pairing mit richtigem Code: Token, danach 410", .muss, "POST /pairing/{id}/bestaetigen, T04"), s11),
            (Self.punkt("S12", "Suche tolerant gegen Tippfehler", .muss, "GET /titel?suche, S1, T07"), s12),
            (Self.punkt("S13", "Seiten mit limit und weiter", .muss, "Limit/Nach, G5, T09"), s13),
            (Self.punkt("S14", "Titel lesen, unbekannter Titel 404", .muss, "GET /titel/{id}"), s14),
            (Self.punkt("S15", "Aushandeln: Angebote passen zu den Faehigkeiten", .muss, "POST /wiedergabe/aushandeln, Abschnitt 4"), s15),
            (Self.punkt("S16", "Aushandeln ohne passende Faehigkeiten: keine Angebote, Gruende", .muss, "POST /wiedergabe/aushandeln (nichts_passt)"), s16),
            (Self.punkt("S17", "Aushandeln wertet faehigkeiten.regeln aus", .muss, "Faehigkeitsregel, Grund.regel, Abschnitt 4"), s17),
            (Self.punkt("S18", "Stream: HEAD mit Groesse, ETag, Accept-Ranges", .muss, "HEAD /dateien/{id}/stream, W4"), s18),
            (Self.punkt("S19", "Stream: Range bytes=0-1023 gibt 206", .muss, "GET /dateien/{id}/stream, RFC 9110 14"), s19),
            (Self.punkt("S20", "Stream: ueberlappende, offene und Suffix-Bereiche", .muss, "GET /dateien/{id}/stream"), s20),
            (Self.punkt("S21", "Stream: Bereich hinter dem Ende gibt 416", .muss, "GET /dateien/{id}/stream 416"), s21),
            (Self.punkt("S22", "Stream: If-Range mit passendem und fremdem ETag", .muss, "If-Range, RFC 9110 13.1.5"), s22),
            (Self.punkt("S23", "Stream ohne Token: 401", .muss, "GET /dateien/{id}/stream"), s23),
            (Self.punkt("S24", "Ereignisstrom: text/event-stream mit Lebenszeichen", .muss, "GET /ereignisse, B1"), s24),
            (Self.punkt("S38", "Sprachcodes: Ausgabe ISO 639-2/B, Eingabe in jeder Form", .muss, "Konventionen: Sprachcodes, W8"), s38),
            (Self.punkt("S41", "Abbild: Ordnerliste, innere M2TS und Titelstrom im Aushandeln", .soll, "GET /dateien/{id}/inhalt, /titelstrom, AbbildOrdner, Angebot abbild_inhalt"), s41),
            (Self.punkt("S45", "Abbild als HLS: remux einer Blu-ray-Fassung", .soll, "GET /dateien/{id}/hls/, Angebot remux"), s45),
            (Self.punkt("S79", "Begleitton: Spuren ab 20001 mit datei_id und Quellspur, Tondatei mit rolle begleitton (nie Fassung), Stream, Aushandeln mit audio_eingeschraenkt, Uebersicht", .soll, "AudioSpur.datei_id/abgeleitet_von, Datei.rolle begleitton, Faehigkeiten.audio_eingeschraenkt, Auftragsuebersicht.begleitton"), s79),
            (Self.punkt("S46", "Versatz je Fassung: setzen, lesen, Grenze, wiederherstellen", .soll, "GET/PUT /dateien/{id}/versatz, Versatz"), s46),
            (Self.punkt("S47", "Metadaten je Titel in de und en (sprache, Accept-Language)", .soll, "GET /titel/{id}, Metadaten, Textsprache"), s47),
            (Self.punkt("S48", "Filter, Sortierung und Genres mit Zaehlern", .soll, "GET /titel?genre&jahr_von&jahr_bis&fsk&sortierung, GET /genres"), s48),
            (Self.punkt("S43", "Serien: Staffeln, Folgen, erste und naechste Folge", .soll, "GET /serien, GET /serien/{id}/folgen, Serie"), s43),
            (Self.punkt("S49", "Merkliste je Konto: aufnehmen, gemerkt, entfernen", .soll, "GET/PUT/DELETE /listen/merkliste/{titel_id}, GET /listen/merkliste, TitelKurz.gemerkt"), s49),
            (Self.punkt("S50", "Rechte-Matrix: 401 ohne Token, 403 ohne Recht", .muss, "protokoll/rechte.md, x-recht in openapi.yaml"), s50),
            (Self.punkt("S51", "Bilder: Poster und Hintergrund mit passendem Typ, Hintergrund quer", .soll, "GET /titel/{id}/bilder/{art}, GET /serien/{id}/bilder/{art}, Titel.bilder"), s51),
            (Self.punkt("S52", "Profile: lesen, mit PIN wechseln, Altersfreigabe, loeschen", .soll, "GET/POST/DELETE /profile, PATCH /ich, Profil, altersfreigabe"), s52),
            (Self.punkt("S54", "Titelliste: Fortsetzung nach, Quellen, Filter umwandlung", .soll, "Parameter Nach, GET /quellen, GET /titel?umwandlung, TitelKurz.umwandlung"), s54),
            (Self.punkt("S59", "Titelliste nach Verfuegbarkeit filtern, Grund bei nicht verfuegbaren", .soll, "GET /titel?verfuegbar, TitelKurz.verfuegbar_grund"), s59),
            (Self.punkt("S55", "Anfragegrenze: 429 mit Retry-After, Medien frei, last in /server", .soll, "Konventionen (Anfragegrenze), ServerAuskunft.last"), s55),
            (Self.punkt("S60", "Gesundheit ohne Token, Metriken nur mit messen", .soll, "GET /gesundheit, GET /metrics, Recht messen"), s60),
            (Self.punkt("S62", "Bilduntertitel (PGS, VobSub) als Zeitplan und PNG", .soll, "GET /dateien/{id}/untertitel/{spur}?format=bilder, .../bilder/{nummer}, untertitel_bilder"), s62),
            (Self.punkt("S63", "Suche tolerant und geordnet: ganzer Titel, Anfang, Tippfehler, Jahr, Umlaute, Besetzung", .soll, "GET /titel?suche, TitelKurz.treffer_grund"), s63),
            (Self.punkt("S64", "Einrichtung: Stand in /server und /gesundheit, eingerichteter Server gibt kein Token mehr", .soll, "POST /einrichtung, GET /einrichtung/laufwerke, GET /pairing, POST /quellen"), s64),
            (Self.punkt("S65", "Selbstaktualisierung: Stand lesen, verfuegbar in /server und /gesundheit, nichts ausloesen", .soll, "GET /aktualisierung, POST /aktualisierung/einspielen, aktualisierung_verfuegbar"), s65),
            (Self.punkt("S66", "Suche zusammengeschrieben; Umwandler ohne Werkzeug in Uebersicht und Gesundheit", .soll, "GET /titel?suche, Auftragsuebersicht.umwandler, GesundheitGrund umwandler_ohne_werkzeug"), s66),
            (Self.punkt("S69", "Erweiterungen halten, was sie nennen; unbekannte Route 404 pfad_unbekannt", .soll, "ServerAuskunft.erweiterungen, Versionsregel"), s69),
            (Self.punkt("S71", "Textuntertitel im HLS: SUBTITLES-Gruppe, WebVTT-Playlists mit den Grenzen des Videos, Segmente mit X-TIMESTAMP-MAP", .soll, "GET /dateien/{id}/hls/master.m3u8, R4, Untertiteldateien"), s71),
            (Self.punkt("S72", "Untertiteldateien als Spuren ab 10001: Liste, WebVTT und Original, Aushandeln, gleich wie s<n> im HLS", .soll, "GET /dateien/{id}/untertitel, GET /dateien/{id}/untertitel/{spur}, Angebot.untertitel"), s72),
            (Self.punkt("S74", "Aktualisierung mit Ruecksicht auf Zuschauer: trotz_stream, Strom typen=server.; mit --neustart-probe Warten, stream_laeuft, Ankuendigung und Neustart", .soll, "POST /aktualisierung/einspielen, AktualisierungEinspielen.trotz_stream, NeustartAnkuendigung, Ereignis server.neustart_angekuendigt"), s74),
            (Self.punkt("S75", "Sicherung geprueft: Trockenlauf der Wiederherstellung in /server, /gesundheit und /einstellungen gleich, Grund bei fehler", .soll, "ServerAuskunft.sicherung_geprueft, Gesundheit.sicherung_geprueft, GesundheitGrund sicherung_nicht_wiederherstellbar"), s75),
            (Self.punkt("S77", "Einlesen-Stand in /einstellungen: Zeiten, Zahlen nicht negativ, Angaben zum laufenden und letzten Lauf stimmig, nur lesend", .soll, "GET /einstellungen einlesen, EinlesenStand"), s77),
            (Self.punkt("S40", "Testmedien: Technik, Kapitel und Bytes wie in den Sollwerten", .soll, "pruefen/testmedien, docs/pruefstand.md Ebene c"), s40),
            // Stufe B: Steuerbar
            (Self.punkt("S25", "Geraete auflisten und lesen", .muss, "GET /geraete, GET /geraete/{id}", stufe: .b), s25),
            (Self.punkt("S26", "Geraet meldet Faehigkeiten mit PATCH", .muss, "PATCH /geraete/{id}, B4", stufe: .b), s26),
            (Self.punkt("S27", "Nicht verbundenes Geraet: sofort 409", .muss, "POST /geraete/{id}/wiedergabe, Abschnitt 4", stufe: .b), s27),
            (Self.punkt("S28", "Verbunden, solange der Strom des Geraete-Tokens offen ist", .muss, "GET /ereignisse, B1", stufe: .b), s28),
            (Self.punkt("S29", "Befehle kommen nur beim Zielgeraet an", .muss, "geraet.befehl, POST /geraete/{id}/befehle, B2, T24", stufe: .b), s29),
            (Self.punkt("S30", "Zustand meldet nur das Geraet selbst", .muss, "PUT /geraete/{id}/zustand, B3", stufe: .b), s30),
            (Self.punkt("S31", "Nachlieferung mit Last-Event-ID", .muss, "GET /ereignisse, B1, T22", stufe: .b), s31),
            (Self.punkt("S32", "Unbekannte Last-Event-ID: zuerst strom.luecke", .muss, "GET /ereignisse, B1, T23", stufe: .b), s32),
            (Self.punkt("S33", "Ereignisse nach typen filtern", .soll, "GET /ereignisse?typen", stufe: .b), s33),
            // Stufe C: Pflege
            (Self.punkt("S34", "Pruefliste: offen vor vorschlag, Filter und Seiten", .muss, "GET /pruefen, P1", stufe: .c), s34),
            (Self.punkt("S35", "Identitaet lesen mit starkem ETag", .muss, "GET /titel/{id}/identitaet", stufe: .c), s35),
            (Self.punkt("S36", "Identitaet aendern mit If-Match, veralteter ETag gibt 412", .muss, "PUT /titel/{id}/identitaet, P2, T27", stufe: .c), s36),
            (Self.punkt("S37", "Gesperrter Titel: 409 ohne gesperrt false", .muss, "PUT /titel/{id}/identitaet, P2, T28", stufe: .c), s37),
            (Self.punkt("S39", "Pruefberichte lesen, widerspruechlichen Bericht ablehnen", .muss, "GET/PUT /titel/{id}/pruefberichte", stufe: .c), s39),
            (Self.punkt("S44", "Gleiche Filme: Gruppen in der Pruefliste, Entscheidung pruefen", .soll, "Pruefliste.gleiche_filme, POST /pruefen/gleiche-filme", stufe: .c), s44),
            (Self.punkt("S53", "Auftrag video_umwandeln: DVD-Parameter, Warteschlange, Ablehnung, Abbruch", .soll, "POST /auftraege, GET /auftraege, Auftrag.platz, AuftragArt video_umwandeln", stufe: .c), s53),
            (Self.punkt("S56", "Alle DVDs einreihen: Vorschau zaehlt, legt nichts an", .soll, "POST /auftraege/einreihen?probe=1, Einreihung", stufe: .c), s56),
            (Self.punkt("S57", "Uebersicht der Warteschlange und Einstellungen des Umwandlers", .soll, "GET /auftraege/uebersicht, GET/PATCH /einstellungen", stufe: .c), s57),
            (Self.punkt("S58", "Verwaiste Sidecars: Quelle nennt sie, Aufraeumen als Vorschau aendert nichts", .soll, "GET /quellen/{id} verwaiste_sidecars, POST /quellen/{id}/aufraeumen?probe=1", stufe: .c), s58),
            (Self.punkt("S61", "Quelleninhalt mit Sidecar-Zustand; Scannen als Auftrag (nur mit --scannen)", .soll, "GET /quellen/{id}/inhalt, POST /quellen/{id}/scannen, Auftrag art scan", stufe: .c), s61),
            (Self.punkt("S67", "Befunde einer Quelle: verwaiste Sidecars mit Kandidat und Vorschlag, nur lesend", .soll, "GET /quellen/{id}/befunde, Quellenbefund", stufe: .c), s67),
            (Self.punkt("S68", "Wiederherstellung aus der Sicherung: Stand wie vorher, Kopplungen gelten, sicherung_wiederhergestellt (nur mit --stand)", .soll, "GET /einstellungen sicherung_wiederhergestellt, filmhort-server wiederherstellen", stufe: .c), s68),
            (Self.punkt("S70", "Datenverzeichnis einer aelteren Fassung: Stand wie vorher, einrichtung fertig, Token und Kopplungen gelten, Vorgaben fuer neue Einstellungen (nur mit --alt-stand)", .soll, "GET /server einrichtung, GET /einstellungen, Versionsregel", stufe: .c), s70),
            (Self.punkt("S76", "Untertitel erkennen: Auftrag fuer eine Bildspur mit format und tesseract_sprache, Ablehnung von Textspur, unbekannter Spur und Abbild, Bild mit darstellung=ocr doppelt so gross (mit rand groesser), Ergebnis nur vom Bearbeiter (nur mit --erkennen)", .soll, "POST /auftraege untertitel_erkennen, GET /dateien/{id}/untertitel/{spur}/bilder/{nummer}?darstellung=ocr, PUT /auftraege/{id}/ergebnis text/vtt", stufe: .c), s76),
            (Self.punkt("S78", "Vergabe mit Empfangsbestaetigung: ohne Bestaetigung nach rund 5 s wieder wartet, danach 409 auftrag_neu_vergeben; bestaetigt oder ohne empfang_bestaetigen bleibt er laufend (nur mit --vergabe)", .soll, "POST /auftraege/abholen empfang_bestaetigen, PUT /auftraege/{id}/fortschritt, Fehlercode auftrag_neu_vergeben", stufe: .c), s78),
            (Self.punkt("S73", "Dateien in Bewegung: umbenannt 503 datei_in_bewegung mit Retry-After, nach dem Einlesen dieselbe Kennung mit Fortschritt und Merkliste, geloescht 404 (nur mit --bewegen)", .soll, "Antwort QuelleNichtErreichbar, Fehlercode datei_in_bewegung, Umzug", stufe: .c), s73),
            // zuletzt: nimmt dem Geraet aus dem Pairing das Token
            (Self.punkt("S42", "Letztes Token widerrufen: Geraet bleibt entkoppelt, DELETE entfernt es", .soll, "Geraet.status, DELETE /tokens/{id}, DELETE /geraete/{id}, R6", stufe: .b), s42),
        ]
    }

    // MARK: Server

    func s01() async throws {
        let a = try await klient.anfrage("GET", "/server")
        guard pruefe(a.status == 200, "Status \(a.status) statt 200") else { throw Abbruch(grund: "ohne /server keine weitere Aussage") }
        json(a, "GET /server")
        let s = try dekodiere(ServerAuskunft.self, a, "GET /server")
        k.auskunft = s
        pruefe(s.protokollVersionen.contains { $0.hasPrefix("1.") }, "protokoll_versionen \(s.protokollVersionen) ohne Hauptversion 1 (G1)")
        pruefe(s.protokollVersionen.contains(s.protokollVersion), "protokoll_version \(s.protokollVersion) fehlt in protokoll_versionen")
        pruefe(!s.serverId.isEmpty && !s.name.isEmpty, "name oder server_id leer")
        if a.text.contains("\"eintraege\"") { meldungen.append("/server enthaelt Katalogdaten") }
    }

    func s02() async throws {
        let g = try await klient.anfrage("GET", "/server")
        let h = try await klient.anfrage("HEAD", "/server")
        pruefe(h.status == 200, "HEAD /server: Status \(h.status) statt 200")
        pruefe(h.daten.isEmpty, "HEAD /server mit Koerper (\(h.daten.count) Bytes)")
        if let gl = g.kopfzeile("content-length"), let hl = h.kopfzeile("content-length") {
            pruefe(gl == hl, "Content-Length bei HEAD \(hl), bei GET \(gl)")
        }
    }

    func s03() async throws {
        guard klient.istTLS else { throw Ueberspringen(grund: "Server ohne TLS (http); Pinning nicht pruefbar") }
        guard let s = k.auskunft else { throw Ueberspringen(grund: "keine Selbstauskunft (S01)") }
        guard let wert = s.schluesselFingerabdruck else {
            meldungen.append("schluessel_fingerabdruck fehlt in /server")
            return
        }
        let roh = Data(base64Encoded: wert)
        pruefe(roh?.count == 32, "schluessel_fingerabdruck ist kein Base64 von 32 Bytes: \(wert)")
        guard Klient.siehtZertifikat else { throw Ueberspringen(grund: "Base64 geprueft; das Zertifikat sieht die Pruefung nur unter macOS (FoundationNetworking zeigt es nicht)") }
        guard let gesehen = klient.spkiFingerabdruck else { throw Ueberspringen(grund: "SPKI des Zertifikats nicht bestimmbar (nur P-256/P-384 unter macOS)") }
        pruefe(gesehen == wert, "schluessel_fingerabdruck \(wert), Zertifikat zeigt \(gesehen)")
    }

    func s04() async throws {
        let a = try await klient.anfrage("GET", "/titel?limit=1")
        let b = try await klient.anfrage("GET", "/dateien/dat-1/stream", hoechstens: 0)
        // Mindestens einer der Pfade muss es geben; der andere darf 404 sein, wenn er fehlt.
        let geprueft = [a, b].filter { $0.status != 404 }
        guard !geprueft.isEmpty else { throw Abbruch(grund: "weder /titel noch /dateien/{id}/stream vorhanden (404)") }
        for x in geprueft {
            problem(x, 401, "nicht_angemeldet", "ohne Token")
            pruefe(x.kopfzeile("www-authenticate")?.lowercased().hasPrefix("bearer") == true,
                   "ohne Token: WWW-Authenticate fehlt oder nicht Bearer (\(x.kopfzeile("www-authenticate") ?? "-"))")
        }
        if a.status == 404 { k.hinweise.append("GET /titel gibt 404: Titel-Katalog fehlt (Suche, Titel, Aushandeln nicht pruefbar).") }
    }

    func s05() async throws {
        let a = try await klient.anfrage("GET", "/dateien/dat-1/stream", token: "mh1_gibtesnicht0000000000", hoechstens: 0)
        let b = try await klient.anfrage("GET", "/titel?limit=1", token: "mh1_gibtesnicht0000000000")
        for x in [a, b] where x.status != 404 { problem(x, 401, "nicht_angemeldet", "falsches Token") }
    }

    func s06() async throws {
        let a = try await klient.anfrage("GET", "/gibt-es-nicht-\(Int.random(in: 1000...9999))")
        problem(a, 404, "nicht_gefunden", "unbekannter Pfad")
    }

    func s07() async throws {
        let a = try await klient.anfrage("DELETE", "/server")
        problem(a, 405, "methode_nicht_erlaubt", "DELETE /server")
        let allow = a.kopfzeile("allow") ?? ""
        pruefe(allow.contains("GET"), "Allow fehlt oder ohne GET (\(allow.isEmpty ? "-" : allow))")
    }

    // MARK: Pairing

    static let pairingAnfrage = PairingAnfrage(geraetName: "Konformitaetspruefung", geraetArt: "skript", plattform: "pruefen",
                                               client: Programm(name: "protokoll-pruefen", version: "0.1"))

    func s08() async throws {
        let a = try await klient.anfrage("POST", "/pairing", json: Self.kodiere(Self.pairingAnfrage))
        if a.status == 403 { throw Ueberspringen(grund: "Kopplung am Server abgeschaltet (403)") }
        guard pruefe(a.status == 201, "POST /pairing: Status \(a.status) statt 201") else { throw Abbruch(grund: a.text.prefix(200).description) }
        json(a, "POST /pairing")
        let v = try dekodiere(PairingVorgang.self, a, "POST /pairing")
        k.pairing = v
        pruefe(v.status == .wartet, "status \(v.status.rawValue) statt wartet")
        pruefe(v.codeLaenge == nil || v.codeLaenge == 6, "code_laenge \(v.codeLaenge ?? 0) statt 6")
        pruefe((try? Date(v.gueltigBis, strategy: .iso8601)).map { $0 > Date() } ?? false, "gueltig_bis \(v.gueltigBis) unlesbar oder vergangen")
        if klient.istTLS { pruefe(v.schluesselFingerabdruck != nil, "schluessel_fingerabdruck fehlt im Pairing (K3)") }
        let s = try await klient.anfrage("GET", "/pairing/\(v.id)")
        pruefe(s.status == 200, "GET /pairing/\(v.id): Status \(s.status) statt 200")
        if s.status == 200 {
            let w = try dekodiere(PairingVorgang.self, s, "GET /pairing/{id}")
            pruefe(w.id == v.id && w.status == .wartet, "GET /pairing/{id}: \(w.id) \(w.status.rawValue) statt \(v.id) wartet")
        }
        if let ort = a.kopfzeile("location") { pruefe(ort.hasSuffix("/pairing/\(v.id)"), "Location \(ort) zeigt nicht auf den Vorgang") }
    }

    func s09() async throws {
        let a = try await klient.anfrage("POST", "/pairing", json: Data("{\"geraet_name\": 7}".utf8))
        problem(a, 400, "ungueltige_anfrage", "POST /pairing mit falschem Typ")
    }

    /// Code aus dem Log des Servers (Zeile `Kopplung <id>: ... Code 123456`), hoechstens 5 s warten.
    func code(fuer id: String) async -> String? {
        if let c = einstellungen.pairingCode { return c }
        guard let pfad = einstellungen.pairingLog else { return nil }
        for _ in 0..<50 {
            if let text = try? String(contentsOfFile: pfad, encoding: .utf8) {
                for zeile in text.split(separator: "\n").reversed() where zeile.contains("Kopplung \(id):") {
                    if let r = zeile.range(of: #"Code (\d{6})"#, options: .regularExpression) {
                        return String(zeile[r].suffix(6))
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func s10() async throws {
        guard let v = k.pairing else { throw Ueberspringen(grund: "kein Pairing-Vorgang (S08)") }
        let richtig = await code(fuer: v.id)
        let falsch = richtig == "000000" ? "000001" : "000000"
        let a = try await klient.anfrage("POST", "/pairing/\(v.id)/bestaetigen", json: Self.kodiere(PairingBestaetigung(code: falsch)))
        problem(a, 400, "code_falsch", "falscher Code")
        let unbekannt = try await klient.anfrage("POST", "/pairing/pair-gibtesnicht/bestaetigen", json: Self.kodiere(PairingBestaetigung(code: "123456")))
        problem(unbekannt, 404, "nicht_gefunden", "unbekannter Vorgang")
    }

    func s11() async throws {
        guard let v = k.pairing else { throw Ueberspringen(grund: "kein Pairing-Vorgang (S08)") }
        guard let code = await code(fuer: v.id) else {
            throw Ueberspringen(grund: "Code unbekannt (--pairing-log <Logdatei des Servers> oder --pairing-code)")
        }
        let a = try await klient.anfrage("POST", "/pairing/\(v.id)/bestaetigen", json: Self.kodiere(PairingBestaetigung(code: code)))
        guard pruefe(a.status == 200, "richtiger Code: Status \(a.status) statt 200") else { throw Abbruch(grund: a.text.prefix(200).description) }
        let e = try dekodiere(PairingErgebnis.self, a, "bestaetigen")
        k.pairingErgebnis = e
        pruefe(!e.token.isEmpty, "token leer")
        pruefe(e.rechte.contains(.lesen) && e.rechte.contains(.abspielen), "Rechte \(e.rechte.map(\.rawValue)) ohne lesen/abspielen")
        if klient.istTLS, let s = k.auskunft?.schluesselFingerabdruck {
            pruefe(e.schluesselFingerabdruck == s, "schluessel_fingerabdruck im Ergebnis \(e.schluesselFingerabdruck ?? "-") statt \(s)")
        }
        if k.token == nil {
            k.token = e.token
            k.tokenQuelle = "Pairing (\(e.tokenId))"
        }
        let s = try await klient.anfrage("GET", "/pairing/\(v.id)")
        if s.status == 200, let w = try? Protokoll.decoder.decode(PairingVorgang.self, from: s.daten) {
            pruefe(w.status == .gekoppelt, "Status nach Bestaetigung \(w.status.rawValue) statt gekoppelt")
        }
        let nochmal = try await klient.anfrage("POST", "/pairing/\(v.id)/bestaetigen", json: Self.kodiere(PairingBestaetigung(code: code)))
        problem(nochmal, 410, "pairing_abgelaufen", "zweite Bestaetigung")
        // Das neue Token muss tragen.
        let probe = try await klient.anfrage("GET", "/server", token: e.token)
        pruefe(probe.status == 200, "GET /server mit neuem Token: \(probe.status)")
    }

    // MARK: Titel

    func alleTitel() async throws -> [TitelKurz] {
        if !k.titel.isEmpty { return k.titel }
        let t = try token()
        let a = try await klient.anfrage("GET", "/titel?limit=100", token: t)
        if a.status == 404 { throw Abbruch(grund: "GET /titel fehlt (404)") }
        guard a.status == 200 else { throw Abbruch(grund: "GET /titel: Status \(a.status)") }
        k.titel = try dekodiere(Suchergebnis.self, a, "GET /titel").eintraege
        return k.titel
    }

    public static func tippfehlerFuerTest(_ titel: String) -> String? { tippfehler(titel) }

    /// "The Divide" -> "divde": laengstes Wort, ein Buchstabe in der Mitte fehlt.
    static func tippfehler(_ titel: String) -> String? {
        guard let wort = titel.lowercased().split(whereSeparator: { !$0.isLetter }).max(by: { $0.count < $1.count }), wort.count >= 5 else { return nil }
        var z = Array(wort)
        z.remove(at: z.count / 2)
        return String(z)
    }

    func s12() async throws {
        let t = try token()
        let titel = try await alleTitel()
        guard let ziel = titel.first(where: { Self.tippfehler($0.titel) != nil }), let suche = Self.tippfehler(ziel.titel) else {
            throw Ueberspringen(grund: "kein Titel mit einem Wort ab 5 Buchstaben")
        }
        let q = suche.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? suche
        let a = try await klient.anfrage("GET", "/titel?suche=\(q)", token: t)
        guard pruefe(a.status == 200, "Status \(a.status)") else { return }
        json(a, "GET /titel?suche")
        let e = try dekodiere(Suchergebnis.self, a, "GET /titel?suche")
        pruefe(e.eintraege.contains { $0.id == ziel.id }, "\"\(suche)\" findet \"\(ziel.titel)\" (\(ziel.id)) nicht")
        if let i = e.eintraege.firstIndex(where: { $0.id == ziel.id }) { pruefe(i < 3, "\"\(ziel.titel)\" erst an Stelle \(i + 1)") }
        if a.daten.count > 0, let ms = klient.aufgezeichnet.last?.ms, ms > 200 { k.hinweise.append("Suche brauchte \(ms) ms (Ziel < 50 ms).") }
    }

    func s13() async throws {
        let t = try token()
        var ids: [String] = []
        var nach: String?
        var gesamt: Int?
        var limit = 1
        for seite in 0..<Self.hoechstSeiten {
            let pfad = "/titel?limit=\(limit)" + (nach.map { "&nach=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let a = try await klient.anfrage("GET", pfad, token: t)
            if a.status == 404 { throw Abbruch(grund: "GET /titel fehlt (404)") }
            guard pruefe(a.status == 200, "Seite \(seite + 1): Status \(a.status)") else { return }
            let e = try dekodiere(Suchergebnis.self, a, "GET /titel?limit=\(limit)")
            pruefe(e.eintraege.count <= limit, "limit=\(limit), aber \(e.eintraege.count) Eintraege")
            gesamt = gesamt ?? e.gesamt
            ids += e.eintraege.map(\.id)
            guard let w = e.weiter else { break }
            if seite == Self.hoechstSeiten - 1 { meldungen.append("nach \(Self.hoechstSeiten) Seiten noch weiter") }
            nach = w
            limit = Self.seitengroesse(gesamt)
        }
        pruefe(Set(ids).count == ids.count, "Eintraege doppelt ueber die Seiten: \(ids)")
        if let gesamt { pruefe(ids.count == gesamt, "\(ids.count) Eintraege ueber alle Seiten, gesamt sagt \(gesamt)") }
        let b = try await klient.anfrage("GET", "/titel?limit=0", token: t)
        problem(b, 400, "ungueltige_anfrage", "limit=0")
    }

    /// Erste Seite mit `limit=1`, danach so gross, dass es etwa 50 Seiten werden (ein grosser Katalog
    /// braucht sonst eine Anfrage je Titel).
    static func seitengroesse(_ gesamt: Int?) -> Int { max(1, ((gesamt ?? 1) + 49) / 50) }
    static let hoechstSeiten = 1000

    func s14() async throws {
        let t = try token()
        guard let erster = try await alleTitel().first else { throw Ueberspringen(grund: "Katalog leer") }
        let a = try await klient.anfrage("GET", "/titel/\(erster.id)", token: t)
        guard pruefe(a.status == 200, "GET /titel/\(erster.id): Status \(a.status)") else { return }
        json(a, "GET /titel/{id}")
        let v = try dekodiere(Titel.self, a, "GET /titel/{id}")
        k.titelVoll = v
        pruefe(v.id == erster.id, "id \(v.id) statt \(erster.id)")
        pruefe(a.kopfzeile("etag") != nil, "ETag fehlt (noetig fuer If-Match beim Aendern)")
        let b = try await klient.anfrage("GET", "/titel/tit-gibtesnicht", token: t)
        problem(b, 404, "nicht_gefunden", "unbekannter Titel")
    }

    // MARK: Aushandeln

    /// Breites Profil (etwa ein Apple TV ohne DTS) fuer S15.
    static let profil = """
    {"container": ["mkv", "mp4", "m2ts", "hls"], "video": ["h264", "hevc"], "hdr": ["sdr", "hdr10", "hlg", "dv8"],
     "audio": ["aac", "ac3", "eac3", "flac", "lpcm"], "untertitel": ["srt", "webvtt", "pgs"], "max_bitrate": 100000000,
     "max_aufloesung": {"breite": 3840, "hoehe": 2160}}
    """

    func handle(_ titelId: String, _ faehigkeiten: String) async throws -> (Antwort, AushandelnAntwort?) {
        let t = try token()
        let koerper = Data("{\"titel_id\": \"\(titelId)\", \"faehigkeiten\": \(faehigkeiten), \"sprachen\": [\"de\", \"en\"]}".utf8)
        let a = try await klient.anfrage("POST", "/wiedergabe/aushandeln", json: koerper, token: t)
        if a.status == 404, (try? Protokoll.decoder.decode(Fehler.self, from: a.daten))?.detail?.contains("Pfad") ?? true {
            throw Abbruch(grund: "POST /wiedergabe/aushandeln fehlt (404)")
        }
        guard pruefe(a.status == 200, "Status \(a.status) statt 200") else { return (a, nil) }
        json(a, "aushandeln")
        return (a, try dekodiere(AushandelnAntwort.self, a, "aushandeln"))
    }

    /// Angebote, die nach den Faehigkeiten nicht passen (Zusicherung in konformitaet.md 4).
    func pruefeAngebote(_ antwort: AushandelnAntwort, _ f: Faehigkeiten) {
        let audio = Set(f.audio + (f.audioDurchreichen ?? []))
        for x in antwort.angebote {
            let wo = "Angebot \(x.rang) (\(x.dateiId), \(x.art.rawValue))"
            if let c = x.container, x.art == .original { pruefe(f.container.contains(c), "\(wo): Container \(c.rawValue) nicht gemeldet") }
            if let v = x.videoCodec { pruefe(f.video.contains(v), "\(wo): Video \(v.rawValue) nicht gemeldet") }
            if let h = x.hdrEffektiv, let hdr = f.hdr { pruefe(hdr.contains(h), "\(wo): HDR \(h.rawValue) nicht gemeldet") }
            for s in x.audio ?? [] { pruefe(audio.contains(s.codec), "\(wo): Audio \(s.codec.rawValue) (Spur \(s.spur)) nicht gemeldet") }
            if let b = x.bitrate, let m = f.maxBitrate { pruefe(b <= m, "\(wo): Bitrate \(b) ueber max_bitrate \(m)") }
            pruefe(!x.url.isEmpty, "\(wo): url leer")
            if x.eignung == .eingeschraenkt { pruefe(!(x.einschraenkungen ?? []).isEmpty, "\(wo): eingeschraenkt ohne Gruende") }
        }
        let raenge = antwort.angebote.map(\.rang)
        pruefe(raenge == raenge.sorted(), "Angebote nicht nach rang sortiert: \(raenge)")
    }

    static let hoechstAushandeln = 100

    func s15() async throws {
        let titel = try await stichprobe()
        guard !titel.isEmpty else { throw Ueberspringen(grund: "Katalog leer") }
        let f = try Protokoll.decoder.decode(Faehigkeiten.self, from: Data(Self.profil.utf8))
        // Die ersten zehn Titel der Stichprobe immer; hat keiner ein Angebot (etwa lauter DVD-Abbilder), weiter
        // bis zum ersten Angebot, hoechstens bis Titel 100 der Stichprobe.
        var geprueft = 0
        for t in titel.prefix(Self.hoechstAushandeln) {
            if geprueft >= 10, !k.angebotTitel.isEmpty { break }
            geprueft += 1
            let (_, antwort) = try await handle(t.id, Self.profil)
            guard let antwort else { continue }
            pruefeAngebote(antwort, f)
            if let erstes = antwort.angebote.first(where: { $0.art == .original }), k.dateiId == nil {
                k.dateiId = erstes.dateiId
                k.dateiQuelle = "Angebot fuer \(t.id)"
            }
            if !antwort.angebote.isEmpty { k.angebotTitel.append(t.id) }
        }
        if geprueft > 10, let erster = k.angebotTitel.first {
            k.hinweise.append("S15: in den ersten zehn Titeln kein Angebot; erstes Angebot bei Titel \(geprueft) (\(erster)).")
        }
        pruefe(!k.angebotTitel.isEmpty, "kein einziges Angebot fuer ein breites Profil (H.264/HEVC in MKV/MP4/M2TS) in \(geprueft) Titeln der Stichprobe")
    }

    func s16() async throws {
        guard let t = try await alleTitel().first else { throw Ueberspringen(grund: "Katalog leer") }
        let (_, antwort) = try await handle(t.id, #"{"container": ["gibtesnicht"], "video": ["gibtesnicht"], "audio": []}"#)
        guard let antwort else { return }
        pruefe(antwort.angebote.isEmpty, "\(antwort.angebote.count) Angebote, obwohl nichts passt")
        pruefe(!antwort.abgelehnt.isEmpty, "keine abgelehnten Fassungen mit Gruenden")
        for x in antwort.abgelehnt { pruefe(!x.gruende.isEmpty, "\(x.dateiId) abgelehnt ohne Grund") }
    }

    func s17() async throws {
        let titel = try await stichprobe()
        // Regel 0 ohne Bedingung: kein Ton ausser AAC. Jeder Titel mit anderem Ton muss das zeigen.
        let mitRegel = Self.profil.dropLast() + #", "regeln": [{"wenn": {}, "nur": {"audio": ["aac"]}, "hinweis": "Pruefregel"}]}"#
        let f = try Protokoll.decoder.decode(Faehigkeiten.self, from: Data(mitRegel.utf8))
        var regelGesehen = false
        // Zuerst Titel mit Angebot aus S15: dort greift die Regel, bei abgelehnten Fassungen nicht.
        let ids = k.angebotTitel + titel.prefix(10).map(\.id).filter { !k.angebotTitel.contains($0) }
        for id in ids.prefix(10) {
            let (_, antwort) = try await handle(id, String(mitRegel))
            guard let antwort else { continue }
            for x in antwort.angebote {
                for s in x.audio ?? [] { pruefe(s.codec == .aac, "Angebot \(x.dateiId): Audio \(s.codec.rawValue) trotz Regel nur aac") }
            }
            pruefeAngebote(antwort, f)
            let gruende = antwort.angebote.flatMap { $0.einschraenkungen ?? [] } + antwort.abgelehnt.flatMap(\.gruende)
            if gruende.contains(where: { $0.regel == 0 }) { regelGesehen = true }
        }
        pruefe(regelGesehen, "kein Grund nennt regel 0, obwohl die Regel Ton ausschliesst")
    }

    // MARK: Stream

    /// Datei fuer die Range-Pruefung: aus dem Aushandeln, `--datei` oder (ausserhalb des Protokolls) `GET /dateien`.
    func datei() async throws -> String {
        if let d = einstellungen.datei { k.dateiQuelle = "--datei"; k.dateiId = d; return d }
        if let d = k.dateiId { return d }
        if let v = k.titelVoll, let f = v.fassungen.first?.id { k.dateiId = f; k.dateiQuelle = "Titel \(v.id)"; return f }
        let t = try token()
        let a = try await klient.anfrage("GET", "/dateien", token: t)
        if a.status == 200, let w = try? JSONWert.lies(a.daten), let liste = w["eintraege"]?.liste {
            let videos = liste.filter { $0["medienart"]?.text == "video" || $0["art"]?.text == "video" }
            if let id = (videos.first ?? liste.first)?["id"]?.text {
                k.dateiId = id
                k.dateiQuelle = "GET /dateien (ausserhalb des Protokolls)"
                k.hinweise.append("Datei fuer die Range-Pruefung aus GET /dateien (ausserhalb des Protokolls), weil es keine Titel gibt.")
                return id
            }
        }
        throw Ueberspringen(grund: "keine Datei (kein Angebot, kein Titel, --datei fehlt)")
    }

    func strom(_ id: String) -> String { "/dateien/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)/stream" }

    static func bereich(_ wert: String?) -> (Int64, Int64, Int64)? {
        guard let w = wert, w.hasPrefix("bytes ") else { return nil }
        let teile = w.dropFirst(6).split(separator: "/")
        guard teile.count == 2, let n = Int64(teile[1]) else { return nil }
        let ab = teile[0].split(separator: "-")
        guard ab.count == 2, let a = Int64(ab[0]), let b = Int64(ab[1]) else { return nil }
        return (a, b, n)
    }

    func s18() async throws {
        let t = try token(), id = try await datei()
        let a = try await klient.anfrage("HEAD", strom(id), token: t)
        guard pruefe(a.status == 200, "HEAD \(strom(id)): Status \(a.status) statt 200") else { throw Abbruch(grund: "ohne HEAD keine Groesse") }
        pruefe(a.kopfzeile("accept-ranges") == "bytes", "Accept-Ranges \(a.kopfzeile("accept-ranges") ?? "-") statt bytes")
        let n = a.kopfzeile("content-length").flatMap(Int64.init)
        pruefe((n ?? 0) > 0, "Content-Length fehlt oder 0")
        k.groesse = n
        k.etag = a.kopfzeile("etag")
        pruefe(k.etag != nil, "ETag fehlt")
        if let e = k.etag { pruefe(!e.hasPrefix("W/"), "ETag \(e) ist schwach; If-Range braucht einen starken") }
        pruefe(a.kopfzeile("last-modified") != nil, "Last-Modified fehlt")
        pruefe(!(a.kopfzeile("content-type") ?? "").isEmpty, "Content-Type fehlt")
        pruefe(a.daten.isEmpty, "HEAD mit Koerper")
        k.hinweise.append("Datei fuer S18 bis S23: \(id) (\(k.dateiQuelle)), \(n ?? 0) Bytes.")
    }

    func groesse() throws -> Int64 {
        guard let n = k.groesse else { throw Ueberspringen(grund: "Groesse unbekannt (S18)") }
        return n
    }

    func s19() async throws {
        let t = try token(), id = try await datei(), n = try groesse()
        let ende = min(1023, n - 1)
        let a = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=0-1023"], token: t, hoechstens: 4096)
        guard pruefe(a.status == 206, "Status \(a.status) statt 206") else { return }
        let b = Self.bereich(a.kopfzeile("content-range"))
        pruefe(b.map { $0 == (0, ende, n) } ?? false, "Content-Range \(a.kopfzeile("content-range") ?? "-") statt bytes 0-\(ende)/\(n)")
        pruefe(a.kopfzeile("content-length") == "\(ende + 1)", "Content-Length \(a.kopfzeile("content-length") ?? "-") statt \(ende + 1)")
        pruefe(a.daten.count == Int(ende + 1), "\(a.daten.count) Bytes statt \(ende + 1)")
        k.anfang = a.daten
    }

    func s20() async throws {
        let t = try token(), id = try await datei(), n = try groesse()
        guard n >= 2048 else { throw Ueberspringen(grund: "Datei kleiner als 2 KiB") }
        let a = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=512-1535"], token: t, hoechstens: 4096)
        if pruefe(a.status == 206, "512-1535: Status \(a.status) statt 206") {
            pruefe(Self.bereich(a.kopfzeile("content-range")).map { $0 == (512, 1535, n) } ?? false, "512-1535: Content-Range \(a.kopfzeile("content-range") ?? "-")")
            if let anfang = k.anfang, anfang.count >= 1024, a.daten.count >= 512 {
                pruefe(anfang.subdata(in: 512..<1024) == a.daten.prefix(512), "Bytes 512..1023 unterscheiden sich zwischen zwei Anfragen")
            }
        }
        let s = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=-100"], token: t, hoechstens: 4096)
        if pruefe(s.status == 206, "bytes=-100: Status \(s.status) statt 206") {
            pruefe(Self.bereich(s.kopfzeile("content-range")).map { $0 == (n - 100, n - 1, n) } ?? false,
                   "bytes=-100: Content-Range \(s.kopfzeile("content-range") ?? "-") statt bytes \(n - 100)-\(n - 1)/\(n)")
            pruefe(s.daten.count == 100, "bytes=-100: \(s.daten.count) Bytes")
        }
        let o = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=\(n - 10)-"], token: t, hoechstens: 4096)
        if pruefe(o.status == 206, "bytes=\(n - 10)-: Status \(o.status) statt 206") {
            pruefe(Self.bereich(o.kopfzeile("content-range")).map { $0 == (n - 10, n - 1, n) } ?? false, "offener Bereich: Content-Range \(o.kopfzeile("content-range") ?? "-")")
            pruefe(o.daten.count == 10, "offener Bereich: \(o.daten.count) Bytes")
            if s.status == 206, s.daten.count == 100 { pruefe(s.daten.suffix(10) == o.daten, "letzte 10 Bytes unterscheiden sich zwischen bytes=-100 und bytes=\(n - 10)-") }
        }
        let gross = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=\(n - 5)-\(n + 1000)"], token: t, hoechstens: 4096)
        if pruefe(gross.status == 206, "Ende ueber der Groesse: Status \(gross.status) statt 206") {
            pruefe(Self.bereich(gross.kopfzeile("content-range")).map { $0 == (n - 5, n - 1, n) } ?? false, "Ende ueber der Groesse: Content-Range \(gross.kopfzeile("content-range") ?? "-") (Ende wird gekuerzt)")
        }
    }

    func s21() async throws {
        let t = try token(), id = try await datei(), n = try groesse()
        let a = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=\(n)-"], token: t, hoechstens: 4096)
        problem(a, 416, "bereich_unerfuellbar", "bytes=\(n)-")
        pruefe(a.kopfzeile("content-range") == "bytes */\(n)", "Content-Range \(a.kopfzeile("content-range") ?? "-") statt bytes */\(n)")
    }

    func s22() async throws {
        let t = try token(), id = try await datei(), n = try groesse()
        guard let etag = k.etag else { throw Ueberspringen(grund: "kein ETag (S18)") }
        let a = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=0-99", "If-Range": etag], token: t, hoechstens: 4096)
        pruefe(a.status == 206, "If-Range mit passendem ETag: Status \(a.status) statt 206")
        let b = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=0-99", "If-Range": "\"anders\""], token: t, hoechstens: 0)
        pruefe(b.status == 200, "If-Range mit fremdem ETag: Status \(b.status) statt 200 (ganze Datei)")
        if b.status == 200 { pruefe(b.kopfzeile("content-length") == "\(n)", "If-Range mit fremdem ETag: Content-Length \(b.kopfzeile("content-length") ?? "-") statt \(n)") }
    }

    func s23() async throws {
        let id = try await datei()
        let a = try await klient.anfrage("GET", strom(id), kopf: ["Range": "bytes=0-99"], hoechstens: 0)
        problem(a, 401, "nicht_angemeldet", "Stream ohne Token")
    }

    // MARK: Ereignisse

    func s24() async throws {
        let t = try token()
        let sekunden = einstellungen.sseSekunden
        let (status, typ, zeilen) = try await klient.ereignisse("/ereignisse", token: t, sekunden: sekunden) { z in
            z.contains { $0.hasPrefix(":") || $0.hasPrefix("data:") }
        }
        if status == 404 { throw Abbruch(grund: "GET /ereignisse fehlt (404)") }
        guard pruefe(status == 200, "Status \(status) statt 200") else { return }
        pruefe(typ.lowercased().hasPrefix("text/event-stream"), "Content-Type \(typ) statt text/event-stream")
        pruefe(zeilen.contains { $0.hasPrefix(":") || $0.hasPrefix("data:") }, "in \(Int(sekunden)) s weder Lebenszeichen noch Ereignis")
        for d in zeilen where d.hasPrefix("data:") {
            let json = d.dropFirst(5).trimmingCharacters(in: .whitespaces)
            pruefe((try? Protokoll.decoder.decode(Ereignis.self, from: Data(json.utf8))) != nil, "data ist kein Ereignis: \(json.prefix(120))")
        }
    }
}
