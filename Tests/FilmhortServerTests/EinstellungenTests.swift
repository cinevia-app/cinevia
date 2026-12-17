import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `GET/PATCH /einstellungen`, Grenzen fuer `video_umwandeln` und `GET /auftraege/uebersicht`
/// (Server-Sitzung 19, Auftrag 13 Schritt 1).
@Suite("Einstellungen und Uebersicht", .serialized, .timeLimit(.minutes(3)))
struct EinstellungenTests {
    typealias H = HTTPTests

    /// Wartender (oder anders gestellter) `video_umwandeln` mit `dauer` Sekunden Film.
    @discardableResult
    static func video(_ k: Katalog, titel: Int64 = 1, status: String = "wartet", dauer: Double = 3600, angelegt: Int64 = 1_700_000_000,
                      begonnen: Int64? = nil, beendet: Int64? = nil, restzeit: Int64? = nil) throws -> Int64 {
        let anlage = #"{"art":"video_umwandeln","titel_id":"tit-\#(titel)","ziel":{"video":"h264","container":"mkv"},"parameter":{"dauer":\#(dauer)}}"#
        let s = try k.db.anweisung("""
            INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt, begonnen, beendet, restzeit, frist_bis)
            VALUES ('video_umwandeln', ?, ?, 0, ?, ?, ?, ?, ?, ?)
            """)
        s.binde(1, status); s.binde(2, titel); s.binde(3, anlage); s.binde(4, angelegt); s.binde(5, begonnen); s.binde(6, beendet)
        s.binde(7, restzeit); s.binde(8, status == "laeuft" ? Int64(4_000_000_000) : nil)
        try s.fertig()
        return k.db.letzteZeile
    }

    static let kann = AuftragAbholung.Kann(video: [.h264])

    static func abholen(_ k: Katalog, jetzt: Int64) throws -> Auftrag? {
        try k.auftragAbholen(kann: kann, frist: 600, bearbeiter: "test", token: 1, jetzt: jetzt)
    }

    @Test func ablageUndHerkunft() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            var konf = Konfiguration()
            konf.umwandlungNachtfenster = "23:00-06:30"
            let pfad = v + "/einstellungen.json"
            let a = Einstellungsablage(konfiguration: konf, ausDatei: ["umwandlungNachtfenster"], pfad: pfad, katalog: k)
            var e = a.lesen()
            #expect(e.umwandlungNachtfenster == "23:00-06:30" && e.umwandlungReihenfolge == "weiterschauen" && e.umwandlungGleichzeitig == nil)
            #expect(e.herkunft["umwandlung_nachtfenster"] == "konfiguration" && e.herkunft["umwandlung_gleichzeitig"] == "standard")
            #expect(e.nachtfensterOffen != nil && k.umwandlungNachtfenster == Nachtfenster("23:00-06:30"))

            // Setzen: Katalog sofort, Datei im Datenverzeichnis
            var g = try a.aendern(EinstellungenAenderung(umwandlungNachtfenster: .setzen("01:00-05:00"), umwandlungGleichzeitig: .setzen(1),
                                                         umwandlungenJeTag: .setzen(3)))
            #expect(g == ["umwandlung_nachtfenster", "umwandlung_gleichzeitig", "umwandlung_je_tag"])
            #expect(k.umwandlungNachtfenster == Nachtfenster("01:00-05:00") && k.umwandlungGleichzeitig == 1 && k.umwandlungenJeTag == 3)
            #expect(FileManager.default.fileExists(atPath: pfad))
            // Gleiches noch einmal: nichts geaendert
            g = try a.aendern(EinstellungenAenderung(umwandlungGleichzeitig: .setzen(1)))
            #expect(g.isEmpty)
            // null schaltet aus, auch gegen die Konfiguration
            g = try a.aendern(EinstellungenAenderung(umwandlungNachtfenster: .loeschen))
            #expect(g == ["umwandlung_nachtfenster"] && k.umwandlungNachtfenster == nil)
            e = a.lesen()
            #expect(e.umwandlungNachtfenster == nil && e.herkunft["umwandlung_nachtfenster"] == "api" && e.nachtfensterOffen == nil)

