import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private let heim = FileManager.default.homeDirectoryForCurrentUser.path
private let appDaten = heim + "/Projekte/filmhort-app/Testdaten"
private let filmDatei = appDaten + "/h264_aac.mkv"
private let hdrDatei = appDaten + "/hevc10_hdr10_ac3_aac_eac3.mkv"
private let ffmpeg = testWerkzeug("ffmpeg")

/// JSON senden (PUT/POST) mit eigenem Token.
private func senden(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ json: String, token: String? = nil,
                    kopf: [String] = []) async throws -> H.Antwort {
    try await H.curl(u, pfad, ["-X", methode, "-H", "content-type: application/json", "--data-binary", json,
                         "-H", "Authorization: Bearer \(token ?? u.token)"] + kopf.flatMap { ["-H", $0] }, anmelden: false)
}

private func lies<T: Decodable>(_ t: T.Type, _ a: H.Antwort) throws -> T { try Protokoll.decoder.decode(t, from: Data(a.koerper)) }

@Suite("Titel: Suche, Dateiname, Technik", .timeLimit(.minutes(3)))
struct TitelEinheitTests {
    @Test func woerterUndSuche() {
        #expect(Suche.woerter("Amélie (2001)") == ["amelie", "2001"])
        #expect(Suche.woerter("Die Brücke am Fluss") == ["die", "bruecke", "am", "fluss"])
        #expect(Suche.sortierung("The Divide") == "divide")
    }

