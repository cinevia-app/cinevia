import FilmhortMCP
import FilmhortProtokoll
import Foundation
import SocketHTTP
import Testing
@testable import filmhort_umwandler

private let ffmpeg = Unterprozess.suchen("ffmpeg")
private let ffprobe = Unterprozess.suchen("ffprobe")

/// Begleitton (Auftrag Server 70): Tondatei aus einem Titelstrom mit zwei Clips (DTS 5.1 und DTS Stereo, eine Luecke
/// im Ton), aus einer Datei mit 7.1, Selbstpruefung mit und ohne absichtlich verschobenes Ergebnis.
@Suite("Umwandler: Begleitton", .serialized, .timeLimit(.minutes(5)))
struct BegleittonTests {
    // MARK: Testdaten

    /// Ton, den E-AC-3 gut traegt und der sich nicht wiederholt: zwei frequenzmodulierte Toene unter 2 kHz, Huellkurve.
    static func ton(_ seed: Double) -> String {
        "aevalsrc=exprs='0.25*sin(2*PI*(300+\(Int(seed * 37) % 200)+180*sin(0.37*t+\(seed)))*t)*(0.6+0.4*sin(1.3*t+\(seed)))+0.15*sin(2*PI*(900+250*sin(0.23*t+\(seed * 2)))*t)':s=48000:d=12"
    }