            // Neustart: einstellungen.json geht vor konfiguration.json
            let k2 = try Katalog(pfad: v + "/katalog2.sqlite")
            let b = Einstellungsablage(konfiguration: konf, ausDatei: ["umwandlungNachtfenster"], pfad: pfad, katalog: k2)
            #expect(b.lesen() == e)
            #expect(k2.umwandlungNachtfenster == nil && k2.umwandlungGleichzeitig == 1 && k2.umwandlungenJeTag == 3)

            // Ungueltig: nichts uebernommen
            for x in [EinstellungenAenderung(umwandlungNachtfenster: .setzen("abends")), EinstellungenAenderung(umwandlungReihenfolge: "zufall"),
                      EinstellungenAenderung(umwandlungGleichzeitig: .setzen(0)), EinstellungenAenderung(umwandlungenJeTag: .setzen(1001))] {
                #expect(throws: Einstellungsablage.Fehler.self) { try b.aendern(x) }
            }
            #expect(b.lesen() == e)

            // Zuruecksetzen: Datei weg, wieder konfiguration.json
            g = try b.aendern(EinstellungenAenderung(zuruecksetzen: true))
            #expect(Set(g) == ["umwandlung_nachtfenster", "umwandlung_gleichzeitig", "umwandlung_je_tag"])
            #expect(!FileManager.default.fileExists(atPath: pfad) && k2.umwandlungNachtfenster == Nachtfenster("23:00-06:30"))
            #expect(b.lesen().herkunft.values.allSatisfy { $0 != "api" })
        }
    }

    @Test func gleichzeitigUndTagesgrenze() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let jetzt: Int64 = 1_800_000_000
            for t in 1...4 { try Self.video(k, titel: Int64(t), angelegt: jetzt - 100 + Int64(t)) }
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: 1, jeTag: 2)
            let a1 = try #require(try Self.abholen(k, jetzt: jetzt))
            #expect(try Self.abholen(k, jetzt: jetzt + 1) == nil)
            let w = try k.auftraege(status: [.wartet], art: nil, limit: 10, ab: 0, jetzt: jetzt + 1).eintraege
            #expect(w.count == 3 && w.allSatisfy { $0.meldungCode == "wartet_auf_gleichzeitig" } && w.contains { $0.platz == 1 })
            // Zwei gleichzeitig: der zweite darf, der dritte stoesst an die Tagesgrenze (2 je Tag)
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: 2, jeTag: 2)
            #expect(try Self.abholen(k, jetzt: jetzt + 2) != nil)
            try k.db.ausfuehren("UPDATE auftrag SET status = 'fertig', beendet = \(jetzt + 3) WHERE id = \(Zugang.nummer(a1.id, praefix: "auf-")!)")
            #expect(try Self.abholen(k, jetzt: jetzt + 4) == nil)
            let w2 = try #require(try k.auftraege(status: [.wartet], art: nil, limit: 10, ab: 0, jetzt: jetzt + 4).eintraege.first)
            #expect(w2.meldungCode == "wartet_auf_tagesgrenze" && w2.meldungWerte?["je_tag"] == .ganz(2))
            // Ein unterbrochener (schon begonnener) Auftrag zaehlt nicht noch einmal
            try k.db.ausfuehren("UPDATE auftrag SET begonnen = \(jetzt - 200_000) WHERE id = 4")
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: 3, jeTag: 2)
            #expect(try Self.abholen(k, jetzt: jetzt + 5)?.id == "auf-4")
            // Naechster Tag: wieder frei (die laufenden haben die Frist versaeumt und warten wieder; auf-2 war schon begonnen)
            #expect(try Self.abholen(k, jetzt: jetzt + 86_400)?.id == "auf-2")
            #expect(try Self.abholen(k, jetzt: jetzt + 86_401)?.id == "auf-3")
            // Ohne Grenzen wie bisher
            try Self.video(k, titel: 9, angelegt: jetzt)
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: nil, jeTag: nil)
            #expect(try Self.abholen(k, jetzt: jetzt + 86_402) != nil)
        }
    }

    @Test func tagesbeginnUndFenster() {
        let jetzt: Int64 = 1_800_000_000
        let m = Nachtfenster.minute(jetzt)
        func fenster(_ ab: Int, _ lang: Int) -> Nachtfenster {
            Nachtfenster(Katalog.uhrzeit((m + ab + 1440) % 1440) + "-" + Katalog.uhrzeit((m + ab + lang + 1440) % 1440))!
        }
        let minute0 = jetzt - jetzt % 60
        // Fenster beginnt in 60 min: Tag (Nacht) begann vor 23 h, offen in 60 min
        let f = fenster(60, 120)
        #expect(Nachtfenster.tagesbeginn(jetzt, f) == minute0 + 60 * 60 - 86_400)
        #expect(f.naechsteOffen(jetzt) == minute0 + 3600)
        // Fenster offen seit 30 min
        let g = fenster(-30, 120)
        #expect(g.naechsteOffen(jetzt) == jetzt && Nachtfenster.tagesbeginn(jetzt, g) == minute0 - 1800)
        #expect(Nachtfenster.tagesbeginn(jetzt, nil) == minute0 - Int64(m) * 60)
    }

    @Test func uebersicht() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let jetzt: Int64 = 1_800_000_000
            // Gemessen: 5400 s Film in 2000 s und 3600 s in 1500 s (2,7 und 2,4), Median 2,55
            try Self.video(k, titel: 1, status: "fertig", dauer: 5400, begonnen: jetzt - 10_000, beendet: jetzt - 8000)
            try Self.video(k, titel: 2, status: "fertig", dauer: 3600, begonnen: jetzt - 7000, beendet: jetzt - 5500)
            try Self.video(k, titel: 3, status: "laeuft", dauer: 3000, begonnen: jetzt - 100, restzeit: 900)
            for t in 4...6 { try Self.video(k, titel: Int64(t), dauer: 2550, angelegt: jetzt - 50 + Int64(t)) }
            k.umwandlungEinstellen(nachtfenster: nil, reihenfolge: "angelegt", gleichzeitig: 1, jeTag: nil)
            var u = try k.auftragsuebersicht(jetzt: jetzt, frei: { _ in 5_000_000_000 })
            #expect(u.anzahl == ["fertig": 2, "laeuft": 1, "wartet": 3] && u.video == u.anzahl)
            #expect(u.geschwindigkeit == 2.55 && u.gemessen == 2)
            #expect(u.filmSekunden == 3000 + 3 * 2550)   // laufender ohne Fortschritt zaehlt ganz
            #expect(u.restzeit.map { Int($0) } == 3900)
            // Ein Platz: der naechste beginnt, wenn der laufende fertig ist (in 900 s)
            #expect(u.naechsterStart == Zeitformat.iso(jetzt + 900) && u.wartetAuf == "gleichzeitig")
            #expect(u.fertigEtwa == Zeitformat.iso(jetzt + 900 + 3000))
            #expect(u.laeuftSeit == Zeitformat.iso(jetzt - 100) && u.naechsterFertig == Zeitformat.iso(jetzt + 900))
            #expect(u.heuteBegonnen >= 1)
            #expect(u.meldungCode == "auftraege_uebersicht_zeit" && u.meldung.contains("3 warten") && u.meldung.contains("2,6-facher"))

            // Andere Arten (Server-Sitzung 48): ein wartendes untertitel_erkennen und ein fertiges vorschaubild haengen
            // nur das offene an, der Teil fuer Video bleibt wortgleich
            for (art, status) in [("untertitel_erkennen", "wartet"), ("vorschaubild", "fertig")] {
                let s = try k.db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt) VALUES (?, ?, 1, 0, '{}', ?)")
                s.binde(1, art); s.binde(2, status); s.binde(3, jetzt - 10)
                try s.fertig()
            }
            let mitAnderen = try k.auftragsuebersicht(jetzt: jetzt, frei: { _ in 5_000_000_000 })
            #expect(mitAnderen.meldungCode == "auftraege_uebersicht_zeit_andere")
            #expect(mitAnderen.meldung == u.meldung + "; andere Arten: 1 warten, 0 laufen (untertitel_erkennen)", "\(mitAnderen.meldung)")
            #expect(mitAnderen.meldungWerte?["arten"] == .liste([.text("untertitel_erkennen")]) && mitAnderen.meldungWerte?["andere_wartet"] == .ganz(1))
            #expect(mitAnderen.video == u.video && mitAnderen.anzahl["wartet"] == 4)
            try k.db.ausfuehren("DELETE FROM auftrag WHERE art IN ('untertitel_erkennen', 'vorschaubild')")

            // Nachtfenster in 60 min fuer 2 h, eine Umwandlung je Nacht: Starts an drei Abenden
            let m = Nachtfenster.minute(jetzt), minute0 = jetzt - jetzt % 60
            let f = Katalog.uhrzeit((m + 60) % 1440) + "-" + Katalog.uhrzeit((m + 180) % 1440)
            k.umwandlungEinstellen(nachtfenster: Nachtfenster(f), reihenfolge: "angelegt", gleichzeitig: 2, jeTag: 1)
            u = try k.auftragsuebersicht(jetzt: jetzt, frei: { _ in nil })
            #expect(u.nachtfenster == f && u.nachtfensterOffen == false && u.wartetAuf == "nachtfenster")
            #expect(u.naechsterStart == Zeitformat.iso(minute0 + 3600))
            #expect(u.fertigEtwa == Zeitformat.iso(minute0 + 3600 + 2 * 86_400 + 1000))
            #expect(u.jeTag == 1 && u.gleichzeitig == 2 && u.frei.isEmpty)
        }
    }

    /// Vor 1.0.0-rc.1 gespeicherte einstellungen.json mit dem alten Namen gilt weiter.
    @Test func alterNameInDatei() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/einstellungen.json"
            try Data(#"{"umwandlungen_je_tag": 7}"#.utf8).write(to: URL(fileURLWithPath: pfad))
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let a = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: pfad, katalog: k)
            #expect(k.umwandlungenJeTag == 7 && a.lesen().herkunft["umwandlung_je_tag"] == "api")
            let b = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: ["umwandlungJeTag"], pfad: nil, katalog: k)
            #expect(b.lesen().herkunft["umwandlung_je_tag"] == "konfiguration")
        }
    }

    @Test func ueberHTTP() async throws {
        try await H.mitServer { u in
            let a = try await H.curl(u, "/api/v1/einstellungen")
            #expect(a.status == 200)
            let e = try Protokoll.decoder.decode(Einstellungen.self, from: Data(a.koerper))
            #expect(e.umwandlungReihenfolge == "weiterschauen" && e.herkunft["umwandlung_reihenfolge"] == "standard")
            let p = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                  "-d", #"{"umwandlung_nachtfenster": "23:00-06:30", "umwandlung_gleichzeitig": 1}"#])
            #expect(p.status == 200)
            let n = try Protokoll.decoder.decode(Einstellungen.self, from: Data(p.koerper))
            #expect(n.umwandlungNachtfenster == "23:00-06:30" && n.umwandlungGleichzeitig == 1 && n.herkunft["umwandlung_gleichzeitig"] == "api")
            #expect(u.dienste.katalog.umwandlungGleichzeitig == 1)
            let falsch = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                       "-d", #"{"umwandlung_reihenfolge": null}"#])
            #expect(falsch.status == 400)
            let falsch2 = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                        "-d", #"{"umwandlung_je_tag": 0}"#])
            #expect(falsch2.status == 400 && String(decoding: falsch2.koerper, as: UTF8.self).contains("umwandlung_je_tag"))
            // Unbekanntes Feld (Tippfehler) ist 400 statt still uebergangen; Felder aus GET (herkunft) duerfen mit
            let tipp = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                     "-d", #"{"umwandlung_gleichzeitg": 2}"#])
            #expect(tipp.status == 400 && String(decoding: tipp.koerper, as: UTF8.self).contains("umwandlung_gleichzeitg"))
            #expect(u.dienste.katalog.umwandlungGleichzeitig == 1)
            let zurueck = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                        "-d", String(decoding: p.koerper, as: UTF8.self)])
            #expect(zurueck.status == 200)
            // Neuer Name umwandlung_je_tag (1.0.0-rc.1); der alte gilt bis 1.0.0 mit Deprecation-Kopf
            let neu = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                    "-d", #"{"umwandlung_je_tag": 4}"#])
            let neuText = String(decoding: neu.koerper, as: UTF8.self)
            #expect(neu.status == 200 && neu.kopf["deprecation"] == nil)
            #expect(neuText.contains(#""umwandlung_je_tag":4"#) && neuText.contains(#""umwandlungen_je_tag":4"#))
            let alt = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                    "-d", #"{"umwandlungen_je_tag": 5}"#])
            #expect(alt.status == 200 && alt.kopf["deprecation"] == "@1794268800" && u.dienste.katalog.umwandlungenJeTag == 5)
            let a2 = try Protokoll.decoder.decode(Einstellungen.self, from: Data(alt.koerper))
            #expect(a2.umwandlungenJeTag == 5 && a2.herkunft["umwandlung_je_tag"] == "api" && a2.herkunft["umwandlungen_je_tag"] == nil)
            let beide = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                      "-d", #"{"umwandlung_je_tag": 3, "umwandlungen_je_tag": 4}"#])
            #expect(beide.status == 400 && u.dienste.katalog.umwandlungenJeTag == 5)
            let gleich = try await H.curl(u, "/api/v1/einstellungen", ["-X", "PATCH", "-H", "Content-Type: application/json",
                                                                       "-d", #"{"umwandlung_je_tag": null, "umwandlungen_je_tag": null}"#])
            #expect(gleich.status == 200 && u.dienste.katalog.umwandlungenJeTag == nil)
            let audit = try await H.curl(u, "/api/v1/audit")
            #expect(String(decoding: audit.koerper, as: UTF8.self).contains("umwandlung_gleichzeitig=1"))
            // Rechte: lesen darf die Uebersicht, nicht die Einstellungen
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/einstellungen", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 403)
            let ue = try await H.curl(u, "/api/v1/auftraege/uebersicht", ["-H", "Authorization: Bearer \(lesen)"], anmelden: false)
            #expect(ue.status == 200)
            let x = try Protokoll.decoder.decode(Auftragsuebersicht.self, from: Data(ue.koerper))
            #expect(x.nachtfenster == "23:00-06:30" && x.gleichzeitig == 1 && x.naechsterStart == nil && x.meldungCode == "auftraege_uebersicht")
        }
    }
}

