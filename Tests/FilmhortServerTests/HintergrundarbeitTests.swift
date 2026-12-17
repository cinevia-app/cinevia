import Foundation
import Testing
import FilmhortKern
import NIOConcurrencyHelpers
@testable import filmhort_server

/// Vorrang des Streams auch gegen fremde Last (Server-Sitzung 43, Auftrag 37 Punkt 2; feiner in Sitzung 44, Auftrag 38
/// Punkt 2): `Lastdruck` trennt eigene von fremder Last, glaettet, mit Hysterese und Haltezeit; Lesebremse bei hoher
/// Last, Threads mit niedriger Prioritaet, Sicherung wartet. Keine echte Uhr, keine echte Last.
@Suite("Hintergrund und Lastdruck", .serialized, .timeLimit(.minutes(2)))
struct HintergrundarbeitTests {
    /// Einstellbare Messung: Zaehler wie in /proc, die der Test weiterdreht (4 Kerne, 100 Ticks je Kern und Sekunde).
    final class Messer: Sendable {
        let zeit = NIOLockedValueBox(1000.0)
        let load = NIOLockedValueBox(0.0)
        let m = NIOLockedValueBox(Lastdruck.Messung(cpu: (0, 0, 0), eigenCPU: 0, eigenIO: 0, systemIO: 0))
        let gemessen = NIOLockedValueBox(0)
        let meldungen = NIOLockedValueBox<[Lastdruck.Stand]>([])

        func druck(_ schwellen: Lastdruck.Schwellen = Messer.scharf) -> Lastdruck {
            Lastdruck(kerne: 4, schwellen: schwellen, messen: {
                self.gemessen.withLockedValue { $0 += 1 }
                var r = self.m.withLockedValue { $0 }
                r.loadavg1 = self.load.withLockedValue { $0 }
                return r
            }, uhr: { self.zeit.withLockedValue { $0 } }, melden: { s in self.meldungen.withLockedValue { $0.append(s) } })
        }
        /// Ohne Glaettung und Haltezeit: jede Messung zaehlt sofort (fuer die Schwellen selbst).
        static let scharf = Lastdruck.Schwellen(glaettung: 0.000_001, haltezeit: 0)

        /// `sekunden` vergehen. Prozente der ganzen Rechenzeit: `iowait`, Rechenzeit anderer (`fremd`) und des Servers
        /// (`eigen`); von der Platten-E/A (`io` Bytes) kommt `eigenerAnteil` vom Server.
        func vergehen(_ sekunden: Double, iowait: Double = 0, fremd: Double = 0, eigen: Double = 0,
                      io: UInt64 = 0, eigenerAnteil: Double = 0) {
            zeit.withLockedValue { $0 += sekunden }
            let t = sekunden * 400
            m.withLockedValue { m in
                let w = UInt64(t * iowait / 100), b = UInt64(t * (fremd + eigen) / 100)
                m.cpu = m.cpu.map { c in (c.gesamt + UInt64(t), c.idle + UInt64(t) - w - b, c.iowait + w) }
                m.eigenCPU = m.eigenCPU.map { $0 + UInt64(t * eigen / 100) }
                m.systemIO = m.systemIO.map { $0 + io }
                m.eigenIO = m.eigenIO.map { $0 + UInt64(Double(io) * eigenerAnteil) }
            }
        }
    }

    @Test func fremdesIowaitMitHysterese() {
        let m = Messer(), d = m.druck()
        #expect(!d.hoch())                                   // erste Messung: noch kein Anteil
        m.vergehen(2, iowait: 48.5)                          // GitLab wie S55 im Lauf 40
        #expect(d.hoch())
        #expect(d.momentaufnahme().fremdIowait.map { abs($0 - 48.5) < 0.1 } == true)
        m.vergehen(2, iowait: 15)                            // unter an, ueber aus: bleibt
        #expect(d.hoch())
        m.vergehen(2, iowait: 5)
        #expect(!d.hoch())
        m.vergehen(2, iowait: 20)                            // unter an
        #expect(!d.hoch())
        #expect(m.meldungen.withLockedValue { $0.map(\.hoch) } == [true, false])
    }

