import FilmhortKern
import Foundation
import NIOCore
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// HLS-Segmente stueckweise (HLS+Stueckweise.swift, HTTP/Segmentlieferung.swift; Auftrag 26 Punkt 2).
// Unter voller Testlast 207 s auf macOS (grosse M2TS), im Container ueber 300 s (Server-Sitzung 83)
@Suite("HLS-Segmente stueckweise", .timeLimit(.minutes(10)))
struct HLSStueckweiseTests {
    /// Das Rohr laesst den Bau warten, solange mehr als `grenze` Bytes nicht freigegeben sind.
    @Test func rohrHaeltDieGrenze() async throws {
        let stand = Pufferstand()
        let rohr = Rohr(grenze: 1 << 20, stand: stand)
        let bau = Task {
            for _ in 0..<12 { try await rohr.geben([UInt8](repeating: 7, count: 256 << 10)) }
            rohr.schliessen(.success(()))
        }
        var genommen = 0
        var hoechst = 0
        while true {
            hoechst = max(hoechst, rohr.gehalten)
            switch rohr.nehmen() {
            case let .stueck(s):
                genommen += s.count
                try await Task.sleep(nanoseconds: 2_000_000)
                rohr.freigeben(s.count)
            case .leer:
                try await Task.sleep(nanoseconds: 1_000_000)
                continue
            case let .ende(r):
                try r.get()
                #expect(genommen == 12 * (256 << 10))
                // hoechstens die Grenze plus das Stueck, mit dem der Bau sie ueberschreitet
                #expect(hoechst <= (1 << 20) + (256 << 10), "\(hoechst)")
                #expect(stand.hoechst <= (1 << 20) + (256 << 10) && stand.aktuell == 0)
                try await bau.value
                return
            }
        }
    }

    /// Bricht der Client ab, endet der Bau mit einem Fehler statt weiter zu warten.
    @Test func rohrAbbrechenBeendetDenBau() async throws {
        let stand = Pufferstand()
        let rohr = Rohr(grenze: 1024, stand: stand)
        let bau = Task { () -> Bool in
            do {
                for _ in 0..<100 { try await rohr.geben([UInt8](repeating: 1, count: 1024)) }
                return false
            } catch { return true }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        rohr.abbrechen()
        #expect(await bau.value)
        #expect(stand.aktuell == 0)
    }

    /// `Ausgabe` buendelt kleine Proben, teilt grosse und prueft die Summe.
    @Test func ausgabeBuendeltUndTeilt() async throws {
        let stuecke = Kasten<[Int]>()
        stuecke.wert = []
        var a = HLS.Ausgabe({ s in stuecke.wert!.append(s.count) }, erwartet: 100 + (600 << 10) + 50)
        try await a.gib([UInt8](repeating: 0, count: 100))
        try await a.gib([UInt8](repeating: 0, count: 600 << 10))
        try await a.gib([UInt8](repeating: 0, count: 50))
        try await a.ende()
        #expect(stuecke.wert!.allSatisfy { $0 <= HLS.stueckAus } && stuecke.wert!.reduce(0, +) == 100 + (600 << 10) + 50)
        var b = HLS.Ausgabe({ _ in }, erwartet: 10)
        try await b.gib([UInt8](repeating: 0, count: 5))
        await #expect(throws: HLS.StueckFehler.self) { try await b.ende() }
    }

    /// Eine grosse M2TS (rund 30 MB je Segment) ueber den Server, mit langsamem Client: das Segment kommt
    /// vollstaendig und gleich dem lokal gebauten, der Server haelt dabei nur einen Bruchteil davon.
    @Test(.enabled(if: ffmpeg != nil)) func grosseM2TSMitLangsamemClient() async throws {
        try await HTTPTests.mitServer(quelle: { q in
            try await HLSTests.ff(["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24,noise=alls=24:allf=t+u", "-f", "lavfi",
                                   "-i", "sine=frequency=440:sample_rate=48000", "-t", "12", "-c:v", "libx264", "-preset", "ultrafast",
                                   "-b:v", "24M", "-maxrate", "24M", "-bufsize", "8M", "-g", "240", "-pix_fmt", "yuv420p", "-c:a", "ac3",
                                   "-f", "mpegts", "-mpegts_m2ts_mode", "1", q + "/Gross (2024).m2ts"])
        }) { u in
            let id = try #require(u.ids["Gross (2024).m2ts"])
            let l = try LokaleDatei(pfad: u.basis + "/quelle/Gross (2024).m2ts")
            let i = try await HLS.index(l)
            let lokal = try await HLS.segment(i, "v", 0, l)
            #expect(lokal.count > 16 << 20, "Segment nur \(lokal.count) Bytes")
            let pfad = "/api/v1/dateien/\(id)/hls/v-0.m4s"
            let kopf = try await HTTPTests.curl(u, pfad, ["-I"])
            #expect(kopf.status == 200 && kopf.kopf["content-length"] == String(lokal.count), "\(kopf.status) \(kopf.kopf)")   // curl -I schreibt den Kopf in die Ausgabe
            let a = try await HTTPTests.curl(u, pfad, ["--limit-rate", "12M"])
            #expect(a.status == 200 && a.koerper.count == lokal.count)
            #expect(a.koerper == lokal)
            let s = u.dienste.hlsSegmente
            let grenze = u.dienste.vorauslesen + HLS.fenster + HLS.stueckAus + (4 << 20)   // plus ein grosses Bild
            #expect(s.stand.hoechst > 0 && s.stand.hoechst <= grenze, "hoechstens \(grenze), war \(s.stand.hoechst)")
            #expect(s.stand.hoechst < lokal.count / 2)
            print("HLS-Segment \(lokal.count) Bytes, gehalten hoechstens \(s.stand.hoechst)")
            #expect(s.stand.aktuell == 0 && s.anzahl == 0)
            // Ton ebenso (klein, im Speicher)
            let ton = try #require(i.ton.first)
            let at = try await HTTPTests.curl(u, "/api/v1/dateien/\(id)/hls/a\(ton.spur.nummer)-0.m4s")
            let atLokal = try await HLS.segment(i, "a\(ton.spur.nummer)", 0, l)
            #expect(at.status == 200 && at.koerper == atLokal)
            // Abbruch mitten im Segment: nichts bleibt gehalten
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-k", "--http1.1", "-H", "Authorization: Bearer \(u.token)", "--limit-rate", "1M", "-m", "1", "-o", "/dev/null",
                           u.url(pfad)]
            try await p.laufenLassen()
            // unter Last (ganze Suite parallel) merkt der Server den Abbruch erst nach einigen Sekunden
            for _ in 0..<300 where s.anzahl > 0 || s.stand.aktuell != 0 { try await Task.sleep(nanoseconds: 100_000_000) }
            #expect(s.stand.aktuell == 0 && s.anzahl == 0, "nach Abbruch \(s.stand.aktuell) Bytes, \(s.anzahl) laufend")
            #expect(try await HTTPTests.curl(u, "/api/v1/server").status == 200)
            // Metrik
            let m = String(decoding: try await HTTPTests.curl(u, "/api/v1/metrics").koerper, as: UTF8.self)
            #expect(m.contains("filmhort_speicher_zwischenspeicher_bytes{speicher=\"hls_segmente\"} 0"), "\(m.split(separator: "\n").filter { $0.contains("hls_segmente") })")
        }
    }
}

