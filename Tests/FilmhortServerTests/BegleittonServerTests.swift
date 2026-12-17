import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")
private let werkzeuge = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pruefen/werkzeuge").standardized.path

private func lies<T: Decodable>(_ t: T.Type, _ a: HTTPTests.Antwort) throws -> T { try Protokoll.decoder.decode(t, from: Data(a.koerper)) }

private func senden(_ u: HTTPTests.Umgebung, _ methode: String, _ pfad: String, _ json: String, token: String? = nil) async throws -> HTTPTests.Antwort {
    try await HTTPTests.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", json,
                                       "-H", "Authorization: Bearer \(token ?? u.token)"], anmelden: false)
}

/// Begleitton im Server (Auftrag Server 70): Vorbereiten aus dem Blu-ray-Abbild (Teile, PIDs, Stand), Annehmen der
/// Tondatei als eigene Kennung, Spuren ab 20001 in der Fassung, Stream, Gueltigkeit, verwaist.
@Suite("Begleitton im Server", .enabled(if: ffmpeg != nil && FileManager.default.fileExists(atPath: "/usr/bin/hdiutil")),
       .timeLimit(.minutes(3)))
struct BegleittonServerTests {
    typealias H = HTTPTests

    static func abbild(_ q: String, name: String) async throws {
        let tmp = q + "/../bd"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", werkzeuge + "/bdmv_dts.py", tmp]
        p.standardOutput = FileHandle.nullDevice
        try await p.laufenLassen()
        #expect(p.terminationStatus == 0)
        let h = Process()
        h.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        h.arguments = ["makehybrid", "-quiet", "-udf", "-o", q + "/" + name, "-default-volume-name", "T", tmp + "/bdmv-dts"]
        try await h.laufenLassen()
        #expect(h.terminationStatus == 0)
    }

