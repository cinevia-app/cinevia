import FilmhortMCP
import FilmhortProtokoll
import Foundation
import SocketHTTP
import Testing
@testable import filmhort_umwandler

private let ffmpeg = Unterprozess.suchen("ffmpeg")
private let ffprobe = Unterprozess.suchen("ffprobe")
private let x264 = ffmpeg.map(Werkzeuge.hatX264) ?? false

/// Ein 2048-Byte-Pack (MPEG-2) mit einem PES; `unterstrom` fuer private stream 1 (0x20+n Untertitel, 0x80+n AC-3).
func pack(_ id: UInt8, pts: Int64?, unterstrom: UInt8? = nil, fuellung: UInt8 = 0x55) -> [UInt8] {
    var p: [UInt8] = [0, 0, 1, 0xBA, 0x44, 0, 4, 0, 4, 1, 0x01, 0x89, 0xC3, 0xF8]
    var pes: [UInt8] = [0x81, pts == nil ? 0 : 0x80, pts == nil ? 0 : 5]
    if let pts {
        pes += [0x21 | UInt8((pts >> 29) & 0x0E), UInt8((pts >> 22) & 0xFF), UInt8((pts >> 14) & 0xFE) | 1,
                UInt8((pts >> 7) & 0xFF), UInt8((pts << 1) & 0xFE) | 1]
    }
    if let unterstrom { pes.append(unterstrom) }
    let laenge = 2048 - p.count - 6
    pes += [UInt8](repeating: fuellung, count: laenge - pes.count)
    p += [0, 0, 1, id, UInt8(laenge >> 8), UInt8(laenge & 0xFF)] + pes
    return p
}

@Suite("Umwandler: video_umwandeln", .serialized, .timeLimit(.minutes(5)))
struct VideoumwandlungTests {
    static func auftrag(_ parameter: [String: JSONWert], id: String = "auf-1") -> Auftrag {
        Auftrag(id: id, art: .videoUmwandeln, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                ziel: Umwandlungsziel(container: .mkv, video: .h264), parameter: parameter, angelegtAm: "2026-11-09T12:00:00Z")
    }

    static func abschnitte(_ a: [(Int, Int, Double)]) -> JSONWert {
        .liste(a.map { .objekt(["von": .ganz($0.0), "bis": .ganz($0.1), "start": .zahl($0.2)]) })
    }

    // MARK: Einheiten

    @Test func plan() throws {
        var p: [String: JSONWert] = ["abschnitte": Self.abschnitte([(0, 2048, 0), (2048, 4096, 300), (4096, 6144, 600)]), "dauer": .zahl(800),
                                     "ton": .liste([.objekt(["strom": .ganz(0x80), "codec": .text("ac3"), "sprache": .text("deu")]),
                                                    .objekt(["strom": .ganz(0xA0), "codec": .text("pcm")])]),
                                     "untertitel": .liste([.objekt(["strom": .ganz(0x21), "sprache": .text("eng"), "erzwungen": .bool(true)])]),
                                     "norm": .text("ntsc"), "bild": .text("weicher_pulldown")]
        var plan = try Videoumwandlung.Plan(Self.auftrag(p))
        #expect(plan.ziel == 800 && plan.crf == 18 && plan.hoehe == 480)
        #expect(plan.zuRechnen.map(\.nummer) == [0, 1, 2] && plan.zuRechnen.allSatisfy { $0.laenge == nil })
        #expect(plan.untertitel == [.init(strom: 0x21, codec: "", sprache: "eng", erzwungen: true)])
        p["nur_sekunden"] = .ganz(400)
        plan = try Videoumwandlung.Plan(Self.auftrag(p))
        #expect(plan.zuRechnen.map(\.nummer) == [0, 1] && plan.zuRechnen.last?.laenge == 100)

        let args = Videoumwandlung.abschnittArgumente(plan, eingabe: "e.vob", ausgabe: "a.mkv", laenge: 100, bild: .keiner)
        let text = args.joined(separator: " ")
        #expect(text.contains("-map 0:v:0 -map 0:i:0x80 -map 0:i:0xa0"))
        #expect(text.contains("-c:v libx264 -profile:v high") && text.contains("-vf fps=24000/1001,setfield=prog"))
        // kopierter Ton mit setts (Zeitstempel gerade), FLAC ohne; ohne Schnitt -t
        #expect(text.contains("-c:a:0 copy -bsf:a:0 setts=ts=if(eq(PTS\\,NEXT_PTS)\\,PTS-DURATION\\,PTS) -c:a:1 flac -t 100.000") && args.last == "a.mkv", "\(text)")
        let mitSchnitt = Videoumwandlung.abschnittArgumente(plan, eingabe: "e.vob", ausgabe: "a.mkv", laenge: 100, bild: .keiner,
                                                            schnitt: (von: 1.2, bis: 301.2), tonZeiten: false).joined(separator: " ")
        #expect(mitSchnitt.contains("-copyts") && mitSchnitt.contains("-ss 1.200000 -copypriorss 0 -to 301.200000")
                && !mitSchnitt.contains("-t 100") && !mitSchnitt.contains("setts"), "\(mitSchnitt)")
        p["bild"] = .text("zeilensprung")
        let z = Videoumwandlung.abschnittArgumente(try Videoumwandlung.Plan(Self.auftrag(p)), eingabe: "e", ausgabe: "a", laenge: nil, bild: .deinterlace)
        #expect(z.joined(separator: " ").contains("bwdif=mode=send_frame:deint=interlaced,setfield=prog") && !z.contains("-t"))

