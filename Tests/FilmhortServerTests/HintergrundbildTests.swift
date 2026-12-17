import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests
private let testmedien = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/testmedien").standardized.path
private let sdrMKV = testmedien + "/h264-1080p23976-sdr.mkv"
private let hdrMKV = testmedien + "/hevc10-2160p23976-hdr10.mkv"

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", text])
}

/// Auftrag `hintergrundbild` und Bildart `logo` (Server-Sitzung 73, Auftrag 67): Standbild aus der eigenen Fassung als
/// Hintergrund-Rueckfall, Schriftzug von TMDB, beides in Detail und Liste.
@Suite("Hintergrundbild und Logo", .serialized, .timeLimit(.minutes(5)))
struct HintergrundbildTests {
    static func technik(_ c: Container, breite: Int, hoehe: Int, hdr: [HDR] = [.sdr]) -> Technik {
        var t = Technik(dauer: 6000, container: c)
        t.video = Technik.Video(codec: .h264, breite: breite, hoehe: hoehe, hdr: hdr)
        return t
    }

    @Test func rangUndHDR() {
        #expect(Katalog.hintergrundRang(Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.hdr10])) == 3)
        #expect(Katalog.hintergrundRang(Self.technik(.m2ts, breite: 1920, hoehe: 1080)) == 2)
        #expect(Katalog.hintergrundRang(Self.technik(.iso, breite: 720, hoehe: 576)) == 1)
        #expect(Katalog.hintergrundRang(Self.technik(.mp4, breite: 1920, hoehe: 1080)) == nil)
        // Dolby Vision 5 ohne HDR10-Basis: Farben waeren falsch
        #expect(Katalog.hintergrundRang(Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.dv5])) == nil)
        #expect(Katalog.hintergrundRang(Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.dv8, .hdr10])) == 3)
        #expect(Katalog.hintergrundHDR(Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.dv7, .hdr10])) == "pq")
        #expect(Katalog.hintergrundHDR(Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.hlg])) == "hlg")
        #expect(Katalog.hintergrundHDR(Self.technik(.mkv, breite: 1920, hoehe: 1080)) == nil)
        #expect(Katalog.hintergrundBytes(hoehe: 2160) > Katalog.hintergrundBytes(hoehe: 1080))
    }

    @Test func anteiligeBereiche() {
        let s = Katalog.anteilig(groesse: 10_000_000_000, dauer: 6000, bytes: 10 << 20)
        #expect(s.count == Katalog.hintergrundAnteile.count)
        for (x, a) in zip(s, Katalog.hintergrundAnteile) {
            let von = x["von"]?.ganz ?? -1, bis = x["bis"]?.ganz ?? -1
            #expect(von % 6144 == 0 && bis - von == 10 << 20 && x["anteil"]?.zahl == a && x["sekunde"]?.zahl == (6000 * a * 1000).rounded() / 1000)
        }
        // kleiner als ein Bereich: einer ueber die ganze Datei
        let klein = Katalog.anteilig(groesse: 1000, dauer: nil, bytes: 10 << 20)
        #expect(klein.count == 1 && klein[0]["bis"]?.ganz == 1000)
        #expect(Katalog.anteilig(groesse: 0, dauer: nil, bytes: 1).isEmpty)
    }

