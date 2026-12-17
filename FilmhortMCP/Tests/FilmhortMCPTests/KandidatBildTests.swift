@testable import Beispielkatalog
import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing

/// `GET /titel/{id}/kandidaten/{kandidat}/bild` im Beispielserver wie am Server (Server-Sitzung 54): `bild` nur an
/// Kandidaten, fuer die die Demo eins hat (`<demo>/kandidaten/<kandidat>.png`), 404 mit Code sonst.
@Suite("Beispielserver: Bilder der Kandidaten")
struct KandidatBildTests {
    /// Ein Testmedium wie in `pruefen/testmedien` (die Videos selbst liegen nicht im Repo), mit einer Textspur
    /// (`codec`) und einer Bildspur (`format`, wie die Sollwerte der Abbilder seit 10.11.).
    static func testmedien(_ ordner: URL) throws -> [Testmedium] {
        let soll = #"""
        {"name": "probe", "datei": "probe.mkv", "container": "mkv", "dauer": 10,
         "video": {"codec": "h264", "breite": 720, "hoehe": 576, "bildrate_wert": 25, "abtastung": "progressiv", "hdr": "sdr"},
         "audio": [{"spur": 1, "codec": "aac", "sprache": "ger", "kanaele": 2}],
         "untertitel": [{"codec": "subrip", "sprache": "ger", "erzwungen": false},
                        {"format": "pgs", "sprache": "eng", "erzwungen": false}],
         "kapitel": []}
        """#
        try Data(soll.utf8).write(to: ordner.appendingPathComponent("probe.soll.json"))
        try Data(repeating: 0, count: 4096).write(to: ordner.appendingPathComponent("probe.mkv"))
        return try Testmedien.lade(ordner: ordner.path)
    }

    @Test func bildNurWennDieDemoEinsHat() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("kandidatbild-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        try FileManager.default.createDirectory(at: ordner.appendingPathComponent("kandidaten"), withIntermediateDirectories: true)
        let katalog = #"""
        {"titel": [{"id": "tit-1", "titel": "Probe", "medium": "probe", "status": "vorschlag",
          "kandidaten": [{"wikidata_id": "Q1", "titel": "Probe", "jahr": 2001, "punkte": 0.8, "quelle": "wikidata"},
                         {"tmdb_id": 7, "titel": "Probe 2", "punkte": 0.4}]}]}
        """#
        try Data(katalog.utf8).write(to: ordner.appendingPathComponent("katalog.json"))
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try png.write(to: ordner.appendingPathComponent("kandidaten/Q1.png"))
        let medien = try Self.testmedien(ordner)
        #expect(medien.first?.datei.technik.untertitel.map(\.format) == [UntertitelFormat(rawValue: "subrip"), .pgs])
        let demo = try Demo.lade(ordner: ordner.path, testmedien: medien)
        let r = Beispielrest(katalog: Katalog(demo: demo), token: "geheim")
        func hole(_ pfad: String) async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
        }

        let liste = try JSONWert.lies(await hole("/api/v1/pruefen").koerper ?? Data()).als(Pruefliste.self)
        let k = try #require(liste.eintraege.first { $0.titel.id == "tit-1" }?.kandidaten)
        #expect(k.map(\.bild) == ["/api/v1/titel/tit-1/kandidaten/Q1/bild", nil])
        #expect(k.first?.jahr == 2001 && k.first?.quelle == .wikidata)

        let a = await hole("/api/v1/titel/tit-1/kandidaten/Q1/bild")
        #expect(a.status == 200 && a.kopfzeile("Content-Type") == "image/png" && a.koerper == png)
        let ohne = await hole("/api/v1/titel/tit-1/kandidaten/tmdb-7/bild")
        #expect(ohne.status == 404 && String(decoding: ohne.koerper ?? Data(), as: UTF8.self).contains("kein_bild"))
        let fremd = await hole("/api/v1/titel/tit-1/kandidaten/Q2/bild")
        #expect(fremd.status == 404 && String(decoding: fremd.koerper ?? Data(), as: UTF8.self).contains("kandidat_unbekannt"))
        #expect(await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: "/api/v1/titel/tit-1/kandidaten/Q1/bild")).status == 401)
    }

    /// Poster aus dem Kandidatenbild wie am Server (Sitzung 60, hier Server-Sitzung 61): zwei Demo-Titel ohne Plakat
    /// zeigen das Bild ihres zugeordneten Kandidaten, mit Herkunft und Bildnachweis; Plakat, offener Titel, fremder
    /// Kandidat und Kandidat ohne Bild bleiben wie bisher.
    @Test func posterAusDemKandidatenbild() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("kandidatposter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        for o in ["kandidaten", "poster"] { try FileManager.default.createDirectory(at: ordner.appendingPathComponent(o), withIntermediateDirectories: true) }
        let katalog = #"""
        {"titel": [
          {"id": "tit-1", "titel": "Logo", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q1",
           "kandidaten": [{"wikidata_id": "Q9", "titel": "Anderer", "punkte": 0.5},
                          {"wikidata_id": "Q1", "titel": "Logo", "jahr": 2001, "punkte": 0.8, "quelle": "wikidata",
                           "bild_nachweis": {"quelle": "commons", "seite": "https://commons.wikimedia.org/wiki/File:Logo.png",
                                             "lizenz": "CC BY-SA 4.0", "lizenz_url": "https://creativecommons.org/licenses/by-sa/4.0", "urheber": "Beispiel"}}]},
          {"id": "tit-2", "titel": "Standbild", "medium": "probe", "status": "bestaetigt", "tmdb_id": 7,
           "kandidaten": [{"tmdb_id": 7, "titel": "Standbild", "punkte": 0.9,
                           "bild_nachweis": {"quelle": "commons", "seite": "https://commons.wikimedia.org/wiki/File:Standbild.png", "lizenz": "Public domain", "urheber": "Studio"}}]},
          {"id": "tit-3", "titel": "Plakat", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q3",
           "kandidaten": [{"wikidata_id": "Q3", "titel": "Plakat", "punkte": 0.9, "bild_nachweis": {"quelle": "commons"}}]},
          {"id": "tit-4", "titel": "Offen", "medium": "probe", "status": "offen", "wikidata_id": "Q4",
           "kandidaten": [{"wikidata_id": "Q4", "titel": "Offen", "punkte": 0.3}]},
          {"id": "tit-5", "titel": "Fremd", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q5",
           "kandidaten": [{"wikidata_id": "Q1", "titel": "Logo", "punkte": 0.2}]},
          {"id": "tit-6", "titel": "Ohne Bild", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q6",
           "kandidaten": [{"wikidata_id": "Q6", "titel": "Ohne Bild", "punkte": 0.7}]},
          {"id": "tit-7", "titel": "Ohne Kennung", "medium": "probe", "status": "vorschlag",
           "kandidaten": [{"wikidata_id": "Q1", "titel": "Logo", "punkte": 0.7}]}]}
        """#
        try Data(katalog.utf8).write(to: ordner.appendingPathComponent("katalog.json"))
        func png(_ n: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, n]) }
        for (name, n) in [("kandidaten/Q1.png", 1), ("kandidaten/tmdb-7.png", 2), ("kandidaten/Q3.png", 3), ("kandidaten/Q4.png", 4), ("poster/tit-3.png", 30)] as [(String, UInt8)] {
            try png(n).write(to: ordner.appendingPathComponent(name))
        }
        let demo = try Demo.lade(ordner: ordner.path, testmedien: try Self.testmedien(ordner))
        let r = Beispielrest(katalog: Katalog(demo: demo), token: "geheim")
        func hole(_ pfad: String) async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
        }
        func bilder(_ id: String) async throws -> Titel.Bilder? {
            try JSONWert.lies(await hole("/api/v1/titel/\(id)").koerper ?? Data()).als(Titel.self).bilder
        }

        // Zwei Titel mit Kandidatenbild: Wikidata-ID (nicht der erste Kandidat) und TMDB-ID
        let eins = try #require(try await bilder("tit-1"))
        #expect(eins.poster == "/api/v1/titel/tit-1/bilder/poster" && eins.posterHerkunft == "kandidat")
        #expect(eins.posterNachweis == BildNachweis(quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:Logo.png", lizenz: "CC BY-SA 4.0",
                                                    lizenzUrl: "https://creativecommons.org/licenses/by-sa/4.0", urheber: "Beispiel"))
        let zwei = try #require(try await bilder("tit-2"))
        #expect(zwei.posterHerkunft == "kandidat" && zwei.posterNachweis?.lizenz == "Public domain" && zwei.posterNachweis?.urheber == "Studio")
        #expect(zwei.posterNachweis?.lizenzUrl == nil)
        let a = await hole("/api/v1/titel/tit-1/bilder/poster")
        #expect(a.status == 200 && a.kopfzeile("Content-Type") == "image/png" && a.koerper == png(1))
        #expect(await hole("/api/v1/titel/tit-2/bilder/poster").koerper == png(2))

        // Plakat geht vor: Herkunft abgleich, kein Nachweis des Kandidaten, das Plakat selbst
        let drei = try #require(try await bilder("tit-3"))
        #expect(drei.posterHerkunft == "abgleich" && drei.posterNachweis == nil)
        #expect(await hole("/api/v1/titel/tit-3/bilder/poster").koerper == png(30))

        // Kein Ersatz: offener Titel (vielleicht der falsche Film), Kandidat mit anderer Kennung, Kandidat ohne Bild, Titel ohne Kennung
        for id in ["tit-4", "tit-5", "tit-6", "tit-7"] {
            #expect(try await bilder(id) == nil, "\(id)")
            let ohne = await hole("/api/v1/titel/\(id)/bilder/poster")
            #expect(ohne.status == 404 && String(decoding: ohne.koerper ?? Data(), as: UTF8.self).contains("kein_bild"), "\(id)")
        }

        // Titelliste sagt dasselbe wie der Einzeltitel; der Nachweis steht nur am Einzeltitel
        let liste = try JSONWert.lies(await hole("/api/v1/titel?limit=50").koerper ?? Data()).als(Suchergebnis.self)
        let herkunft = Dictionary(uniqueKeysWithValues: liste.eintraege.map { ($0.id, $0.posterHerkunft) })
        #expect(herkunft["tit-1"] == "kandidat" && herkunft["tit-2"] == "kandidat" && herkunft["tit-3"] == "abgleich")
        #expect(herkunft["tit-4"] == .some(nil) && herkunft["tit-6"] == .some(nil))
        #expect(liste.eintraege.first { $0.id == "tit-4" }?.poster == nil)
        // die Pruefliste nennt das Kandidatenbild weiter am Kandidaten
        let pruefen = try JSONWert.lies(await hole("/api/v1/pruefen").koerper ?? Data()).als(Pruefliste.self)
        #expect(pruefen.eintraege.first { $0.titel.id == "tit-1" }?.kandidaten?.map(\.bild) == [nil, "/api/v1/titel/tit-1/kandidaten/Q1/bild"])
    }

    /// Bild aus dem Film als Poster (Server-Sitzung 64, Befund 19 der App): `vorschaubild/<titel-id>.png` steht nach dem
    /// Plakat und vor dem Kandidatenbild, mit Herkunft `vorschaubild` und Nachweis `umwandler`, wie am Server. Dazu
    /// `poster_grund` fuer einen Titel, dessen Kandidatenbild kein Poster ist.
    @Test func vorschaubildUndPosterGrund() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("vorschaubild-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        for o in ["kandidaten", "poster", "vorschaubild"] { try FileManager.default.createDirectory(at: ordner.appendingPathComponent(o), withIntermediateDirectories: true) }
        let katalog = #"""
        {"titel": [
          {"id": "tit-1", "titel": "Nur Vorschaubild", "medium": "probe", "status": "offen"},
          {"id": "tit-2", "titel": "Vorschaubild und Kandidat", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q2",
           "kandidaten": [{"wikidata_id": "Q2", "titel": "Vorschaubild und Kandidat", "punkte": 0.8, "bild_nachweis": {"quelle": "commons"}}]},
          {"id": "tit-3", "titel": "Plakat und Vorschaubild", "medium": "probe"},
          {"id": "tit-4", "titel": "Messefoto", "medium": "probe", "status": "vorschlag", "wikidata_id": "Q4", "poster_grund": "bild_foto",
           "kandidaten": [{"wikidata_id": "Q4", "titel": "Messefoto", "punkte": 0.9}]},
          {"id": "tit-5", "titel": "Grund neben Vorschaubild", "medium": "probe", "poster_grund": "bild_ohne_bezug"}]}
        """#
        try Data(katalog.utf8).write(to: ordner.appendingPathComponent("katalog.json"))
        func png(_ n: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, n]) }
        for (name, n) in [("vorschaubild/tit-1.png", 1), ("vorschaubild/tit-2.png", 2), ("kandidaten/Q2.png", 20), ("vorschaubild/tit-3.png", 3),
                          ("poster/tit-3.png", 30), ("vorschaubild/tit-5.png", 5)] as [(String, UInt8)] {
            try png(n).write(to: ordner.appendingPathComponent(name))
        }
        let demo = try Demo.lade(ordner: ordner.path, testmedien: try Self.testmedien(ordner))
        let r = Beispielrest(katalog: Katalog(demo: demo), token: "geheim")
        func hole(_ pfad: String) async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
        }
        func bilder(_ id: String) async throws -> Titel.Bilder? {
            try JSONWert.lies(await hole("/api/v1/titel/\(id)").koerper ?? Data()).als(Titel.self).bilder
        }

        // auch ein offener Titel: das Bild stammt aus dem Film selbst
        let eins = try #require(try await bilder("tit-1"))
        #expect(eins.poster == "/api/v1/titel/tit-1/bilder/poster" && eins.posterHerkunft == "vorschaubild")
        #expect(eins.posterNachweis == BildNachweis(quelle: "umwandler") && eins.posterGrund == nil)
        #expect(await hole("/api/v1/titel/tit-1/bilder/poster").koerper == png(1))
        // vor dem Kandidatenbild
        #expect(try await bilder("tit-2")?.posterHerkunft == "vorschaubild")
        #expect(await hole("/api/v1/titel/tit-2/bilder/poster").koerper == png(2))
        // nach dem Plakat
        #expect(try await bilder("tit-3")?.posterHerkunft == "abgleich")
        #expect(await hole("/api/v1/titel/tit-3/bilder/poster").koerper == png(30))
        // kein Poster, aber der Grund; mit Poster kein Grund
        let vier = try #require(try await bilder("tit-4"))
        #expect(vier.poster == nil && vier.posterHerkunft == nil && vier.posterGrund == "bild_foto")
        #expect(await hole("/api/v1/titel/tit-4/bilder/poster").status == 404)
        let roh = await hole("/api/v1/titel/tit-4").koerper ?? Data()
        #expect(String(decoding: roh, as: UTF8.self).contains(#""poster_grund":"bild_foto""#))
        let fuenf = try #require(try await bilder("tit-5"))
        #expect(fuenf.posterGrund == nil && fuenf.posterHerkunft == "vorschaubild")

        let liste = try JSONWert.lies(await hole("/api/v1/titel?limit=50").koerper ?? Data()).als(Suchergebnis.self)
        let herkunft = Dictionary(uniqueKeysWithValues: liste.eintraege.map { ($0.id, $0.posterHerkunft) })
        #expect(herkunft["tit-1"] == "vorschaubild" && herkunft["tit-2"] == "vorschaubild" && herkunft["tit-3"] == "abgleich")
        #expect(herkunft["tit-4"] == .some(nil) && liste.eintraege.first { $0.id == "tit-4" }?.poster == nil)
    }

    /// Server-Sitzung 66: `hintergrund_nachweis` am Titel in `katalog.json` erscheint als `bilder.hintergrund_nachweis`,
    /// nur wenn es `hintergrund/<titel-id>.png` gibt (wie am Server nur neben `hintergrund`).
    @Test func hintergrundNachweis() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("hintergrund-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        try FileManager.default.createDirectory(at: ordner.appendingPathComponent("hintergrund"), withIntermediateDirectories: true)
        let katalog = #"""
        {"titel": [
          {"id": "tit-1", "titel": "Mit Hintergrund", "medium": "probe",
           "hintergrund_nachweis": {"quelle": "commons", "seite": "https://commons.wikimedia.org/wiki/File:Szene.jpg", "lizenz": "CC BY 4.0"}},
          {"id": "tit-2", "titel": "Ohne Datei", "medium": "probe", "hintergrund_nachweis": {"quelle": "commons"}}]}
        """#
        try Data(katalog.utf8).write(to: ordner.appendingPathComponent("katalog.json"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1]).write(to: ordner.appendingPathComponent("hintergrund/tit-1.png"))
        let demo = try Demo.lade(ordner: ordner.path, testmedien: try Self.testmedien(ordner))
        let r = Beispielrest(katalog: Katalog(demo: demo), token: "geheim")
        func hole(_ pfad: String) async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
        }
        let roh = await hole("/api/v1/titel/tit-1").koerper ?? Data()
        let eins = try #require(try JSONWert.lies(roh).als(Titel.self).bilder)
        #expect(eins.hintergrund == "/api/v1/titel/tit-1/bilder/hintergrund")
        #expect(eins.hintergrundNachweis == BildNachweis(quelle: "commons", seite: "https://commons.wikimedia.org/wiki/File:Szene.jpg", lizenz: "CC BY 4.0"))
        #expect(String(decoding: roh, as: UTF8.self).contains(#""hintergrund_nachweis""#))
        let zwei = try JSONWert.lies(await hole("/api/v1/titel/tit-2").koerper ?? Data()).als(Titel.self).bilder
        #expect(zwei?.hintergrundNachweis == nil)
    }

    /// Server-Sitzung 68 (App offen.md 1v (1)): `hinweis_code`/`hinweis_werte` an Belegen und `nicht_lesbar` aus
    /// `katalog.json` kommen in `GET /titel/{id}/identitaet` und `GET /quellen` an, mit dem Text der Vorlage.
    @Test func hinweisUndNichtLesbar() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("hinweis-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ordner) }
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let katalog = #"""
        {"nicht_lesbar": 3, "titel": [
          {"id": "tit-1", "titel": "Langfassung", "medium": "probe", "laufzeit": 6000, "belege": [
            {"feld": "titel", "quelle": "dateiname", "wert": "Langfassung", "passt": true},
            {"feld": "laufzeit", "quelle": "datei", "wert": 6600, "vergleich_quelle": "wikidata", "vergleich_wert": 6000,
             "toleranz": 180, "passt": null, "hinweis_code": "laufzeit_andere_fassung", "hinweis_werte": {"minuten": 10, "prozent": 10}}]},
          {"id": "tit-2", "titel": "Ohne Hinweis", "medium": "probe", "belege": [{"feld": "titel", "quelle": "dateiname", "wert": "x", "passt": true}]}]}
        """#
        try Data(katalog.utf8).write(to: ordner.appendingPathComponent("katalog.json"))
        let demo = try Demo.lade(ordner: ordner.path, testmedien: try Self.testmedien(ordner))
        let r = Beispielrest(katalog: Katalog(demo: demo), token: "geheim")
        func hole(_ pfad: String) async -> HTTPAntwort {
            await r.bearbeite(HTTPAnfrage(methode: "GET", pfad: pfad, kopf: ["Authorization": "Bearer geheim"]))
        }
        let i = try JSONWert.lies(await hole("/api/v1/titel/tit-1/identitaet").koerper ?? Data()).als(Identitaet.self)
        let lz = try #require(i.belege.first { $0.feld == .laufzeit })
        #expect(lz.hinweisCode == "laufzeit_andere_fassung" && lz.hinweisWerte == ["minuten": 10, "prozent": 10])
        #expect(lz.hinweis == "Andere Fassung moeglich: die Datei laeuft 10 min (10 %) laenger")
        #expect(lz.wert == 6600 && lz.vergleichWert == 6000 && lz.vergleichQuelle == .wikidata && lz.toleranz == 180 && lz.passt == nil)
        #expect(i.belege.first { $0.feld == .titel }?.wert == "Langfassung")
        let roh = await hole("/api/v1/titel/tit-2/identitaet").koerper ?? Data()
        #expect(!String(decoding: roh, as: UTF8.self).contains("hinweis"))
        let q = try JSONWert.lies(await hole("/api/v1/quellen").koerper ?? Data()).als(Liste<Quelle>.self)
        #expect(q.eintraege.map(\.nichtLesbar) == [3])
    }
}