    @Test func titelAusDateiname() {
        let d = Katalog.identitaet(ausDateiname: "Dune (2021).mkv")
        #expect(d.titel == "Dune" && d.jahr == 2021 && d.status == .offen && d.herkunft == .dateiname)
        #expect(d.belege.map(\.feld) == [.titel, .jahr] && d.belege.allSatisfy { $0.quelle == .dateiname && $0.passt == nil })
        #expect(Katalog.identitaet(ausDateiname: "Blade Runner 2049 (2017).mkv").titel == "Blade Runner 2049")
        let l = Katalog.identitaet(ausDateiname: "the-loved-ones.img")
        #expect(l.titel == "the-loved-ones" && l.jahr == nil)
        #expect(Katalog.identitaet(ausDateiname: "Film [1999].mkv").jahr == 1999)
        #expect(Katalog.identitaet(ausDateiname: "1917.mkv").titel == "1917")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrDatei)))
    func technikAusMatroska() async throws {
        let e = try await Technikleser.lies(pfad: hdrDatei, groesse: 26_095_985)
        let t = e.technik
        #expect(e.art == .mkv && t.container == .mkv && t.kapitelAnzahl == 3 && abs((t.dauer ?? 0) - 30.03) < 0.01)
        #expect(t.video == Technik.Video(codec: .hevc, profil: "main10", breite: 1920, hoehe: 1080, bildrate: 23.976, zeilensprung: false, hdr: [.hdr10],
                                         anzeigeBreite: 1920, anzeigeHoehe: 1080, seitenverhaeltnis: "16:9"), "\(String(describing: t.video))")
        #expect(t.audio.map(\.codec) == [.ac3, .aac, .eac3] && t.audio.map(\.kanaele) == [6, 2, 2])
        #expect(t.audio.map(\.sprache) == ["ger", "eng", "fre"])
        #expect(t.untertitel.map(\.format) == [.srt] && t.untertitel[0].sprache == "ger")
        #expect(t.bitrate.map { $0 > 6_000_000 && $0 < 7_500_000 } == true)
    }

    /// Dieselbe Datei als MP4 (Remux mit ffmpeg): gleiche Technik wie aus Matroska, ohne Untertitel.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: hdrDatei) && ffmpeg != nil))
    func technikAusMP4() async throws {
        let v = FileManager.default.temporaryDirectory.appendingPathComponent("mp4-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: v, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: v) }
        let ziel = v + "/Film.mp4"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-i", hdrDatei, "-map", "0:v", "-map", "0:a", "-c", "copy", "-tag:v", "hvc1", "-movflags", "+faststart", ziel]
        try await p.laufenLassen()
        #expect(p.terminationStatus == 0)
        let groesse = try FileManager.default.attributesOfItem(atPath: ziel)[.size] as! UInt64
        let e = try await Technikleser.lies(pfad: ziel, groesse: groesse)
        let t = e.technik
        #expect(e.art == .mp4 && t.container == .mp4 && abs((t.dauer ?? 0) - 30.03) < 0.05)
        #expect(t.video == Technik.Video(codec: .hevc, profil: "main10", breite: 1920, hoehe: 1080, bildrate: 23.976, hdr: [.hdr10],
                                         anzeigeBreite: 1920, anzeigeHoehe: 1080, seitenverhaeltnis: "16:9"), "\(String(describing: t.video))")
        #expect(t.audio.map(\.codec) == [.ac3, .aac, .eac3] && t.audio.map(\.sprache) == ["ger", "eng", "fre"])
        #expect(t.audio.map(\.spur) == [2, 3, 4] && t.untertitel.isEmpty)
        #expect(Technikleser.mp4AudioCodec("mlpa", nil) == .truehd && Technikleser.mp4VideoCodec("dvh1") == .hevc)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: heim + "/Testdaten/the-loved-ones.img")))
    func technikAusBlurayAbbild() async throws {
        let p = heim + "/Testdaten/the-loved-ones.img"
        let groesse = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
        let e = try await Technikleser.lies(pfad: p, groesse: groesse)
        let t = e.technik
        #expect(e.art == .img && e.playlist == "00002.mpls" && t.container == .img)
        #expect(t.playlist?.name == "00002.mpls" && t.playlist?.nummer == 2 && t.kapitelAnzahl == 17)
        #expect(abs((t.dauer ?? 0) - 5045.874) < 0.01)
        #expect(t.video?.breite == 1920 && t.video?.hoehe == 1080 && t.video?.hdr == [.sdr])
        #expect(!t.audio.isEmpty && t.audio.allSatisfy { $0.sprache?.count == 3 })
        print("the-loved-ones:", String(decoding: try Protokoll.encoder.encode(t), as: UTF8.self))
    }

    /// Transportstroeme (Server-Sitzung 17): H.264 aus dem Seitenverhaeltnis der Bildpunkte in der VUI
    /// (720x576 mit 16:9 traegt 64:45), MPEG-2 aus aspect_ratio_information (4:3).
    @Test(.enabled(if: ffmpeg != nil))
    func anzeigeAusTransportstrom() async throws {
        for (codec, aspekt, breite, name) in [("libx264", "16:9", 1024, "16:9"), ("mpeg2video", "4:3", 768, "4:3")] {
            let pfad = NSTemporaryDirectory() + "anzeige-\(UUID().uuidString).ts"
            defer { try? FileManager.default.removeItem(atPath: pfad) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-t", "1", "-c:v", codec,
                           "-aspect", aspekt, "-f", "mpegts", pfad]
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0, codec == "libx264" { continue }   // ffmpeg ohne libx264
            let groesse = try FileManager.default.attributesOfItem(atPath: pfad)[.size] as! UInt64
            let v = try await Technikleser.lies(pfad: pfad, groesse: groesse).technik.video
            #expect(v?.breite == 720 && v?.anzeigeBreite == breite && v?.anzeigeHoehe == 576 && v?.seitenverhaeltnis == name,
                    "\(codec): \(String(describing: v))")
        }
    }

    /// Echte Filme aus ~/Testdaten/filme, sobald kopie.log sie als fertig meldet.
    /// DVD-Groesse mit 16:9 (wie ein Ergebnis von video_umwandeln): 720x576 gespeichert, Anzeige 1024x576.
    @Test(.enabled(if: ffmpeg != nil))
    func anzeigeAusMatroska() async throws {
        let pfad = NSTemporaryDirectory() + "anzeige-\(UUID().uuidString).mkv"
        defer { try? FileManager.default.removeItem(atPath: pfad) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg!)
        p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-t", "1", "-c:v", "mpeg2video",
                       "-aspect", "16:9", "-f", "matroska", pfad]
        try p.run()
        p.waitUntilExit()
        let groesse = try FileManager.default.attributesOfItem(atPath: pfad)[.size] as! UInt64
        let v = try await Technikleser.lies(pfad: pfad, groesse: groesse).technik.video
        #expect(v?.breite == 720 && v?.hoehe == 576 && v?.anzeigeBreite == 1024 && v?.anzeigeHoehe == 576 && v?.seitenverhaeltnis == "16:9",
                "\(String(describing: v))")
        var w = Technik.Video(codec: .h264, breite: 1920, hoehe: 800)
        w.anzeige(breite: 1920, hoehe: 800)
        #expect(w.seitenverhaeltnis == "2.40:1")
        w.anzeige(breite: 1000, hoehe: 700)
        #expect(w.seitenverhaeltnis == "1.43:1")
    }

    @Test func technikEchterFilme() async throws {
        let ordner = heim + "/Testdaten/filme"
        let log = (try? String(contentsOfFile: ordner + "/kopie.log", encoding: .utf8)) ?? ""
        let namen = ((try? FileManager.default.contentsOfDirectory(atPath: ordner)) ?? []).filter { $0.hasSuffix(".mkv") && log.contains("fertig: \($0)") }
        for n in namen.sorted() {
            let p = ordner + "/" + n
            let groesse = try FileManager.default.attributesOfItem(atPath: p)[.size] as! UInt64
            let t = try await Technikleser.lies(pfad: p, groesse: groesse).technik
            #expect(t.video != nil && !t.audio.isEmpty && (t.dauer ?? 0) > 3600, "\(n)")
            print("\(n):", String(decoding: try Protokoll.encoder.encode(t), as: UTF8.self))
        }
    }
}