    /// Automatische Schlange: aus nach Vorgabe, Wiedergabe und Platz halten an, immer nur ein Auftrag, nicht vergeben
    /// waehrend einer Wiedergabe, nach zwei gescheiterten Versuchen nicht mehr von selbst.
    @Test func schlange() async throws {
        let name = "Odyssee (2026).iso"
        try await H.mitServer(quelle: { try await Self.abbild($0, name: name) }) { u in
            let k = u.dienste.katalog
            let viel: (String) -> Int64? = { _ in 300_000_000_000 }
            var stand = try k.db.mitSperre { try k.begleittonStand() }
            #expect(stand == .init(mit: 0, betroffen: 1, automatisch: false, angehalten: "aus"), "\(stand)")
            #expect(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: viel).0 == nil)

            let e = try await senden(u, "PATCH", "/api/v1/einstellungen", #"{"begleitton_automatisch": true}"#)
            #expect(e.status == 200)
            let gesetzt = try lies(Einstellungen.self, e)
            #expect(gesetzt.begleittonAutomatisch == true)
            #expect(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: true, frei: viel).0 == nil)
            #expect(try k.db.mitSperre { try k.begleittonStand() }.angehalten == "wiedergabe")
            let (keiner, grund) = await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: { _ in 150_000_000_000 })
            #expect(keiner == nil && grund?.contains("150 GB frei") == true)
            #expect(try k.db.mitSperre { try k.begleittonStand() }.angehalten == "platz")

            let a = try #require(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: viel).0)
            #expect(a.art == .tonUmwandeln && a.parameter?["begleitton"] == .bool(true) && a.parameter?["automatisch"] == .bool(true))
            #expect(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: viel).0 == nil)
            stand = try k.db.mitSperre { try k.begleittonStand() }
            #expect(stand.wartet == 1 && stand.angehalten == nil, "\(stand)")
            let ueb = try lies(Auftragsuebersicht.self, try await H.curl(u, "/api/v1/auftraege/uebersicht"))
            #expect(ueb.begleitton?.betroffen == 1 && ueb.begleitton?.automatisch == true)

            // waehrend einer Wiedergabe nicht vergeben
            let kann = AuftragAbholung.Kann(arten: [.tonUmwandeln], audio: [.eac3])
            k.wiedergabeLaeuft = { true }
            #expect(try k.auftragAbholen(kann: kann, frist: 600, bearbeiter: "u", token: 7, jetzt: Posix.jetzt) == nil)
            k.wiedergabeLaeuft = { false }
            // zwei Fehlversuche, dann nicht mehr von selbst
            for versuch in 1...2 {
                let g = try #require(try k.auftragAbholen(kann: kann, frist: 600, bearbeiter: "u", token: 7, jetzt: Posix.jetzt), "Versuch \(versuch)")
                let n = try #require(Zugang.nummer(g.id, praefix: "auf-"))
                _ = try k.auftragMelden(n, AuftragMeldung(status: .fehler, meldung: "Selbstpruefung"), token: 7, jetzt: Posix.jetzt)
                if versuch == 1 { #expect(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: viel).0 != nil) }
            }
            #expect(await k.begleittonPlanen(jetzt: Posix.jetzt, wiedergabe: false, frei: viel).0 == nil)
            #expect(try k.db.mitSperre { try k.begleittonStand() }.fehler == 2)
        }
    }

    @Test func vorbereitenAnnehmenGueltigkeit() async throws {
        let name = "Odyssee (2026).iso"
        try await H.mitServer(quelle: { try await Self.abbild($0, name: name) }) { u in
            let dat = try #require(u.ids[name])
            let original = try lies(Datei.self, try await H.curl(u, "/api/v1/dateien/\(dat)"))
            #expect(original.technik.audio.map(\.spur) == [0x1100, 0x1101] && original.technik.audio.first?.codec == .dts, "\(original.technik.audio)")
            #expect(Katalog.begleittonBetroffen(original.technik).map(\.spur) == [0x1100])

            // Anlegen: Vorgabe Begleitton, nur die englische DTS-Spur, zwei Teile
            let r = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)"}"#)
            #expect(r.status == 201, "\(String(decoding: r.koerper, as: UTF8.self))")
            let a = try lies(Auftrag.self, r)
            let p = try #require(a.parameter)
            #expect(a.ziel?.container == .mka && a.ziel?.audio == .eac3 && p["begleitton"] == .bool(true))
            #expect(p["spuren"] == .liste([.ganz(0x1100)]))
            let info = try #require(p["spurinfo"]?.liste?.first?.objekt)
            #expect(info["pid"] == .ganz(0x1100) && info["codec"] == .text("dts") && info["sprache"] == .text("eng"))
            let teile = (p["teile"]?.liste ?? []).compactMap { $0.objekt }
            #expect(teile.count == 2)
            #expect(teile[0]["von"] == .ganz(0) && teile[1]["von"] == teile[0]["bis"] && teile[1]["start"] == .ganz(900_000), "\(teile)")
            #expect(teile[0]["aus"]?.ganz.map { $0 - (teile[0]["ein"]?.ganz ?? 0) } == 900_000)
            #expect(teile.allSatisfy { ($0["marken"]?.liste?.count ?? 0) >= 1 })
            #expect(p["quelle"]?.objekt?["playlist"] == .text("00800.mpls") && p["dauer"]?.zahl == 18)
            // gleicher Auftrag: derselbe
            let nochmal = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)"}"#)
            #expect(try nochmal.status == 200 && lies(Auftrag.self, nochmal).id == a.id)
            // ausdruecklich die alte Kopie: kein Begleitton
            let kopie = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)", "ziel": {"audio": "eac3"}, "parameter": {"kopie": true}}"#)
            #expect(try kopie.status == 201 && lies(Auftrag.self, kopie).parameter?["begleitton"] == nil && lies(Auftrag.self, kopie).ziel?.container == .mkv)

