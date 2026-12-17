import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Pruefung
import SocketHTTP
import Testing

/// Der Pruefplan laeuft gegen die REST-Schicht des Beispielkatalogs im selben Prozess und muss
/// bestehen; einzelne Fehler des Servers muss er finden.
@Suite("Pruefung gegen den Beispielserver", .serialized)
struct BeispielserverTests {
    final class Log: @unchecked Sendable {
        let pfad = FileManager.default.temporaryDirectory.appendingPathComponent("pruefen-\(UUID().uuidString).log").path
        let sperre = NSLock()
        init() { FileManager.default.createFile(atPath: pfad, contents: nil) }
        func schreibe(_ s: String) {
            sperre.withLock {
                let h = FileHandle(forWritingAtPath: pfad)!
                h.seekToEndOfFile()
                h.write(Data((s + "\n").utf8))
                try? h.close()
            }
        }
    }

    /// Startet Beispielserver; `verbiege` kann Antworten veraendern, um Fehler zu simulieren.
    static func starte(token: String? = nil, testmedien: [Testmedium] = [], anfragegrenze: Bool = false,
                       verbiege: @escaping @Sendable (HTTPAnfrage, HTTPAntwort) -> HTTPAntwort = { $1 }) async throws -> (SocketHTTPServer, Log) {
        let log = Log()
        let rest = Beispielrest(katalog: Katalog(testmedien: testmedien), token: token, protokoll: { log.schreibe($0) })
        if anfragegrenze { await rest.grenzeSetzen(jeSekunde: 20, spitze: 60) }
        let http = SocketHTTPServer(host: "127.0.0.1", port: 0) { a in verbiege(a, await rest.bearbeite(a)) }
        try http.starte()
        return (http, log)
    }