    /// Ein Clip wie auf einer Blu-ray: H.264, DTS 5.1 (PID 0x1100) und DTS Stereo (0x1101), M2TS, PTS ab 1,4 s.
    /// `luecke`: der 5.1-Ton fehlt in diesem Bereich (Sekunden ab Clipbeginn).
    static func clip(_ ziel: String, seed: Double, dauer: Double, luecke: ClosedRange<Double>? = nil) async throws {
        var a1 = "[1:a]pan=5.1(side)|FL=c0|FR=0.8*c0|FC=0.6*c0|LFE=0.3*c0|SL=0.5*c0|SR=0.4*c0"
        if let l = luecke { a1 += ",aselect='not(between(t,\(l.lowerBound),\(l.upperBound)))'" }
        a1 += "[a1]"
        let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24000/1001:d=\(dauer)",
                                                 "-f", "lavfi", "-i", ton(seed), "-f", "lavfi", "-i", ton(seed + 5),
                                                 "-filter_complex", a1 + ";[2:a]pan=stereo|FL=c0|FR=0.7*c0[a2]", "-t", String(dauer),
                                                 "-map", "0:v", "-map", "[a1]", "-map", "[a2]", "-c:v", "libx264", "-preset", "ultrafast", "-g", "24",
                                                 "-c:a", "dca", "-strict", "-2", "-b:a", "1509k", "-f", "mpegts", "-mpegts_m2ts_mode", "1",
                                                 "-streamid", "0:0x1011", "-streamid", "1:0x1100", "-streamid", "2:0x1101", ziel]).lauf()
        #expect(e.status == 0, "\(e.fehlertext)")
    }

    /// Titelstrom aus zwei Clips und der Auftrag: Clip 1 von 1 bis 9 s, Clip 2 von 0,5 bis 7,5 s (15 s Playlist).
    static func abbildAuftrag(_ v: String, luecke: Bool = true) async throws -> (Data, Auftrag) {
        try await clip(v + "/c1.m2ts", seed: 1, dauer: 10)
        try await clip(v + "/c2.m2ts", seed: 2, dauer: 8, luecke: luecke ? 3.0...3.5 : nil)
        let c1 = try Data(contentsOf: URL(fileURLWithPath: v + "/c1.m2ts")), c2 = try Data(contentsOf: URL(fileURLWithPath: v + "/c2.m2ts"))
        let null: Int64 = 126_000   // 1,4 s
        func teil(_ von: Int, _ bis: Int, _ ein: Double, _ aus: Double, _ start: Double) -> JSONWert {
            .objekt(["von": .ganz(von), "bis": .ganz(bis), "ein": .ganz(Int(null) + Int(ein * 90_000)), "aus": .ganz(Int(null) + Int(aus * 90_000)),
                     "start": .ganz(Int(start * 90_000))])
        }
        let p: [String: JSONWert] = [
            "begleitton": .bool(true), "spuren": .liste([.ganz(1), .ganz(2)]),
            "spurinfo": .liste([
                .objekt(["spur": .ganz(1), "codec": .text("dtshd"), "kanaele": .ganz(6), "sprache": .text("eng"), "pid": .ganz(0x1100)]),
                .objekt(["spur": .ganz(2), "codec": .text("dts"), "kanaele": .ganz(2), "sprache": .text("ger"), "pid": .ganz(0x1101)]),
            ]),
            "teile": .liste([teil(0, c1.count, 1, 9, 0), teil(c1.count, c1.count + c2.count, 0.5, 7.5, 8)]),
            "dauer": .zahl(15),
        ]
        let a = Auftrag(id: "auf-1", art: .tonUmwandeln, status: .laeuft, titelId: "tit-1", dateiId: "dat-1",
                        ziel: Umwandlungsziel(container: .mka, audio: .eac3), parameter: p, angelegtAm: "2026-12-13T12:00:00Z")
        return (c1 + c2, a)
    }

    static func abbildDatei(_ pfad: String) -> Datei {
        Datei(id: "dat-1", titelId: "tit-1", art: .iso, groesse: 1000,
              speicherorte: [Speicherort(id: "ort-1", quelleId: "qu-filme", pfad: pfad, groesse: 1000, erreichbar: true)],
              technik: Technik(dauer: 15, container: .iso, playlist: .init(nummer: 800, name: "00800.mpls"),
                               video: .init(codec: .h264, breite: 320, hoehe: 180, bildrate: 23.976),
                               audio: [AudioSpur(spur: 1, codec: .dtshd, kanaele: 6, sprache: "eng"), AudioSpur(spur: 2, codec: .dts, kanaele: 2, sprache: "ger")]))
    }

    // MARK: Einheiten

    @Test func belegungAusKopfzeile() throws {
        let kopf = """
          Stream #0:0[0x1011]: Video: h264 (High) (HDMV / 0x564D4448), yuv420p(progressive), 1920x1080, 23.98 fps
          Stream #0:1[0x1100]: Audio: dts (DTS-HD MA) ([134][0][0][0] / 0x0086), 48000 Hz, 7.1, s32p (24 bit)
          Stream #0:2[0x1101]: Audio: dts (DTS) ([130][0][0][0] / 0x0082), 48000 Hz, 5.1(side), fltp, 1536 kb/s
          Stream #0:3[0x1102](eng): Audio: ac3, 48000 Hz, stereo, fltp, 192 kb/s
        """
        let (pid, index) = Begleitton.belegungen(kopf: kopf)
        #expect(pid == [0x1100: "7.1", 0x1101: "5.1(side)", 0x1102: "stereo"])
        #expect(index == ["7.1", "5.1(side)", "stereo"])
        let b = try Begleitton.belegung("7.1")
        #expect(b.ziel == "5.1(side)" && b.kanaele == 6 && b.mischung?.contains("SL=0.7071*SL+0.7071*BL") == true)
        #expect(try Begleitton.belegung("6.1").mischung?.contains("SL=SL+0.7071*BC") == true)
        #expect(try Begleitton.belegung("5.1(side)").mischung == nil)
        #expect(try Begleitton.belegung("mono").kanaele == 1)
        #expect(throws: DienstFehler.self) { try Begleitton.belegung("hexadecagonal") }
    }

    @Test func planUndGrenzen() throws {
        let (_, a) = (Data(), Auftrag(id: "auf-1", art: .tonUmwandeln, status: .laeuft, dateiId: "dat-1", parameter: [
            "begleitton": .bool(true), "spurinfo": .liste([.objekt(["spur": .ganz(1), "codec": .text("dts"), "pid": .ganz(0x1100)])]),
            "teile": .liste([
                .objekt(["von": .ganz(0), "bis": .ganz(10), "ein": .ganz(0), "aus": .ganz(90_000 * 3600 + 1), "start": .ganz(0)]),
                .objekt(["von": .ganz(10), "bis": .ganz(20), "ein": .ganz(5), "aus": .ganz(5 + 90_000 * 3600 + 1), "start": .ganz(90_000 * 3600 + 1)]),
                .objekt(["von": .ganz(20), "bis": .ganz(30), "ein": .ganz(0), "aus": .ganz(90_000 * 3600 + 1), "start": .ganz(2 * (90_000 * 3600 + 1))]),
            ]),
        ], angelegtAm: "2026-12-13T12:00:00Z"))
        let p = try Begleitton.plan(a)
        // 3 h ohne Drift: Grenzen aus der aufsummierten Zeit, nicht je Teil gerundet
        #expect(p.grenzen == [0, 172_800_001, 345_600_001, 518_400_002])
        #expect(p.rahmenZahl == (518_400_002 + 1535) / 1536)
        let s = Begleittonpruefung.stellen(p.grenzen)
        #expect(s.filter { $0.art.hasPrefix("clip") }.count == 4)
        #expect(s.allSatisfy { $0.beginn >= p.grenzen[$0.teil] && $0.beginn + $0.laenge <= p.grenzen[$0.teil + 1] })
        #expect(s.first?.beginn == 0 && s[4].beginn + s[4].laenge == p.gesamt)
    }

    @Test func messenErkenntVersatz() {
        // 2 s Stereo, Ergebnis um 100 Abtastwerte spaeter und 1 dB leiser
        let n = 96_000
        var q = [Float](repeating: 0, count: n * 2), e = q
        var x: UInt64 = 7
        var roh = [Float](repeating: 0, count: n + 200)
        for i in roh.indices { x = x &* 6364136223846793005 &+ 1; roh[i] = Float(Int64(bitPattern: x >> 11) % 1000) / 4000 }
        // grob tiefpassen (gleitender Mittelwert), damit es "unter 2 kHz" ist
        var tief = roh
        for i in 4..<roh.count { tief[i] = (roh[i] + roh[i - 1] + roh[i - 2] + roh[i - 3] + roh[i - 4]) / 5 }
        for i in 0..<n {
            q[2 * i] = tief[i + 100]; q[2 * i + 1] = 0.5 * tief[i + 100]
            e[2 * i] = 0.891 * tief[i]; e[2 * i + 1] = 0.891 * 0.5 * tief[i]
        }
        let m = Begleittonpruefung.messen(quelle: q, ergebnis: e, quelleTief: q, ergebnisTief: e, kanaele: 2)
        #expect(m.versatz == 100, "\(m)")
        #expect(abs((m.pegel ?? 0) + 1) < 0.05, "\(m)")
        #expect((m.fehlerabstand ?? 0) > 18 && (m.fehlerabstand ?? 99) < 20, "\(m)")
        #expect(Begleittonpruefung.bewerte(m)?.contains("Versatz 100") == true)
        let gleich = Begleittonpruefung.messen(quelle: q, ergebnis: q, quelleTief: q, ergebnisTief: q, kanaele: 2)
        #expect(gleich.versatz == 0 && Begleittonpruefung.bewerte(gleich) == nil, "\(gleich)")
        let still = Begleittonpruefung.messen(quelle: [Float](repeating: 0, count: n * 2), ergebnis: e, quelleTief: q, ergebnisTief: e, kanaele: 2)
        #expect(still.still && Begleittonpruefung.bewerte(still)?.contains("Quelle still") == true)
    }

    // MARK: Ganze Auftraege

    /// Zwei Clips, zwei Spuren, Luecke im 5.1-Ton: Tondatei neben dem Abbild, Selbstpruefung bestanden, Zeitachse der
    /// Playlist (Clip 2 beginnt bei 8 s), ohne CodecDelay, Dauer 15 s auf einen Rahmen.
    /// Pi, Server-Sitzung 82 (auf-540): ffmpeg liest eine Pruefstelle aus dem Titelstrom und hoert nach dem Fenster auf
    /// zu lesen; curl bekommt EPIPE ("(23) Failure writing output") und das galt als Ladefehler. Ein Leser, der sauber
    /// endet, ist kein Fehler; ein echter Ladefehler (HTTP 500) bleibt einer.
    @Test(.enabled(if: ffmpeg != nil))
    func fruehEndenderLeserIstKeinLadefehler() async throws {
        try await DienstTests.mitOrdner { v in
            try await Self.clip(v + "/lang.m2ts", seed: 3, dauer: 40)
            let daten = try Data(contentsOf: URL(fileURLWithPath: v + "/lang.m2ts"))
            #expect(daten.count > 4 << 20, "\(daten.count)")
            let (_, auftrag) = try await Self.abbildAuftrag(v)
            let x = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            x.titelstrom = daten
            try await DienstTests.mitServer(x) { url in
                let s = Serververbindung(basis: url, token: "mh1_attrappe", curl: Unterprozess.suchen("curl")!, arbeitsordner: v)
                let q = Begleitton.Quelle(art: .titelstrom(s, pfad: "/dateien/dat-1/titelstrom"))
                let teil = Begleitton.Teil(von: 0, bis: daten.count, ein: 0, aus: 40 * 90_000, start: 0)
                let args = ["-nostdin", "-hide_banner", "-v", "error", "-y", "-copyts"] + q.eingabeArgumente
                    + ["-filter_complex", "[0:i:0x1100]atrim=start=2:end=3[o]", "-map", "[o]", "-f", "f32le", v + "/fenster.f32"]
                let e = try await q.lauf(ffmpeg: ffmpeg!, teil: teil, argumente: args)
                #expect(e.status == 0)
                let groesse = try FileManager.default.attributesOfItem(atPath: v + "/fenster.f32")[.size] as? Int ?? 0
                #expect(groesse == 48_000 * 6 * 4, "\(groesse)")
                // echter Ladefehler bleibt einer (Fehler beim Laden oder ffmpeg ohne Eingabe; der Aufrufer prueft den Status)
                x.titelstromAnders = { _ in HTTPAntwort(status: 500, inhalt: .daten(Data("kaputt".utf8))) }
                let f = try? await q.lauf(ffmpeg: ffmpeg!, teil: teil, argumente: args)
                #expect(f == nil || f!.status != 0)
            }
        }
    }

    /// Scheitert die Selbstpruefung selbst (hier: der Titelstrom liefert ab dem vierten Abruf 500), bleibt die fertig
    /// gerechnete Tondatei als `.teil` liegen; der Auftrag endet mit `begleitton_pruefung` (Server-Sitzung 82).
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func pruefungScheitertTondateiBleibt() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, auftrag) = try await Self.abbildAuftrag(v)
            FileManager.default.createFile(atPath: v + "/quelle/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            x.titelstrom = daten
            x.quellwurzel = v + "/quelle"
            // Abruf 1 Kopf, 2 und 3 die Teile, danach die Pruefstellen
            x.titelstromAnders = { n in n >= 4 ? HTTPAntwort(status: 500, inhalt: .daten(Data("kaputt".utf8))) : nil }
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"]).lauf(einmal: true)
            }
            let letzte = x.meldungen.last
            #expect(letzte?.status == .fehler && letzte?.meldungCode == "begleitton_pruefung", "\(x.meldungen.suffix(2))")
            #expect(letzte?.meldung?.contains("nicht durchgelaufen") == true, "\(letzte?.meldung ?? "")")
            #expect(FileManager.default.fileExists(atPath: v + "/quelle/Filme/Film (2020).p800.eac3.mka.teil"))
            #expect(x.verweis == nil)

            // Uebernahme (Server-Sitzung 84): derselbe Plan noch einmal, jetzt ohne Fehler. Die liegengebliebene Tondatei
            // (gleicher Name) wird beiseite gelegt, passt zum Plan und wird nur neu geprueft: kein Abruf der Teile mehr.
            let gesichert = v + "/gesichert.mka.teil"
            try FileManager.default.copyItem(atPath: v + "/quelle/Filme/Film (2020).p800.eac3.mka.teil", toPath: gesichert)
            let y = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            y.titelstrom = daten
            y.quellwurzel = v + "/quelle"
            let zeilen = Merkliste()
            try await DienstTests.mitServer(y) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"])
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(y.meldungen.last?.status == .fertig && y.meldungen.last?.meldungCode == "begleitton_geprueft", "\(y.meldungen.suffix(2))")
            #expect(zeilen.alle.contains { $0.contains("uebernommen, nur die Selbstpruefung laeuft") }, "\(zeilen.alle.suffix(5))")
            #expect(y.verweis == "Filme/Film (2020).p800.eac3.mka")
            // Abrufe: Kopf und Pruefstellen, nicht die beiden ganzen Teile
            #expect(!y.bereiche.contains("bytes=0-\(daten.count - 1)"), "\(y.bereiche)")

            // ausdruecklich genannt (dienen --tondatei), ohne Pruefbericht und an einem anderen Ort: wird kopiert
            try FileManager.default.removeItem(atPath: v + "/quelle/Filme/Film (2020).p800.eac3.mka")
            let z = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            z.titelstrom = daten
            z.quellwurzel = v + "/quelle"
            let zeilen2 = Merkliste()
            try await DienstTests.mitServer(z) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"])
                d.protokoll = { zeilen2.dazu($0) }
                d.tondateien = [gesichert]
                try await d.lauf(einmal: true)
            }
            #expect(z.meldungen.last?.status == .fertig, "\(z.meldungen.suffix(2))")
            #expect(zeilen2.alle.contains { $0.contains("gesichert.mka.teil passt zum Plan") }, "\(zeilen2.alle.suffix(5))")
        }
    }

    /// Pi, auf-542 (Server-Sitzung 84): 323615 Rahmen je Spur, gezaehlt wurden 6025, weil `Unterprozess` von der Ausgabe
    /// von framecrc hoechstens 1 MiB behaelt (rund 18 000 Zeilen). Zwei Spuren zu je 10 min sind gut 2 MiB Ausgabe.
    @Test(.enabled(if: ffmpeg != nil))
    func rahmenzaehlungUeberEinMiB() async throws {
        try await DienstTests.mitOrdner { v in
            let mka = v + "/lang.mka"
            let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=5.1(side)", "-f", "lavfi",
                                                     "-i", "anullsrc=r=48000:cl=stereo", "-t", "600", "-map", "0", "-map", "1",
                                                     "-c:a", "eac3", "-b:a", "96k", mka]).lauf()
            #expect(e.status == 0, "\(e.fehlertext)")
            let rahmen = try Begleitton.rahmenLesenMatroska(mka, ffmpeg: ffmpeg!)
            #expect(rahmen.count == 2 && rahmen.allSatisfy { (18_750...18_752).contains($0) }, "\(rahmen)")
        }
    }

    /// Uebersteuerung gemessen an der Quelle (Server-Sitzung 84): am Pi Quelle +0,11 dBFS, Tondatei +0,27 dBFS, 252 Werte
    /// ueber 0 dBFS, Fehlerabstand 35,7 dB: kein Befund. Weit ueber der Quelle oder Clipping, das die Quelle nicht hat: Befund.
    @Test func uebersteuerungGegenQuelle() {
        func m(_ spitze: Double, _ quelle: Double, _ ueber: Int) -> Begleittonpruefung.Messung {
            Begleittonpruefung.Messung(versatz: 0, fehlerabstand: 35.7, fehlerabstandKanaele: [35.7], pegel: 0, spitze: spitze,
                                       spitzeQuelle: quelle, ueber: ueber, still: false, pegelQuelle: -18.8, pegelErgebnis: -18.8)
        }
        #expect(Begleittonpruefung.uebersteuerung(m(0.27, 0.11, 252)) == nil)
        #expect(Begleittonpruefung.uebersteuerung(m(0.4, -3, 0)) == nil)
        #expect(Begleittonpruefung.uebersteuerung(m(0.3, -1, 30)) == nil)
        #expect(Begleittonpruefung.uebersteuerung(m(0.7, -3, 10)) != nil)
        #expect(Begleittonpruefung.uebersteuerung(m(1.0, 0.4, 500)) != nil)
        #expect(Begleittonpruefung.uebersteuerung(m(0.3, -1, 100)) != nil)
        #expect(Begleittonpruefung.bewerte(m(0.27, 0.11, 252)) == nil)
    }

    /// Pi, auf-544 (Server-Sitzung 85): Pruefung bestanden, Abliefern scheitert am Server (Ziel nicht beschreibbar). Die
    /// gepruefte Tondatei bleibt mit Plan-Vermerk liegen, statt geloescht zu werden.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func ablieferfehlerBehaeltTondatei() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, auftrag) = try await Self.abbildAuftrag(v, luecke: false)
            FileManager.default.createFile(atPath: v + "/quelle/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            x.titelstrom = daten
            x.quellwurzel = v + "/quelle"
            x.ergebnisAntwort = HTTPAntwort(status: 422, kopf: [("Content-Type", "application/problem+json")],
                                            inhalt: .daten(Data(#"{"code": "ungueltige_anfrage", "detail": "Der Server darf in /x nicht schreiben", "meldung_code": "ziel_nicht_beschreibbar"}"#.utf8)))
            try await DienstTests.mitServer(x) { url in
                try await DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"]).lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fehler, "\(x.meldungen.suffix(2))")
            let teil = v + "/quelle/Filme/Film (2020).p800.eac3.mka.teil"
            #expect(FileManager.default.fileExists(atPath: teil))
            #expect(FileManager.default.fileExists(atPath: teil + ".plan.json"))
        }
    }

    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func abbildMitZweiClips() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, auftrag) = try await Self.abbildAuftrag(v)
            FileManager.default.createFile(atPath: v + "/quelle/Filme/Film (2020).iso", contents: Data(count: 1000))
            let x = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            x.titelstrom = daten
            x.quellwurzel = v + "/quelle"
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"])
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fertig, "\(x.meldungen.suffix(3)) \(zeilen.alle.suffix(5))")
            #expect(x.verweis == "Filme/Film (2020).p800.eac3.mka")
            #expect(x.meldungen.last?.meldungCode == "begleitton_geprueft")
            let mka = v + "/quelle/Filme/Film (2020).p800.eac3.mka"
            let bericht = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: mka + ".pruefung.json"))) as? [String: Any]
            #expect(bericht?["bestanden"] as? Bool == true, "\(String(describing: bericht?["befunde"]))")
            let stellen = bericht?["stellen"] as? [[String: Any]] ?? []
            #expect(stellen.count >= 7, "\(stellen.count)")
            let spuren = bericht?["spuren"] as? [[String: Any]] ?? []
            for s in spuren {
                #expect((s["versatz_max"] as? Int ?? 99) <= 1, "\(s)")
                #expect((s["fehlerabstand_min"] as? Double ?? 0) >= 25, "\(s)")
            }
            print("Begleitton-Bericht:", spuren)
            // Datei: zwei E-AC-3-Spuren, Start 0, kein CodecDelay, Sprache und Belegung
            let streams = try await DienstTests.probe(mka)
            #expect(streams.count == 2)
            #expect(streams.map { $0["codec_name"] as? String } == ["eac3", "eac3"])
            #expect(streams.map { $0["channel_layout"] as? String } == ["5.1(side)", "stereo"])
            #expect(streams.map { ($0["tags"] as? [String: Any])?["language"] as? String } == ["eng", "ger"])
            #expect(streams.allSatisfy { ($0["start_time"] as? String).flatMap(Double.init) == 0 && ($0["initial_padding"] as? Int ?? 0) == 0 })
            // 15 s, aufgerundet auf ganze Rahmen
            let pakete = try await Unterprozess(ffprobe!, ["-v", "error", "-select_streams", "a:0", "-count_packets", "-show_entries",
                                                           "stream=nb_read_packets", "-of", "csv=p=0", mka]).lauf()
            #expect(Int(String(decoding: pakete.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) == (15 * 48_000 + 1535) / 1536)
            // Luecke: Clip 2 ab 0,5 s, Luecke 3,0-3,5 s im Clip = 10,5-11,0 s in der Playlist, dort still
            let pcm = v + "/luecke.f32"
            _ = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-ss", "10.55", "-t", "0.4", "-i", mka, "-map", "0:a:0", "-f", "f32le", pcm]).lauf()
            let still = try Begleittonpruefung.lesen(pcm)
            #expect(!still.isEmpty && still.allSatisfy { abs($0) < 0.01 }, "\(still.map(abs).max() ?? -1)")
            #expect(zeilen.alle.contains { $0.contains("Selbstpruefung bestanden") })
        }
    }

    /// Absichtlich verschobenes Ergebnis (10 ms) und eine Spur, die 2 dB leiser ist: die Selbstpruefung verwirft.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func verschobenesErgebnisFaelltDurch() async throws {
        try await DienstTests.mitOrdner { v in
            let (daten, auftrag) = try await Self.abbildAuftrag(v, luecke: false)
            let x = Attrappe(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), original: Data())
            x.titelstrom = daten
            try await DienstTests.mitServer(x) { url in
                let s = Serververbindung(basis: url, token: x.token, curl: Unterprozess.suchen("curl")!, arbeitsordner: v + "/arbeit")
                let arbeit = Arbeit(auftrag: auftrag, datei: Self.abbildDatei("Filme/Film (2020).iso"), eingabe: .strom(s, pfad: ""),
                                    ausgabe: v + "/gut.mka", server: s, arbeitsordner: v + "/arbeit/b")
                let e = try await Begleitton.ausfuehren(arbeit, ffmpeg: ffmpeg!, ordner: v + "/arbeit/b", nice: false, fortschritt: { _, _ in })
                #expect(e.pruefung.bestanden, "\(e.pruefung.befunde)")
                // Verschieben (480 Abtastwerte) und leiser machen, neu kodieren wie der Umwandler
                let f = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-i", v + "/gut.mka", "-filter_complex",
                                                         "[0:a:0]adelay=480S:all=1[a];[0:a:1]volume=-2dB[b]", "-map", "[a]", "-map", "[b]",
                                                         "-c:a", "eac3", "-b:a", "640k", "-f", "matroska", v + "/schlecht.mka"]).lauf()
                #expect(f.status == 0, "\(f.fehlertext)")
                let plan = try Begleitton.plan(auftrag)
                let b = try [Begleitton.belegung("5.1(side)"), Begleitton.belegung("stereo")]
                let quelle = try Begleitton.Quelle(a: arbeit, plan: plan)
                try FileManager.default.createDirectory(atPath: v + "/arbeit/p", withIntermediateDirectories: true)
                let bericht = try await Begleittonpruefung.pruefen(plan: plan, belegungen: b, tondatei: v + "/schlecht.mka", quelle: quelle,
                                                                   ffmpeg: ffmpeg!, ordner: v + "/arbeit/p") { _, _ in }
                #expect(!bericht.bestanden)
                #expect(bericht.befunde.contains { $0.contains("Spur 1") && $0.contains("Versatz") }, "\(bericht.befunde)")
                #expect(bericht.befunde.contains { $0.contains("Spur 2") && $0.contains("Pegel -2") }, "\(bericht.befunde)")
                // 480 Abtastwerte (ffmpeg 7+: genau, oder mit den 256 Vorlauf des Encoders); ffmpeg 6.1 misst 496
                #expect(bericht.spuren[0].versatzMax.map { abs($0 - 480) <= 20 || abs($0 - 480 - 256) <= 20 } == true, "\(bericht.spuren[0])")
            }
        }
    }

    /// Datei (MKV) mit 7.1 (FLAC): Mischung auf 5.1 mit -3 dB je Seiten- und Rueckkanal, Pruefung bestanden.
    @Test(.enabled(if: ffmpeg != nil && ffprobe != nil))
    func dateiMit71() async throws {
        try await DienstTests.mitOrdner { v in
            let film = v + "/quelle/Filme/Film (2020).mkv"
            let e = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=6", "-f", "lavfi", "-i", Self.ton(3),
                                                     "-filter_complex", "[1:a]pan=7.1|FL=c0|FR=0.9*c0|FC=0.5*c0|LFE=0.2*c0|BL=0.6*c0|BR=0.3*c0|SL=0.2*c0|SR=0.6*c0[a]",
                                                     "-t", "6", "-map", "0:v", "-map", "[a]", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "flac",
                                                     "-metadata:s:a:0", "language=ger", "-metadata:s:a:0", "title=Deutsch 7.1", film]).lauf()
            #expect(e.status == 0, "\(e.fehlertext)")
            let p: [String: JSONWert] = ["begleitton": .bool(true), "spuren": .liste([.ganz(1)]), "dauer": .zahl(6),
                                         "spurinfo": .liste([.objekt(["spur": .ganz(1), "codec": .text("flac"), "kanaele": .ganz(8), "sprache": .text("ger"),
                                                                      "bezeichnung": .text("Deutsch 7.1"), "index": .ganz(0)])])]
            let a = Auftrag(id: "auf-1", art: .tonUmwandeln, status: .laeuft, dateiId: "dat-1", ziel: Umwandlungsziel(container: .mka, audio: .eac3),
                            parameter: p, angelegtAm: "2026-12-13T12:00:00Z")
            let datei = DienstTests.datei("Filme/Film (2020).mkv", groesse: 1000)
            let x = Attrappe(auftrag: a, datei: datei, original: Data())
            x.quellwurzel = v + "/quelle"
            let zeilen = Merkliste()
            try await DienstTests.mitServer(x) { url in
                var d = try DienstTests.dienst(url, v, Werkzeuge(ffmpeg: ffmpeg, selbst: nil), mounts: [v + "/quelle"])
                d.protokoll = { zeilen.dazu($0) }
                try await d.lauf(einmal: true)
            }
            #expect(x.meldungen.last?.status == .fertig, "\(x.meldungen.suffix(2)) \(zeilen.alle.suffix(4))")
            #expect(x.verweis == "Filme/Film (2020).eac3.mka")
            let mka = v + "/quelle/Filme/Film (2020).eac3.mka"
            let s = try await DienstTests.probe(mka)
            #expect(s.first?["channel_layout"] as? String == "5.1(side)")
            #expect(((s.first?["tags"] as? [String: Any])?["title"] as? String)?.hasPrefix("Deutsch 7.1 (Begleitton") == true)
            #expect(zeilen.alle.contains { $0.contains("7.1 wird 5.1") }, "\(zeilen.alle)")
            // SL = 0.7071*(0.2+0.6) = 0.566 von c0, SR = 0.7071*(0.6+0.3) = 0.636: Verhaeltnis der Pegel
            let pcm = v + "/m.f32"
            _ = try await Unterprozess(ffmpeg!, ["-v", "error", "-y", "-ss", "1", "-t", "4", "-i", mka, "-f", "f32le", pcm]).lauf()
            let w = try Begleittonpruefung.lesen(pcm)
            func rms(_ k: Int) -> Double { var s = 0.0; var i = k; while i < w.count { s += Double(w[i] * w[i]); i += 6 }; return (s / Double(w.count / 6)).squareRoot() }
            let fl = rms(0), sl = rms(4), sr = rms(5)
            #expect(abs(sl / fl - 0.566) < 0.03 && abs(sr / fl - 0.636) < 0.03, "FL \(fl) SL \(sl) SR \(sr)")
        }
    }
}