            // Abholen und Ergebnis als Verweis (wie der Umwandler mit Mount)
            let (_, umwandler) = try u.dienste.zugang.anlegen(name: "Umwandler", rechte: [.umwandeln], jetzt: Posix.jetzt)
            let geholt = try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"audio": ["eac3"], "arten": ["ton_umwandeln"]}}"#, token: umwandler)
            #expect(try geholt.status == 200 && lies(Auftrag.self, geholt).id == a.id)
            let mka = "Odyssee (2026).p800.eac3.mka"
            let e = Process()
            e.executableURL = URL(fileURLWithPath: ffmpeg!)
            e.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=500:sample_rate=48000:duration=18",
                           "-af", "pan=5.1(side)|FL=c0|FR=c0|FC=c0|LFE=c0|SL=c0|SR=c0", "-c:a", "eac3", "-b:a", "640k",
                           "-metadata:s:a:0", "language=eng", "-f", "matroska", u.basis + "/quelle/" + mka + ".teil"]
            try await e.laufenLassen()
            #expect(e.terminationStatus == 0)
            let pfad = "/api/v1/auftraege/\(a.id)"
            #expect(try await senden(u, "PUT", pfad + "/ergebnis", #"{"pfad": "Odyssee (2026).p800.eac3.mkv"}"#, token: umwandler).status == 400)
            let an = try await senden(u, "PUT", pfad + "/ergebnis", #"{"pfad": "\#(mka)", "pruefung": {"bestanden": true, "stellen": 9}}"#, token: umwandler)
            #expect(an.status == 201, "\(String(decoding: an.koerper, as: UTF8.self))")
            let ton = try lies(Datei.self, an)
            #expect(ton.id == "dat-1000000001" && ton.rolle == .begleitton && ton.abgeleitetVon == dat && ton.art == .mka && ton.herkunft == .umwandler)
            #expect(ton.speicherorte.first?.pfad == mka && ton.technik.audio.first?.spur == 20001 && ton.technik.container == .mka)
            #expect(try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "fertig", "meldung_code": "begleitton_geprueft"}"#, token: umwandler).status == 200)
            let fertig = try lies(Auftrag.self, try await H.curl(u, "/api/v1/auftraege/\(a.id)"))
            #expect(fertig.status == .fertig && fertig.ergebnisDateiId == ton.id && fertig.ergebnis?.pruefung?["stellen"] == .ganz(9), "\(fertig)")

            // Die Fassung fuehrt die Spur ab 20001; keine weitere Fassung; Stream der Tondatei
            func spuren() async throws -> [AudioSpur] { try lies(Datei.self, try await H.curl(u, "/api/v1/dateien/\(dat)")).technik.audio }
            let s = try await spuren()
            #expect(s.map(\.spur) == [0x1100, 0x1101, 20001], "\(s)")
            #expect(s.last?.dateiId == ton.id && s.last?.abgeleitetVon == 0x1100 && s.last?.sprache == "eng" && s.last?.codec == .eac3)
            #expect(s.last?.bezeichnung?.contains("Begleitton") == true)
            let titel = original.titelId
            #expect(try lies(Liste<Datei>.self, try await H.curl(u, "/api/v1/titel/\(titel)/fassungen")).eintraege.map(\.id) == [dat])
            let anfang = try await H.curl(u, "/api/v1/dateien/\(ton.id)/stream", ["-r", "0-3"])
            #expect(anfang.status == 206 && anfang.koerper == [0x1A, 0x45, 0xDF, 0xA3])
            #expect(try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)"}"#).status == 400)

            // Aushandeln: mit audio_eingeschraenkt [dts] die Begleitton-Spur per Range statt DTS; ohne Einschraenkung DTS;
            // ohne DTS die Begleitton-Spur statt ton_nicht_abspielbar
            func angebot(_ fk: String) async throws -> Angebot? {
                let r = try await senden(u, "POST", "/api/v1/wiedergabe/aushandeln", #"{"titel_id": "\#(titel)", "faehigkeiten": \#(fk)}"#)
                #expect(r.status == 200, "\(String(decoding: r.koerper, as: UTF8.self))")
                return try lies(AushandelnAntwort.self, r).angebote.first
            }
            let mitEinschraenkung = try #require(try await angebot(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3", "dts"], "audio_eingeschraenkt": ["dts"]}"#))
            #expect((mitEinschraenkung.audio ?? []).map(\.spur) == [20001, 0x1101], "\(mitEinschraenkung.audio)")
            let b = try #require(mitEinschraenkung.audio?.first)
            #expect(b.dateiId == ton.id && b.url?.hasPrefix("/api/v1/dateien/\(ton.id)/stream?zugang=") == true && b.codec == .eac3)
            #expect(try await H.curl(u, b.url!, ["-r", "0-3"], anmelden: false).status == 206)
            let voll = try #require(try await angebot(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3", "dts"]}"#))
            #expect((voll.audio ?? []).map(\.spur) == [0x1100, 0x1101] && voll.eignung == .voll, "\(voll.audio)")
            let ohneDTS = try #require(try await angebot(#"{"container": ["m2ts"], "video": ["h264"], "audio": ["eac3", "ac3"]}"#))
            #expect((ohneDTS.audio ?? []).map(\.spur) == [20001, 0x1101] && ohneDTS.eignung == .voll, "\(ohneDTS)")
            // HLS: Rendition a20001 in der Gruppe ec-3, Segmente aus der Tondatei
            let hls = try #require(try await angebot(#"{"container": ["hls"], "video": ["h264"], "audio": ["eac3", "ac3"]}"#))
            #expect(hls.art == .remux && (hls.audio ?? []).contains { $0.spur == 20001 && $0.url == nil }, "\(hls)")
            let master = String(decoding: try await H.curl(u, "/api/v1/dateien/\(dat)/hls/master.m3u8").koerper, as: UTF8.self)
            #expect(master.contains("URI=\"a20001.m3u8") && master.contains("LANGUAGE=\"en\""), "\(master)")
            #expect(try await H.curl(u, "/api/v1/dateien/\(dat)/hls/a20001-init.mp4").status == 200)
            let liste = String(decoding: try await H.curl(u, "/api/v1/dateien/\(dat)/hls/a20001.m3u8").koerper, as: UTF8.self)
            let anzahl = liste.split(separator: "\n").filter { $0.hasPrefix("a20001-") }.count
            #expect(anzahl >= 2, "\(liste)")
            var rahmen = 0
            for n in 0..<anzahl {
                let seg = try await H.curl(u, "/api/v1/dateien/\(dat)/hls/a20001-\(n).m4s")
                #expect(seg.status == 200)
                // Nutzlast der mdat-Box
                let k = seg.koerper
                if let m = (4..<max(4, k.count - 4)).first(where: { k[$0] == 0x6D && k[$0 + 1] == 0x64 && k[$0 + 2] == 0x61 && k[$0 + 3] == 0x74 }) {
                    let groesse = Int(k[m - 4]) << 24 | Int(k[m - 3]) << 16 | Int(k[m - 2]) << 8 | Int(k[m - 1])
                    rahmen += (groesse - 8) / 2560
                }
            }
            // jeder Rahmen der Tondatei genau einmal (je 2560 Bytes, ein wenig Kopf je Segment)
            let zaehlen = Process(), aus = Pipe()
            zaehlen.executableURL = URL(fileURLWithPath: ffmpeg!.replacing("ffmpeg", with: "ffprobe"))
            zaehlen.arguments = ["-v", "error", "-count_packets", "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", u.basis + "/quelle/" + mka]
            zaehlen.standardOutput = aus
            try zaehlen.run()
            await zaehlen.beendet()
            let soll = Int(String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(rahmen == soll, "\(rahmen) von \(String(describing: soll))")

            // Neues Einlesen: kein neuer Titel, Spur bleibt
            let n = try await u.dienste.katalog.einlesen(Katalog.quellen(aus: [u.basis + "/quelle"]))
            #expect(n.titelNeu == 0 && n.titelEntfernt == 0)
            #expect(try await spuren().map(\.spur).contains(20001))
            #expect(try u.dienste.katalog.begleittonVerwaist().isEmpty)

            // Original geaendert: die Spur faellt weg, die Tondatei bleibt liegen und ist verwaist
            let iso = u.basis + "/quelle/" + name
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: iso)
            _ = try await u.dienste.katalog.einlesen(Katalog.quellen(aus: [u.basis + "/quelle"]))
            #expect(try await !spuren().map(\.spur).contains(20001))
            let v = try u.dienste.katalog.begleittonVerwaist()
            #expect(v.map(\.pfad) == [mka] && v.first?.grund == "original_geaendert", "\(v)")
            #expect(FileManager.default.fileExists(atPath: u.basis + "/quelle/" + mka))
            // ... und steht in den Befunden der Quelle, mit Vorschlag behalten
            let quelle = try #require(u.dienste.katalog.quellen.first)
            let bq = try u.dienste.katalog.befunde(quelle)
            #expect(bq.begleittonVerwaist == 1 && bq.sidecarVerwaist == 0, "\(bq)")
            let bef = try #require(bq.befunde.first { $0.grund == "begleitton_verwaist" })
            #expect(bef.pfad == mka && bef.vorschlag == "behalten" && bef.vorschlagCode == "befund_begleitton_verwaist" && (bef.groesse ?? 0) > 0)
            // neu anlegen geht wieder
            #expect(try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)"}"#).status == 201)
        }
    }
}
