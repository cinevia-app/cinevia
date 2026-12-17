@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// Glaetten und Ton umwandeln (docs/umwandler.md im Server-Repo): Auftrag anlegen, abholen, melden,
/// Ergebnis als neue Datei, Ereignis auftrag.fertig, Auswahl der geglaetteten Fassung beim Aushandeln.
@Suite("Umwandler")
struct UmwandlerTests {
    static func code(_ f: () async throws -> Void) async -> String? {
        do { try await f(); return nil } catch let e as WerkzeugFehler { return e.daten?["code"]?.text ?? "ohne code" } catch { return "\(error)" }
    }

    let mac = AuftragAbholung(kann: .init(arten: [.glaetten], video: [.hevc], bildrateMax: 60,
                                          aufloesungMax: Aufloesung(breite: 3840, hoehe: 2160)),
                              umwandler: Programm(name: "filmhort-umwandler", version: "0.1.0"), frist: 600)
    let pi = AuftragAbholung(kann: .init(arten: [.tonUmwandeln], audio: [.eac3, .aac]),
                             umwandler: Programm(name: "pi-umwandler", version: "ffmpeg 7.1"))

    @Test func glaettenVorhandenIst409() async throws {
        let k = Katalog()
        let ziel = Umwandlungsziel(bildrate: 59.94)
        let c = await Self.code { _ = try await k.legeAuftragAn(.init(art: .glaetten, titelId: "tit-0001", ziel: ziel)) }
        #expect(c == "fassung_vorhanden")
        // erneuern rechnet trotzdem
        let a = try await k.legeAuftragAn(.init(art: .glaetten, titelId: "tit-0001", ziel: ziel, parameter: ["erneuern": true]))
        #expect(a.dateiId == "dat-0001")
        #expect(a.ziel?.container == .mp4 && a.ziel?.video == .hevc)
    }