/// Warum DVD-Titel beim Einreihen fehlen (Auftrag 13 Schritt 2, Differenz 174/178/199 am Pi).
@Suite("Einreihen: uebersprungen", .serialized, .timeLimit(.minutes(2)))
struct UebersprungenTests {
    @Test func gruende() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek"
            try schreibe(q + "/Offen (2001).iso", [1, 2, 3])
            try schreibe(q + "/Fertig (2002).iso", [4, 5, 6])
            try schreibe(q + "/Moeglich (2003).iso", [7, 8, 9])
            try schreibe(q + "/Aufnahme (2004).mkv", [10, 11])
            try schreibe(q + "/Kaputt (2005).img", [12])
            #expect(link(q + "/Moeglich (2003).iso", q + "/kopie.img") == 0)
            // Abbild verschoben: nur die Sidecar ist da (eine Folgen-DVD mit drei Titeln)
            let identitaet = Identitaet(titel: "Weg", status: .offen, belege: [], herkunft: .dateiname)
            let sc = SidecarJeDatei(datei: .init(art: .iso, groesse: 8_000_000_000, pfade: ["Weg S01E01-E03.iso"]),
                                    titel: (1...3).map { .init(titelId: "tit-\(90 + $0)", art: .folge, playlist: "titel-\($0)", dauer: 2500, identitaet: identitaet) },
                                    geschriebenAm: Zeitformat.iso(1_800_000_000))
            try sc.schreiben(zu: q + "/Weg S01E01-E03.iso")
            // Blu-ray-Abbild verschoben: zaehlt nicht
            var bd = sc
            bd.datei.technik = Technik(container: "img", video: .init(codec: .h264, breite: 1920, hoehe: 1080))
            bd.titel = Array(bd.titel.prefix(1))
            try bd.schreiben(zu: q + "/Blu (2010).img")

