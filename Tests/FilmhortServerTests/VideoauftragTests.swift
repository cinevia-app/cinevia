import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests
private let gattaca = NSHomeDirectory() + "/Testdaten/gattaca.img"

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text])
}

/// Auftrag `video_umwandeln` (Server-Sitzung 15): DVD-Titel nach H.264, Parameter aus der IFO,
/// Warteschlange, Nachtfenster, Vorschlag im Aushandeln.
@Suite("Auftrag video_umwandeln", .serialized, .timeLimit(.minutes(5)))
struct VideoauftragTests {
    @Test func nachtfenster() {
        let f = Nachtfenster("23:00-06:30")!
        #expect(f.enthaelt(23 * 60) && f.enthaelt(0) && f.enthaelt(6 * 60 + 29) && !f.enthaelt(6 * 60 + 30) && !f.enthaelt(12 * 60))
        let t = Nachtfenster("01:00-05:00")!
        #expect(t.enthaelt(60) && !t.enthaelt(5 * 60) && !t.enthaelt(0))
        #expect(Nachtfenster("1-5") == nil && Nachtfenster("01:00-01:00") == nil && Nachtfenster("25:00-01:00") == nil)
        #expect(Katalog.uhrzeit(6 * 60 + 5) == "06:05")
    }

    @Test func farbtabelle() {
        #expect(Katalog.rgb(0x108080) == "000000")
        #expect(Katalog.rgb(0xEB8080) == "ffffff")
        #expect(Katalog.rgb(0x51F05A) == "fe0000")   // BT.601 Rot (Y 81, Cr 240, Cb 90)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func parameterAusDerIFO() async throws {
        let disc = try await DVDDisc.open(try await AbbildDateien.oeffnen(try await Abbild.oeffnen(try LokaleDatei(pfad: gattaca))))
        let haupt = try #require(disc.hauptTitel?.name)
        let p = try await Katalog.dvdParameter(pfad: gattaca, titelName: haupt, technik: Technik(container: .img))
        #expect(p["dvd_titel"]?.ganz != nil && p["seitenverhaeltnis"]?.text == "16:9")
        let ton = try #require(p["ton"]?.liste)
        #expect(!ton.isEmpty && ton.allSatisfy { $0["strom"]?.ganz.map { (0x80...0xC7).contains($0) } == true })
        #expect(ton.contains { $0["codec"]?.text == "ac3" && $0["sprache"]?.text != nil })
        let ut = try #require(p["untertitel"]?.liste)
        #expect(ut.allSatisfy { $0["strom"]?.ganz.map { (0x20...0x3F).contains($0) } == true })
        #expect(p["farbtabelle"]?.liste?.count == 16)
        let ab = try #require(p["abschnitte"]?.liste)
        let groesse = try #require(p["groesse"]?.ganz)
        // lueckenlos, an Sektorgrenzen, aufsteigend, etwa alle 5 Minuten
        #expect(ab.first?["von"]?.ganz == 0 && ab.last?["bis"]?.ganz == groesse)
        for (a, b) in zip(ab, ab.dropFirst()) {
            #expect(a["bis"]?.ganz == b["von"]?.ganz && (b["von"]?.ganz ?? 1) % 2048 == 0)
            #expect((b["start"]?.zahl ?? 0) - (a["start"]?.zahl ?? 0) >= 299)
        }
        let dauer = try #require(p["dauer"]?.zahl)
        #expect(ab.count >= Int(dauer / 300) - 1)
        #expect((p["kapitel"]?.liste?.count ?? 0) > 1)
        // Anzeige aus dem IFO: PAL 16:9 -> 1024x576
        let t = try await Technikleser.lies(pfad: gattaca, groesse: UInt64(try FileManager.default.attributesOfItem(atPath: gattaca)[.size] as! Int)).technik
        #expect(t.video?.anzeigeBreite == 1024 && t.video?.anzeigeHoehe == 576 && t.video?.seitenverhaeltnis == "16:9", "\(String(describing: t.video))")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func anlegenWarteschlangeAbholen() async throws {
        try await H.mitServer(quelle: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: Klon; ein Link aus der Quelle heraus zaehlt nicht mehr
        }, anpassen: { d, _ in d.abholenWarten = 1 }) { u in
            let k = u.dienste.katalog
            let titel = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=gattaca").koerper)).eintraege
            let g = try #require(titel.first)
            #expect(g.umwandlung == .moeglich)
            func mit(_ stand: String) async throws -> [String] {
                try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?umwandlung=\(stand)").koerper)).eintraege.map(\.id)
            }
            let vorher = (try await mit("moeglich"), try await mit("wartet"))
            #expect(vorher.0 == [g.id] && vorher.1.isEmpty)
            let a = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "video_umwandeln", "titel_id": "\#(g.id)", "parameter": {"nur_sekunden": 120}}"#)
            #expect(a.status == 201, "\(String(decoding: a.koerper, as: UTF8.self))")
            let auftrag = try Protokoll.decoder.decode(Auftrag.self, from: Data(a.koerper))
            #expect(auftrag.ziel?.video == .h264 && auftrag.ziel?.container == .mkv && auftrag.parameter?["crf"]?.ganz == 18)
            #expect(auftrag.parameter?["nur_sekunden"]?.ganz == 120 && auftrag.parameter?["abschnitte"]?.liste?.isEmpty == false)
            #expect(auftrag.platz == 1)
            let danach = (try await mit("moeglich"), try await mit("wartet"), try await mit("wartet&umwandlung=laeuft"))
            #expect(danach.0.isEmpty && danach.1 == [g.id] && danach.2 == [g.id])
            // gleicher Auftrag: 200 mit dem vorhandenen
            #expect(try await json(u, "POST", "/api/v1/auftraege", #"{"art": "video_umwandeln", "titel_id": "\#(g.id)", "parameter": {"nur_sekunden": 120}}"#).status == 200)
            #expect(try await json(u, "POST", "/api/v1/auftraege", #"{"art": "video_umwandeln", "titel_id": "\#(g.id)", "parameter": {"crf": 40}}"#).status == 400)
            // Aushandeln: Client ohne MPEG-2 bekommt den Vorschlag
            let h = try await json(u, "POST", "/api/v1/wiedergabe/aushandeln",
                                   #"{"titel_id": "\#(g.id)", "faehigkeiten": {"container": ["mkv", "mp4", "hls", "m2ts", "mpeg_ps"], "video": ["h264", "hevc"], "audio": ["ac3", "aac"]}}"#)
            let antwort = try Protokoll.decoder.decode(AushandelnAntwort.self, from: Data(h.koerper))
            #expect(antwort.angebote.isEmpty && antwort.vorschlag?.auftrag?.art == .videoUmwandeln, "\(String(decoding: h.koerper, as: UTF8.self))")
            // Nachtfenster: ausserhalb wartet er (Meldung), innerhalb wird er vergeben
            let jetzt = Nachtfenster.minute(Posix.jetzt)
            k.umwandlungNachtfenster = Nachtfenster("\(Katalog.uhrzeit((jetzt + 60) % 1440))-\(Katalog.uhrzeit((jetzt + 120) % 1440))")
            let liste = try Protokoll.decoder.decode(Liste<Auftrag>.self, from: Data(try await H.curl(u, "/api/v1/auftraege?status=wartet").koerper)).eintraege
            #expect(liste.first?.meldungCode == "wartet_auf_nachtfenster" && liste.first?.platz == 1)
            let holen = #"{"kann": {"video": ["h264"], "arten": ["video_umwandeln"]}, "frist": 60}"#
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", holen).status == 204)
            k.umwandlungNachtfenster = Nachtfenster("\(Katalog.uhrzeit(jetzt))-\(Katalog.uhrzeit((jetzt + 60) % 1440))")
            let geholt = try await json(u, "POST", "/api/v1/auftraege/abholen", holen)
            #expect(geholt.status == 200)
            #expect(try await mit("laeuft") == [g.id])
            // Fortschritt mit Restzeit
            let m = try await json(u, "PUT", "/api/v1/auftraege/\(auftrag.id)/fortschritt", #"{"status": "laeuft", "fortschritt": 0.25, "restzeit": 90}"#)
            #expect(m.status == 200 && (try? Protokoll.decoder.decode(Auftrag.self, from: Data(m.koerper)))?.restzeit == 90)
            // Umwandler wird beendet: status wartet gibt den Auftrag frei, er ist sofort wieder abholbar
            let frei = try await json(u, "PUT", "/api/v1/auftraege/\(auftrag.id)/fortschritt", #"{"status": "wartet"}"#)
            let freiA = try? Protokoll.decoder.decode(Auftrag.self, from: Data(frei.koerper))
            #expect(frei.status == 200 && freiA?.status == .wartet && freiA?.meldung == "Umwandler getrennt, wartet auf Wiederaufnahme", "\(String(decoding: frei.koerper, as: UTF8.self))")
            #expect(try await json(u, "PUT", "/api/v1/auftraege/\(auftrag.id)/fortschritt", #"{"status": "laeuft"}"#).status == 409)
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", holen).status == 200)
            #expect(try await json(u, "PUT", "/api/v1/auftraege/\(auftrag.id)/fortschritt", #"{"status": "abgebrochen"}"#).status == 400)
            #expect(try await json(u, "DELETE", "/api/v1/auftraege/\(auftrag.id)", "").status == 200)
        }
    }

    /// `POST /auftraege/stapel`: Liste mit einer DVD und einer Datei ohne DVD; vorhandener Auftrag nicht doppelt.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func stapel() async throws {
        try await H.mitServer(quelle: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: Klon; ein Link aus der Quelle heraus zaehlt nicht mehr
        }) { u in
            let alle = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?limit=50").koerper)).eintraege
            let g = try #require(alle.first { $0.titel.contains("Gattaca") })
            let andere = try #require(alle.first { $0.id != g.id })
            let text = #"{"art": "video_umwandeln", "titel_ids": ["\#(g.id)", "\#(andere.id)", "\#(g.id)"], "parameter": {"nur_sekunden": 60}}"#
            let a = try await json(u, "POST", "/api/v1/auftraege/stapel", text)
            #expect(a.status == 201, "\(String(decoding: a.koerper, as: UTF8.self))")
            let r = try Protokoll.decoder.decode(StapelErgebnis.self, from: Data(a.koerper))
            #expect(r.neu == 1 && r.eintraege.count == 1 && r.eintraege[0].titelId == g.id && r.eintraege[0].platz == 1)
            #expect(r.abgelehnt.map(\.titelId) == [andere.id] && r.abgelehnt[0].grundCode == "video_umwandeln_nur_dvd")
            // noch einmal: nichts neu, 200
            let b = try await json(u, "POST", "/api/v1/auftraege/stapel", text)
            let zweit = try Protokoll.decoder.decode(StapelErgebnis.self, from: Data(b.koerper))
            #expect(b.status == 200 && zweit.neu == 0 && zweit.eintraege.first?.id == r.eintraege[0].id)
            #expect(try await json(u, "POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln", "serie_id": "ser-gibtesnicht"}"#).status == 404)
            #expect(try await json(u, "POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln"}"#).status == 400)
            #expect(try await json(u, "POST", "/api/v1/auftraege/stapel", #"{"art": "video_umwandeln", "titel_ids": ["\#(g.id)"], "staffel": 1}"#).status == 400)
            #expect(try await json(u, "DELETE", "/api/v1/auftraege/\(r.eintraege[0].id)", "").status == 200)
        }
    }

    /// Folgen einer Serie bleiben in der Warteschlange beisammen und in Spielreihenfolge; eine Serie mit
    /// Fortschritt (auch zu Ende gesehen) kommt vor Filmen ohne.
    @Test func reihenfolgeFolgen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            for n in ["Serie S01E02.mkv", "Film (2020).mkv", "Serie S01E01.mkv", "Serie S02E01.mkv"] { try schreibe(q + "/" + n, [1]) }
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            func nummer(_ t: String) throws -> Int64 {
                let z = try #require(alle.first { $0.titel == t }, "\(t) in \(alle.map(\.titel))")
                return try #require(Zugang.nummer(z.id, praefix: "tit-"))
            }
            // Auftraege in dieser Reihenfolge angelegt: S02E01, S01E02, Film, S01E01
            let titel = ["Serie S02E01", "Serie S01E02", "Film", "Serie S01E01"]
            try k.db.mitSperre {
                for (i, t) in titel.enumerated() {
                    let s = try k.db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt) VALUES ('video_umwandeln', 'wartet', ?, 0, '{}', ?)")
                    s.binde(1, try nummer(t)); s.binde(2, Int64(i))
                    try s.fertig()
                }
            }
            // Film (2020) vor der Serie ohne Jahr; in der Serie Staffel und Folge aufsteigend
            #expect(try k.db.mitSperre { try k.warteschlange() } == [3, 4, 2, 1])
            let p = try k.wirksamesProfil(nil)
            _ = try k.fortschrittSetzen(titel: try nummer("Serie S01E01"), profil: p.nummer, FortschrittMeldung(position: 990, dauer: 1000, geaendertAm: Zeitformat.iso(5)),
                                        geaendert: 5, fassung: nil, geraet: nil)
            #expect(try k.db.mitSperre { try k.warteschlange() } == [4, 2, 1, 3])
        }
    }

    /// Reihenfolge: angefangene Titel zuerst, dann nach Jahr (neuere zuerst).
    @Test func reihenfolge() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            for n in ["Alt (1950).mkv", "Neu (2020).mkv", "Mitte (1990).mkv"] { try schreibe(q + "/" + n, [1]) }
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            func nummer(_ t: String) throws -> Int64 {
                let z = try #require(alle.first { $0.titel == t })
                return try #require(Zugang.nummer(z.id, praefix: "tit-"))
            }
            // Auftraege direkt in die Tabelle (ohne DVD); Mitte hat Fortschritt
            try k.db.mitSperre {
                for (i, t) in ["Alt", "Neu", "Mitte"].enumerated() {
                    let s = try k.db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt) VALUES ('video_umwandeln', 'wartet', ?, 0, '{}', ?)")
                    s.binde(1, try nummer(t)); s.binde(2, Int64(i))
                    try s.fertig()
                }
                let t = try k.db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, angelegt) VALUES ('ton_umwandeln', 'wartet', ?, 0, '{}', 9)")
                t.binde(1, try nummer("Alt"))
                try t.fertig()
            }
            let p = try k.wirksamesProfil(nil)
            _ = try k.fortschrittSetzen(titel: try nummer("Mitte"), profil: p.nummer, FortschrittMeldung(position: 100, dauer: 1000, geaendertAm: Zeitformat.iso(5)),
                                        geaendert: 5, fassung: nil, geraet: nil)
            #expect(try k.db.mitSperre { try k.warteschlange() } == [4, 3, 2, 1])
            k.umwandlungReihenfolge = "angelegt"
            #expect(try k.db.mitSperre { try k.warteschlange() } == [4, 1, 2, 3])
        }
    }

    /// `POST /auftraege/einreihen` (Server-Sitzung 18): alle DVDs mit `umwandlung: moeglich`, Vorschau, Grenze, Wiederholung.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: gattaca)))
    func einreihenUeberREST() async throws {
        try await H.mitServer(quelle: { q in
            try FileManager.default.copyItem(atPath: gattaca, toPath: q + "/Gattaca (1997).img")  // APFS: Klon; ein Link aus der Quelle heraus zaehlt nicht mehr
        }) { u in
            func einreihung(_ a: H.Antwort) throws -> Einreihung { try Protokoll.decoder.decode(Einreihung.self, from: Data(a.koerper)) }
            let p = try await json(u, "POST", "/api/v1/auftraege/einreihen?probe=1", "")
            let vorschau = try einreihung(p)
            #expect(p.status == 200 && vorschau.probe && vorschau.moeglich == 1 && vorschau.neu == 1 && vorschau.uebrig == 0 && vorschau.filme == 1)
            #expect(vorschau.titel.first?.titel.contains("Gattaca") == true && vorschau.titel.first?.auftragId == nil)
            #expect(vorschau.meldungCode == "einreihung_probe" && vorschau.nachtfenster == nil)
            // ohne Abgleich keine Laufzeit aus den Metadaten: die Dauer kommt aus der Technik (6130 s)
            #expect(abs((vorschau.titel.first?.dauer ?? 0) - 6130) < 2 && abs(vorschau.dauer - 6130) < 2, "\(vorschau.dauer)")
            // die Vorschau legt nichts an
            #expect(try Protokoll.decoder.decode(Liste<Auftrag>.self, from: Data(try await H.curl(u, "/api/v1/auftraege?status=wartet").koerper)).eintraege.isEmpty)
            #expect(try await json(u, "POST", "/api/v1/auftraege/einreihen", #"{"grenze": 0}"#).status == 400)
            #expect(try await json(u, "POST", "/api/v1/auftraege/einreihen", #"{"grenze": 501}"#).status == 400)
            u.dienste.katalog.umwandlungNachtfenster = Nachtfenster("01:00-05:00")
            let a = try await json(u, "POST", "/api/v1/auftraege/einreihen", #"{"grenze": 10, "parameter": {"nur_sekunden": 60}}"#)
            let r = try einreihung(a)
            #expect(a.status == 201 && !r.probe && r.neu == 1 && r.uebrig == 0 && r.meldungCode == "einreihung", "\(String(decoding: a.koerper, as: UTF8.self))")
            #expect(r.titel.first?.auftragId != nil && r.titel.first?.platz == 1 && r.nachtfenster == "01:00-05:00" && r.nachtfensterOffen != nil)
            // noch einmal: nichts mehr moeglich, 200
            let b = try await json(u, "POST", "/api/v1/auftraege/einreihen", "")
            let zweit = try einreihung(b)
            #expect(b.status == 200 && zweit.moeglich == 0 && zweit.neu == 0 && zweit.titel.isEmpty)
            #expect(try await json(u, "DELETE", "/api/v1/auftraege/\(try #require(r.titel.first?.auftragId))", "").status == 200)
        }
    }

    /// Reihenfolge beim Einreihen: angefangene Filme, Filme nach Jahr, dann Serien staffelweise; Staffeln nicht geteilt.
    @Test func einreihenReihenfolge() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            for n in ["Alt (1990).img", "Neu (2020).img", "Mitte (2005).img", "Zett S01E01.img", "Abc S02E01.img", "Abc S01E02.img", "Abc S01E01.img"] {
                try schreibe(q + "/" + n, [1])
            }
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [q]))
            // als DVD-Abbild mit MPEG-2 ausgeben (die Dateien sind keine)
            try k.db.mitSperre {
                try k.db.ausfuehren(#"UPDATE fassung SET art = 'img', rolle = 'original', technik = json_set(technik, '$.video', json('{"codec": "mpeg2", "breite": 720, "hoehe": 576, "hdr": []}'))"#)
                k.titelSpeicher = nil
            }
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 20, ab: 0, erreichbar: [:]).eintraege
            func nummer(_ t: String) throws -> Int64 {
                let z = try #require(alle.first { $0.titel == t }, "\(t) in \(alle.map(\.titel))")
                return try #require(Zugang.nummer(z.id, praefix: "tit-"))
            }
            let p = try k.wirksamesProfil(nil)
            _ = try k.fortschrittSetzen(titel: try nummer("Mitte"), profil: p.nummer, FortschrittMeldung(position: 100, dauer: 1000, geaendertAm: Zeitformat.iso(5)),
                                        geaendert: 5, fassung: nil, geraet: nil)
            let plan = try k.einreihenPlan()
            #expect(plan.moeglich == 7)
            #expect(plan.filme.map(\.identitaet.titel) == ["Mitte", "Neu", "Alt"])
            #expect(plan.staffeln.map { $0.map { "\($0.identitaet.serie!.titel) \($0.identitaet.serie!.staffel)/\($0.identitaet.serie!.folge)" } }
                    == [["Abc 1/1", "Abc 1/2"], ["Abc 2/1"], ["Zett 1/1"]])
            // Grenze 4: drei Filme, die Staffel Abc 1 (zwei Folgen) passt nicht mehr ganz
            #expect(plan.auswahl(4).count == 3 && plan.auswahl(5).count == 5 && plan.auswahl(1).count == 1)
            // eine Staffel allein groesser als die Grenze wird doch geteilt (sonst ginge es nie weiter)
            #expect(Katalog.Einreihenplan(filme: [], staffeln: plan.staffeln).auswahl(1).count == 1)
            let vorschau = try await k.einreihen(Einreihen(grenze: 4, probe: true), jetzt: Posix.jetzt)
            #expect(vorschau.neu == 3 && vorschau.uebrig == 4 && vorschau.filme == 3 && vorschau.folgen == 0)
            // ohne echtes DVD-Abbild lehnt das Anlegen ab; die Titel bleiben moeglich
            let r = try await k.einreihen(Einreihen(grenze: 4), jetzt: Posix.jetzt)
            #expect(r.neu == 0 && r.abgelehnt.count == 3 && r.titel.isEmpty && r.uebrig == 7)
        }
    }
}