@Suite("Titel und Auftraege Ende zu Ende", .serialized, .timeLimit(.minutes(3)))
struct TitelHTTPTests {
    static func film(_ q: String) throws {
        try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: filmDatei, toPath: q + "/Film (2020).mkv")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: filmDatei)))
    func titelIdentitaetUndSidecar() async throws {
        try await H.mitServer(quelle: Self.film) { u in
            let liste = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?suche=flim"))   // Tippfehler
            #expect(liste.gesamt == 1 && liste.eintraege.first?.titel == "Film" && liste.eintraege.first?.jahr == 2020)
            #expect(liste.eintraege.first?.relevanz != nil && liste.eintraege.first?.verfuegbar == true)
            #expect(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?suche=nichts")).gesamt == 0)
            #expect(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?status=bestaetigt")).gesamt == 0)
            #expect(try await H.curl(u, "/api/v1/titel?limit=0").status == 400)
            let tid = try #require(liste.eintraege.first?.id)

            let g = try await H.curl(u, "/api/v1/titel/\(tid)")
            let t = try lies(Titel.self, g)
            let etag = try #require(g.kopf["etag"])
            #expect(t.identitaet.status == .offen && t.identitaet.herkunft == .dateiname && t.fassungen.count == 1)
            let f = t.fassungen[0]
            #expect(f.rolle == .original && f.art == .mkv && f.technik.video?.codec == .h264 && f.technik.video?.bildrate == 25)
            #expect(f.technik.audio.map(\.codec) == [.aac] && f.speicherorte[0].pfad == "Film (2020).mkv" && f.speicherorte[0].erreichbar)
            #expect(try await H.curl(u, "/api/v1/titel/\(tid)", ["-H", "If-None-Match: \(etag)"]).status == 304)
            #expect(try lies(Datei.self, try await H.curl(u, "/api/v1/dateien/\(f.id)")) == f)
            #expect(try await H.curl(u, "/api/v1/titel/tit-999").status == 404)
            #expect(try await H.curl(u, "/api/v1/dateien/dat-999").status == 404)

            // Recht pflegen fehlt
            let (_, leser) = try u.dienste.zugang.anlegen(name: "Leser", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"tmdb_id": 1}"#, token: leser).status == 403)

            // tmdb_id setzen: Vorschlag. Mit altem ETag: 412.
            let v = try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"tmdb_id": 38541, "originaltitel": "Film O"}"#,
                               kopf: ["If-Match: \(etag)"])
            #expect(try v.status == 200 && (try lies(Identitaet.self, v).status) == .vorschlag && v.kopf["etag"] != etag)
            let alt = try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"jahr": 2021}"#, kopf: ["If-Match: \(etag)"])
            #expect(try alt.status == 412 && (try lies(Fehler.self, alt).code) == .etagVeraltet)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"jahr": 3000}"#).status == 400)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"wikidata_id": "X1"}"#).status == 400)

            // Bestaetigen sperrt; danach nur mit gesperrt=false
            let b = try lies(Identitaet.self, try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"status": "bestaetigt", "notiz": "geprueft"}"#))
            #expect(b.status == .bestaetigt && b.gesperrt && b.gesperrtVon == "Test" && b.gesperrtAm != nil && b.herkunft == .nutzer)
            #expect(b.belege.contains { $0.quelle == .nutzer && $0.wert == "geprueft" })
            let zu = try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"titel": "Anders"}"#)
            #expect(try zu.status == 409 && (try lies(Fehler.self, zu).code) == .titelGesperrt)
            let k = try lies(Identitaet.self, try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet",
                                                          #"{"gesperrt": false, "titel": "Der Film", "status": "bestaetigt", "originaltitel": null}"#))
            // gesperrt=false und bestaetigt: bleibt entsperrt ("sofern nicht ausdruecklich gesperrt: false")
            #expect(k.titel == "Der Film" && !k.gesperrt && k.status == .bestaetigt && k.originaltitel == nil && k.tmdbId == 38541, "\(k)")
            let wiederZu = try lies(Identitaet.self, try await senden(u, "PUT", "/api/v1/titel/\(tid)/identitaet", #"{"status": "bestaetigt"}"#))
            #expect(wiederZu.gesperrt)
            #expect(try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel?status=bestaetigt")).eintraege.map(\.titel) == ["Der Film"])

            // Sidecar neben der Datei, in der Form mit Liste `titel`
            let sc = try #require(try SidecarJeDatei.lesen(zu: u.basis + "/quelle/Film (2020).mkv"))
            #expect(sc.titel.count == 1 && sc.titel[0].titelId == tid && sc.titel[0].identitaet == wiederZu && sc.datei.pfade == ["Film (2020).mkv"])
            #expect(sc.datei.art == .mkv && sc.titel[0].dauer.map { abs($0 - 30.021) < 0.01 } == true)
            #expect(sc.datei.technik?.video != nil && sc.datei.technik?.dauer == sc.titel[0].dauer)

            // Katalog verloren: Titel kommt aus der Sidecar zurueck, bestaetigt und gesperrt
            let neu = try Katalog(pfad: u.basis + "/neu.sqlite")
            let e = try await neu.einlesen(Katalog.quellen(aus: [u.basis + "/quelle"]))
            #expect(e.titelNeu == 4, "\(e)")   // Film und die drei Dateien aus mitServer
            let wieder = try neu.titelSuchen(suche: nil, status: [.bestaetigt], art: nil, serie: nil, limit: 10, ab: 0,
                                             erreichbar: neu.erreichbarkeit()).eintraege
            #expect(wieder.map(\.titel) == ["Der Film"])
        }
    }

    /// Glaetten von Anfang bis Ende: anlegen, abholen, melden, Ergebnis hochladen (falsch, dann richtig),
    /// fertig; dazu die Ereignisse im Strom.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: filmDatei) && ffmpeg != nil))
    func glaettenUndTonUmwandeln() async throws {
        try await H.mitServer(quelle: Self.film) { u in
            let dat = try #require(u.ids["Film (2020).mkv"])
            let titel = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel")).eintraege[0].id

            // Ereignisstrom im Hintergrund
            let strom = u.basis + "/strom.txt"
            let sse = Process()
            sse.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            sse.arguments = ["-s", "-N", "--http1.1", "-k", "--pinnedpubkey", "sha256//\(u.pin)", "--max-time", "120",
                             "-H", "Authorization: Bearer \(u.token)", "-o", strom, u.url("/api/v1/ereignisse?typen=auftrag.,titel.")]
            try sse.run()
            // erst handeln, wenn der Strom offen ist (erste Zeile des Servers); unter Volllast dauerte das
            // laenger als die frueheren festen 0,5 s, und 12 s Mitschnitt endeten vor den Ereignissen
            func stromEnthaelt(_ t: String, sekunden: Double) async -> Bool {
                let ende = Date().addingTimeInterval(sekunden)
                while Date() < ende && sse.isRunning {
                    if (try? String(contentsOfFile: strom, encoding: .utf8))?.contains(t) == true { return true }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return (try? String(contentsOfFile: strom, encoding: .utf8))?.contains(t) == true
            }
            #expect(await stromEnthaelt(" Ereignisse", sekunden: 30))

            // Anlegen
            #expect(try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "umwandlung", "datei_id": "\#(dat)"}"#).status == 400)
            let keinTon = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "datei_id": "\#(dat)", "ziel": {"audio": "flac"}}"#)
            #expect(try keinTon.status == 400 && (try lies(Fehler.self, keinTon).detail?.contains("DTS") == true))
            let ton = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "ton_umwandeln", "titel_id": "\#(titel)", "ziel": {"audio": "flac"}, "parameter": {"spuren": [2]}}"#)
            #expect(ton.status == 201)
            let a = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)"}"#)
            #expect(a.status == 201 && a.kopf["location"]?.hasPrefix("/api/v1/auftraege/auf-") == true)
            let auftrag = try lies(Auftrag.self, a)
            #expect(auftrag.status == .wartet && auftrag.parameter?["bildrate"] == 60 && auftrag.ziel?.video == .hevc && auftrag.ziel?.container == .mp4 && auftrag.titelId == titel)
            let doppelt = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)"}"#)
            #expect(try doppelt.status == 200 && (try lies(Auftrag.self, doppelt).id) == auftrag.id)
            #expect(try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "parameter": {"bildrate": 25}}"#).status == 400)
            let alle = try lies(Liste<Auftrag>.self, try await H.curl(u, "/api/v1/auftraege?status=wartet"))
            let tonID = try lies(Auftrag.self, ton).id
            #expect(alle.eintraege.map(\.id) == [auftrag.id, tonID])   // neueste zuerst

            // Abholen: nur mit Recht umwandeln; ohne passenden Codec 204 nach dem Warten; mit kann.arten nur diese Arten
            let (_, umwandler) = try u.dienste.zugang.anlegen(name: "Umwandler Mac", rechte: [.lesen, .abspielen, .umwandeln], jetzt: Posix.jetzt)
            let (_, anderer) = try u.dienste.zugang.anlegen(name: "Zweiter", rechte: [.umwandeln], jetzt: Posix.jetzt)
            #expect(try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264"]}}"#, token: try u.dienste.zugang.anlegen(name: "x", rechte: [.lesen], jetzt: Posix.jetzt).1).status == 403)
            let nichts = try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["av1"]}}"#, token: umwandler)
            #expect(nichts.status == 204)
            #expect(try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264"], "arten": ["ton_umwandeln"]}}"#, token: umwandler).status == 204)
            let tonGeholt = try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264"], "audio": ["flac"], "arten": ["ton_umwandeln"]}}"#, token: anderer)
            #expect(try tonGeholt.status == 200 && (try lies(Auftrag.self, tonGeholt).id) == (try lies(Auftrag.self, ton).id))
            let geholt = try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["h264", "hevc"]}, "frist": 600}"#, token: umwandler)
            #expect(geholt.status == 200)
            let g = try lies(Auftrag.self, geholt)
            #expect(g.id == auftrag.id && g.status == .laeuft && g.bearbeiter == "Umwandler Mac" && g.begonnenAm != nil)

            // Melden
            let pfad = "/api/v1/auftraege/\(g.id)"
            #expect(try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "laeuft", "fortschritt": 0.5}"#, token: anderer).status == 409)
            let halb = try lies(Auftrag.self, try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "laeuft", "fortschritt": 0.5, "meldung": "60 fps"}"#, token: umwandler))
            #expect(halb.fortschritt == 0.5 && halb.meldung == "60 fps")
            #expect(try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "fertig"}"#, token: umwandler).status == 400)

            // Ergebnis: erst mit falscher Bildrate (abgelehnt), dann richtig, mit 64 MiB Anhang fuer den Rueckstau
            func erzeuge(_ rate: Int, _ ziel: String) async throws {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: ffmpeg!)
                p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=\(rate)", "-t", "1",
                               "-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "mp4", ziel]
                try await p.laufenLassen()
                #expect(p.terminationStatus == 0)
            }
            let falsch = u.basis + "/falsch.mp4", richtig = u.basis + "/richtig.mp4"
            try await erzeuge(25, falsch); try await erzeuge(60, richtig)
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: richtig))
            h.seekToEndOfFile(); h.write(Data(count: 64 << 20)); try h.close()
            func hoch(_ datei: String, _ token: String) async throws -> H.Antwort {
                try await H.curl(u, pfad + "/ergebnis", ["-T", datei, "-H", "Authorization: Bearer \(token)"], anmelden: false)
            }
            let abgelehnt = try await hoch(falsch, umwandler)
            #expect(try abgelehnt.status == 400 && (try lies(Fehler.self, abgelehnt).detail?.contains("25") == true))
            #expect(try await hoch(falsch, anderer).status == 409)
            #expect(try await hoch(falsch, leerToken(u)).status == 401)
            let teil = u.basis + "/quelle/.umwandlungen"
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: teil)) ?? []).isEmpty)   // abgelehnt: nichts liegen geblieben

            let an = try await hoch(richtig, umwandler)
            #expect(an.status == 201)
            let ergebnis = try lies(Datei.self, an)
            #expect(ergebnis.rolle == .umwandlung && ergebnis.abgeleitetVon == dat && ergebnis.titelId == titel && ergebnis.bezeichnung == "60 fps")
            #expect(ergebnis.technik.video?.bildrate == 60 && ergebnis.speicherorte[0].pfad == ".umwandlungen/Film (2020) [60 fps].mp4")
            let groesse = try FileManager.default.attributesOfItem(atPath: richtig)[.size] as! UInt64
            #expect(ergebnis.groesse == Int64(groesse))
            #expect(try await hoch(richtig, umwandler).status == 400)   // schon da

            let fertig = try lies(Auftrag.self, try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "fertig", "ergebnis_datei_id": "\#(ergebnis.id)"}"#, token: umwandler))
            #expect(fertig.status == .fertig && fertig.ergebnisDateiId == ergebnis.id && fertig.fortschritt == 1 && fertig.beendetAm != nil)
            #expect(try await senden(u, "PUT", pfad + "/fortschritt", #"{"status": "laeuft"}"#, token: umwandler).status == 409)

            let fassungen = try lies(Liste<Datei>.self, try await H.curl(u, "/api/v1/titel/\(titel)/fassungen")).eintraege
            #expect(fassungen.map(\.rolle) == [.original, .umwandlung])
            // Ergebnis steht in der Sidecar, ein neuer Scan aendert nichts, der Stream liefert es
            let sc = try #require(try SidecarJeDatei.lesen(zu: u.basis + "/quelle/.umwandlungen/Film (2020) [60 fps].mp4"))
            #expect(sc.titel.first?.titelId == titel && sc.datei.herkunft == .umwandler && ergebnis.herkunft == .umwandler)
            #expect(sc.datei.umwandlung?.art == .glaetten && sc.datei.umwandlung?.quelle == "Film (2020).mkv")
            #expect(sc.datei.umwandlung?.parameter?["bildrate"]?.zahl == 60 && sc.datei.umwandlung?.umwandler != nil)
            #expect(sc.datei.umwandlung?.erzeugtAm != nil)
            // Technik des Ergebnisses steht mit in der Sidecar (Befund am Pi: dort fehlte sie)
            #expect(sc.datei.technik?.video?.codec == .h264 && sc.datei.technik?.video?.anzeigeBreite != nil, "\(String(describing: sc.datei.technik))")
            // Das Original bleibt ohne herkunft (= original)
            #expect(try SidecarJeDatei.lesen(zu: u.basis + "/quelle/Film (2020).mkv")?.datei.herkunft == nil)
            let e = try await u.dienste.katalog.einlesen(Katalog.quellen(aus: [u.basis + "/quelle"]))
            #expect(e.titelNeu == 0 && e.titelEntfernt == 0)
            #expect(try await H.curl(u, "/api/v1/dateien/\(ergebnis.id)/stream", ["-r", "4-7"]).koerper == Array("ftyp".utf8))

            // Ton: Ergebnis als Verweis auf eine Datei, die der Umwandler neben das Original geschrieben hat
            let tonPfad = "/api/v1/auftraege/\(try lies(Auftrag.self, ton).id)"
            func verweis(_ pfad: String, _ token: String) async throws -> H.Antwort {
                try await senden(u, "PUT", tonPfad + "/ergebnis", #"{"pfad": "\#(pfad)"}"#, token: token)
            }
            let neben = u.basis + "/quelle/Film (2020).flac.mkv"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg!)
            p.arguments = ["-v", "error", "-i", u.basis + "/quelle/Film (2020).mkv", "-map", "0", "-c", "copy", "-c:a:0", "flac", "-f", "matroska", neben + ".teil"]
            try await p.laufenLassen()
            #expect(p.terminationStatus == 0)
            for (falscherPfad, teil) in [("../Film (2020).flac.mkv", "."), ("/Film (2020).flac.mkv", "relativ"), ("Unter/Film (2020).flac.mkv", "Ordner"),
                                         ("Film (2020).flac.mp4", ".mkv"), ("Film (2020).mkv", "schon"), ("Film (2020).anders.mkv", "liegt nicht")] {
                let r = try await verweis(falscherPfad, anderer)
                #expect(try r.status == 400 && (try lies(Fehler.self, r).detail?.contains(teil) == true), "\(falscherPfad): \(String(decoding: r.koerper, as: UTF8.self))")
            }
            #expect(try await verweis("Film (2020).flac.mkv", umwandler).status == 409)   // gehoert dem anderen
            let tonAn = try await verweis("Film (2020).flac.mkv", anderer)
            #expect(tonAn.status == 201, "\(String(decoding: tonAn.koerper, as: UTF8.self))")
            let tonErgebnis = try lies(Datei.self, tonAn)
            #expect(tonErgebnis.rolle == .umwandlung && tonErgebnis.bezeichnung == "Ton FLAC" && tonErgebnis.speicherorte[0].pfad == "Film (2020).flac.mkv")
            #expect(tonErgebnis.technik.audio.map(\.codec) == [.flac])
            #expect(FileManager.default.fileExists(atPath: neben) && !FileManager.default.fileExists(atPath: neben + ".teil"))
            #expect(try await senden(u, "PUT", tonPfad + "/fortschritt", #"{"status": "fertig"}"#, token: anderer).status == 200)
            let nachScan = try await u.dienste.katalog.einlesen(Katalog.quellen(aus: [u.basis + "/quelle"]))
            #expect(nachScan.titelNeu == 0 && nachScan.titelEntfernt == 0)
            #expect(try lies(Liste<Datei>.self, try await H.curl(u, "/api/v1/titel/\(titel)/fassungen")).eintraege.map(\.rolle) == [.original, .umwandlung, .umwandlung])
            #expect(try await senden(u, "PUT", tonPfad + "/fortschritt", #"{"status": "fertig", "ergebnis_pfad": "x.mkv"}"#, token: anderer).status == 409)   // schon fertig

            // Glaetten auf 50: fertig mit ergebnis_pfad (protokoll-3, Kann-Weg) statt Hochladen
            let fuenfzig = try lies(Auftrag.self, try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "parameter": {"bildrate": 50}}"#))
            #expect(fuenfzig.ziel?.container == .mp4)
            #expect(try lies(Auftrag.self, try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["hevc"], "arten": ["glaetten"]}}"#, token: umwandler)).id == fuenfzig.id)
            try await erzeuge(50, u.basis + "/quelle/Film (2020).50p.mp4.teil")
            let melde = "/api/v1/auftraege/\(fuenfzig.id)/fortschritt"
            #expect(try await senden(u, "PUT", melde, #"{"status": "laeuft", "ergebnis_pfad": "Film (2020).50p.mp4"}"#, token: umwandler).status == 400)
            let daneben = try await senden(u, "PUT", melde, #"{"status": "fertig", "ergebnis_pfad": "../Film (2020).50p.mp4"}"#, token: umwandler)
            #expect(try daneben.status == 400 && (try lies(Fehler.self, daneben).detail?.contains("ergebnis_pfad") == true))
            let mitPfad = try await senden(u, "PUT", melde, #"{"status": "fertig", "ergebnis_pfad": "Film (2020).50p.mp4", "meldung": "Fertig"}"#, token: umwandler)
            #expect(mitPfad.status == 200, "\(String(decoding: mitPfad.koerper, as: UTF8.self))")
            let a50 = try lies(Auftrag.self, mitPfad)
            #expect(a50.status == .fertig && a50.ergebnisDateiId != nil)
            let d50 = try lies(Datei.self, try await H.curl(u, "/api/v1/dateien/\(a50.ergebnisDateiId ?? "")"))
            #expect(d50.bezeichnung == "50 fps" && d50.technik.video?.bildrate == 50 && d50.speicherorte[0].pfad == "Film (2020).50p.mp4")

            // Befund der Selbstpruefung: fehler mit meldung_code und meldung_werte, beides im Auftrag
            let gp = try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "parameter": {"bildrate": 30}}"#)
            let geprueft = try lies(Auftrag.self, gp)
            #expect(try lies(Auftrag.self, try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["hevc"], "arten": ["glaetten"]}}"#, token: umwandler)).id == geprueft.id)
            let befund = #"{"status": "fehler", "meldung": "Selbstpruefung des Ergebnisses: 1 Befunde: Fuge 1", "meldung_code": "ergebnis_unstimmig", "meldung_werte": {"anzahl": 1, "einzelheiten": [{"art": "luecke", "fuge": 1}]}}"#
            let fa = try await senden(u, "PUT", "/api/v1/auftraege/\(geprueft.id)/fortschritt", befund, token: umwandler)
            let fehler = try lies(Auftrag.self, fa)
            #expect(fehler.status == .fehler && fehler.meldungCode == "ergebnis_unstimmig" && fehler.meldungWerte?["einzelheiten"]?.liste?.first?["fuge"] == 1)
            let w = try await H.curl(u, "/api/v1/auftraege/\(geprueft.id)")
            let wieder = try lies(Auftrag.self, w)
            #expect(wieder.meldungCode == "ergebnis_unstimmig" && wieder.meldungWerte?["anzahl"] == 1 && wieder.meldung?.hasPrefix("Selbstpruefung") == true)
            // ungueltiger Code faellt weg, der Text bleibt
            let komisch = try lies(Auftrag.self, try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "parameter": {"bildrate": 40}}"#))
            _ = try await senden(u, "POST", "/api/v1/auftraege/abholen", #"{"kann": {"video": ["hevc"], "arten": ["glaetten"]}}"#, token: umwandler)
            let k = try lies(Auftrag.self, try await senden(u, "PUT", "/api/v1/auftraege/\(komisch.id)/fortschritt", #"{"status": "fehler", "meldung": "x", "meldung_code": "Nicht Gueltig"}"#, token: umwandler))
            #expect(k.meldung == "x" && k.meldungCode == nil)

            // Abbrechen
            let neu = try lies(Auftrag.self, try await senden(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "ziel": {"bildrate": 48}}"#))
            #expect(neu.parameter?["bildrate"] == 48)   // ziel.bildrate wie in protokoll-3
            #expect(try lies(Auftrag.self, try await H.curl(u, "/api/v1/auftraege/\(neu.id)", ["-X", "DELETE"])).status == .abgebrochen)
            #expect(try await H.curl(u, "/api/v1/auftraege/\(neu.id)", ["-X", "DELETE"]).status == 409)

            _ = await stromEnthaelt(": lebt", sekunden: 60)   // Herzschlag abwarten, dann Schluss
            sse.terminate()
            await sse.beendet()
            let text = try String(contentsOfFile: strom, encoding: .utf8)
            #expect(text.contains("event: auftrag.geaendert") && text.contains("\"status\":\"fertig\""))
            #expect(text.contains("event: titel.geaendert") && text.contains(": lebt"))
            #expect(!text.contains("zuordnung."))   // gefiltert
            // Nachholen mit Last-Event-ID: alles nach dem ersten Ereignis; zu alt ergibt strom.luecke
            let ids = text.components(separatedBy: "\n").filter { $0.hasPrefix("id: ") }.map { String($0.dropFirst(4)) }
            #expect(ids.count >= 5 && ids == ids.sorted { UInt64($0)! < UInt64($1)! })
            // Strom im Hintergrund und auf das Ereignis warten statt `curl --max-time 2` (unter Last zu kurz,
            // wie GeraeteTests). Die Nachlieferung kommt in einem Block direkt nach dem Kopf.
            let nach = try Strom(u, token: u.token, pfad: "/api/v1/ereignisse?typen=auftrag.", kopf: ["Last-Event-ID: \(ids[0])"], sekunden: 60)
            #expect(await nach.warte({ nach.text.contains("event: auftrag.geaendert") }, sekunden: 30))
            let nachText = nach.text
            #expect(nachText.contains("id: \(ids[1])") || nachText.contains("event: auftrag.geaendert"))
            #expect(!nachText.contains("id: \(ids[0])\n"))
            await nach.schliesse()
            let luecke = try Strom(u, token: u.token, kopf: ["Last-Event-ID: 5"], sekunden: 60)
            #expect(await luecke.warte({ luecke.text.contains("event: strom.luecke") }, sekunden: 30))
            await luecke.schliesse()
        }
    }

    private func leerToken(_ u: H.Umgebung) -> String { "mh1_falsch" }
}

@Suite("Pruefberichte ueber HTTP", .serialized, .timeLimit(.minutes(3)))
struct PruefberichtHTTPTests {
    static let bericht = """
        {"datei_id":"DATEI","geprueft_am":"2026-11-08T19:42:00Z","pruefplan":"1",
         "geraet":{"modell":"Apple TV 4K (3. Generation)","art":"tv"},
         "software":{"name":"Filmhort","version":"1.2.0 (412)","system":"tvOS 26.1","engine":"AVPlayer"},
         "ebenen":["innen"],"ergebnis":"ERGEBNIS","abweichungen":ABWEICHUNGEN,"menues":"MENUES"}
        """

    static func text(_ datei: String, ergebnis: String = "bestanden", abweichungen: String = "[]", menues: String = "nicht_geprueft",
                     am: String = "2026-11-08T19:42:00Z") -> String {
        bericht.replacing("DATEI", with: datei).replacing("ERGEBNIS", with: ergebnis).replacing("ABWEICHUNGEN", with: abweichungen)
            .replacing("MENUES", with: menues).replacing("2026-11-08T19:42:00Z", with: am)
    }

    @Test func meldenErsetzenLesen() async throws {
        try await H.mitServer(quelle: { q in try schreibe(q + "/Film (2020).mkv", [1, 2, 3]) }) { u in
            let liste = try lies(Suchergebnis.self, try await H.curl(u, "/api/v1/titel"))
            let tid = try #require(liste.eintraege.first?.id)
            let t = try lies(Titel.self, try await H.curl(u, "/api/v1/titel/\(tid)"))
            let did = try #require(t.fassungen.first?.id)
            #expect(t.letztePruefung == nil)
            #expect(try lies([String: [Pruefbericht]].self, try await H.curl(u, "/api/v1/titel/\(tid)/pruefberichte"))["eintraege"] == [])

            let a = try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte", Self.text(did))
            #expect(a.status == 201 && a.kopf["location"] == "/api/v1/titel/\(tid)/pruefberichte")
            let b = try lies(Pruefbericht.self, a)
            #expect(b.id?.hasPrefix("pb-") == true && b.titelId == tid)
            // gleicher Schluessel: ersetzt, gleiche ID
            let c = try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte",
                               Self.text(did, ergebnis: "abweichungen", abweichungen: #"[{"merkmal":"bildrate","soll":23.976,"ist":59.94}]"#,
                                         am: "2026-11-09T08:00:00Z"))
            let cb = try lies(Pruefbericht.self, c)
            #expect(c.status == 200 && cb.id == b.id)
            // anderes Modell: zweiter Bericht
            let d = try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte",
                               Self.text(did, am: "2026-11-07T10:00:00Z").replacing("(3. Generation)", with: "(2. Generation)"))
            #expect(d.status == 201)
            let alle = try lies([String: [Pruefbericht]].self, try await H.curl(u, "/api/v1/titel/\(tid)/pruefberichte"))["eintraege"] ?? []
            #expect(alle.count == 2 && alle[0].ergebnis == .abweichungen && alle[1].geraet.modell == "Apple TV 4K (2. Generation)")
            let gefiltert = try lies([String: [Pruefbericht]].self,
                                     try await H.curl(u, "/api/v1/titel/\(tid)/pruefberichte?modell=Apple%20TV%204K%20(2.%20Generation)"))["eintraege"]
            #expect(gefiltert?.count == 1)
            let neu = try lies(Titel.self, try await H.curl(u, "/api/v1/titel/\(tid)"))
            #expect(neu.letztePruefung == PruefungKurz(berichtId: b.id!, dateiId: did, geprueftAm: "2026-11-09T08:00:00Z",
                                                       modell: "Apple TV 4K (3. Generation)", ergebnis: .abweichungen))

            // Regeln: 400
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte", Self.text(did, menues: "bestanden")).status == 400)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte", Self.text(did, ergebnis: "abweichungen")).status == 400)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte",
                               Self.text(did, abweichungen: #"[{"merkmal":"x","soll":1,"ist":2}]"#)).status == 400)
            #expect(try await senden(u, "PUT", "/api/v1/titel/\(tid)/pruefberichte", Self.text("dat-999")).status == 400)
            #expect(try await senden(u, "PUT", "/api/v1/titel/tit-999/pruefberichte", Self.text(did)).status == 404)
        }
    }
}
