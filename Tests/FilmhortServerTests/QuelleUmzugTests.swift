import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Eine Quelle auf einen zweiten Server (Auftrag 15 Schritt 2): Teilexport `?quelle=`, Import mit
/// `--quelle-von qu-alt=/pfad/neu`. Zwei Kataloge stehen fuer zwei Server; die Abbilder sind Attrappen,
/// deren Kopf nicht lesbar ist: kommt die Technik am Ziel an, stammt sie aus dem Export.
@Suite("Quelle auf einen zweiten Server", .serialized, .timeLimit(.minutes(3)))
struct QuelleUmzugTests {
    typealias H = HTTPTests

    static func fassungen(_ k: Katalog) throws -> [(id: Int64, titel: Int64, pfad: String, rolle: String, von: Int64?, technik: String)] {
        try k.db.mitSperre {
            let s = try k.db.anweisung("SELECT f.id, f.titel, d.pfad, f.rolle, f.abgeleitet_von, f.technik FROM fassung f JOIN datei d ON d.id = f.ort ORDER BY d.pfad")
            var r: [(Int64, Int64, String, String, Int64?, String)] = []
            while try s.zeile() { r.append((s.zahl(0), s.zahl(1), s.text(2), s.text(3), s.zahlOderNil(4), s.text(5))) }
            return r
        }
    }