    /// Matroska: der Kopf endet am ersten Cluster, jede Stelle beginnt an einem Cluster (ID 1F 43 B6 75) aus den Cues.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: sdrMKV)))
    func matroskaStellen() async throws {
        let l = try LokaleDatei(pfad: sdrMKV)
        let p = try await Katalog.hintergrundParameter(pfad: sdrMKV, datei: "dat-7", technik: Self.technik(.mkv, breite: 1920, hoehe: 1080))
        #expect(p["format"]?.text == "mkv" && p["quelle"]?.text == "/dateien/dat-7/stream" && p["hdr"] == nil && p["breite"]?.ganz == 1920)
        let kopfBis = try #require(p["kopf"]?["bis"]?.ganz)
        #expect(p["kopf"]?["von"]?.ganz == 0)
        #expect(try await l.lies(UInt64(kopfBis)..<UInt64(kopfBis + 4)) == [0x1F, 0x43, 0xB6, 0x75])
        let stellen = try #require(p["stellen"]?.liste)
        #expect(!stellen.isEmpty)
        for s in stellen {
            let von = try #require(s["von"]?.ganz), bis = try #require(s["bis"]?.ganz)
            #expect(bis > von && UInt64(bis) <= l.groesse)
            #expect(try await l.lies(UInt64(von)..<UInt64(von + 4)) == [0x1F, 0x43, 0xB6, 0x75])
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrMKV)))
    func hdrParameter() async throws {
        let p = try await Katalog.hintergrundParameter(pfad: hdrMKV, datei: "dat-9", technik: Self.technik(.mkv, breite: 3840, hoehe: 2160, hdr: [.hdr10]))
        #expect(p["hdr"]?.text == "pq" && p["quelle_hoehe"]?.ganz == 2160)
    }

    @Test func logoWahl() {
        typealias B = Abgleich.TMDBBilder
        func bild(_ pfad: String, _ sprache: String?, _ wert: Double = 5, _ breite: Int = 500) -> B.Bild {
            B.Bild(file_path: pfad, iso_639_1: sprache, vote_average: wert, width: breite)
        }
        // de vor en vor ohne Sprache; darin die beste Bewertung; SVG als PNG-Stufe
        let b = B(logos: [bild("/en.png", "en", 9), bild("/de1.svg", "de", 5), bild("/de2.png", "de", 3), bild("/x.png", nil, 10)])
        #expect(Abgleich.logoWahl(b)?.adresse == "https://image.tmdb.org/t/p/w500/de1.png" && Abgleich.logoWahl(b)?.sprache == "de")
        #expect(Abgleich.logoWahl(B(logos: [bild("/fr.png", "fr"), bild("/en.png", "en")]))?.adresse == "https://image.tmdb.org/t/p/w500/en.png")
        #expect(Abgleich.logoWahl(B(logos: [bild("/fr.png", "fr"), bild("/ohne.png", "")]))?.sprache == nil)
        #expect(Abgleich.logoWahl(B(logos: [bild("/fr.png", "fr")])) == nil)
        #expect(Abgleich.logoWahl(B(logos: nil)) == nil)
        // keine fremden Endungen oder Pfade
        #expect(Abgleich.logoWahl(B(logos: [bild("/a.jpg", "de"), bild("http://x/a.png", "de")])) == nil)
    }

    /// Regie und Besetzung aus den TMDB-Credits (Auftrag 67 Punkt 3): nur, wenn Wikidata keine hat.
    @Test func tmdbCredits() throws {
        let text = #"{"overview": "x", "credits": {"cast": [{"name": "B", "order": 1}, {"name": "A", "order": 0}, {"name": "A", "order": 5}],"#
            + #" "crew": [{"name": "R", "job": "Director"}, {"name": "K", "job": "Writer"}]}}"#
        let d = try JSONDecoder().decode(Abgleich.TMDBDetails.self, from: Data(text.utf8))
        let p = Abgleich.tmdbPersonen(d)
        #expect(p.regie == ["R"] && p.besetzung == ["A", "B"])
        let folge = try JSONDecoder().decode(Abgleich.TMDBDetails.self, from: Data(#"{"guest_stars": [{"name": "G"}], "crew": [{"name": "S", "job": "Director"}]}"#.utf8))
        #expect(Abgleich.tmdbPersonen(folge).regie == ["S"] && Abgleich.tmdbPersonen(folge).besetzung == ["G"])
        var w = Metadatensatz(), t = Metadatensatz()
        w.regie = ["Wiki"]; t.regie = ["Tmdb"]; t.besetzung = ["Tmdb-Darsteller"]
        let m = try #require(Abgleich.vereinen(w, t))
        #expect(m.regie == ["Wiki"] && m.besetzung == ["Tmdb-Darsteller"])
    }

    /// Ueber HTTP mit dem SDR-Testmedium: Anlegen nennt die Stellen, Abholen nur mit `arten: [hintergrundbild]`, ein
    /// hochkantes JPEG wird abgelehnt, das quere schliesst den Auftrag ab; danach liefert `bilder/hintergrund` das
    /// Standbild, Detail und Liste nennen `hintergrund_herkunft: standbild`. Der Planer nimmt den Titel nicht noch einmal.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: sdrMKV)))
    func ueberHTTP() async throws {
        try await H.mitServer(quelle: { q in
            try FileManager.default.copyItem(atPath: sdrMKV, toPath: q + "/Probe (2001).mkv")
        }, anpassen: { d, _ in d.abholenWarten = 1 }) { u in
            let titel = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=probe").koerper)).eintraege
            let g = try #require(titel.first)
            let n = try #require(Int64(g.id.dropFirst(4)))
            #expect(g.hintergrund == nil)
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/hintergrund").status == 404)
            #expect(try u.dienste.katalog.db.mitSperre { try u.dienste.katalog.hintergrundKandidaten(hoechstens: 10) }.contains(n))

            let a = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "hintergrundbild", "titel_id": "\#(g.id)", "parameter": {"automatisch": true}}"#)
            #expect(a.status == 201, "\(String(decoding: a.koerper, as: UTF8.self))")
            let auftrag = try Protokoll.decoder.decode(Auftrag.self, from: Data(a.koerper))
            #expect(auftrag.parameter?["format"]?.text == "mkv" && (auftrag.parameter?["stellen"]?.liste?.count ?? 0) > 0)
            // von Hand angelegt: nie `automatisch` (sonst nur im Nachtfenster vergeben)
            #expect(auftrag.parameter?["automatisch"] == nil)
            // schon ein Auftrag: kein Kandidat mehr
            #expect(try !u.dienste.katalog.db.mitSperre { try u.dienste.katalog.hintergrundKandidaten(hoechstens: 10) }.contains(n))

            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {}, "frist": 60}"#).status == 204)
            #expect(try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["vorschaubild"]}, "frist": 60}"#).status == 204)
            let geholt = try await json(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"arten": ["hintergrundbild"]}, "frist": 60}"#)
            #expect(geholt.status == 200 && (try? Protokoll.decoder.decode(Auftrag.self, from: Data(geholt.koerper)))?.id == auftrag.id)

            let tmp = NSTemporaryDirectory() + "standbild-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            func bild(_ b: [UInt8]) async throws -> H.Antwort {
                let datei = tmp + "/bild-\(b.count)"
                try Data(b).write(to: URL(fileURLWithPath: datei))
                return try await H.curl(u, "/api/v1/auftraege/\(auftrag.id)/ergebnis?sekunde=10", ["-X", "PUT", "-H", "content-type: image/jpeg", "--data-binary", "@" + datei])
            }
            let hoch = try await bild(jpegKopf(breite: 800, hoehe: 1200))
            #expect(hoch.status == 400 && (try? JSONDecoder().decode(Fehler.self, from: Data(hoch.koerper)))?.detailWerte?["meldung_code"] == .text("bild_nicht_quer"),
                    "\(String(decoding: hoch.koerper, as: UTF8.self))")
            #expect(try await bild(jpegKopf(breite: 2560, hoehe: 1080)).status == 400)
            let jpeg = jpegKopf(breite: 1920, hoehe: 800, fuellung: 70_000)
            let ok = try await bild(jpeg)
            #expect(ok.status == 201, "\(String(decoding: ok.koerper, as: UTF8.self))")
            #expect((try? Protokoll.decoder.decode(Auftrag.self, from: Data(ok.koerper)))?.meldung == "Standbild 1920x800")

            // Auftrag 68: ungeprueft nirgends gezeigt, nur in /standbilder (verwalten), bis zur Freigabe
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/hintergrund").status == 404)
            let vorher = try Protokoll.decoder.decode(Titel.self, from: Data(try await H.curl(u, "/api/v1/titel/\(g.id)").koerper))
            #expect(vorher.bilder?.hintergrund == nil)
            let lv = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=probe").koerper)).eintraege
            #expect(lv.first?.hintergrund == nil)
            let offen = try Protokoll.decoder.decode(StandbildListe.self, from: Data(try await H.curl(u, "/api/v1/standbilder").koerper))
            #expect(offen.freigabeNoetig && offen.eintraege.map(\.titelId) == [g.id], "\(offen)")
            #expect(offen.eintraege.first?.bild == "/api/v1/standbilder/\(g.id)/bild" && offen.eintraege.first?.sekunde == 10
                    && offen.eintraege.first?.breite == 1920 && offen.eintraege.first?.freigabe == "ungeprueft" && offen.eintraege.first?.auftragId == auftrag.id)
            let roh = try await H.curl(u, "/api/v1/standbilder/\(g.id)/bild")
            #expect(roh.status == 200 && roh.koerper == jpeg)
            #expect(try await H.curl(u, "/api/v1/standbilder/tit-999999/bild").status == 404)
            #expect(try await H.curl(u, "/api/v1/standbilder?freigabe=bunt").status == 400)
            let frei = try await H.curl(u, "/api/v1/standbilder/\(g.id)/freigeben", ["-X", "POST"])
            #expect(frei.status == 200 && (try? Protokoll.decoder.decode(Standbild.self, from: Data(frei.koerper)))?.freigabe == "freigegeben",
                    "\(String(decoding: frei.koerper, as: UTF8.self))")
            #expect(try await H.curl(u, "/api/v1/standbilder/\(g.id)/freigeben", ["-X", "POST"]).status == 200)   // idempotent
            #expect(try Protokoll.decoder.decode(StandbildListe.self, from: Data(try await H.curl(u, "/api/v1/standbilder").koerper)).eintraege.isEmpty)
            #expect(try Protokoll.decoder.decode(StandbildListe.self, from: Data(try await H.curl(u, "/api/v1/standbilder?freigabe=alle").koerper)).eintraege.count == 1)

            let h = try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/hintergrund")
            #expect(h.status == 200 && h.koerper == jpeg)
            // das Poster bleibt unberuehrt
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/poster").status == 404)
            let detail = try Protokoll.decoder.decode(Titel.self, from: Data(try await H.curl(u, "/api/v1/titel/\(g.id)").koerper))
            #expect(detail.bilder?.hintergrund == "/api/v1/titel/\(g.id)/bilder/hintergrund" && detail.bilder?.hintergrundHerkunft == "standbild")
            #expect(detail.bilder?.hintergrundNachweis?.quelle == "umwandler" && detail.bilder?.poster == nil)
            let liste = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?sortierung=hinzugefuegt").koerper)).eintraege
            let z = try #require(liste.first { $0.id == g.id })
            #expect(z.hintergrund == "/api/v1/titel/\(g.id)/bilder/hintergrund" && z.hintergrundHerkunft == "standbild" && z.logo == nil)
            #expect(try !u.dienste.katalog.db.mitSperre { try u.dienste.katalog.hintergrundKandidaten(hoechstens: 10) }.contains(n))

            // Logo: ohne Abgleich 404 kein_bild; mit bekanntem Eintrag in Detail und Liste (Film per TMDB-ID)
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/logo").status == 404)
            let k = u.dienste.katalog
            try k.db.mitSperre {
                guard var (i, _, _) = try k.titelRoh(n) else { return }
                i.tmdbId = 335984
                let s = try k.db.anweisung("UPDATE titel SET identitaet = ? WHERE id = ?")
                s.binde(1, try Katalog.json(i)); s.binde(2, n)
                try s.fertig()
                k.titelSpeicher = nil
            }
            try k.logoMerken("movie", 335984, adresse: "https://image.tmdb.org/t/p/w500/logo.png", sprache: "de", jetzt: Posix.jetzt)
            k.db.mitSperre { k.titelSpeicher = nil }
            let d2 = try Protokoll.decoder.decode(Titel.self, from: Data(try await H.curl(u, "/api/v1/titel/\(g.id)").koerper))
            #expect(d2.bilder?.logo == "/api/v1/titel/\(g.id)/bilder/logo" && d2.bilder?.logoNachweis?.quelle == "tmdb")
            let l2 = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?suche=probe").koerper)).eintraege
            #expect(l2.first?.logo == "/api/v1/titel/\(g.id)/bilder/logo")

            // Verwerfen: Bild weg, Stelle gemerkt; die Datei ist 10 s lang, also keine andere Stelle mehr (grund)
            let weg = try await H.curl(u, "/api/v1/standbilder/\(g.id)/verwerfen", ["-X", "POST"])
            let v = try Protokoll.decoder.decode(StandbildVerworfen.self, from: Data(weg.koerper))
            #expect(weg.status == 200 && v.verworfeneSekunden == [10] && v.auftrag == nil && v.grund?.contains("verworfen") == true, "\(v)")
            #expect(try await H.curl(u, "/api/v1/titel/\(g.id)/bilder/hintergrund").status == 404)
            #expect(try await H.curl(u, "/api/v1/standbilder/\(g.id)/verwerfen", ["-X", "POST"]).status == 404)
            #expect(try k.db.mitSperre { try k.verworfeneSekunden(n) } == [10])

            // Einstellung aus: Standbilder sofort sichtbar
            k.standbildEinstellen(freigabe: false)
            #expect(try k.db.mitSperre { try k.standbildSichtbar("ungeprueft") })
            k.standbildEinstellen(freigabe: true)
        }
    }

    /// Nach einem verworfenen Standbild: dichtere Stellen ohne die nahe der verworfenen (lange M2TS, duenn belegt).
    @Test func meidetVerworfeneStellen() async throws {
        try await mitTempVerzeichnis { v in
            let pfad = v + "/lang.m2ts"
            FileManager.default.createFile(atPath: pfad, contents: nil)
            let f = try FileHandle(forWritingTo: URL(fileURLWithPath: pfad))
            try f.truncate(atOffset: 400 << 20)
            try f.close()
            let t = Technik(dauer: 6000, container: .m2ts, video: Technik.Video(codec: .h264, breite: 1920, hoehe: 1080, hdr: []))
            let normal = try await Katalog.hintergrundParameter(pfad: pfad, datei: "dat-1", technik: t)
            #expect(normal["stellen"]?.liste?.count == 7)
            let p = try await Katalog.hintergrundParameter(pfad: pfad, datei: "dat-1", technik: t, meiden: [900, 2100])
            let sek = (p["stellen"]?.liste ?? []).compactMap { $0["sekunde"]?.zahl }
            #expect(sek.count == 11 && !sek.contains { abs($0 - 900) < 30 || abs($0 - 2100) < 30 }, "\(sek)")
            await #expect(throws: (any Error).self) {
                _ = try await Katalog.hintergrundParameter(pfad: pfad, datei: "dat-1", technik: t,
                                                           meiden: Katalog.hintergrundAnteileDicht.map { $0 * 6000 })
            }
        }
    }
}