    @Test func eigeneEAZaehltNicht() {
        let m = Messer(), d = m.druck()
        _ = d.hoch()
        // iowait 40 %, aber 90 % der Platten-E/A sind die eigenen (Einlesen, Stream): fremd 4 %
        m.vergehen(2, iowait: 40, io: 100 << 20, eigenerAnteil: 0.9)
        #expect(!d.hoch())
        let s = d.momentaufnahme()
        #expect(s.iowait == 40 && s.eigenIOAnteil == 90 && s.fremdIowait.map { abs($0 - 4) < 0.1 } == true)
        // dieselbe E/A von anderen: hoch
        m.vergehen(2, iowait: 40, io: 100 << 20, eigenerAnteil: 0)
        #expect(d.hoch())
    }

    @Test func eigeneRechenzeitZaehltNicht() {
        let m = Messer(), d = m.druck()
        _ = d.hoch()
        m.vergehen(2, fremd: 10, eigen: 80)                  // der Server rechnet selbst: nicht hoch
        #expect(!d.hoch())
        #expect(d.momentaufnahme().eigenCPU.map { abs($0 - 80) < 0.1 } == true)
        m.vergehen(2, fremd: 80, eigen: 5)                   // andere: hoch
        #expect(d.hoch())
        m.vergehen(2, fremd: 60)                             // zwischen aus (50) und an (75): bleibt
        #expect(d.hoch())
        m.vergehen(2, fremd: 40)
        #expect(!d.hoch())
    }

    @Test func loadavgSchaltetNicht() {
        // Lauf 41 am Pi: Loadavg 2,2 bei 4 Kernen (0,55 je Kern), iowait 5 %: die erste Fassung blieb vier Stunden hoch
        let m = Messer(), d = m.druck()
        m.load.withLockedValue { $0 = 15.8 }
        _ = d.hoch()
        m.vergehen(2, iowait: 5, fremd: 20)
        #expect(!d.hoch())
        #expect(d.momentaufnahme().loadavg1 == 15.8)
    }

    @Test func glaettungUndHaltezeit() {
        let m = Messer(), d = m.druck(Lastdruck.Schwellen())   // Standard: 20 s Glaettung, 60 s Haltezeit
        _ = d.hoch()
        m.vergehen(2, iowait: 30)                            // erste Messung zaehlt ganz
        #expect(d.hoch())
        // kurzer ruhiger Moment: geglaettet noch ueber aus, und die Haltezeit ist nicht um
        m.vergehen(2, iowait: 0)
        #expect(d.hoch())
        // lange Ruhe, aber erst 60 s nach dem Wechsel aus
        for _ in 0..<20 { m.vergehen(2, iowait: 0) }         // 42 s seit dem Wechsel
        #expect(d.hoch())
        for _ in 0..<10 { m.vergehen(2, iowait: 0) }         // 62 s
        #expect(!d.hoch())
        // einzelner Schub von 2 s mit 40 %: geglaettet unter 25 %, bleibt aus
        m.vergehen(2, iowait: 40)
        #expect(!d.hoch())
        #expect(d.momentaufnahme().fremdIowait.map { $0 < 25 } == true)
    }

    @Test func misstHoechstensAlleZweiSekunden() {
        let m = Messer(), d = m.druck()
        for _ in 0..<1000 { _ = d.hoch() }
        #expect(m.gemessen.withLockedValue { $0 } == 1)
        m.vergehen(1.9, iowait: 90)
        #expect(!d.hoch())                                   // noch der alte Wert
        m.vergehen(0.1, iowait: 90)
        #expect(d.hoch())
        #expect(m.gemessen.withLockedValue { $0 } == 2)
        // laufende Zeit mit hoher Last zaehlt auch ohne Wechsel
        m.vergehen(30, iowait: 90)
        #expect(abs(d.momentaufnahme().sekundenHoch - 30) < 1e-9)
    }

    @Test func momentaufnahmeMisstNeu() {
        // Lauf 41: niemand fragte, "hoch" stand vier Stunden; die Metrik misst jetzt selbst
        let m = Messer(), d = m.druck()
        _ = d.hoch()
        m.vergehen(2, iowait: 50)
        #expect(d.momentaufnahme().hoch)
        m.vergehen(600, iowait: 0)
        let s = d.momentaufnahme()
        #expect(!s.hoch && s.wechsel == 2 && abs(s.sekundenHoch - 600) < 1e-9)
    }