        #expect(throws: DienstFehler.self) { try Videoumwandlung.Plan(Self.auftrag(["dauer": .zahl(10)])) }
    }

    @Test func packsLesen() {
        let v = Videoumwandlung.packLesen(pack(0xE0, pts: 0x1_2345_6789))
        #expect(v?.pts == 0x1_2345_6789 && v?.untertitel == nil)
        #expect(Videoumwandlung.packLesen(pack(0xBD, pts: 9000, unterstrom: 0x23))?.untertitel == 0x23)
        #expect(Videoumwandlung.packLesen(pack(0xBD, pts: 9000, unterstrom: 0x80))?.untertitel == nil)
        let ohne = Videoumwandlung.packLesen(pack(0xBD, pts: nil, unterstrom: 0x21))
        #expect(ohne?.pts == nil && ohne?.untertitel == 0x21)
        #expect(Videoumwandlung.packLesen([UInt8](repeating: 0, count: 2048)) == nil)
    }

    /// Untertitel-Packs je Unterstrom heraus, Zeitpunkte nur fuer Packs mit PTS (Beginn eines Bildes);
    /// ffmpeg liest die daraus gebaute `.idx`/`.sub` mit den richtigen Zeiten.
    @Test func untertitelZerlegen() async throws {
        try await DienstTests.mitOrdner { v in
            let vob = v + "/t.vob"
            let packs = [pack(0xE0, pts: 9000), pack(0xBD, pts: 9500, unterstrom: 0x80), pack(0xBD, pts: 99000, unterstrom: 0x21),
                         pack(0xBD, pts: nil, unterstrom: 0x21, fuellung: 0x66), pack(0xBD, pts: 189_000, unterstrom: 0x22),
                         pack(0xBD, pts: 279_000, unterstrom: 0x21)]
            try Data(packs.flatMap { $0 }).write(to: URL(fileURLWithPath: vob))
            let z = try Videoumwandlung.zerlegen(vob, ordner: v)
            #expect(z.nullpunkt == 9000)
            #expect(z.stroeme[0x21]?.eintraege == [[0, 99000], [4096, 279_000]] && z.stroeme[0x22]?.eintraege == [[0, 189_000]])
            let sub = try Data(contentsOf: URL(fileURLWithPath: v + "/sub-33.sub"))
            #expect(sub.count == 3 * 2048 && Array(sub[2048..<4096]) == packs[3])

            var plan = try Videoumwandlung.Plan(Self.auftrag(["abschnitte": Self.abschnitte([(0, 12288, 0)]), "dauer": .zahl(10)]))
            plan.farbtabelle = (0..<16).map { _ in "ffffff" }
            let idx = Videoumwandlung.idx(plan, strom: 0x21, sprache: "eng", eintraege: [(0, 1.0), (4096, 3.0)])
            #expect(idx.contains("id: en, index: 1\n") && idx.contains("palette: ffffff, ") && idx.contains("timestamp: 00:00:03:000, filepos: 000001000"))
            guard let ffprobe else { return }
            try idx.write(toFile: v + "/sub-33.idx", atomically: true, encoding: .utf8)
            let e = try await Unterprozess(ffprobe, ["-v", "error", "-show_entries", "packet=pts_time", "-of", "csv=p=0", v + "/sub-33.idx"]).lauf()
            #expect(String(decoding: e.stdout, as: UTF8.self).split(separator: "\n") == ["1.000000", "3.000000"], "\(e.fehlertext)")
        }
    }

    @Test func kapitelUndZeit() {
        #expect(Videoumwandlung.zeitstempel(3725.5) == "01:02:05:500")
        let k = Videoumwandlung.kapiteldatei([0, 100, 250], bis: 200)
        #expect(k == ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=100000\ntitle=Kapitel 1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=100000\nEND=200000\ntitle=Kapitel 2\n")
    }

    // MARK: Selbstpruefung

    /// framecrc-Ausgabe lesen; 0,24 s Luecke im Bild und doppelter Ton-Zeitstempel an der Fuge bei 4 s,
    /// ein zu dichter Tonrahmen bei 0,6 s (Quelle, nur Hinweis).
    @Test func selbstpruefungEinheiten() {
        var z = ["#tb 0: 1/1000", "#media_type 0: video", "#codec_id 0: h264", "#tb 1: 1/1000", "#media_type 1: audio", "#codec_id 1: ac3"]
        for k in 0..<200 { z.append("0, \(k * 40), \(k * 40 + (k >= 100 ? 240 : 0)), 40, 1000, 0x1") }
        var t = 0
        for k in 0..<250 {
            z.append("1, \(t), \(t), 32, 384, 0x2")
            t += k == 124 ? 0 : (k == 20 ? 16 : 32)
        }
        let stroeme = Selbstpruefung.lesen(Data(z.joined(separator: "\n").utf8))
        #expect(stroeme.map(\.video) == [true, false] && stroeme.map(\.pakete.count) == [200, 250])
        #expect(stroeme[0].pakete[1] == Selbstpruefung.Paket(pts: 0.04, dauer: 0.04))
        let r = Selbstpruefung.pruefen(stroeme, soll: 8, fugen: [4])
        #expect(r.bilder == 200 && abs(r.dauer - 8.24) < 1e-9)
        #expect(r.befunde.map(\.art) == ["dauer", "luecke", "doppelt"], "\(r.befunde.map(\.text))")
        #expect(r.befunde[1].fuge == 1 && r.befunde[1].spur == "Bild" && abs((r.befunde[1].wert ?? 0) - 0.28) < 1e-9)
        #expect(r.befunde[2].spur == "Ton 1" && r.befunde[2].fuge == 1, "\(r.befunde[2])")
        #expect(r.hinweise.count == 1 && r.hinweise[0].contains("zu dicht"), "\(r.hinweise)")
        // ohne Luecke: 200 Bilder in 8 s, keine Befunde; 3 Bilder zu wenig bei einer Fuge sind zu viel
        let gut = Selbstpruefung.lesen(Data((z.prefix(6) + (0..<200).map { "0, \($0 * 40), \($0 * 40), 40, 1000, 0x1" }).joined(separator: "\n").utf8))
        #expect(Selbstpruefung.pruefen(gut, soll: 8, fugen: [4]).befunde.isEmpty)
        #expect(Selbstpruefung.pruefen(gut, soll: 8.12, fugen: [4]).befunde.map(\.art) == ["dauer", "bilder"])
        let m = Selbstpruefung.meldung(r.befunde)
        #expect(m.code == "ergebnis_unstimmig" && m.text.hasPrefix("Selbstpruefung des Ergebnisses: 3 Befunde: Dauer 8.240 s statt 8.000 s"), "\(m.text)")
        #expect(m.werte["einzelheiten"]?.liste?.count == 3)
        // harte Telecine: an der Fuge bis ein Halbbild (16,7 ms) nur Hinweis, darueber Befund; Ton unberuehrt
        func telecine(_ versatz: Int) -> [Selbstpruefung.Strom] {
            Selbstpruefung.lesen(Data((z.prefix(3) + (0..<240).map { k in let p = k * 42 + (k >= 120 ? versatz : 0); return "0, \(p), \(p), 42, 1000, 0x1" })
                .joined(separator: "\n").utf8))
        }
        let halb = Selbstpruefung.halbbildNTSC
        // 23,976 Bilder/s, in Matroska auf ms gerundet (Median 42 ms): 240 Bilder in 10,01 s, ohne Fuge
        let ntsc = Selbstpruefung.lesen(Data((z.prefix(3) + (0..<240).map { k in
            let p = Int((Double(k) * 1001 / 24).rounded()); return "0, \(p), \(p), 42, 1000, 0x1" }).joined(separator: "\n").utf8))
        #expect(abs(Selbstpruefung.schritt(ntsc[0].pakete) - 0.042) < 1e-9 && Selbstpruefung.bilddauer(ntsc[0].pakete) == 1001.0 / 24000)
        let n = Selbstpruefung.pruefen(ntsc, soll: 10.01, fugen: [])
        #expect(n.befunde.isEmpty && n.bilder == 240, "\(n.befunde.map(\.text))")
        #expect(Selbstpruefung.pruefen(ntsc, soll: 10.0, fugen: []).befunde.isEmpty)
        #expect(Selbstpruefung.bilddauer(gut[0].pakete) == 0.04)
        let acht = Selbstpruefung.pruefen(telecine(8), soll: 10.088, fugen: [5.04], bildFuge: halb)
        #expect(acht.befunde.isEmpty && acht.hinweise.first?.hasPrefix("Telecine: Fuge 1") == true, "\(acht)")
        #expect(Selbstpruefung.pruefen(telecine(8), soll: 10.088, fugen: [5.04]).befunde.map(\.art) == ["luecke"])
        #expect(Selbstpruefung.pruefen(telecine(-8), soll: 10.072, fugen: [5.04], bildFuge: halb).befunde.isEmpty)
        #expect(Selbstpruefung.pruefen(telecine(20), soll: 10.1, fugen: [5.04], bildFuge: halb).befunde.map(\.art) == ["luecke"])
    }

    /// Zwei Abschnitte zu je 4 s, wie vor Server-Sitzung 16 mit der Dateilaenge (4,24 s) als Abstand
    /// aneinandergehaengt: die Selbstpruefung findet Dauer, Bilderzahl passt, Luecke in Bild und Ton an
    /// Fuge 1. Mit dem richtigen Abstand nichts.
    @Test(.enabled(if: x264))
    func selbstpruefungKaputteFuge() async throws {
        try await DienstTests.mitOrdner { v in
            for k in 0..<2 {
                let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=25", "-f", "lavfi",
                                                         "-i", "sine=frequency=\(440 + 220 * k):sample_rate=48000", "-t", "4", "-c:v", "libx264", "-preset", "veryfast",
                                                         "-c:a", "ac3", "-af", "atrim=end_sample=191744", "-f", "matroska", v + "/teil-\(k).mkv"]).lauf()
                #expect(e.status == 0, "\(e.fehlertext)")
            }
            for (name, abstand) in [("gut", 4.0), ("kaputt", 4.24)] {
                try "ffconcat version 1.0\nfile 'teil-0.mkv'\nduration \(abstand)\nfile 'teil-1.mkv'\nduration 4\n"
                    .write(toFile: v + "/liste.txt", atomically: true, encoding: .utf8)
                let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", v + "/liste.txt", "-c", "copy",
                                                         "-f", "matroska", v + "/\(name).mkv"]).lauf()
                #expect(e.status == 0, "\(e.fehlertext)")
            }
            let gut = try await Selbstpruefung.ausfuehren(ffmpeg: ffmpeg!, pfad: v + "/gut.mkv", soll: 8, fugen: [4], ordner: v)
            #expect(gut.befunde.isEmpty && gut.bilder == 200, "\(gut)")
            let r = try await Selbstpruefung.ausfuehren(ffmpeg: ffmpeg!, pfad: v + "/kaputt.mkv", soll: 8, fugen: [4.24], ordner: v)
            #expect(r.befunde.contains { $0.art == "dauer" }, "\(r.befunde.map(\.text))")
            #expect(r.befunde.contains { $0.art == "luecke" && $0.spur == "Bild" && $0.fuge == 1 }, "\(r.befunde.map(\.text))")
            #expect(r.befunde.contains { $0.art == "luecke" && $0.spur == "Ton 1" && $0.fuge == 1 }, "\(r.befunde.map(\.text))")
            #expect(!FileManager.default.fileExists(atPath: v + "/pakete.framecrc"))
        }
    }

    // MARK: Ablauf gegen die Attrappe

    /// 8 s MPEG-2 mit AC-3 als DVD-Programmstrom, in zwei Abschnitten (Grenze an einem Pack).
    /// Ton in den Testquellen 256 Abtastwerte (Vorlauf des AC-3-Encoders) kuerzer als das Bild (`atrim`): ffmpeg 9.1
    /// fuellt sonst am Ende einen Rahmen mehr auf, das gab doppelte Ton-Zeitstempel an den Fugen (Server-Sitzung 78).
    static func dvdStrom(_ ziel: String) async throws -> (Data, [(Int, Int, Double)]) {
        let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-f", "lavfi",
                                                 "-i", "sine=frequency=440:sample_rate=48000", "-t", "8", "-c:v", "mpeg2video", "-g", "12", "-b:v", "3M",
                                                 "-aspect", "16:9", "-c:a", "ac3", "-af", "atrim=end_sample=383744", "-f", "dvd", ziel]).lauf()
        #expect(e.status == 0, "\(e.fehlertext)")
        let d = try Data(contentsOf: URL(fileURLWithPath: ziel))
        let mitte = d.count / 2 / 2048 * 2048
        return (d, [(0, mitte, 0), (mitte, d.count, 4)])
    }

    /// Zwei Programmstroeme zu je 4 s hintereinander: die zweite Zelle hat ihren eigenen Zeitnullpunkt
    /// (der PTS springt um 4 s zurueck). Abschnitte bei drei Vierteln, der Sprung liegt im ersten.
    static func dvdStromMitSprung(_ ordner: String) async throws -> (Data, [(Int, Int, Double)]) {
        var d = Data()
        for k in 0..<2 {
            let ziel = ordner + "/zelle-\(k).vob"
            let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=720x576:rate=25", "-f", "lavfi",
                                                     "-i", "sine=frequency=\(440 + 220 * k):sample_rate=48000", "-t", "4", "-c:v", "mpeg2video", "-g", "12",
                                                     "-b:v", "3M", "-aspect", "16:9", "-c:a", "ac3", "-af", "atrim=end_sample=191744", "-f", "dvd", ziel]).lauf()
            #expect(e.status == 0, "\(e.fehlertext)")
            d += try Data(contentsOf: URL(fileURLWithPath: ziel))
        }
        let teil = d.count * 3 / 4 / 2048 * 2048
        return (d, [(0, teil, 0), (teil, d.count, 6)])
    }

    /// Ohne Glaetten springt der Video-PTS zurueck; danach steigt er ueber den Sprung hinweg weiter, der
    /// erste Bild-PTS der zweiten Zelle liegt eine Bilddauer (40 ms) nach dem letzten der ersten.
    @Test(.enabled(if: ffmpeg != nil))
    func zeitachseUeberZellen() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, _) = try await Self.dvdStromMitSprung(v)
            try daten.write(to: URL(fileURLWithPath: v + "/titel.vob"))
            func videoPTS() throws -> [Int64] {
                let b = [UInt8](try Data(contentsOf: URL(fileURLWithPath: v + "/titel.vob")))
                return (0..<(b.count / 2048)).compactMap { Videoumwandlung.videoPTS(Array(b[($0 * 2048)..<($0 * 2048 + 2048)])) }
            }
            let vorher = try videoPTS()
            #expect(zip(vorher, vorher.dropFirst()).contains { $1 < $0 - 90_000 })
            let s = try Videoumwandlung.zeitachseGlaetten(v + "/titel.vob")
            #expect(s.count == 1 && (s.first?.versatz ?? 0) > 3 * 90_000, "\(s)")
            let nachher = try videoPTS()
            #expect(!zip(nachher, nachher.dropFirst()).contains { $1 < $0 - 90_000 || $1 > $0 + 90_000 }, "\(nachher)")
            // zweites Glaetten findet nichts mehr, die Datei bleibt gleich
            let einmal = try Data(contentsOf: URL(fileURLWithPath: v + "/titel.vob"))
            #expect(try Videoumwandlung.zeitachseGlaetten(v + "/titel.vob").isEmpty)
            #expect(try Data(contentsOf: URL(fileURLWithPath: v + "/titel.vob")) == einmal && einmal.count == daten.count)
            // ffmpeg liest die geglaettete Datei mit 200 Bildern ohne Sprung
            let p = try await Unterprozess(ffprobe!, ["-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0",
                                                      v + "/titel.vob"]).lauf()
            let zeiten = String(decoding: p.stdout, as: UTF8.self).split(separator: "\n").compactMap { Double($0) }.sorted()
            #expect(zeiten.count == 200 && zip(zeiten, zeiten.dropFirst()).allSatisfy { abs($1 - $0 - 0.04) < 0.002 }, "\(zeiten.count)")
        }
    }

    /// Ganzer Auftrag ueber die Zelle mit eigenem Nullpunkt: Schnitt am Zeitstempel statt am Byte,
    /// 200 Bilder ohne Luecke, 8 s.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func umwandelnUeberZeitsprung() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.dvdStromMitSprung(v)
            let x = Attrappe(auftrag: Self.videoAuftrag(ab), datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fertig, "\(x.meldungen)")
            let texte = x.meldungen.compactMap(\.meldung) + zeilen.alle
            #expect(texte.contains { $0.contains("1 Zeitsprung weitergezaehlt") } && !texte.contains { $0.contains("Schnitt am Byte") }, "\(texte)")
            try #require(x.hochgeladen).write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            let fugen = try await Self.fugen(v + "/hoch.mkv")
            #expect(fugen.bilder == 200 && fugen.auffaellig.isEmpty, "\(fugen)")
            let f = try await Unterprozess(ffprobe!, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", v + "/hoch.mkv"]).lauf()
            #expect(abs((Double(String(decoding: f.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) - 8) < 0.1)
        }
    }

    /// Bilder und Auffaelligkeiten an den Fugen (wie pruefen/werkzeuge/fugen.py): Abstaende der Pakete
    /// von Bild und erster Tonspur, die nicht der Dauer entsprechen, und Meldungen beim Dekodieren.
    static func fugen(_ pfad: String) async throws -> (bilder: Int, auffaellig: [String]) {
        func pakete(_ spur: String) async throws -> [(Double, Double)] {
            let e = try await Unterprozess(ffprobe!, ["-v", "error", "-select_streams", spur, "-show_entries", "packet=pts_time,duration_time",
                                                      "-of", "csv=p=0", pfad]).lauf()
            return String(decoding: e.stdout, as: UTF8.self).split(separator: "\n").compactMap { z in
                let t = z.split(separator: ",").compactMap { Double($0) }
                return t.count == 2 ? (t[0], t[1]) : nil
            }.sorted { $0.0 < $1.0 }
        }
        var auffaellig: [String] = []
        for (name, spur) in [("Bild", "v:0"), ("Ton", "a:0")] {
            let p = try await pakete(spur)
            guard let schritt = p.map(\.1).sorted().dropFirst(p.count / 2).first else { auffaellig.append("\(name): leer"); continue }
            for (a, b) in zip(p, p.dropFirst()) where abs(b.0 - a.0 - schritt) > 0.002 {
                auffaellig.append("\(name) \(a.0) -> \(b.0)")
            }
        }
        let d = try await Unterprozess(ffmpeg!, ["-nostdin", "-hide_banner", "-v", "warning", "-i", pfad, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"]).lauf()
        // ffmpeg 9.1 warnt beim Dekodieren nach null ueber verworfene DURATION-Metadaten: harmlos
        auffaellig += d.fehlertext.split(separator: "\n").filter { !$0.contains("Discarding stream metadata") }.map { "ffmpeg: \($0)" }
        return (try await pakete("v:0").count, auffaellig)
    }

    static func videoAuftrag(_ abschnitte: [(Int, Int, Double)]) -> Auftrag {
        auftrag(["dvd_titel": .ganz(2), "abschnitte": Self.abschnitte(abschnitte), "dauer": .zahl(8), "seitenverhaeltnis": .text("16:9"),
                 "bild": .text("progressiv"), "preset": .text("veryfast"), "crf": .ganz(30),
                 "ton": .liste([.objekt(["strom": .ganz(0x80), "codec": .text("ac3"), "sprache": .text("deu")])]),
                 "kapitel": .liste([.zahl(0), .zahl(5)])])
    }

    /// Harte Telecine (Server-Sitzung 19): 10 s NTSC-Film (240 Bilder, 23,976/s) mit eingebrannten
    /// 3:2-Halbbildern als 29,97i (300 Bilder), als Zeilensprung gekennzeichnet, in zwei Abschnitten.
    /// Wie `pruefen/werkzeuge/dvd.py --hart-telecine`, aber nur der Programmstrom.
    static func telecineStrom(_ ziel: String, quelle: String = "testsrc2=size=720x480:rate=24000/1001",
                              filter: String = "telecine=first_field=top:pattern=23,setfield=tff") async throws -> (Data, [(Int, Int, Double)]) {
        let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", quelle, "-f", "lavfi",
                                                 "-i", "sine=frequency=440:sample_rate=48000", "-t", "10", "-vf", filter,
                                                 "-c:v", "mpeg2video", "-flags", "+ilme+ildct", "-alternate_scan", "1", "-g", "15", "-b:v", "6M",
                                                 "-aspect", "16:9", "-c:a", "ac3", "-f", "dvd", ziel]).lauf()
        #expect(e.status == 0, "\(e.fehlertext)")
        let d = try Data(contentsOf: URL(fileURLWithPath: ziel))
        let mitte = d.count / 2 / 2048 * 2048
        return (d, [(0, mitte, 0), (mitte, d.count, 5)])
    }

    @Test func bildfilterAusIdet() {
        func idet(_ tff: Int, _ voll: Int, wiederholt: Int, neither: Int) -> String {
            """
            [Parsed_idet_0 @ 0x1] Repeated Fields: Neither:     0 Top:     0 Bottom:     0
            [Parsed_idet_0 @ 0x1] Multi frame detection: TFF:     0 BFF:     0 Progressive:     0 Undetermined:     0
            [Parsed_idet_0 @ 0x2] Repeated Fields: Neither: \(neither) Top: \(wiederholt / 2) Bottom: \(wiederholt - wiederholt / 2)
            [Parsed_idet_0 @ 0x2] Single frame detection: TFF:   268 BFF:    21 Progressive:    11 Undetermined:     0
            [Parsed_idet_0 @ 0x2] Multi frame detection: TFF: \(tff) BFF:     0 Progressive: \(voll) Undetermined:     0
            """
        }
        // NTSC hart telecint: alle Bilder "Halbbild", 2 von 5 mit wiederholtem Halbbild
        let (t, text) = Videoumwandlung.bildfilter(idet: idet(1500, 0, wiederholt: 600, neither: 900))
        #expect(t == .telecine && text == "idet: 600 von 1500 Bildern mit wiederholtem Halbbild", "\(text)")
        // echter Zeilensprung (Fernsehen): keine Wiederholung
        #expect(Videoumwandlung.bildfilter(idet: idet(1400, 100, wiederholt: 3, neither: 1497)).0 == .deinterlace)
        // PAL-Film mit Kennzeichen (Gattaca): Vollbilder ueberwiegen
        #expect(Videoumwandlung.bildfilter(idet: idet(55, 1445, wiederholt: 10, neither: 1490)) == (.keiner, "idet: 55 Halbbild-, 1445 Vollbilder"))
        // Telecine gemischt mit Video (Abspann): ab 20 % wiederholter Halbbilder
        #expect(Videoumwandlung.bildfilter(idet: idet(1500, 0, wiederholt: 299, neither: 1201)).0 == .deinterlace)
        #expect(Videoumwandlung.bildfilter(idet: idet(1500, 0, wiederholt: 300, neither: 1200)).0 == .telecine)
        #expect(Videoumwandlung.bildfilter(idet: "kaputt").0 == .deinterlace)
        #expect(Videoumwandlung.Bildfilter.telecine.filter == "fieldmatch=combmatch=full,bwdif=mode=send_frame:deint=interlaced,decimate,setfield=prog")
    }

    /// Ganzer Auftrag ueber harte Telecine: `idet` erkennt das Muster, `fieldmatch,decimate` gibt die 240
    /// Filmbilder mit 23,976/s zurueck (Deinterlacing gaebe 300 Bilder mit Ruckeln), ohne wiederholte
    /// Halbbilder; die Selbstpruefung ist zufrieden (Dauer 10,01 s).
    @Test(.enabled(if: x264 && ffprobe != nil))
    func umwandelnHarteTelecine() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.telecineStrom(v + "/titel.vob")
            var a = Self.videoAuftrag(ab)
            a.parameter?["bild"] = .text("zeilensprung")
            a.parameter?["dauer"] = .zahl(10.01)
            a.parameter?["seitenverhaeltnis"] = .text("16:9")
            let x = Attrappe(auftrag: a, datei: DienstTests.datei("Filme/Film (1999).iso", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fertig, "\(x.meldungen.map { $0.meldung ?? "" })")
            let texte = x.meldungen.compactMap(\.meldung) + zeilen.alle
            #expect(texte.contains { $0.contains("harte Telecine (idet: ") && $0.contains("fieldmatch,decimate") }, "\(texte)")
            try #require(x.hochgeladen).write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            let fugen = try await Self.fugen(v + "/hoch.mkv")
            // an der Fuge (5 s) liegt das Filmbild auf einem Halbbild der Quelle: hoechstens ein Bildabstand
            // weicht um bis zu 16,7 ms ab, der Ton nicht; die Selbstpruefung nennt es im Log
            #expect(abs(fugen.bilder - 240) <= 1 && fugen.auffaellig.count <= 1 && fugen.auffaellig.allSatisfy { a in
                let t = a.split(separator: " ").compactMap { Double($0) }
                return a.hasPrefix("Bild ") && t.count == 2 && abs(t[0] - 5) < 0.2 && abs(t[1] - t[0] - 1001.0 / 24000) <= Selbstpruefung.halbbildNTSC + 0.002
            }, "\(fugen)")
            #expect(fugen.auffaellig.isEmpty || texte.contains { $0.contains("Telecine: Fuge 1") }, "\(texte)")
            let f = try await Unterprozess(ffprobe!, ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=avg_frame_rate:format=duration",
                                                      "-of", "csv=p=0", v + "/hoch.mkv"]).lauf()
            let aus = String(decoding: f.stdout, as: UTF8.self)
            #expect(aus.contains("24000/1001"), "\(aus)")
            // keine eingebrannten Halbbilder mehr
            let i = try await Unterprozess(ffmpeg!, ["-nostdin", "-hide_banner", "-nostats", "-i", v + "/hoch.mkv", "-map", "0:v:0", "-vf", "idet",
                                                     "-f", "null", "-"]).lauf()
            #expect(Videoumwandlung.bildfilter(idet: i.fehlertext).0 != .telecine, "\(i.fehlertext.suffix(300))")
        }
    }

    @Test func sollDauerGegenIFO() {
        #expect(Videoumwandlung.sollDauer(ifo: 5738.2, strom: 5738.12) == (5738.2, nil))
        // 1 % ist die Grenze: bis dahin die IFO (Luecken an Fugen fallen so weiter auf)
        #expect(Videoumwandlung.sollDauer(ifo: 100, strom: 101).1 == nil)
        let (s, h) = Videoumwandlung.sollDauer(ifo: 12, strom: 10)
        #expect(s == 10 && h == "Dauer der IFO 12.000 s weicht um 16.7 % vom Strom (10.000 s) ab; Selbstpruefung gegen den Strom", "\(String(describing: h))")
        #expect(Videoumwandlung.sollDauer(ifo: 0, strom: 10).0 == 10 && Videoumwandlung.sollDauer(ifo: 10, strom: 0) == (10, nil))
    }

    /// Falsche IFO-Dauer (Auftrag 13 Schritt 5): die Standard-Test-DVD aus `dvd.py --falsche-ifo-dauer`
    /// (250 Bilder, 10 s; die IFO sagt 12 s, der Server schickt `dauer: 12`). Der Auftrag wird fertig, die
    /// Selbstpruefung prueft gegen den Strom und das Log sagt es; mit 10,05 s (0,5 %) gilt die IFO ohne Hinweis.
    @Test(.enabled(if: x264 && ffprobe != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
    func falscheIFODauer() async throws {
        try await DienstTests.mitOrdner { v in
            let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", wurzel + "/pruefen/werkzeuge/dvd.py", "--falsche-ifo-dauer", v + "/dvd"]
            var umgebung = ProcessInfo.processInfo.environment
            umgebung["PATH"] = URL(fileURLWithPath: ffmpeg!).deletingLastPathComponent().path + ":/usr/bin:/bin"
            p.environment = umgebung
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            let daten = try Data(contentsOf: URL(fileURLWithPath: v + "/dvd/dvd-pal-falsche-ifo-dauer/VIDEO_TS/VTS_01_1.VOB"))
            let mitte = daten.count / 2 / 2048 * 2048
            for (ifo, hinweis) in [(12.0, true), (10.05, false)] {
                var a = Self.videoAuftrag([(0, mitte, 0), (mitte, daten.count, 5)])
                a.id = ifo == 12 ? "auf-1" : "auf-2"
                a.parameter?["dauer"] = .zahl(ifo)
                a.parameter?["kapitel"] = .liste([.zahl(0), .zahl(6)])
                let x = Attrappe(auftrag: a, datei: DienstTests.datei("Filme/Test (2026).iso", groesse: Int64(daten.count)), original: Data())
                x.titelstrom = daten
                let zeilen = Merkliste()
                try FileManager.default.createDirectory(atPath: v + "/\(a.id)/arbeit", withIntermediateDirectories: true)
                try await DienstTests.mitServer(x) { url in
                    var d = try DienstTests.dienst(url, v + "/\(a.id)", Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true))
                    d.protokoll = { zeilen.dazu($0) }
                    try await d.lauf(einmal: true)
                }
                #expect(x.meldungen.last?.status == .fertig, "\(ifo): \(x.meldungen.map { $0.meldung ?? "" })")
                let texte = zeilen.alle
                #expect(texte.contains { $0.contains("Dauer der IFO 12.000 s weicht um 16.") && $0.contains("Selbstpruefung gegen den Strom") } == hinweis, "\(texte)")
                #expect(texte.contains { $0.contains("Selbstpruefung: 250 Bilder") }, "\(texte)")
            }
        }
    }

    /// Ohne Mount: Abschnitte als Byte-Bereiche des Titelstroms, Ergebnis hochladen; H.264 mit Ton,
    /// Sprache und Kapiteln, Arbeitsordner danach leer.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func umwandelnInAbschnitten() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.dvdStrom(v + "/titel.vob")
            let x = Attrappe(auftrag: Self.videoAuftrag(ab), datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true)).lauf(einmal: true)
            }
            let k = try #require(x.abholungen.first?["kann"] as? [String: [String]])
            #expect(k["arten"]?.contains("video_umwandeln") == true && k["video"] == ["h264"])
            // mit Ueberlappung (4 MiB): bei 8 s Teststrom laedt jeder Abschnitt die ganze Datei
            #expect(x.bereiche == ["bytes=0-\(daten.count - 1)", "bytes=0-\(daten.count - 1)"] && x.streamAbrufe == 0, "\(x.bereiche)")
            #expect(x.meldungen.last?.status == .fertig, "\(x.meldungen)")
            let hoch = try #require(x.hochgeladen)
            try hoch.write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            let s = try await DienstTests.probe(v + "/hoch.mkv")
            #expect(s.map { $0["codec_name"] as? String } == ["h264", "ac3"])
            #expect(s.first?["profile"] as? String == "High" && s.first?["display_aspect_ratio"] as? String == "16:9")
            #expect((s.last?["tags"] as? [String: Any])?["language"] as? String == "deu")
            let f = try await Unterprozess(ffprobe!, ["-v", "error", "-show_entries", "format=duration:chapter=start_time", "-of", "csv=p=0", v + "/hoch.mkv"]).lauf()
            let werte = String(decoding: f.stdout, as: UTF8.self).split(separator: "\n").compactMap { Double($0) }
            #expect(werte.count == 3 && werte[0] == 0 && werte[1] == 5 && abs(werte[2] - 8) < 0.1, "\(String(decoding: f.stdout, as: UTF8.self))")
            // Fuge bei 4 s: alle 200 Bilder im Abstand 40 ms, Ton im Abstand 32 ms ohne doppelte Zeitstempel,
            // Dekodieren ohne Meldung (Befund am Pi: 0,24 s Luecke und doppelter Ton-Zeitstempel je Fuge)
            let fugen = try await Self.fugen(v + "/hoch.mkv")
            #expect(fugen.bilder == 200 && fugen.auffaellig.isEmpty, "\(fugen)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Original in Bewegung (Server-Sitzung 41): `503 datei_in_bewegung` mit `Retry-After` wartet curl ab und laedt
    /// weiter (fertig, ein Abruf mehr); `404` (geloescht) beendet den Auftrag als `fehler` mit `datei_fehlt`, der
    /// Arbeitsordner wird leer.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func originalInBewegung() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.dvdStrom(v + "/titel.vob")
            for (fall, antwort) in [("503", HTTPAntwort(status: 503, kopf: [("Retry-After", "1"), ("Content-Type", "application/problem+json")],
                                                         inhalt: .daten(Data(#"{"status":503,"code":"datei_in_bewegung","detail_code":"datei_in_bewegung"}"#.utf8)))),
                                    ("404", Attrappe.problem(404, "Datei dat-1 fehlt"))] {
                let x = Attrappe(auftrag: Self.videoAuftrag(ab), datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
                x.titelstrom = daten
                x.titelstromAnders = { n in n == 2 ? antwort : nil }
                try FileManager.default.createDirectory(atPath: v + "/\(fall)/arbeit", withIntermediateDirectories: true)
                try await DienstTests.mitServer(x) { url in
                    try await DienstTests.dienst(url, v + "/\(fall)", Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true)).lauf(einmal: true)
                }
                let letzte = x.meldungen.last
                if fall == "503" {
                    #expect(letzte?.status == .fertig && x.bereiche.count == 3, "\(fall): \(x.bereiche), \(x.meldungen.map { $0.meldung ?? "" })")
                } else {
                    #expect(letzte?.status == .fehler && letzte?.meldungCode == "datei_fehlt", "\(fall): \(String(describing: letzte))")
                    #expect(x.hochgeladen == nil)
                }
                #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/\(fall)/arbeit")) ?? []).isEmpty, "\(fall)")
            }
        }
    }

    /// `--parallel 2`: beide Abschnitte rechnen zugleich; Ergebnis wie nacheinander (Reihenfolge beim
    /// Zusammenfuegen, Fuge ohne Luecke, Selbstpruefung), Log nennt die Breite.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func umwandelnParallel() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.dvdStrom(v + "/titel.vob")
            let x = Attrappe(auftrag: Self.videoAuftrag(ab), datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true, parallel: 2))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(zeilen.alle.contains { $0.contains("2 Abschnitte, 2 gleichzeitig") }, "\(zeilen.alle)")
            #expect(zeilen.alle.contains { $0.contains("Selbstpruefung: 200 Bilder") }, "\(zeilen.alle)")
            #expect(x.bereiche.count == 2 && x.meldungen.last?.status == .fertig, "\(x.bereiche) \(x.meldungen)")
            // Fortschritt steigt nicht zurueck, auch wenn zwei Abschnitte melden
            let werte = x.meldungen.filter { $0.status == .laeuft }.compactMap(\.fortschritt)
            #expect(zip(werte, werte.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "\(werte)")
            try #require(x.hochgeladen).write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            let fugen = try await Self.fugen(v + "/hoch.mkv")
            #expect(fugen.bilder == 200 && fugen.auffaellig.isEmpty, "\(fugen)")
        }
    }

    /// Restzeit aus den gemessenen Abschnittszeiten: Rechenzeit je Filmsekunde der fertigen Abschnitte,
    /// geteilt durch die Abschnitte, die zugleich rechnen; vorher aus dem Durchsatz.
    @Test func restzeitAusAbschnitten() {
        let beginn = Date(timeIntervalSince1970: 1000)
        // 10 Abschnitte zu 300 s, 2 gleichzeitig, einer schon aus einem frueheren Lauf fertig
        let s = Videoumwandlung.Abschnittsstand(ziel: 3000, anzahl: 10, parallel: 2, schonFertig: 300, offen: 2700, beginn: beginn)
        #expect(s.restzeit(jetzt: beginn.addingTimeInterval(10)) == nil)
        s.beginne(1, film: 300); s.beginne(2, film: 300)
        s.rechnet(1, 30); s.rechnet(2, 30)
        // parallel: vor dem ersten fertigen Abschnitt keine Schaetzung
        #expect(s.restzeit(jetzt: beginn.addingTimeInterval(20)) == nil)
        #expect(abs(s.stand.anteil - 360.0 / 3000) < 1e-9 && s.stand.laufend == [2, 3])
        // Abschnitt 2 fertig nach 150 s (0,5 s je Filmsekunde); Rest 2400 - 30 = 2370 s Film, 2 zugleich,
        // dazu Abschluss 4 % von 3000 s Film zu 0,5 s durch 2
        let abschluss = Videoumwandlung.Abschnittsstand.abschlussAnteil * 3000 * 0.5 / 2
        s.rechnet(1, 300); s.fertig(1, sekunden: 150)
        #expect(s.restzeit() == Int((2370 * 0.5 / 2 + abschluss).rounded()))
        // zum Schluss rechnet nur noch einer: nicht mehr durch 2
        let t = Videoumwandlung.Abschnittsstand(ziel: 600, anzahl: 2, parallel: 2, schonFertig: 0, offen: 600)
        t.beginne(0, film: 300); t.beginne(1, film: 300)
        t.rechnet(0, 300); t.fertig(0, sekunden: 100)
        t.rechnet(1, 200)
        #expect(t.restzeit() == Int((100.0 / 3 + Videoumwandlung.Abschnittsstand.abschlussAnteil * 600 / 3 / 2).rounded()))
        // nacheinander: Durchsatz seit Beginn, 30 s Film in 20 s, Rest 2670 s -> 1780 s
        let u = Videoumwandlung.Abschnittsstand(ziel: 3000, anzahl: 10, parallel: 1, schonFertig: 300, offen: 2700, beginn: beginn)
        u.beginne(1, film: 300); u.rechnet(1, 30)
        #expect(u.restzeit(jetzt: beginn.addingTimeInterval(20)) == 1780)
    }

    /// `vorschaubild`: Bereich aus `parameter` laden, ein JPEG mit 600 px Breite (16:9 aus dem Strom)
    /// als `image/jpeg` abliefern; kein eigenes `fertig`, kein Rest im Arbeitsordner.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func vorschaubild() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, _) = try await Self.dvdStrom(v + "/titel.vob")
            let a = Auftrag(id: "auf-9", art: .vorschaubild, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                            parameter: ["von": .ganz(2048 * 100), "bis": .ganz(daten.count), "breite": .ganz(600), "sekunde": .zahl(0.8)], angelegtAm: "x")
            let x = Attrappe(auftrag: a, datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: false))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            let k = try #require(x.abholungen.first?["kann"] as? [String: [String]])
            #expect(k["arten"]?.contains("vorschaubild") == true)
            #expect(x.bereiche == ["bytes=\(2048 * 100)-\(daten.count - 1)"], "\(x.bereiche)")
            #expect(zeilen.alle.contains { $0.contains("auf-9: fertig, Vorschaubild") }, "\(zeilen.alle)")
            #expect(!x.meldungen.contains { $0.status == .fertig } && !x.meldungen.contains { $0.status == .fehler }, "\(x.meldungen)")
            let bild = try #require(x.hochgeladen)
            try bild.write(to: URL(fileURLWithPath: v + "/bild.jpg"))
            let s = try await DienstTests.probe(v + "/bild.jpg")
            #expect(s.first?["codec_name"] as? String == "mjpeg" && s.first?["width"] as? Int == 600, "\(s)")
            // Teststrom 16:9 (720x576, SAR 64:45): 600x338
            #expect(s.first?["height"] as? Int == 338, "\(s)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Vorschaubild mit Balken und Schwarzvorspann (Server-Sitzung 23): DVD aus `dvd.py --balken-schwarzvorspann`
    /// (40 s, 8,4 s schwarz, dann 2,39:1 in 16:9 mit 72 Zeilen Balken oben und unten). Die Stellen bei 10 und
    /// 15 % sind schwarz, der Umwandler nimmt 20 %, schneidet auf 720x432 (600x253) und meldet `?sekunde=8.000`.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
        && FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../pruefen/werkzeuge/dvd.py").standardized.path)))
    func vorschaubildOhneBalkenUndSchwarzbild() async throws {
        try await DienstTests.mitOrdner { v in
            let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized.path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", wurzel + "/pruefen/werkzeuge/dvd.py", "--balken-schwarzvorspann", v + "/dvd"]
            var umgebung = ProcessInfo.processInfo.environment
            umgebung["PATH"] = URL(fileURLWithPath: ffmpeg!).deletingLastPathComponent().path + ":/usr/bin:/bin"
            p.environment = umgebung
            let aus = Pipe()
            p.standardOutput = aus
            try p.run()
            let json = aus.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
            let info = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
            let zellen = try #require(info["zellen"] as? [[String: Int]])
            let daten = try Data(contentsOf: URL(fileURLWithPath: v + "/dvd/dvd-pal-balken-schwarzvorspann/VIDEO_TS/VTS_01_1.VOB"))
            // Bereiche wie der Server (Katalog.vorschauParameter): anteilig in der Zelle, 4 MiB, auf 2048 Byte
            let starts = [0.0, 8.4], dauer = 40.0
            let stellen: [JSONWert] = [0.1, 0.15, 0.2, 0.25].map { a in
                let sek = dauer * a
                let i = starts.lastIndex { $0 <= sek } ?? 0
                let erste = zellen[i]["erster_sektor"]! * 2048, letzte = (zellen[i]["letzter_sektor"]! + 1) * 2048
                let naechster = i + 1 < starts.count ? starts[i + 1] : dauer
                var von = erste + Int(Double(letzte - erste) * (sek - starts[i]) / (naechster - starts[i]))
                von -= von % 2048
                let bis = min(daten.count, von + (4 << 20))
                return .objekt(["anteil": .zahl(a), "sekunde": .zahl(sek), "von": .ganz(von), "bis": .ganz(bis)])
            }
            guard case let .objekt(erste) = stellen[0] else { return }
            let a = Auftrag(id: "auf-9", art: .vorschaubild, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                            parameter: ["von": erste["von"]!, "bis": erste["bis"]!, "sekunde": .zahl(4), "breite": .ganz(600),
                                        "stellen": .liste(stellen)], angelegtAm: "x")
            let x = Attrappe(auftrag: a, datei: DienstTests.datei("Filme/Film (2020).iso", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: false))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            // 10 % ist schwarz. Wie viele Bytes der Schwarzvorspann belegt, haengt vom MPEG-2-Encoder ab: ffmpeg 7+
            // laedt bei 15 % noch Schwarz und nimmt 20 % (drei Stellen, die vierte nicht mehr); ffmpeg 6.1 (Ubuntu
            // 24.04) kodiert ihn kleiner, dort trifft das Fenster bei 15 % schon das Bild (zwei Stellen).
            let t = zeilen.alle
            let stelle = x.bereiche.count == 3 ? 20 : 15
            #expect([2, 3].contains(x.bereiche.count), "\(x.bereiche)")
            #expect(t.contains { $0.contains("bei 10 % zu dunkel") } && (stelle == 15 || t.contains { $0.contains("bei 15 % zu dunkel") }), "\(t)")
            #expect(t.contains { $0.contains("Stelle \(stelle) %") && $0.contains("Balken weg (720x576 -> 720x432)") }, "\(t)")
            #expect(x.anfragen.contains("PUT /api/v1/auftraege/auf-9/ergebnis?sekunde=\(stelle == 20 ? "8.000" : "6.000")"), "\(x.anfragen)")
            let bild = try #require(x.hochgeladen)
            try bild.write(to: URL(fileURLWithPath: v + "/bild.jpg"))
            let s = try await DienstTests.probe(v + "/bild.jpg")
            // 720x432 mit SAR 64:45 = 1024x432, auf 600 Breite: 600x253 (gerade: 252 oder 254)
            #expect(s.first?["width"] as? Int == 600 && [252, 254].contains(s.first?["height"] as? Int ?? 0), "\(s)")
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: v + "/arbeit")) ?? []).isEmpty)
        }
    }

    /// Werte aus den ffmpeg-Ausgaben: Groesse des Eingangs, Zuschnitt nur, wenn plausibel.
    @Test func vorschaubildZuschnitt() {
        let e = Vorschaubild.eingangsgroesse("  Stream #0:0[0x1e0]: Video: mpeg2video (Main), yuv420p(tv, top first), 720x576 [SAR 64:45 DAR 16:9], 25 fps")
        #expect(e?.breite == 720 && e?.hoehe == 576)
        func z(_ w: Int, _ h: Int, _ x: Int, _ y: Int) -> Vorschaubild.Zuschnitt? {
            Vorschaubild.zuschnitt(stdout: "frame:9\nlavfi.cropdetect.w=\(w)\nlavfi.cropdetect.h=\(h)\nlavfi.cropdetect.x=\(x)\nlavfi.cropdetect.y=\(y)\n", eingang: e)
        }
        #expect(z(720, 432, 0, 72) == .init(breite: 720, hoehe: 432, x: 0, y: 72))
        #expect(z(704, 576, 8, 0) == .init(breite: 704, hoehe: 576, x: 8, y: 0))   // Pillarbox-Rand
        #expect(z(716, 572, 2, 2) == nil)      // kaum etwas weg
        #expect(z(-718, -574, 720, 576) == nil) // ganz schwarz
        #expect(z(720, 100, 0, 238) == nil)     // weniger als 30 % Hoehe: eher dunkle Szene als Balken
        #expect(z(300, 576, 0, 0) == nil)       // weniger als die halbe Breite
        #expect(Vorschaubild.zuschnitt(stdout: "lavfi.cropdetect.w=720\nlavfi.cropdetect.h=432\nlavfi.cropdetect.x=0\nlavfi.cropdetect.y=72", eingang: nil) == nil)
        // alte Server: nur von/bis
        #expect(Vorschaubild.stellen(["von": .ganz(0), "bis": .ganz(4096), "sekunde": .zahl(3)]) == [.init(anteil: 0.1, sekunde: 3, von: 0, bis: 4096)])
    }

    /// Abbruch waehrend des zweiten Abschnitts: der erste bleibt liegen, der naechste Lauf laedt nur
    /// noch den zweiten.
    @Test(.enabled(if: x264 && ffprobe != nil))
    func wiederaufnahme() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, ab) = try await Self.dvdStrom(v + "/titel.vob")
            let x = Attrappe(auftrag: Self.videoAuftrag(ab), datei: DienstTests.datei("Filme/Film (2020).img", groesse: Int64(daten.count)), original: Data())
            x.titelstrom = daten
            let lauf = Laufgriff()
            x.beiTitelstrom = { n in if n == 2 { lauf.abbrechen() } }
            try await DienstTests.mitServer(x) { url in
                let d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true))
                let t = Task { try await d.lauf(einmal: true) }
                lauf.setze(t)
                _ = await t.result
            }
            let ordner = v + "/arbeit/auf-1.video"
            #expect(FileManager.default.fileExists(atPath: ordner + "/teil-0.mkv") && FileManager.default.fileExists(atPath: ordner + "/teil-0.json"))
            #expect(!FileManager.default.fileExists(atPath: ordner + "/teil-1.mkv") && x.hochgeladen == nil)
            // beim Beenden freigegeben statt die Frist abzuwarten
            #expect(x.meldungen.last?.status == .wartet && x.meldungen.last?.meldung == "Umwandler getrennt, wartet auf Wiederaufnahme", "\(x.meldungen)")

            x.mit { x.auftrag = Self.videoAuftrag(ab); x.beiTitelstrom = nil; x.bereiche = [] }
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil, x264: true))
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(zeilen.alle.contains { $0.contains("setze fort") })
            #expect(x.bereiche == ["bytes=0-\(daten.count - 1)"] && x.meldungen.last?.status == .fertig, "\(x.bereiche)")
            try #require(x.hochgeladen).write(to: URL(fileURLWithPath: v + "/hoch.mkv"))
            let f = try await Unterprozess(ffprobe!, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", v + "/hoch.mkv"]).lauf()
            #expect(abs((Double(String(decoding: f.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) - 8) < 0.6)
            #expect(!FileManager.default.fileExists(atPath: ordner))
        }
    }
}

final class Laufgriff: @unchecked Sendable {
    private let s = NSLock()
    private var t: Task<Void, any Error>?
    private var frueh = false
    func setze(_ x: Task<Void, any Error>) { s.lock(); t = x; let f = frueh; s.unlock(); if f { x.cancel() } }
    func abbrechen() { s.lock(); frueh = true; let x = t; s.unlock(); x?.cancel() }
}