    @Test func teilexportUndImportMitZuordnung() async throws {
        try await mitTempVerzeichnis { v in
            // Server A (Pi): mediathek mit Alpha (Abbild, umgewandelt) und Beta, archiv mit Gamma
            let med = v + "/a/mediathek", arch = v + "/a/archiv", weg = v + "/unterwegs"
            try schreibe(med + "/DVD/Alpha (2001).iso", UmzugTests.gross(1))
            try schreibe(med + "/.umwandlungen/DVD/Alpha (2001).titel-1.mkv", [4, 5, 6, 7])
            try schreibe(med + "/Beta (2002).mkv", [8, 9])
            try schreibe(arch + "/Gamma (2003).mkv", [1, 1, 1])
            let a = try Katalog(pfad: v + "/a.sqlite")
            let qa = Katalog.quellen(aus: [med, arch])
            try await a.einlesen(qa)
            var fa = try Self.fassungen(a)
            let orig = try #require(fa.first { $0.pfad == "DVD/Alpha (2001).iso" })
            let abl = try #require(fa.first { $0.pfad.hasPrefix(".umwandlungen/") })
            let alpha = orig.titel
            let technik = #"{"container":"iso","video":{"codec":"mpeg2","breite":720,"hoehe":576,"bildrate":25,"hdr":[]},"audio":[],"untertitel":[],"dauer":5400,"kapitel_anzahl":12}"#
            var i = Identitaet(titel: "Alpha", jahr: 2001, status: .bestaetigt, belege: [], herkunft: .nutzer)
            i.wikidataId = "Q4711"
            let stand = Katalog.abgleichStand(Abgleich.anfrage(i, art: .film, dauer: 5400), tmdb: false)
            try a.db.ausfuehren("""
                UPDATE fassung SET art = 'iso', technik = '\(technik)' WHERE id = \(orig.id);
                UPDATE fassung SET titel = \(alpha), abgeleitet_von = \(orig.id), bezeichnung = 'umgewandelt' WHERE id = \(abl.id);
                DELETE FROM titel WHERE id = \(abl.titel) AND id <> \(alpha);
                UPDATE titel SET identitaet = '\(try Katalog.json(i))' WHERE id = \(alpha);
                INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(alpha), 1, \(orig.id), 600, 5400, 0, 1);
                INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'pro-1', \(alpha), 1);
                INSERT INTO abgleich (titel, stand, kandidaten, poster, geprueft, hintergrund) VALUES (\(alpha), '\(stand)', '[]', 'https://bild.example/a.jpg', 7, NULL);
                INSERT INTO metadaten (titel, stand, daten, geholt) VALUES (\(alpha), 'm1', '{"genres":["Drama"]}', 8);
                INSERT INTO serienabgleich (serie, stand, kandidat, poster, geprueft, hintergrund) VALUES ('wd:Q99', 's1', NULL, NULL, 9, NULL);
                """)
            a.vergessen()
            #expect(a.sidecarsSchreiben(titel: alpha) >= 1)
            // Der Owner bringt Alpha nach Ferienhaus, die Sidecar bleibt am Pi liegen (abbild_fehlt)
            try FileManager.default.createDirectory(atPath: weg, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: med + "/DVD/Alpha (2001).iso", toPath: weg + "/Alpha (2001).iso")
            #expect(try await a.einlesen(qa).fehlt == 1)

            let e = try a.exportieren(quelle: try #require(a.quelle("qu-mediathek")))
            #expect(e.version == 4 && e.quelle == "qu-mediathek")
            #expect(Set(e.titel.map(\.identitaet.titel)) == ["Alpha", "Beta"], "\(e.titel.map(\.identitaet.titel))")
            let ta = try #require(e.titel.first { $0.nr == alpha })
            #expect(ta.orte.map(\.quelle) == ["qu-mediathek"] && ta.fassungen?.count == 2)
            #expect(ta.fassungen?.first { $0.rolle == "original" }?.technik.dauer == 5400)
            #expect(ta.fassungen?.first { $0.rolle == "original" }?.kopf == Katalog.kopfsumme(weg + "/Alpha (2001).iso"))
            #expect(ta.abgleich?.poster == "https://bild.example/a.jpg" && ta.metadaten?.stand == "m1")
            #expect(e.serienabgleich?.map(\.serie) == ["wd:Q99"])
            // ganz: auch Gamma
            #expect(try a.exportieren().titel.contains { $0.identitaet.titel.hasPrefix("Gamma") })

            // Server B (Ferienhaus): eine Quelle, die Pi-Dateien unter vom-pi/, die Umwandlung dazu in .umwandlungen/vom-pi/
            let filme = v + "/b/filme"
            try schreibe(filme + "/Delta (2004).mkv", [3, 3])
            try FileManager.default.createDirectory(atPath: filme + "/vom-pi/DVD", withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: weg + "/Alpha (2001).iso", toPath: filme + "/vom-pi/DVD/Alpha (2001).iso")
            try FileManager.default.copyItem(atPath: med + "/Beta (2002).mkv", toPath: filme + "/vom-pi/Beta (2002).mkv")
            try schreibe(filme + "/.umwandlungen/vom-pi/DVD/Alpha (2001).titel-1.mkv", [4, 5, 6, 7])
            let b = try Katalog(pfad: v + "/b.sqlite")
            let qb = Katalog.quellen(aus: [filme])
            b.quellenSetzen(qb)
            let zuordnung = ["qu-mediathek": filme + "/vom-pi"]
            #expect(b.vorgabenSetzen(e, zuordnung: zuordnung) == 3)
            let ein = try await b.einlesen(qb)
            #expect(ein.gesamt == 4, "\(ein)")
            let r = try b.importieren(e, zuordnung: zuordnung)
            #expect(r.wiedererkannt == 2 && r.ueberName == 0 && r.nichtGefunden.isEmpty, "\(r.zeilen)")
            #expect(!r.mitFortschritt && r.fortschritte == 0 && r.listen == 0)
            #expect(r.abgleiche == 1 && r.metadaten == 1 && r.serien == 1 && r.ableitungen == 1, "\(r.zeilen)")
            let neuAlpha = try ExportTests.nummer(b, "alpha")
            let (ib, _, _) = try #require(try b.titelRoh(neuAlpha))
            #expect(ib.status == .bestaetigt && ib.wikidataId == "Q4711")
            fa = try Self.fassungen(b)
            let o = try #require(fa.first { $0.pfad == "vom-pi/DVD/Alpha (2001).iso" })
            #expect(o.titel == neuAlpha && o.technik.contains("\"dauer\":5400") && o.technik.contains("kapitel_anzahl"), "\(o.technik)")
            let u = try #require(fa.first { $0.pfad == ".umwandlungen/vom-pi/DVD/Alpha (2001).titel-1.mkv" })
            #expect(u.titel == neuAlpha && u.rolle == "umwandlung" && u.von == o.id, "\(u)")
            #expect(try b.db.texte("SELECT kopf FROM datei WHERE pfad = ?", "vom-pi/DVD/Alpha (2001).iso").first == Katalog.kopfsumme(weg + "/Alpha (2001).iso"))
            // Abgleich: derselbe Stand wie am Ziel berechnet, also keine neue Anfrage
            #expect(try b.db.texte("SELECT stand FROM abgleich WHERE titel = ?", String(neuAlpha)).first
                    == Katalog.abgleichStand(Abgleich.anfrage(ib, art: .film, dauer: 5400), tmdb: false))
            #expect(try b.posterAdresse(neuAlpha) == "https://bild.example/a.jpg")
            #expect(try b.db.texte("SELECT count(*) FROM titel WHERE identitaet LIKE ?", "%Gamma%").first == "0")

            // Mit Fortschritt: ein zweiter Import bringt Fortschritt und Merkliste, sonst nichts doppelt
            let r2 = try b.importieren(e, zuordnung: zuordnung, mitFortschritt: true)
            #expect(r2.fortschritte == 1 && r2.listen == 1 && r2.ableitungen == 1 && r2.identitaeten == 0, "\(r2.zeilen)")
            #expect(try b.fortschritt(titel: neuAlpha, profil: try #require(try b.db.mitSperre { try b.standardNummerRoh() }))?.position == 600)
        }
    }