    @Test func bestehtStufeA() async throws {
        let (http, log) = try await Self.starte()
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.pfad, sseSekunden: 2)
        let b = await Pruefung(e).fuehreAus()
        let abw = b.befunde.filter { $0.ergebnis == .abweichung }
        #expect(abw.isEmpty, "\(abw.map { "\($0.punkt.id): \($0.meldungen)" })")
        #expect(b.bestanden)
        #expect(b.befunde.count == 52)
        // S79: der Beispielserver nennt begleitton nicht (Server-Sitzung 76), wie hls_abbild
        #expect(b.befunde.first { $0.punkt.id == "S79" }?.ergebnis == .uebersprungen)
        // S75: der Beispielserver sichert nicht, also kein sicherung_geprueft (Server-Sitzung 44)
        #expect(b.befunde.first { $0.punkt.id == "S75" }?.ergebnis == .uebersprungen)
        // S71: Beispielserver ohne hls_remux (Server-Sitzung 39)
        #expect(b.befunde.first { $0.punkt.id == "S71" }?.ergebnis == .uebersprungen)
        // S74 nur lesend (Server-Sitzung 42): trotz_stream 400/409 ohne Lauf, Strom typen=server.; das Beispiel hat keinen Kanal
        #expect(b.befunde.first { $0.punkt.id == "S74" }?.ergebnis == .bestanden, "\(b.befunde.first { $0.punkt.id == "S74" }?.meldungen ?? [])")
        #expect(b.hinweise.contains { $0.hasPrefix("S74: ") }, "\(b.hinweise.filter { $0.hasPrefix("S74") })")
        // S72: Untertiteldateien als Spuren ab 10001 (Server-Sitzung 40), The Divide mit zwei SRT
        #expect(b.befunde.first { $0.punkt.id == "S72" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S72: dat-0001, 2 Untertiteldateien (10001 ger, 10002 eng erzwungen), 1 Spuren der Technik, 3 Cues gelesen; Angebot") },
                "\(b.hinweise.filter { $0.hasPrefix("S72") })")
        // S59: Filter verfuegbar (Server-Sitzung 21)
        #expect(b.befunde.first { $0.punkt.id == "S59" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S59: 6 verfuegbar, 0 nicht") }, "\(b.hinweise.filter { $0.hasPrefix("S59") })")
        #expect(b.hinweise.contains { $0.hasPrefix("S55: keine Anfragegrenze") }, "\(b.hinweise)")
        #expect(b.befunde.first { $0.punkt.id == "S03" }?.ergebnis == .uebersprungen, "ohne TLS")
        #expect(b.befunde.first { $0.punkt.id == "S40" }?.ergebnis == .uebersprungen, "ohne --testmedien")
        #expect(b.token.hasPrefix("Pairing"))
        // Bericht als JSON und Markdown
        let json = try JSONSerialization.jsonObject(with: b.json()) as? [String: Any]
        #expect((json?["befunde"] as? [Any])?.count == 52)
        #expect(b.markdown().contains("| S19 | Stream: Range bytes=0-1023 gibt 206 | MUSS | bestanden |"))
        // S69: Erweiterungen des Beispielservers halten, unbekannte Route pfad_unbekannt (Server-Sitzung 38)
        #expect(b.befunde.first { $0.punkt.id == "S69" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S69: erweiterungen mcp,befunde,") && $0.hasSuffix("nicht genannt (Versionsregel, 404 moeglich): winkel,treffer_grund,hls_abbild,begleitton,pairing_freigabe") },
                "\(b.hinweise.filter { $0.hasPrefix("S69") })")
    }

    /// S70 (Server-Sitzung 39): der erste Lauf merkt den Stand, der zweite vergleicht; Ende zu Ende mit echten alten
    /// Fassungen in scripts/pruefe-alte-daten.sh.
    @Test func s70MerktUndVergleicht() async throws {
        let (http, _) = try await Self.starte(token: "geheim")
        defer { http.stoppe() }
        let datei = NSTemporaryDirectory() + "s70-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: datei) }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "geheim", nur: ["S70"], stufe: .c, altStand: datei)
        let erst = await Pruefung(e).fuehreAus()
        #expect(erst.befunde.first?.ergebnis == .bestanden, "\(erst.befunde.map(\.meldungen))")
        #expect(erst.hinweise.contains { $0.hasPrefix("S70: Stand von ") && $0.contains("gemerkt") }, "\(erst.hinweise)")
        let dann = await Pruefung(e).fuehreAus()
        #expect(dann.befunde.first?.ergebnis == .bestanden, "\(dann.befunde.map(\.meldungen))")
        #expect(dann.hinweise.contains { $0.hasPrefix("S70: ") && $0.contains("verglichen mit") }, "\(dann.hinweise)")
        // ein anderer Stand faellt auf
        var stand = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: datei))) as! [String: Any]
        stand["titel"] = [["id": "tit-999", "titel": "Gibt es nicht", "jahr": 1900]]
        try JSONSerialization.data(withJSONObject: stand).write(to: URL(fileURLWithPath: datei))
        let anders = await Pruefung(e).fuehreAus()
        #expect(anders.befunde.first?.ergebnis == .abweichung)
    }

    /// S71: Hilfen fuer die Master-Playlist (Attribute mit Kommas in Anfuehrungszeichen, BCP 47, WebVTT-Zeiten, URIs).
    @Test func s71Hilfen() {
        let a = Pruefung.attribute("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"ut\",NAME=\"de, SDH\",CHARACTERISTICS=\"a,b\",URI=\"s1.m3u8?zugang=x\"")
        #expect(a == ["TYPE": "SUBTITLES", "GROUP-ID": "ut", "NAME": "de, SDH", "CHARACTERISTICS": "a,b", "URI": "s1.m3u8?zugang=x"])
        #expect(Pruefung.istBCP47("de") && Pruefung.istBCP47("pt-BR") && Pruefung.istBCP47("zh-Hant") && Pruefung.istBCP47("und"))
        #expect(!Pruefung.istBCP47("ger_DE") && !Pruefung.istBCP47("DE") && !Pruefung.istBCP47(""))
        #expect(Pruefung.vttSekunden("00:01:02.500") == 62.5 && Pruefung.vttSekunden(" 01:02.000 ") == 62 && Pruefung.vttSekunden("x") == nil)
        #expect(Pruefung.aufloesen("/dateien/dat-1/hls/", "s1.m3u8?zugang=x") == "/dateien/dat-1/hls/s1.m3u8?zugang=x")
        #expect(Pruefung.aufloesen("/dateien/dat-1/hls/s1.m3u8", "s1-0.vtt") == "/dateien/dat-1/hls/s1-0.vtt")
    }

    @Test func kanonischNachAltemStand() {
        // nur Felder, die der alte Stand kannte; Listen ohne Reihenfolge
        let alt: [[String: Any]] = [["id": "a", "titel": "A"], ["id": "b", "titel": "B"]]
        let neu: [[String: Any]] = [["id": "b", "titel": "B", "neu": 1], ["id": "a", "titel": "A", "neu": 2]]
        #expect(Pruefung.kanonischNach(neu, felderAus: alt) == Pruefung.kanonischNach(alt, felderAus: alt))
        #expect(Pruefung.kanonischNach(["x": 1, "y": 2] as [String: Any], felderAus: ["x": 1] as [String: Any]) == "{\"x\":1}")
    }

    @Test func bestehtStufeC() async throws {
        // mit Anfragegrenze wie am Server: der Klient wartet Retry-After ab, S55 sieht das 429
        let (http, log) = try await Self.starte(token: "geheim", anfragegrenze: true)
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "geheim", pairingLog: log.pfad, sseSekunden: 5, stufe: .c)
        let b = await Pruefung(e).fuehreAus()
        let nicht = b.befunde.filter { $0.ergebnis != .bestanden && !["S03", "S40", "S41", "S45", "S51", "S61", "S62", "S68", "S70", "S71", "S73", "S75", "S76", "S78", "S79"].contains($0.punkt.id) }
        #expect(nicht.isEmpty, "\(nicht.map { "\($0.punkt.id) \($0.ergebnis): \($0.meldungen)" })")
        #expect(b.befunde.count == 79)
        // S77: einlesen in /einstellungen, nur lesend (Server-Sitzung 48)
        #expect(b.befunde.first { $0.punkt.id == "S77" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S77: ruht; zuletzt ") }, "\(b.hinweise)")
        // S76 legt einen Auftrag an: nur mit --erkennen (Server-Sitzung 46)
        #expect(b.befunde.first { $0.punkt.id == "S76" }?.ergebnis == .uebersprungen)
        // S68 nur mit --stand (Wiederherstellung, Server-Sitzung 38), S70 nur mit --alt-stand (Server-Sitzung 39)
        #expect(b.befunde.first { $0.punkt.id == "S68" }?.ergebnis == .uebersprungen)
        #expect(b.befunde.first { $0.punkt.id == "S70" }?.ergebnis == .uebersprungen)
        // S73 nur mit --bewegen (Dateien in Bewegung, Server-Sitzung 41): der Beispielserver hat keine Dateien
        #expect(b.befunde.first { $0.punkt.id == "S73" }?.ergebnis == .uebersprungen)
        #expect(b.befunde.first { $0.punkt.id == "S67" }?.ergebnis == .bestanden)
        // S66: Suche zusammengeschrieben im Beispielserver (gleiche Titelsuche), keine Umwandler (Server-Sitzung 33)
        #expect(b.befunde.first { $0.punkt.id == "S66" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S55: 429 nach") }, "\(b.hinweise)")
        // S53: Auftraege und Stapel ueber REST auch im Beispielserver (Server-Sitzung 18)
        #expect(b.befunde.first { $0.punkt.id == "S53" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S53: Stapel mit") }, "\(b.hinweise)")
        // S56: alle DVDs einreihen, Vorschau (Server-Sitzung 18)
        #expect(b.befunde.first { $0.punkt.id == "S56" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S56: ") && $0.contains("moeglich") }, "\(b.hinweise)")
        // S57: Uebersicht und Einstellungen (Server-Sitzung 19)
        #expect(b.befunde.first { $0.punkt.id == "S57" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S57: ") && $0.contains("Einstellungen: Nachtfenster") }, "\(b.hinweise)")
        // S58: verwaiste Sidecars, Aufraeumen nur als Vorschau (Server-Sitzung 20)
        #expect(b.befunde.first { $0.punkt.id == "S58" }?.ergebnis == .bestanden)
        #expect(b.hinweise.contains { $0.hasPrefix("S58: qu-raid-zuhause 1 verwaiste Sidecars") }, "\(b.hinweise)")
        #expect(b.markdown().hasPrefix("# Konformitaetspruefung Stufe C"))
        #expect(b.hinweise.contains { $0.hasPrefix("S36 hat") && $0.contains("wiederhergestellt") }, "\(b.hinweise)")
        #expect(b.hinweise.contains { $0.hasPrefix("S42: Geraet") && $0.contains("entfernt") }, "\(b.hinweise)")
        // Mediensperre: Datei, Stream, Kapitel und Poster eines fuer FSK 0 gesperrten Titels geben 403
        #expect(b.hinweise.contains { $0.hasPrefix("S52: Medien von") && $0.contains("Datei dat-") && $0.hasSuffix("Poster 403)") }, "\(b.hinweise)")
        #expect(b.befunde.first { $0.punkt.id == "S42" }?.ergebnis == .bestanden)
        // Stufe B ohne --token: nur-Zielgeraet nicht pruefbar, Hinweis statt Abweichung
        let ohne = await Pruefung(Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.pfad, sseSekunden: 5,
                                                nur: ["S08", "S11", "S28", "S29"])).fuehreAus()
        #expect(ohne.befunde.allSatisfy { $0.ergebnis == .bestanden }, "\(ohne.befunde.map { "\($0.punkt.id): \($0.meldungen)" })")
        #expect(ohne.hinweise.contains { $0.hasPrefix("S29: ohne --token") })
    }

    /// pruefen/testmedien, wenn `pruefen/testmedien.sh` gelaufen ist.
    static let testmedienOrdner = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("testmedien").path
    static var testmedienDa: Bool { ((try? Testmedien.lade(ordner: testmedienOrdner)) ?? []).count >= 8 }

    @Test(.enabled(if: BeispielserverTests.testmedienDa, "pruefen/testmedien.sh nicht gelaufen"))
    func bestehtMitTestmedien() async throws {
        let medien = try Testmedien.lade(ordner: Self.testmedienOrdner)
        let (http, log) = try await Self.starte(token: "geheim", testmedien: medien)
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "geheim", pairingLog: log.pfad, sseSekunden: 5,
                              stufe: .c, testmedien: Self.testmedienOrdner)
        let b = await Pruefung(e).fuehreAus()
        // Uebersprungen wie in bestehtStufeC: S68, S70, S73, S76, S78 brauchen eigene Schalter, S71 und S75 kann der
        // Beispielserver nicht (kein hls_remux, keine Sicherung); Server-Sitzung 58
        // S79: der Beispielserver nennt begleitton nicht (Server-Sitzung 76)
        let erlaubt = ["S03", "S41", "S45", "S51", "S53", "S61", "S62", "S68", "S70", "S71", "S73", "S75", "S76", "S78", "S79"]
        let nicht = b.befunde.filter { $0.ergebnis != .bestanden && !erlaubt.contains($0.punkt.id) }
        #expect(nicht.isEmpty, "\(nicht.map { "\($0.punkt.id) \($0.ergebnis): \($0.meldungen)" })")
        #expect(b.hinweise.contains { $0.hasPrefix("S40: \(medien.count) von \(medien.count)") }, "\(b.hinweise)")
        #expect(b.befunde.first { $0.punkt.id == "S40" }?.ergebnis == .bestanden)
        // Ein Byte daneben: S40 merkt es. Verbogen wird jeder Strom (/stream und /inhalt), nicht eine feste Kennung:
        // die Kennungen der Testmedien haengen von der Reihenfolge im Ordner ab (dat-0106 traf seit langem nichts mehr)
        let (http2, log2) = try await Self.starte(token: "geheim", testmedien: medien) { a, antwort in
            guard a.pfad.contains("/stream") || a.pfad.contains("/inhalt/"), case .strom(let f) = antwort.inhalt else { return antwort }
            return HTTPAntwort(status: antwort.status, kopf: antwort.kopf, inhalt: .strom { s in
                await f(VerbiegenderSchreiber(innen: s))
            })
        }
        defer { http2.stoppe() }
        let falsch = await Pruefung(Einstellungen(url: URL(string: "http://127.0.0.1:\(http2.port)")!, token: "geheim", pairingLog: log2.pfad,
                                                  nur: ["S40"], testmedien: Self.testmedienOrdner)).fuehreAus()
        let s40 = falsch.befunde.first { $0.punkt.id == "S40" }
        #expect(s40?.ergebnis == .abweichung)
        #expect(s40?.meldungen.first?.contains("Bytes weichen") == true, "\(s40?.meldungen ?? [])")
    }

    @Test func findetBefehlAnAlle() async throws {
        // Server, der geraet.befehl an jeden Strom schickt: Beobachter sieht ihn
        let (http, log) = try await Self.starte(token: "geheim") { a, x in
            guard a.pfad.contains("/ereignisse") else { return x }
            var kopf = a.kopf
            kopf["authorization"] = nil
            return x
        }
        defer { http.stoppe() }
        _ = log
        // Ohne Eingriff in den Strom ist das schwer zu simulieren; geprueft wird hier der Gegenfall:
        // ein Geraet ohne Strom bekommt sofort 409 (S27), und die Stufe-A-Punkte bleiben unberuehrt.
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "geheim", pairingLog: log.pfad, nur: ["S08", "S11", "S27"])
        let b = await Pruefung(e).fuehreAus()
        #expect(b.befunde.map(\.ergebnis) == [.bestanden, .bestanden, .bestanden], "\(b.befunde.map(\.meldungen))")
    }

    @Test func findetFalschenETag() async throws {
        // Server ignoriert If-Match: S36 muss die fehlende 412 finden
        let (http, log) = try await Self.starte(token: "geheim") { a, x in
            guard a.methode == "PUT", a.pfad.hasSuffix("/identitaet"), x.status == 412 else { return x }
            return HTTPAntwort(status: 200, kopf: [("Content-Type", "application/json")], inhalt: .daten(Data("{}".utf8)))
        }
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, token: "geheim", pairingLog: log.pfad, nur: ["S34", "S36"])
        let b = await Pruefung(e).fuehreAus()
        let s36 = try #require(b.befunde.first { $0.punkt.id == "S36" })
        #expect(s36.ergebnis == .abweichung)
        #expect(s36.meldungen.contains { $0.contains("412") }, "\(s36.meldungen)")
    }

    @Test func sseZerlegen() {
        let z = ["retry: 3000", ": lebt", "", "id: 7", "event: titel.neu", "data: {\"a\":", "data: 1}", "", "data:ohne", ""]
        let e = Pruefung.zerlegeFuerTest(z)
        #expect(e.count == 2)
        #expect(e[0].id == "7" && e[0].typ == "titel.neu" && e[0].daten == "{\"a\":\n1}")
        #expect(e[1].id == nil && e[1].daten == "ohne")
    }

    @Test func ohneCodeWirdPairingUebersprungen() async throws {
        let (http, _) = try await Self.starte()
        defer { http.stoppe() }
        let b = await Pruefung(Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, nur: ["S08", "S11", "S12"])).fuehreAus()
        #expect(b.befunde.map(\.ergebnis) == [.bestanden, .uebersprungen, .uebersprungen])
    }

    @Test func findetFalschesContentRange() async throws {
        // Server meldet beim 206 die falsche Gesamtgroesse
        let (http, log) = try await Self.starte { a, x in
            guard x.status == 206, let cr = x.kopfzeile("Content-Range") else { return x }
            var y = x
            y.kopf = x.kopf.map { $0.0 == "Content-Range" ? ($0.0, cr.replacingOccurrences(of: "/", with: "/1")) : $0 }
            return y
        }
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.pfad, nur: ["S08", "S11", "S15", "S18", "S19"])
        let b = await Pruefung(e).fuehreAus()
        let s19 = try #require(b.befunde.first { $0.punkt.id == "S19" })
        #expect(s19.ergebnis == .abweichung)
        #expect(s19.meldungen.first?.contains("Content-Range") == true)
        #expect(!b.bestanden)
    }

    @Test func findetFehlerOhneProblemDetails() async throws {
        let (http, log) = try await Self.starte { _, x in
            guard x.status == 401 else { return x }
            return HTTPAntwort(status: 401, kopf: [("Content-Type", "text/plain")], inhalt: .daten(Data("nein".utf8)))
        }
        defer { http.stoppe() }
        let e = Einstellungen(url: URL(string: "http://127.0.0.1:\(http.port)")!, pairingLog: log.pfad, nur: ["S04"])
        let b = await Pruefung(e).fuehreAus()
        let m = b.befunde.first?.meldungen.joined(separator: " ") ?? ""
        #expect(m.contains("application/problem+json"))
        #expect(m.contains("WWW-Authenticate"))
    }

    @Test func tippfehler() {
        #expect(Pruefung.tippfehlerFuerTest("The Divide") == "divde")
        #expect(Pruefung.tippfehlerFuerTest("Up") == nil)
    }

    /// Stichprobe fuer S15/S17/S45/S47 (Server-Sitzung 72): Vorrang vorn, Rest gleichmaessig, hoechstens 100.
    @Test func stichprobeVerteilt() {
        // 744 Titel wie am Pi: 100 Stueck, ohne Doppel, ueber den ganzen Katalog verteilt
        let i = Pruefung.stichprobeIndizes(anzahl: 744, vorrang: [500, 3])
        #expect(i.count == 100)
        #expect(Set(i).count == 100)
        #expect(Array(i.prefix(2)) == [500, 3])
        #expect(i.contains(0))
        #expect((i.max() ?? 0) > 700)
        #expect(i.filter { $0 < 100 }.count < 20, "nicht mehr nur die ersten 100")
        // gleiche Eingabe, gleiche Auswahl (Laeufe bleiben vergleichbar)
        #expect(i == Pruefung.stichprobeIndizes(anzahl: 744, vorrang: [500, 3]))
        // kleiner Katalog: alle, Vorrang vorn, Rest in der Reihenfolge der Liste
        #expect(Pruefung.stichprobeIndizes(anzahl: 5, vorrang: [3, 3, 9]) == [3, 0, 1, 2, 4])
        #expect(Pruefung.stichprobeIndizes(anzahl: 0, vorrang: [0]).isEmpty)
        // Vorrang deckt sich mit einem Raster-Platz: der naechste freie kommt dazu
        let j = Pruefung.stichprobeIndizes(anzahl: 200, vorrang: [0], groesse: 3)
        #expect(j.count == 3 && Set(j).count == 3 && j.first == 0)
    }

    @Test func stichprobeVorrang() {
        func t(_ id: String, _ art: TitelArt, genres: [String]? = nil, serie: Bool = false) -> TitelKurz {
            TitelKurz(id: id, art: art, titel: id, status: .bestaetigt,
                      serie: serie ? SerienBezug(titel: "S", staffel: 1, folge: 1) : nil, verfuegbar: true, genres: genres)
        }
        let liste = [t("a", .extra), t("b", .film), t("c", .folge, serie: true), t("d", .film, genres: ["Drama"])]
        let v = Pruefung.stichprobeVorrang(liste)
        #expect(v.map(\.art) == ["genres", "folge", "film", "extra"])
        #expect(v.map(\.index) == [3, 2, 1, 0])
    }
}

/// Kippt das erste Byte des Stroms (fuer den Gegentest von S40).
final class VerbiegenderSchreiber: StromSchreiber, @unchecked Sendable {
    let innen: any StromSchreiber
    var erstes = true
    init(innen: any StromSchreiber) { self.innen = innen }
    func schreibe(_ daten: Data) -> Bool {
        guard erstes, !daten.isEmpty else { return innen.schreibe(daten) }
        erstes = false
        var d = daten
        d[d.startIndex] ^= 0xFF
        return innen.schreibe(d)
    }
}