    @Test func glaettenPrueftQuelle() async throws {
        let k = Katalog()
        // Blu-ray-Abbild geht nicht
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0003", ziel: .init(bildrate: 59.94))) } == "ungueltige_anfrage")
        // ohne Ziel-Bildrate
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0007")) } == "ungueltige_anfrage")
        // Quelle hat schon 59,94
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0008", ziel: .init(bildrate: 50))) } == "ungueltige_anfrage")
        // Ton: Ziel-Codec Pflicht, Spur muss es geben
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .tonUmwandeln, dateiId: "dat-0007")) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .tonUmwandeln, dateiId: "dat-0007", ziel: .init(audio: .eac3, spuren: [9]))) } == "ungueltige_anfrage")
    }

    @Test func ablaufBisFertig() async throws {
        let k = Katalog()
        let start = await k.letzteEreignisID
        let a = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0007", ziel: .init(bildrate: 59.94),
                                                parameter: ["modus": "hoheQualitaet"]))
        // der Pi kann nur Ton, bekommt nichts; der Mac bekommt den Auftrag
        #expect(await k.holeAuftrag(pi, bearbeiter: "tok-pi") == nil)
        let x = try #require(await k.holeAuftrag(mac, bearbeiter: "tok-mac"))
        #expect(x.id == a.id && x.status == .laeuft && x.bearbeiter == "filmhort-umwandler 0.1.0")
        // vergeben: ein zweites Abholen bekommt ihn nicht
        #expect(await k.holeAuftrag(mac, bearbeiter: "tok-mac2") == nil)
        // fremder Umwandler darf nicht melden
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft, fortschritt: 0.5), bearbeiter: "tok-pi") } == "auftrag_nicht_zugeteilt")
        _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft, fortschritt: 0.5, meldung: "Bild 84000 von 168000"), bearbeiter: "tok-mac")
        // .teil ist nicht fertig
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .fertig, ergebnisPfad: "Filme/UHD_0012/UHD_0012.60p.mp4.teil"), bearbeiter: "tok-mac") } == "ungueltige_anfrage")
        let fertig = try await k.meldeAuftrag(a.id, .init(status: .fertig, ergebnisPfad: "Filme/UHD_0012/UHD_0012.60p.mp4"), bearbeiter: "tok-mac")
        #expect(fertig.status == .fertig && fertig.fortschritt == 1)

        let id = try #require(fertig.ergebnisDateiId)
        let d = try #require(await k.dateien[id])
        #expect(d.herkunft == .umwandler && d.rolle == .umwandlung && d.abgeleitetVon == "dat-0007" && d.art == .mp4)
        #expect(d.technik.video?.bildrate == 59.94)
        #expect(d.technik.video?.hdr == [.hdr10], "Dolby Vision geht verloren")
        #expect(d.technik.audio.map(\.codec) == [.eac3], "DTS-HD wird nicht kopiert")
        #expect(await k.bestand["tit-0006"]?.fassungen.contains(id) == true)

        // Sidecar nennt Herkunft und Quelle
        let s = try #require(await k.sidecar(datei: id))
        #expect(s.datei.herkunft == .umwandler)
        #expect(s.datei.umwandlung?.art == .glaetten)
        #expect(s.datei.umwandlung?.quelle == "Filme/UHD_0012/UHD_0012.mkv")
        #expect(s.datei.umwandlung?.ziel?["bildrate"]?.zahl == 59.94)
        #expect(s.datei.umwandlung?.umwandler == "filmhort-umwandler 0.1.0")

        // Ereignisse: geaendert (anlegen, abholen, fortschritt, fertig), titel.geaendert, auftrag.fertig
        let e = try #require(await k.ereignisse(nach: start))
        let fe = try #require(e.first { $0.typ == .auftragFertig })
        #expect(fe.daten["auftrag_id"]?.text == a.id)
        #expect(fe.daten["art"]?.text == "glaetten")
        #expect(fe.daten["titel_id"]?.text == "tit-0006")
        #expect(fe.daten["datei_id"]?.text == "dat-0007")
        #expect(fe.daten["ergebnis_datei_id"]?.text == id)
        #expect(e.filter { $0.typ == .auftragGeaendert }.count == 4)

        // danach ist glaetten fuer diese Quelle vorhanden
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0007", ziel: .init(bildrate: 59.94))) } == "fassung_vorhanden")
    }

    @Test func tonUmwandelnUndAbholenNachArten() async throws {
        let k = Katalog()
        let a = try await k.legeAuftragAn(.init(art: .tonUmwandeln, dateiId: "dat-0007", ziel: .init(audio: .eac3, spuren: [1])))
        // ohne kann.arten keine glaetten/ton_umwandeln
        #expect(await k.holeAuftrag(AuftragAbholung(kann: .init()), bearbeiter: "tok-alt") == nil)
        let x = try #require(await k.holeAuftrag(pi, bearbeiter: "tok-pi"))
        #expect(x.id == a.id)
        let f = try await k.meldeAuftrag(a.id, .init(status: .fertig, ergebnisPfad: "Filme/UHD_0012/UHD_0012.en.eac3.mka"), bearbeiter: "tok-pi")
        let d = try #require(await k.dateien[f.ergebnisDateiId ?? ""])
        #expect(d.art == .mka && d.technik.video == nil)
        #expect(d.technik.audio.map(\.codec) == [.eac3] && d.technik.audio.first?.sprache == "eng")
    }

    /// Empfang bestaetigen (Server-Sitzung 52): ohne erste Meldung in der Frist wieder `wartet`, der alte Umwandler bekommt
    /// `auftrag_neu_vergeben`; mit Meldung und ohne das Feld bleibt der Auftrag beim Umwandler.
    @Test func empfangBestaetigen() async throws {
        let k = Katalog()
        await k.empfangFristSetzen(0.2)
        let a = try await k.legeAuftragAn(.init(art: .tonUmwandeln, dateiId: "dat-0007", ziel: .init(audio: .eac3, spuren: [1])))
        var mit = pi
        mit.empfangBestaetigen = true
        #expect(try #require(await k.holeAuftrag(mit, bearbeiter: "tok-tot")).id == a.id)
        try await Task.sleep(for: .milliseconds(300))
        // naechstes Abholen: der Auftrag ist wieder frei und geht an den naechsten
        let neu = try #require(await k.holeAuftrag(mit, bearbeiter: "tok-pi"))
        #expect(neu.id == a.id && neu.status == .laeuft)
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft, fortschritt: 0), bearbeiter: "tok-tot") } == "auftrag_neu_vergeben")
        _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft, fortschritt: 0, meldung: "Angenommen"), bearbeiter: "tok-pi")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await k.holeAuftrag(mit, bearbeiter: "tok-x") == nil)
        #expect(await k.auftrag(a.id)?.status == .laeuft)
        // ohne erste Meldung, aber auch ohne das Feld (aelterer Umwandler): bleibt bis zur Frist
        _ = try await k.meldeAuftrag(a.id, .init(status: .wartet), bearbeiter: "tok-pi")
        #expect(try #require(await k.holeAuftrag(pi, bearbeiter: "tok-alt")).id == a.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await k.holeAuftrag(mit, bearbeiter: "tok-x") == nil)
        _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft, fortschritt: 0.1), bearbeiter: "tok-alt")
    }

    /// `video_umwandeln` fuer die DVD dat-0005: Parameter wie vom echten Server, Abholen nur mit h264.
    @Test func videoUmwandelnFuerDVD() async throws {
        let k = Katalog()
        let a = try await k.legeAuftragAn(.init(art: .videoUmwandeln, dateiId: "dat-0005", parameter: ["nur_sekunden": .ganz(120)]))
        #expect(a.ziel == Umwandlungsziel(container: .mkv, video: .h264) && a.parameter?["crf"]?.ganz == 18)
        let p = try #require(a.parameter)
        let ab = try #require(p["abschnitte"]?.liste)
        #expect(ab.count == 19 && ab.first?["von"]?.ganz == 0 && ab.last?["bis"]?.ganz == 7_412_350_976)
        #expect(zip(ab, ab.dropFirst()).allSatisfy { $0["bis"] == $1["von"] && ($1["von"]?.ganz ?? 1) % 2048 == 0 })
        #expect(p["ton"]?.liste?.first?["strom"]?.ganz == 0x80 && p["untertitel"]?.liste?.first?["strom"]?.ganz == 0x20)
        #expect(p["farbtabelle"]?.liste?.count == 16 && p["kapitel"]?.liste?.count == 12 && p["bild"]?.text == "zeilensprung")
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .videoUmwandeln, dateiId: "dat-0007")) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.legeAuftragAn(.init(art: .videoUmwandeln, dateiId: "dat-0005", parameter: ["crf": .ganz(40)])) } == "ungueltige_anfrage")
        #expect(await k.holeAuftrag(AuftragAbholung(kann: .init(arten: [.videoUmwandeln], video: [.hevc])), bearbeiter: "tok-x") == nil)
        #expect(await k.holeAuftrag(AuftragAbholung(kann: .init(video: [.h264])), bearbeiter: "tok-x") == nil)   // nicht ohne kann.arten
        #expect(await k.holeAuftrag(AuftragAbholung(kann: .init(arten: [.videoUmwandeln], video: [.h264])), bearbeiter: "tok-x")?.id == a.id)
    }

    /// REST wie am Server (Liste 18 Punkt 4): `POST /auftraege/stapel` (201 mit neuem Auftrag, 200 ohne),
    /// `POST /auftraege`, `GET /auftraege` mit `platz`, `GET` und `DELETE /auftraege/{id}`; Rechte.
    @Test func auftraegeUeberREST() async throws {
        let r = Beispielrest(katalog: Katalog(), token: "geheim")
        func rufe(_ m: String, _ p: String, _ json: String? = nil, token: String = "geheim") async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: m, pfad: p, kopf: ["Authorization": "Bearer \(token)", "Content-Type": "application/json"],
                                          koerper: Data((json ?? "").utf8)))
        }
        func lies<T: Decodable>(_ t: T.Type, _ a: HTTPAntwort) throws -> T { try JSONWert.lies(a.koerper ?? Data()).als(t) }
        let st = await rufe("POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln", "titel_ids": ["tit-0004", "tit-0001"]}"#)
        #expect(st.status == 201)
        let e = try lies(StapelErgebnis.self, st)
        #expect(e.neu == 1 && e.eintraege.map(\.titelId) == ["tit-0004"] && e.abgelehnt.map(\.grundCode) == ["video_umwandeln_nur_dvd"])
        let zwei = await rufe("POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln", "titel_ids": ["tit-0004"]}"#)
        #expect(try zwei.status == 200 && lies(StapelErgebnis.self, zwei).neu == 0)
        #expect(await rufe("POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln"}"#).status == 400)
        #expect(await rufe("POST", "/api/v1/auftraege/stapel", "kaputt").status == 400)
        #expect(await rufe("GET", "/api/v1/auftraege/stapel").status == 405)
        // einzeln anlegen: wartet auf Platz 2 hinter dem ersten
        let x = await rufe("POST", "/api/v1/auftraege", #"{"art": "glaetten", "titel_id": "tit-0001", "ziel": {"bildrate": 59.94}, "parameter": {"erneuern": true}}"#)
        #expect(x.status == 201)
        let einzeln = try lies(Auftrag.self, x)
        #expect(einzeln.status == .wartet && einzeln.platz == 2 && e.eintraege.first?.platz == nil)
        let l = try lies(Liste<Auftrag>.self, await rufe("GET", "/api/v1/auftraege?status=wartet"))
        #expect(l.eintraege.map(\.platz) == [2, 1] && l.eintraege.last?.id == e.eintraege.first?.id)
        let artListe = try lies(Liste<Auftrag>.self, await rufe("GET", "/api/v1/auftraege?art=glaetten")).eintraege
        #expect(artListe.first?.id == einzeln.id && artListe.allSatisfy { $0.art == .glaetten })
        #expect(try lies(Auftrag.self, await rufe("GET", "/api/v1/auftraege/\(einzeln.id)")).platz == 2)
        #expect(try lies(Auftrag.self, await rufe("DELETE", "/api/v1/auftraege/\(einzeln.id)")).status == .abgebrochen)
        #expect(await rufe("DELETE", "/api/v1/auftraege/\(einzeln.id)").status == 409)
        #expect(await rufe("GET", "/api/v1/auftraege/auf-9999").status == 404)
        #expect(await rufe("GET", "/api/v1/auftraege", token: "falsch").status == 401)
    }

    /// `dvds_einreihen` / `POST /auftraege/einreihen`: Probe zaehlt nur, dann alle DVD-Titel; zweiter Aufruf legt
    /// nichts mehr an; Grenze ausserhalb 1...500 ist ein Fehler.
    @Test func einreihen() async throws {
        let k = Katalog()
        let probe = try await k.einreihen(Einreihen(probe: true))
        #expect(probe.probe && probe.moeglich >= 1 && probe.neu == probe.moeglich && probe.uebrig == 0 && probe.titel.allSatisfy { $0.auftragId == nil })
        #expect(probe.meldungCode == "einreihung_probe" && probe.filme + probe.folgen == probe.titel.count)
        #expect(await k.auftragsListe().eintraege.filter { $0.art == .videoUmwandeln }.isEmpty)
        let r = Beispielrest(katalog: k, token: "geheim")
        let a = await r.bearbeite(HTTPAnfrage(methode: "POST", pfad: "/api/v1/auftraege/einreihen?probe=1", kopf: ["Authorization": "Bearer geheim"]))
        #expect(a.status == 200)
        let b = await r.bearbeite(HTTPAnfrage(methode: "POST", pfad: "/api/v1/auftraege/einreihen", kopf: ["Authorization": "Bearer geheim", "Content-Type": "application/json"],
                                              koerper: Data(#"{"grenze": 1, "parameter": {"crf": 20}}"#.utf8)))
        #expect(b.status == 201)
        let e = try JSONWert.lies(b.koerper ?? Data()).als(Einreihung.self)
        #expect(e.neu == 1 && e.titel.count == 1 && e.titel[0].auftragId != nil && e.uebrig == probe.moeglich - 1 && e.meldungCode == "einreihung")
        #expect(await k.auftrag(e.titel[0].auftragId!)?.parameter?["crf"] == 20)
        let rest = try await k.einreihen(Einreihen())
        #expect(rest.neu == probe.moeglich - 1 && rest.uebrig == 0)
        #expect(try await k.einreihen(Einreihen()).neu == 0)
        #expect(await Self.code { _ = try await k.einreihen(Einreihen(grenze: 501)) } == "ungueltige_anfrage")
    }

    /// `auftraege_anlegen` wie am Server: DVD-Titel bekommt einen Auftrag, Titel ohne DVD steht mit
    /// Grund in `abgelehnt`, ein zweiter Stapel legt nichts doppelt an; falsche Eingaben sind Fehler.
    @Test func stapelWieAmServer() async throws {
        let k = Katalog()
        let r = try await k.stapelAnlegen(.init(art: .videoUmwandeln, titelIds: ["tit-0004", "tit-0001", "tit-0004", "tit-9999"]))
        #expect(r.neu == 1 && r.eintraege.map(\.titelId) == ["tit-0004"])
        #expect(r.abgelehnt.map(\.titelId) == ["tit-0001", "tit-9999"])
        #expect(r.abgelehnt.map(\.grundCode) == ["video_umwandeln_nur_dvd", "titel_unbekannt"])
        let zwei = try await k.stapelAnlegen(.init(art: .videoUmwandeln, titelIds: ["tit-0004"]))
        #expect(zwei.neu == 0 && zwei.eintraege.first?.id == r.eintraege.first?.id)
        #expect(await k.auftragsListe().eintraege.filter { $0.art == .videoUmwandeln }.count == 1)
        #expect(await Self.code { _ = try await k.stapelAnlegen(.init(art: .videoUmwandeln)) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.stapelAnlegen(.init(art: .videoUmwandeln, titelIds: ["tit-0004"], serieId: "ser-1")) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.stapelAnlegen(.init(art: .scan, titelIds: ["tit-0004"])) } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.stapelAnlegen(.init(art: .videoUmwandeln, serieId: "ser-gibtsnicht")) } == "nicht_gefunden")
        // Serie ohne DVD-Folgen: jede Folge abgelehnt, in Spielreihenfolge
        let serie = try #require(await k.serien().first)
        let s = try await k.stapelAnlegen(.init(art: .videoUmwandeln, serieId: serie.id))
        #expect(s.neu == 0 && s.abgelehnt.count == serie.folgen)
    }

    @Test func abbrechenUndFrist() async throws {
        let k = Katalog()
        let a = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0007", ziel: .init(bildrate: 50)))
        // bildrate_max 30 reicht nicht
        let schwach = AuftragAbholung(kann: .init(arten: [.glaetten], bildrateMax: 30))
        #expect(await k.holeAuftrag(schwach, bearbeiter: "tok-a") == nil)
        // HD-Umwandler bekommt keinen UHD-Auftrag
        let hd = AuftragAbholung(kann: .init(arten: [.glaetten], aufloesungMax: Aufloesung(breite: 1920, hoehe: 1080)))
        #expect(await k.holeAuftrag(hd, bearbeiter: "tok-b") == nil)
        let b = try await k.brichAb(a.id)
        #expect(b.status == .abgebrochen)
        #expect(await Self.code { _ = try await k.brichAb(a.id) } == "auftrag_beendet")
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .laeuft), bearbeiter: "tok-a") } == "auftrag_beendet")
    }

    @Test func ergebnisHochladen() async throws {
        let k = Katalog()
        let a = try await k.legeAuftragAn(.init(art: .glaetten, dateiId: "dat-0007", ziel: .init(bildrate: 59.94)))
        _ = try #require(await k.holeAuftrag(mac, bearbeiter: "tok-mac"))
        // fertig ohne Ergebnis, fremder Umwandler, leere Datei
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .fertig), bearbeiter: "tok-mac") } == "ungueltige_anfrage")
        #expect(await Self.code { _ = try await k.nimmErgebnis(a.id, groesse: 10, bearbeiter: "tok-pi") } == "auftrag_nicht_zugeteilt")
        #expect(await Self.code { _ = try await k.nimmErgebnis(a.id, groesse: 0, bearbeiter: "tok-mac") } == "ungueltige_anfrage")
        // zweimal hochladen: das zweite ersetzt das erste
        let erst = try await k.nimmErgebnis(a.id, groesse: 1000, bearbeiter: "tok-mac")
        let d = try await k.nimmErgebnis(a.id, groesse: 1000, bearbeiter: "tok-mac")
        #expect(await k.dateien[erst.id] == nil && erst.id != d.id)
        #expect(d.herkunft == .umwandler && d.abgeleitetVon == "dat-0007")
        #expect(d.speicherorte.first?.pfad == "Filme/UHD_0012/.umwandlungen/UHD_0012 [60 fps].mp4")
        #expect(await k.auftrag(a.id)?.status == .laeuft, "laeuft, bis fertig gemeldet ist")
        #expect(await Self.code { _ = try await k.meldeAuftrag(a.id, .init(status: .fertig, ergebnisDateiId: erst.id), bearbeiter: "tok-mac") } == "ungueltige_anfrage")
        let f = try await k.meldeAuftrag(a.id, .init(status: .fertig, ergebnisDateiId: d.id), bearbeiter: "tok-mac")
        #expect(f.status == .fertig && f.ergebnisDateiId == d.id)
        #expect(await k.bestand["tit-0006"]?.fassungen.contains(d.id) == true)
        #expect(await Self.code { _ = try await k.nimmErgebnis(a.id, groesse: 10, bearbeiter: "tok-mac") } == "auftrag_beendet")
    }

    // MARK: Aushandeln

    @Test func vorabWaehltGeglaetteteFassung() async throws {
        let k = Katalog()
        let r = try await k.handleAus(titelID: "tit-0001", geraetID: "ger-wohnzimmer")
        #expect(r.angebote.map(\.dateiId) == ["dat-0008", "dat-0001", "dat-0002"])
        #expect(r.angebote.first?.bildrate == 59.94)
        // englischer Ton fehlt der 60p-Fassung und kommt aus der Tondatei
        let en = try #require(r.angebote.first?.audio?.first { $0.sprache == "eng" })
        #expect(en.dateiId == "dat-0009" && en.url?.contains("/dateien/dat-0009/stream") == true)
        // Tondatei selbst ist kein Angebot
        #expect(!r.angebote.contains { $0.dateiId == "dat-0009" })
    }

    /// Sprachcodes in jeder Form ergeben dasselbe Angebot, die Antwort nennt ISO 639-2/B.
    @Test func sprachcodesJederForm() async throws {
        let k = Katalog()
        var ergebnisse: [[String]] = []
        for form in [["en"], ["eng"], ["EN-us"], ["en_GB"]] {
            let r = try await k.handleAus(titelID: "tit-0006", faehigkeiten: Beispieldaten.appleTV, sprachen: form)
            ergebnisse.append(r.angebote.flatMap { $0.einschraenkungen?.map(\.code.rawValue) ?? [] })
            let alle = r.angebote.flatMap { ($0.audio ?? []).compactMap(\.sprache) + ($0.untertitel ?? []).compactMap(\.sprache) }
            #expect(alle.allSatisfy { $0.count == 3 }, "\(form): \(alle)")
        }
        #expect(Set(ergebnisse).count == 1)
        #expect(ergebnisse.first?.contains("sprache") == true)   // englisch nur als DTS-HD, das Apple TV nicht kann
        let de = try await k.handleAus(titelID: "tit-0006", faehigkeiten: Beispieldaten.appleTV, sprachen: ["deu"])
        #expect(!de.angebote.contains { $0.einschraenkungen?.contains { $0.code == .sprache } == true })
    }

    @Test func wunschrateUndOhneGlaettung() async throws {
        let k = Katalog()
        // Wunsch 24p: das Original bleibt vorn
        let w = try await k.handleAus(titelID: "tit-0001", faehigkeiten: Beispieldaten.appleTV, sprachen: ["de"], bildrate: 23.976)
        #expect(w.angebote.first?.dateiId == "dat-0001")
        // live (Geraet glaettet selbst): keine Bevorzugung
        var live = Beispieldaten.appleTV
        live.bildrateGlaettung = .live
        #expect(try await k.handleAus(titelID: "tit-0001", faehigkeiten: live, sprachen: ["de"]).angebote.first?.dateiId == "dat-0001")
        // bildrate_max 30: 60p-Fassung abgelehnt mit Grund bildrate
        var alt = Beispieldaten.appleTV
        alt.bildrateMax = 30
        let r = try await k.handleAus(titelID: "tit-0001", faehigkeiten: alt, sprachen: ["de"])
        let ab = try #require(r.abgelehnt.first { $0.dateiId == "dat-0008" })
        #expect(ab.gruende.map(\.code) == [.bildrate])
    }

    @Test func vorabOhneFassungSchlaegtGlaettenVor() async throws {
        let k = Katalog()
        // UHD-MKV hat noch keine geglaettete Fassung
        let r = try await k.handleAus(titelID: "tit-0006", faehigkeiten: Beispieldaten.appleTV, sprachen: ["de", "en"])
        #expect(r.vorschlag?.aktion == .glaettenAnfordern)
        #expect(r.vorschlag?.auftrag?.art == .glaetten)
        #expect(r.vorschlag?.auftrag?.ziel?.bildrate == 59.94)
    }

    // MARK: Ereignisse

    @Test func ereignisLuecke() async throws {
        let k = Katalog()
        let a = await k.letzteEreignisID
        #expect(await k.ereignisse(nach: a) == [])
        _ = await k.meldeVonAussen(.titelGeaendert, ["titel_id": "tit-0001"])
        #expect(await k.ereignisse(nach: a)?.count == 1)
        #expect(await k.ereignisse(nach: "1") == nil, "zu alt: Luecke")
        #expect(await k.ereignisse(nach: "abc") == nil)
    }

    // MARK: MCP

    @Test func werkzeugAuftragAnlegenGlaetten() async throws {
        let k = Katalog()
        let w = try #require(Werkzeuge.alle(k).first { $0.name == "auftrag_anlegen" })
        let art = w.eingabeSchema["properties"]?["art"]?["enum"]?.liste?.compactMap { $0.text } ?? []
        #expect(art.contains("glaetten") && art.contains("ton_umwandeln"))
        #expect(w.eingabeSchema["properties"]?["ziel"]?["properties"]?["bildrate"] != nil)
        #expect(w.eingabeSchema["properties"]?["ziel"]?["properties"]?["spuren"] != nil)
    }
}