    /// Wohin ein Ort des Exports gehoert: Quelle gleichen Namens, Zuordnung in eine Quelle oder einen Ordner
    /// darin (laengster Treffer), Ergebnisse des Umwandlers in `.umwandlungen` der Wurzel; ohne Quelle nil.
    @Test func zielort() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.quellenSetzen(Katalog.quellen(aus: ["/srv/filme", "/srv/filme/serien", "/srv/archiv"]))
            func o(_ q: String?, _ p: String) -> Katalogexport.Ort { .init(pfad: p, playlist: "", groesse: 1, quelle: q) }
            #expect(k.zielort(o("qu-archiv", "A/b.iso"), zuordnung: [:])! == ("/srv/archiv", "A/b.iso"))
            #expect(k.zielort(o("qu-mediathek", "A/b.iso"), zuordnung: [:]) == nil)
            #expect(k.zielort(o(nil, "A/b.iso"), zuordnung: ["qu-mediathek": "/srv/filme"]) == nil)
            let z = ["qu-mediathek": "/srv/filme/vom-pi/", "qu-tv": "/srv/filme/serien/pi", "qu-archiv": "/srv/filme"]
            #expect(k.zielort(o("qu-mediathek", "A/b.iso"), zuordnung: z)! == ("/srv/filme", "vom-pi/A/b.iso"))
            #expect(k.zielort(o("qu-mediathek", ".umwandlungen/A/b.mkv"), zuordnung: z)! == ("/srv/filme", ".umwandlungen/vom-pi/A/b.mkv"))
            #expect(k.zielort(o("qu-tv", "S01/e1.mkv"), zuordnung: z)! == ("/srv/filme/serien", "pi/S01/e1.mkv"))
            #expect(k.zielort(o("qu-archiv", "x.mkv"), zuordnung: z)! == ("/srv/filme", "x.mkv"))
            #expect(k.zielort(o("qu-mediathek", "x.mkv"), zuordnung: ["qu-mediathek": "/anderswo"]) == nil)
        }
    }

    @Test func ueberHTTP() async throws {
        try await H.mitServer { u in
            let a = try await H.curl(u, "/api/v1/export?quelle=qu-quelle")
            #expect(a.status == 200)
            let e = try Katalogexport.aus(String(decoding: a.koerper, as: UTF8.self))
            #expect(e.quelle == "qu-quelle" && !e.titel.isEmpty && e.titel.allSatisfy { $0.orte.allSatisfy { $0.quelle == "qu-quelle" } })
            let n = try await H.curl(u, "/api/v1/export?quelle=qu-nix")
            #expect(n.status == 404 && String(decoding: n.koerper, as: UTF8.self).contains("quelle_unbekannt"))
            let audit = u.dienste.audit.eintraege(limit: 3)
            #expect(audit.contains { $0.art == "export" && $0.ziel == "qu-quelle" && $0.text.hasPrefix("Teilexport qu-quelle") })
        }
    }
}