            let k = try Katalog(pfad: v + "/katalog.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            // Technik wie bei echten DVDs (die Attrappen haben keine lesbare IFO)
            let mpeg2 = #"{"container":"iso","video":{"codec":"mpeg2"},"dauer":5400}"#
            try k.db.ausfuehren("UPDATE fassung SET art = 'iso', technik = '\(mpeg2)' WHERE ort IN (SELECT id FROM datei WHERE pfad LIKE '%.iso')")
            try k.db.ausfuehren("UPDATE fassung SET technik = '{\"container\":\"mkv\",\"video\":{\"codec\":\"mpeg2\"}}' WHERE ort IN (SELECT id FROM datei WHERE pfad LIKE '%.mkv')")
            try k.db.ausfuehren("UPDATE fassung SET art = 'img', technik = '{\"container\":\"img\"}' WHERE ort IN (SELECT id FROM datei WHERE pfad LIKE 'Kaputt%')")
            func titel(_ teil: String) throws -> Int64 { try ExportTests.nummer(k, teil) }
            let fertig = try titel("fertig"), offen = try titel("offen")
            // Ergebnis von video_umwandeln am Titel "Fertig"
            try schreibe(q + "/Fertig (2002).titel-1.h264.mkv", [1])
            try k.db.ausfuehren("INSERT INTO datei (quelle, pfad, groesse, geaendert, gesehen) VALUES ('\(q)', 'Fertig (2002).titel-1.h264.mkv', 1, 0, 0)")
            try k.db.ausfuehren("""
                INSERT INTO fassung (titel, ort, playlist, rolle, abgeleitet_von, bezeichnung, art, technik)
                VALUES (\(fertig), \(k.db.letzteZeile), '', 'umwandlung', NULL, 'umgewandelt', 'mkv', '{"video":{"codec":"h264"}}')
                """)
            try EinstellungenTests.video(k, titel: offen)
            k.vergessen()

            let e = try await k.einreihen(Einreihen(probe: true), jetzt: 1_800_000_000)
            let u = e.uebersprungen ?? []
            func grund(_ code: String) -> [Einreihung.Uebersprungen] { u.filter { $0.grundCode == code } }
            #expect(e.moeglich == 1 && e.titel.map(\.titel) == ["Moeglich"], "\(e.titel)")
            #expect(grund("schon_umgewandelt").map(\.titelId) == [Katalog.titelKennung(fertig)])
            #expect(grund("uebersprungen_auftrag_offen").first?.grundWerte?["status"] == .text("wartet"))
            #expect(grund("video_umwandeln_nur_dvd").count == 1)
            #expect(grund("uebersprungen_technik_fehlt").count == 1)
            let gleich = grund("uebersprungen_gleiche_datei")
            #expect(gleich.map(\.pfad) == ["kopie.img"] && gleich.first?.grundWerte?["pfad"] == .text("Moeglich (2003).iso"), "\(u)")
            let weg = grund("uebersprungen_abbild_fehlt")
            #expect(weg.map(\.pfad) == ["Weg S01E01-E03.iso"] && weg.first?.folgen == 3 && weg.first?.quelleId == "qu-mediathek", "\(u)")
            let text = Werkzeugtexte.einreihung(e)
            #expect(text.contains("Nicht dabei: 3 uebersprungen_abbild_fehlt, 1 schon_umgewandelt,"), "\(text)")
            #expect(u.count == 6, "\(u.map { "\($0.grundCode ?? "") \($0.titelId ?? $0.pfad ?? "")" })")
        }
    }
}