    @Test func ohneProcStatNieHoch() {
        let m = Messer()
        m.m.withLockedValue { $0 = Lastdruck.Messung() }
        let d = m.druck()
        for _ in 0..<5 { m.vergehen(2); #expect(!d.hoch()) }
        #if os(Linux)
        #expect(Lastdruck.linux(kerne: 4) { _ in } != nil)
        #else
        #expect(Lastdruck.linux(kerne: 4) { _ in } == nil)   // macOS: kein /proc/stat
        #endif
    }

    @Test func procLesen() {
        let c = Lastdruck.cpuZaehler("cpu  100 5 50 800 40 1 2 0 0 0\ncpu0 1 2 3")
        #expect(c?.gesamt == 998 && c?.idle == 800 && c?.iowait == 40)
        #expect(Lastdruck.cpuZaehler("intr 5") == nil && Lastdruck.cpuZaehler(nil) == nil)
        // Name mit Leerzeichen und Klammer; utime 1234, stime 56
        let stat = "4711 (filmhort (x) y) S 1 4711 4711 0 -1 4194560 100 0 0 0 1234 56 0 0 20 0 17 0"
        #expect(Lastdruck.eigeneTicks(stat) == 1290)
        let io = "rchar: 999\nwchar: 5\nsyscr: 1\nsyscw: 1\nread_bytes: 4096\nwrite_bytes: 8192\ncancelled_write_bytes: 0\n"
        #expect(Lastdruck.eigeneBytes(io) == 12288)
        #expect(Lastdruck.eigeneBytes("rchar: 1\n") == nil)
        #expect(Lastdruck.systemBytes("nr_free_pages 5\npgpgin 10\npgpgout 6\npswpin 0\n") == 16 * 1024)
        #if os(Linux)
        #expect(Lastdruck.eigeneTicks(try? String(contentsOfFile: "/proc/self/stat", encoding: .utf8)) != nil)
        #expect(Lastdruck.eigeneBytes(try? String(contentsOfFile: "/proc/self/io", encoding: .utf8)) != nil)
        #expect(Lastdruck.systemBytes(try? String(contentsOfFile: "/proc/vmstat", encoding: .utf8)) != nil)
        #endif
    }

    @Test func zahlFuersLog() {
        #expect(Lastdruck.text(3.25) == "3,3" || Lastdruck.text(3.25) == "3,2")
        #expect(Lastdruck.text(48.5) == "48,5" && Lastdruck.text(0) == "0,0" && Lastdruck.text(nil) == "-")
        let s = Lastdruck.Stand(hoch: true, loadavg1: 4.2, fremdCPU: 12.3, eigenCPU: 1, fremdIowait: 30.1, eigenIOAnteil: 5)
        #expect(Lastdruck.text(s, kerne: 4) == "CPU fremd 12,3 %, eigen 1,0 %, iowait fremd 30,1 % (eigen 5,0 % der E/A), Loadavg 4,2 bei 4 Kernen")
    }

    // MARK: Lesebremse bei hoher Last

    final class Uhr: Sendable {
        let zeit = NIOLockedValueBox(1000.0)
        var jetzt: Double { zeit.withLockedValue { $0 } }
        func bremse(stream: NIOLockedValueBox<Bool>, last: NIOLockedValueBox<Bool>) -> Lesebremse {
            Lesebremse(rate: 1000, rateBeiLast: 250, suchkosten: 0, vorlauf: 0, streamLaeuft: { stream.withLockedValue { $0 } },
                       lastHoch: { last.withLockedValue { $0 } }, uhr: { self.jetzt }, schlafen: { s in self.zeit.withLockedValue { $0 += s } })
        }
    }

    @Test func bremseJeNachStreamUndLast() async {
        let u = Uhr(), stream = NIOLockedValueBox(false), last = NIOLockedValueBox(false)
        let b = u.bremse(stream: stream, last: last)
        #expect(await b.gelesen(1000, .technik) == 0)                    // weder noch: frei
        last.withLockedValue { $0 = true }
        #expect(abs(await b.gelesen(1000, .technik) - 0.5) < 1e-9)        // nur Last: milde Stufe (rateOhneStream)
        stream.withLockedValue { $0 = true }
        #expect(abs(await b.gelesen(1000, .technik) - 4) < 1e-9)          // Stream und Last: rateBeiLast
        last.withLockedValue { $0 = false }
        #expect(abs(await b.gelesen(1000, .technik) - 1) < 1e-9)          // nur Stream: rate
        let s = b.momentaufnahme()
        #expect(abs(s.gewartet - 5.5) < 1e-9 && abs(s.gewartetLast - 4.5) < 1e-9 && s.zugriffeLast == 2)
    }

    @Test func rateBeiLastStandard() {
        #expect(Lesebremse().rateBeiLast == 2 * 1_048_576)
        #expect(Lesebremse(rate: 4000).rateBeiLast == 1000)
        #expect(Lesebremse().rateOhneStream == 16 * 1_048_576)
        #expect(Lesebremse(rate: 1000).rateOhneStream == 2000)
    }

    @Test func lastAbfrageNachgereicht() async {
        let b = Lesebremse(rate: 1, suchkosten: 0, vorlauf: 0, uhr: { 0 }, schlafen: { _ in })
        #expect(await b.gelesen(1000, .kopfsumme) == 0)
        b.lastHoch { true }
        #expect(await b.gelesen(1000, .kopfsumme) > 0)
    }

    // MARK: Threads mit niedriger Prioritaet

    @Test func threadsLaufenMitNiedrigerPrioritaet() async throws {
        let h = Hintergrund(threads: 2)
        #expect(h.threads == 2)
        #expect(h.prioritaet.cpu, "\(h.beschreibung)")
        var gesehen = Set<String>()
        for _ in 0..<8 { gesehen.insert(try await h.ausfuehren { Hintergrund.dieserThread() }) }
        #if os(Linux)
        // nice 10 klappt immer; ioprio nur, wenn der Kern es erlaubt (Container): dann 2/7
        #expect(gesehen.allSatisfy { $0.hasPrefix("nice 10, ") }, "\(gesehen)")
        if h.prioritaet.io { #expect(gesehen.allSatisfy { $0.hasSuffix("ioprio 2/7") }, "\(gesehen)") }
        #else
        #expect(gesehen == ["qos utility"], "\(gesehen)")
        #endif
        // der aufrufende Thread bleibt, wie er war (macOS: die QoS des Testlaufs ist nicht festgelegt)
        #if os(Linux)
        #expect(!Hintergrund.dieserThread().hasPrefix("nice 10,"))
        #endif
        #expect(h.beschreibung.hasPrefix("2 Threads"))
    }

    @Test func ohneSenkenNormalePrioritaet() async throws {
        let h = Hintergrund(threads: 1, senken: false)
        #expect(h.prioritaet == .init(cpu: false, io: false))
        #expect(h.beschreibung.contains("normaler Prioritaet"))
        #if os(Linux)
        #expect(try await h.ausfuehren { Hintergrund.dieserThread() }.hasPrefix("nice 0,"))
        #endif
    }

    @Test func gebremsterLeserLiestAufDenHintergrundThreads() async throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("hintergrund-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: ordner) }
        let daten = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        try Data(daten).write(to: URL(fileURLWithPath: ordner + "/a.bin"))
        let b = Lesebremse(hintergrund: Hintergrund(threads: 1), streamLaeuft: { false })
        let l = GebremsterLeser(try LokaleDatei(pfad: ordner + "/a.bin"), bremse: b, art: .technik)
        #expect(try await l.lies(1000..<5000) == Array(daten[1000..<5000]))
        #expect(b.momentaufnahme().bytes[.technik] == 4000)
        // die Arbeit selbst laeuft dort
        #if os(Linux)
        #expect(try await b.imHintergrund { Hintergrund.dieserThread() }.hasPrefix("nice 10,"))
        #else
        #expect(try await b.imHintergrund { Hintergrund.dieserThread() } == "qos utility")
        #endif

        // Pruefsumme ueber die Hintergrund-Threads gleich der ohne
        let i = try #require(Posix.info(ordner + "/a.bin"))
        let ohne = await Katalog.pruefsumme(ordner + "/a.bin", groesse: i.groesse, geaendert: i.geaendert) { _ in true }
        let h = Hintergrund(threads: 1)
        let mit = await Katalog.pruefsumme(ordner + "/a.bin", groesse: i.groesse, geaendert: i.geaendert, lesen: { fd, ab, n in
            try? await h.ausfuehren { Katalog.stueckLesen(fd, ab, n) }
        }) { _ in true }
        #expect(ohne != nil && ohne == mit)
        // Fehler beim Lesen: keine Summe
        let kaputt = await Katalog.pruefsumme(ordner + "/a.bin", groesse: i.groesse, geaendert: i.geaendert, lesen: { _, _, _ in nil }) { _ in true }
        #expect(kaputt == nil)
    }

    // MARK: Sicherung und Metriken

    @Test func sicherungWartetAuchBeiHoherLast() {
        #expect(Sicherung.aufschieben(streamLaeuft: false, lastHoch: true, wartetSeit: nil, jetzt: 1000))
        // Grund im Log: bei einem Stream die Anfrage, die zuletzt zaehlte (Woche 17. bis 24.11. am Pi)
        #expect(Sicherung.aufschubGrund(stream: false, wer: "GET x") == "die Last ist hoch")
        #expect(Sicherung.aufschubGrund(stream: true, wer: nil) == "ein Stream laeuft")
        #expect(Sicherung.aufschubGrund(stream: true, wer: "GET /dateien/{datei_id}/untertitel/{spur} dat-7 von 127.0.0.1")
            == "ein Stream laeuft: GET /dateien/{datei_id}/untertitel/{spur} dat-7 von 127.0.0.1")
        let l = Laststand()
        #expect(l.streamWer(jetzt: 100) == nil)
        l.medien(jetzt: 100, wer: "GET a")
        l.medien(jetzt: 105)
        #expect(l.streamWer(jetzt: 110) == "GET a" && l.streamLaeuft(jetzt: 110))
        #expect(l.streamWer(jetzt: 105 + Laststand.streamNachlauf) == nil)
        #expect(Sicherung.aufschieben(streamLaeuft: false, lastHoch: true, wartetSeit: 1000, jetzt: 1000 + 3 * 3600 - 1))
        #expect(!Sicherung.aufschieben(streamLaeuft: false, lastHoch: true, wartetSeit: 1000, jetzt: 1000 + 3 * 3600))
        #expect(!Sicherung.aufschieben(streamLaeuft: false, lastHoch: false, wartetSeit: nil, jetzt: 1000))
    }

    @Test func metriken() {
        var a = Messwerte.Abruf(version: "0.3.0", laufzeit: 10)
        var h = Lesebremse.Stand()
        h.gewartet = 7.5; h.gewartetLast = 5; h.zugriffeLast = 12
        a.hintergrund = h
        a.hintergrundThreads = (2, .init(cpu: true, io: false))
        a.lastdruck = Lastdruck.Stand(hoch: true, wechsel: 3, sekundenHoch: 42, loadavg1: 6.8, iowait: 48.5,
                                      fremdCPU: 20, eigenCPU: 2.5, fremdIowait: 44, eigenIOAnteil: 9.5)
        let t = Messwerte.text(Messwerte.Stand(), a)
        for z in ["filmhort_hintergrund_gewartet_sekunden_total 7.5", "filmhort_hintergrund_gewartet_last_sekunden_total 5",
                  "filmhort_hintergrund_zugriffe_last_total 12", "filmhort_hintergrund_threads 2",
                  "filmhort_hintergrund_prioritaet_gesenkt{art=\"cpu\"} 1", "filmhort_hintergrund_prioritaet_gesenkt{art=\"io\"} 0",
                  "filmhort_last_hoch 1", "filmhort_last_hoch_sekunden_total 42", "filmhort_last_hoch_wechsel_total 3",
                  "filmhort_last_fremd_cpu_prozent 20", "filmhort_last_eigen_cpu_prozent 2.5", "filmhort_last_fremd_iowait_prozent 44",
                  "filmhort_last_eigen_io_anteil_prozent 9.5"] {
            #expect(t.contains(z + "\n"), "fehlt: \(z)")
        }
        // ohne Lastdruck (macOS) keine Zeilen dazu
        a.lastdruck = nil
        #expect(!Messwerte.text(Messwerte.Stand(), a).contains("filmhort_last_hoch"))
    }
}
