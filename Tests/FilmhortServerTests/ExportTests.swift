import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Sicherung und Umzug: Export aus einem Katalog, Import in einen frisch eingelesenen mit anderem
/// Quellordner (docs/betrieb.md, Sicherung und Umzug).
@Suite("Export und Import", .serialized, .timeLimit(.minutes(3)))
struct ExportTests {
    typealias H = HTTPTests

    static func nummer(_ k: Katalog, _ teil: String) throws -> Int64 {
        let t = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 100, ab: 0, erreichbar: [:]).eintraege
        let e = try #require(t.first { $0.titel.lowercased().contains(teil) }, "\(teil) nicht in \(t.map(\.titel))")
        return try #require(Zugang.nummer(e.id, praefix: "tit-"))
    }

    static func fassung(_ k: Katalog, _ titel: Int64) throws -> Int64 {
        let f = try #require(try k.fassungen(titel: titel, erreichbar: [:])?.first)
        return try #require(Zugang.nummer(f.id, praefix: "dat-"))
    }

    /// Quelle mit drei Filmen; im zweiten Ordner liegt "Heat" unter anderem Pfad (Ordner umbenannt).
    static func quelle(_ q: String, heatOrdner: String) throws {
        try schreibe(q + "/Blade Runner (1982).mkv", [1, 2, 3])
        try schreibe(q + "/Arrival (2016).mkv", [4, 5])
        try schreibe(q + "/\(heatOrdner)/Heat (1995).mkv", [6, 7, 8, 9])
    }

    /// Alter Katalog mit allem, was der Export tragen soll.
    static func alterKatalog(_ v: String) async throws -> (Katalog, Zugang, geheimnis: String) {
        let q = v + "/alt/filme"
        try quelle(q, heatOrdner: "krimi")
        let k = try Katalog(pfad: v + "/alt/katalog.sqlite")
        try await k.einlesen(Katalog.quellen(aus: [q]))
        let zugang = try Zugang(pfad: v + "/alt/zugang.sqlite")
        let g = try zugang.geraetAnlegen(name: "Wohnzimmer", art: "tv", plattform: "tvos", client: "Test", jetzt: 1_700_000_000)
        let (_, geheimnis) = try zugang.anlegen(name: "TV", rechte: [.lesen, .abspielen], geraet: g.nummer, jetzt: 1_700_000_000)

        let blade = try nummer(k, "blade"), arrival = try nummer(k, "arrival"), heat = try nummer(k, "heat")
        // Zweites Profil mit Freigabe und PIN, das Geraet nutzt es
        guard case let .ok(kinder) = try k.profilAnlegen(ProfilAnlage(name: "Kinder", farbe: "#33AA55", fsk: 16, pin: "1234"), jetzt: 1_700_000_050) else {
            Issue.record("Profil nicht angelegt"); return (k, zugang, geheimnis)
        }
        try zugang.profilWaehlen(geraet: g.nummer, kinder.nummer)
        guard case .geaendert = try k.identitaetAendern(arrival, IdentitaetAenderung(tmdbId: .setzen(329865), titel: "Arrival",
                                                                                     jahr: .setzen(2016), status: .bestaetigt),
                                                         wennGleich: nil, von: "test", jetzt: 1_700_000_100) else {
            Issue.record("Identitaet nicht gesetzt"); return (k, zugang, geheimnis)
        }
        _ = try k.fortschrittSetzen(titel: blade, profil: try k.wirksamesProfil(nil).nummer, FortschrittMeldung(position: 1234.5, dauer: 7000, geaendertAm: "2026-11-01T20:00:00Z"),
                                    geaendert: 1_762_027_200, fassung: try fassung(k, blade), geraet: g.nummer)
        _ = try k.fortschrittSetzen(titel: heat, profil: kinder.nummer, FortschrittMeldung(position: 0, gesehen: true, geaendertAm: "2026-11-02T20:00:00Z"),
                                    geaendert: 1_762_113_600, fassung: nil, geraet: nil)
        _ = try k.versatzSetzen(fassung: try fassung(k, heat), profil: try k.wirksamesProfil(nil).nummer, VersatzMeldung(tonMs: -120, untertitelMs: 400), jetzt: 1_762_000_000, geraet: g.nummer)
        _ = try k.listeAufnehmen("merkliste", konto: kinder.konto, titel: arrival, jetzt: 1_762_000_500)
        let bericht = try Protokoll.decoder.decode(Pruefbericht.self, from: Data(PruefberichtHTTPTests.text(Katalog.dateiKennung(try fassung(k, blade))).utf8))
        guard case .neu = try k.pruefberichtMelden(blade, bericht) else { Issue.record("Pruefbericht nicht gemeldet"); return (k, zugang, geheimnis) }
        guard case .getrennt = try k.gleicheFilmeEntscheiden([blade, heat], zusammenlegen: false) else { Issue.record("nicht getrennt"); return (k, zugang, geheimnis) }
        return (k, zugang, geheimnis)
    }

    @Test func hinUndZurueck() async throws {
        try await mitTempVerzeichnis { v in
            let (alt, altZugang, geheimnis) = try await Self.alterKatalog(v)
            let e = try alt.exportieren(zugang: try altZugang.exportieren(), jetzt: 1_762_200_000)
            #expect(e.titel.count == 3 && e.getrennt.count == 1 && e.version == 4 && e.auftraege == [])
            #expect(e.profile?.map(\.name) == ["Familie", "Kinder"] && e.zugang?.geraete.first?.profil == e.profile?.last?.nr)
            #expect(e.profile?.last?.pin?.contains("1234") == false)
            #expect(e.zugang?.tokens.count == 1 && e.zugang?.geraete.count == 1 && e.zugang?.serverId == altZugang.serverId)
            // Text hin und zurueck, stabil
            let text = try e.text()
            #expect(try Katalogexport.aus(text) == e)
            #expect(try alt.exportieren(zugang: try altZugang.exportieren(), jetzt: 1_762_200_000).text() == text)
            #expect(!text.contains(geheimnis))

            // Neuer Rechner: anderer Quellordner, Heat im umbenannten Unterordner
            let q = v + "/neu/medien"
            try Self.quelle(q, heatOrdner: "thriller")
            // ein neuer Film, den der Export nicht kennt
            try schreibe(q + "/Dune (2021).mkv", [10])
            let neu = try Katalog(pfad: v + "/neu/katalog.sqlite")
            try await neu.einlesen(Katalog.quellen(aus: [q]))
            let zugang = try Zugang(pfad: v + "/neu/zugang.sqlite")

            // Probe schreibt nichts
            let probe = try neu.importieren(e, probe: true, jetzt: 1_762_300_000)
            #expect(probe.probe && probe.wiedererkannt == 3 && probe.fortschritte == 2)
            #expect(try neu.fortschritt(titel: try Self.nummer(neu, "blade"), profil: try neu.wirksamesProfil(nil).nummer) == nil)
            #expect(try zugang.importieren(e.zugang!, probe: true) == (1, 1))
            #expect(try zugang.tokens().isEmpty)

            // Ein Profil des neuen Servers mit dem Namen aus der Datei wird wiederverwendet; das ist hier keins
            let r = try neu.importieren(e, mitGeraeten: true, jetzt: 1_762_300_000)
            #expect(r.wiedererkannt == 3 && r.ueberName == 1 && r.nichtGefunden.isEmpty, "\(r.zeilen)")
            #expect(r.identitaeten == 1 && r.fortschritte == 2 && r.versaetze == 1 && r.pruefberichte == 1 && r.getrennt == 1)
            #expect(r.listen == 1 && r.profile == 2)
            let z = try zugang.importieren(e.zugang!, profile: r.profilNummern)
            #expect(z == (1, 1))
            let kinder = try #require(try neu.profile().first { $0.name == "Kinder" })
            let pin = try #require(kinder.pin)
            #expect(kinder.fsk == 16 && kinder.farbe == "#33AA55" && Katalog.pinPasst("1234", pin))
            #expect(try zugang.profilNummer(geraet: 1) == kinder.nummer)

            let blade = try Self.nummer(neu, "blade"), arrival = try Self.nummer(neu, "arrival"), heat = try Self.nummer(neu, "heat")
            let (i, _) = try #require(try neu.identitaet(arrival))
            #expect(try neu.listenEintrag("merkliste", konto: kinder.konto, titel: arrival)?.hinzugefuegtAm == Zeitformat.iso(1_762_000_500))
            #expect(i.status == .bestaetigt && i.tmdbId == 329865 && i.gesperrt)
            let bladeFassung = Katalog.dateiKennung(try Self.fassung(neu, blade))
            let f = try #require(try neu.fortschritt(titel: blade, profil: try neu.wirksamesProfil(nil).nummer))
            #expect(f.position == 1234.5 && f.dateiId == bladeFassung && f.geraetId != nil)
            #expect(try neu.fortschritt(titel: heat, profil: kinder.nummer)?.gesehen == true)
            #expect(try neu.fortschritt(titel: heat, profil: try neu.wirksamesProfil(nil).nummer) == nil)
            let vs = try #require(try neu.versatz(fassung: try Self.fassung(neu, heat), profil: try neu.wirksamesProfil(nil).nummer))
            #expect(vs.tonMs == -120 && vs.untertitelMs == 400 && vs.geraetId == "ger-1")
            let pb = try #require(try neu.pruefberichte(blade)?.first)
            #expect(pb.dateiId == bladeFassung && pb.titelId == Katalog.titelKennung(blade))
            #expect(try neu.getrenntePaare() == [Katalog.Paar(blade, heat)])

            // Tokens gelten weiter, die Server-ID zieht mit (nach dem Neustart)
            #expect(try zugang.pruefen(geheimnis, jetzt: Posix.jetzt)?.name == "TV")
            #expect(try Zugang(pfad: v + "/neu/zugang.sqlite").serverId == altZugang.serverId)
            // Ein zweites Mal in den Zugang: abgelehnt
            #expect(throws: ImportFehler.self) { try zugang.importieren(e.zugang!) }

            // Zweiter Import aendert die Identitaet nicht mehr (gleich), Fortschritt bleibt
            let r2 = try neu.importieren(e, jetzt: 1_762_400_000)
            #expect(r2.identitaeten == 0 && r2.wiedererkannt == 3)
            #expect(try neu.profile().count == 2)
        }
    }

    /// Version 1 (vor den Profilen): Fortschritt, Versatz und Listen landen im Standardprofil.
    @Test func versionEins() async throws {
        try await mitTempVerzeichnis { v in
            let (alt, _, _) = try await Self.alterKatalog(v)
            var e = try alt.exportieren(jetzt: 1_762_200_000)
            e.version = 1
            e.profile = nil
            for i in e.titel.indices {
                e.titel[i].fortschritt = e.titel[i].fortschritte?.first.map { var f = $0; f.profil = nil; return f }
                e.titel[i].fortschritte = nil
                for j in e.titel[i].versatz.indices { e.titel[i].versatz[j].profil = nil }
                for j in (e.titel[i].listen ?? []).indices { e.titel[i].listen![j].konto = "ger-1" }
            }
            let text = try e.text()
            #expect(!text.contains("fortschritte") && !text.contains("\"profile\""))
            let q = v + "/neu/medien"
            try Self.quelle(q, heatOrdner: "krimi")
            let neu = try Katalog(pfad: v + "/neu/katalog.sqlite")
            try await neu.einlesen(Katalog.quellen(aus: [q]))
            let r = try neu.importieren(try Katalogexport.aus(text), jetzt: 1_762_300_000)
            #expect(r.fortschritte == 2 && r.versaetze == 1 && r.listen == 1 && r.profile == 0)
            let std = try neu.wirksamesProfil(nil)
            #expect(try neu.profile().count == 1)
            #expect(try neu.fortschritt(titel: try Self.nummer(neu, "heat"), profil: std.nummer)?.gesehen == true)
            #expect(try neu.listenTitel("merkliste", konto: std.konto) == [try Self.nummer(neu, "arrival")])
        }
    }

    /// Ein alter Titel, dessen Dateien jetzt zwei Titel ergeben: wird zusammengelegt.
    @Test func zusammenlegen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/alt"
            try schreibe(q + "/Matrix (1999).mkv", [1])
            try schreibe(q + "/archiv/the-matrix/the-matrix.img", [2, 3])
            let alt = try Katalog(pfad: v + "/alt.sqlite")
            try await alt.einlesen(Katalog.quellen(aus: [q]))
            let titel = try alt.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            let ids = try titel.map { try #require(Zugang.nummer($0.id, praefix: "tit-")) }
            if ids.count == 2 {
                guard case .zusammengelegt = try alt.gleicheFilmeEntscheiden(ids, zusammenlegen: true) else { Issue.record("nicht zusammengelegt"); return }
            }
            let e = try alt.exportieren()
            #expect(e.titel.count == 1 && e.titel.first?.orte.count == 2)

            let neu = try Katalog(pfad: v + "/neu.sqlite")
            try await neu.einlesen(Katalog.quellen(aus: [q]))
            let vorher = try neu.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).gesamt
            let r = try neu.importieren(e)
            #expect(r.zusammengelegt == (vorher == 2 ? 1 : 0), "\(r.zeilen)")
            #expect(try neu.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).gesamt == 1)
        }
    }

    /// Version 3: die Fassung aus dem Umwandler haengt nach dem Import wieder am Titel (ein frisches
    /// Einlesen macht aus `.umwandlungen/` einen eigenen Titel), die Auftraege kommen mit; ein
    /// laufender wartet wieder, ein zweiter Import legt nichts doppelt an.
    @Test func umwandlungUndAuftraege() async throws {
        try await mitTempVerzeichnis { v in
            func quelle(_ q: String) throws {
                try schreibe(q + "/Film (2020).mkv", [1, 2, 3])
                try schreibe(q + "/.umwandlungen/Film (2020) [umgewandelt].mkv", [4, 5, 6, 7])
            }
            /// Fassungen: Nummer, Titel, Pfad, Rolle, abgeleitet_von, Bezeichnung
            func fassungen(_ k: Katalog) throws -> [(id: Int64, titel: Int64, pfad: String, rolle: String, von: Int64?, bez: String?)] {
                let s = try k.db.anweisung("SELECT f.id, f.titel, d.pfad, f.rolle, f.abgeleitet_von, f.bezeichnung FROM fassung f JOIN datei d ON d.id = f.ort ORDER BY d.pfad")
                var r: [(Int64, Int64, String, String, Int64?, String?)] = []
                while try s.zeile() { r.append((s.zahl(0), s.zahl(1), s.text(2), s.text(3), s.zahlOderNil(4), s.textOderNil(5))) }
                return r
            }
            func auftraege(_ k: Katalog) throws -> [(status: String, titel: Int64?, fassung: Int64?, ergebnis: Int64?, anlage: String)] {
                let s = try k.db.anweisung("SELECT status, titel, fassung, ergebnis, anlage FROM auftrag ORDER BY id")
                var r: [(String, Int64?, Int64?, Int64?, String)] = []
                while try s.zeile() { r.append((s.text(0), s.zahlOderNil(1), s.zahlOderNil(2), s.zahlOderNil(3), s.text(4))) }
                return r
            }
            let qa = v + "/alt/filme"
            try quelle(qa)
            let alt = try Katalog(pfad: v + "/alt/katalog.sqlite")
            try await alt.einlesen(Katalog.quellen(aus: [qa]))
            // Zustand nach einem angenommenen Ergebnis (ohne Umwandler): Fassung am Titel des Originals
            let fa = try fassungen(alt)
            #expect(fa.count == 2 && fa[0].pfad.hasPrefix(".umwandlungen/") && fa[0].rolle == "umwandlung")
            let (abl, orig) = (fa[0], fa[1])
            try alt.db.ausfuehren("UPDATE fassung SET titel = \(orig.titel), abgeleitet_von = \(orig.id), bezeichnung = 'umgewandelt' WHERE id = \(abl.id)")
            try alt.db.ausfuehren("DELETE FROM titel WHERE id = \(abl.titel)")
            let anlage = #"{"art":"video_umwandeln","titel_id":"tit-\#(orig.titel)","datei_id":"dat-\#(orig.id)","parameter":{"crf":18}}"#
            try alt.db.ausfuehren("""
                INSERT INTO auftrag (art, status, titel, fassung, anlage, fortschritt, meldung, angelegt, begonnen, beendet, bearbeiter, ergebnis)
                VALUES ('video_umwandeln', 'fertig', \(orig.titel), \(orig.id), '\(anlage)', 1, 'Ergebnis angenommen', 1700000000, 1700000100, 1700000900, 'pi', \(abl.id)),
                       ('glaetten', 'laeuft', \(orig.titel), \(orig.id), '{"art":"glaetten"}', 0.4, '40 %', 1700001000, 1700001100, NULL, 'mac', NULL)
                """)
            alt.vergessen()
            let e = try alt.exportieren(jetzt: 1_762_200_000)
            #expect(e.version == 4 && e.titel.count == 1 && e.auftraege?.count == 2)
            #expect(e.titel.first?.ableitungen == [.init(ort: .init(pfad: abl.pfad, playlist: "", groesse: 4, quelle: "qu-filme"),
                                                         von: .init(pfad: "Film (2020).mkv", playlist: "", groesse: 3, quelle: "qu-filme"),
                                                         rolle: "umwandlung", bezeichnung: "umgewandelt")])
            #expect(try Katalogexport.aus(try e.text()) == e)

            // Neuer Rechner: das Einlesen macht aus der umgewandelten Datei einen eigenen Titel
            let qn = v + "/neu/medien"
            try quelle(qn)
            let neu = try Katalog(pfad: v + "/neu/katalog.sqlite")
            try await neu.einlesen(Katalog.quellen(aus: [qn]))
            let vorher = try fassungen(neu)
            #expect(Set(vorher.map(\.titel)).count == 2)
            let probe = try neu.importieren(e, probe: true)
            #expect(try probe.ableitungen == 1 && probe.auftraege == 2 && Set(fassungen(neu).map(\.titel)).count == 2)

            let r = try neu.importieren(e)
            #expect(r.ableitungen == 1 && r.auftraege == 2 && r.nichtGefunden.isEmpty, "\(r.zeilen)")
            let fn = try fassungen(neu)
            let (nAbl, nOrig) = (fn[0], fn[1])
            #expect(nAbl.titel == nOrig.titel && nAbl.von == nOrig.id && nAbl.bez == "umgewandelt" && nAbl.rolle == "umwandlung")
            #expect(try neu.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).gesamt == 1)
            let d = try #require(try neu.fassungen(titel: nOrig.titel, erreichbar: [:])?.first { $0.rolle == .umwandlung })
            #expect(d.abgeleitetVon == Katalog.dateiKennung(nOrig.id) && d.bezeichnung == "umgewandelt")
            let au = try auftraege(neu)
            #expect(au.map(\.status) == ["fertig", "wartet"])
            #expect(au.allSatisfy { $0.titel == nOrig.titel && $0.fassung == nOrig.id })
            #expect(au[0].ergebnis == nAbl.id && au[1].ergebnis == nil)
            #expect(au[0].anlage.contains("\"titel_id\":\"\(Katalog.titelKennung(nOrig.titel))\"") && au[0].anlage.contains("crf"))
            let wartend = try #require(try neu.auftrag(2))
            #expect(wartend.status == .wartet && wartend.bearbeiter == nil && wartend.meldungCode == "wartet_auf_umwandler")

            // Zweiter Import: nichts doppelt
            let r2 = try neu.importieren(e)
            #expect(try r2.auftraege == 0 && r2.ableitungen == 1 && auftraege(neu).count == 2)
        }
    }

    /// Ergebnis von `video_umwandeln` neben dem Abbild (nicht in `.umwandlungen/`), wie Running Man
    /// am Pi (`dat-1025`). Die Fassung steht im Export unter `titel[].ableitungen`, nicht oben in der
    /// Datei (Befund des Owners 10.11.2026: oben gesucht und nichts gefunden).
    @Test func ergebnisNebenDemAbbild() async throws {
        try await mitTempVerzeichnis { v in
            func quelle(_ q: String) throws {
                try schreibe(q + "/Running Man (1987).mkv", [1, 2, 3])
                try schreibe(q + "/Running Man (1987).titel-20.h264.mkv", [4, 5])
            }
            func fassungen(_ k: Katalog) throws -> [String: (id: Int64, titel: Int64, rolle: String, von: Int64?, bez: String?)] {
                let s = try k.db.anweisung("SELECT f.id, f.titel, d.pfad, f.rolle, f.abgeleitet_von, f.bezeichnung FROM fassung f JOIN datei d ON d.id = f.ort")
                var r: [String: (Int64, Int64, String, Int64?, String?)] = [:]
                while try s.zeile() { r[s.text(2)] = (s.zahl(0), s.zahl(1), s.text(3), s.zahlOderNil(4), s.textOderNil(5)) }
                return r
            }
            let (pOrig, pAbl) = ("Running Man (1987).mkv", "Running Man (1987).titel-20.h264.mkv")
            let qa = v + "/alt/mediathek"
            try quelle(qa)
            let alt = try Katalog(pfad: v + "/alt/katalog.sqlite")
            try await alt.einlesen(Katalog.quellen(aus: [qa]))
            let fa = try fassungen(alt)
            let orig = try #require(fa[pOrig]), abl = try #require(fa[pAbl])
            // Zustand nach dem angenommenen Ergebnis (wie am Pi): Rolle umwandlung am Titel des Originals
            try alt.db.ausfuehren("UPDATE fassung SET titel = \(orig.titel), rolle = 'umwandlung', abgeleitet_von = \(orig.id), bezeichnung = 'umgewandelt' WHERE id = \(abl.id)")
            if abl.titel != orig.titel { try alt.db.ausfuehren("DELETE FROM titel WHERE id = \(abl.titel)") }
            alt.vergessen()
            let e = try alt.exportieren(jetzt: 1_762_200_000)
            #expect(e.zusammenfassung == "1 Titel, 1 Fassungen aus dem Umwandler, 0 Auftraege")
            #expect(e.titel.first?.orte.map(\.pfad) == [pOrig])
            #expect(e.titel.first?.ableitungen?.map(\.ort.pfad) == [pAbl] && e.titel.first?.ableitungen?.first?.von?.pfad == pOrig)
            // In der Datei: unter titel[].ableitungen, kein Schluessel oben
            let json = try #require(try JSONSerialization.jsonObject(with: Data(e.text().utf8)) as? [String: Any])
            #expect(json["ableitungen"] == nil)
            let t0 = try #require((json["titel"] as? [[String: Any]])?.first)
            #expect((t0["ableitungen"] as? [[String: Any]])?.count == 1)

            // Neuer Rechner: frisch eingelesen ist die Datei ein Original; der Import stellt Rolle und Bezug her
            let qn = v + "/neu/filme"
            try quelle(qn)
            let neu = try Katalog(pfad: v + "/neu/katalog.sqlite")
            try await neu.einlesen(Katalog.quellen(aus: [qn]))
            let r = try neu.importieren(e)
            #expect(r.ableitungen == 1 && r.nichtGefunden.isEmpty, "\(r.zeilen)")
            let fn = try fassungen(neu)
            let nOrig = try #require(fn[pOrig]), nAbl = try #require(fn[pAbl])
            #expect(nAbl.titel == nOrig.titel && nAbl.rolle == "umwandlung" && nAbl.von == nOrig.id && nAbl.bez == "umgewandelt")
            #expect(try neu.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).gesamt == 1)
            #expect(try neu.exportieren().ableitungenAnzahl == 1)
        }
    }

    @Test func fremdeDatei() {
        #expect(throws: ImportFehler.self) { try Katalogexport.aus(#"{"titel": []}"#) }
        #expect(throws: ImportFehler.self) { try Katalogexport.aus("<html>") }
    }

    @Test func ueberHTTP() async throws {
        try await H.mitServer { u in
            let a = try await H.curl(u, "/api/v1/export")
            #expect(a.status == 200)
            #expect(a.kopf["content-disposition"]?.hasPrefix("attachment; filename=") == true)
            let e = try Katalogexport.aus(String(decoding: a.koerper, as: UTF8.self))
            #expect(e.titel.count >= 2 && e.zugang == nil)
            // Client-Sicht aus dem Protokoll (Schema Katalogexport)
            let d = try Protokoll.decoder.decode(Exportdatei.self, from: Data(a.koerper))
            #expect(d.format == "filmhort-export" && d.version == Katalogexport.aktuelleVersion && d.titel.count == e.titel.count)
            let b = try await H.curl(u, "/api/v1/export?tokens=true")
            #expect(try Katalogexport.aus(String(decoding: b.koerper, as: UTF8.self)).zugang?.tokens.count == 1)
            #expect(try await H.curl(u, "/api/v1/export?tokens=ja").status == 400)
            // nur mit verwalten
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/export", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 403)
        }
    }
}
