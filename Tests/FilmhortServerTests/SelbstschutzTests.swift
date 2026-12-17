import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import NIOPosix
import Testing
@testable import filmhort_server

#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Selbstschutz im Dauerbetrieb (Server-Sitzung 31, Auftrag 25 Punkt 3).
@Suite("Selbstschutz", .serialized)
struct SelbstschutzTests {
    @Test func platzwacheMeldetWechselUndGruende() throws {
        let frei = NIOLockedValueBox<[String: Int64]>(["/daten": 5 << 30, "/sicherung": 5 << 30])
        let w = Platzwache(ordner: [.init(pfad: "/daten", grund: .platzKnapp), .init(pfad: "/sicherung", grund: .sicherungPlatzKnapp)],
                           mindestens: 1 << 30, frei: { p in frei.withLockedValue { $0[p] } })
        #expect(w.pruefen().isEmpty && w.gruende.isEmpty)
        frei.withLockedValue { $0["/sicherung"] = 300 << 20 }
        let a = w.pruefen()
        #expect(a == [.init(pfad: "/sicherung", grund: .sicherungPlatzKnapp, frei: 300 << 20, knapp: true)])
        #expect(w.meldung(a[0]).contains("die taegliche Sicherung faellt aus"))
        #expect(w.pruefen().isEmpty, "nur Wechsel, nicht jedes Mal")
        frei.withLockedValue { $0["/daten"] = 100 << 20 }
        _ = w.pruefen()
        #expect(w.gruende == [.platzKnapp, .sicherungPlatzKnapp] && w.istKnapp(.platzKnapp))
        frei.withLockedValue { $0["/daten"] = 2 << 30 }
        let b = w.pruefen()
        #expect(b.count == 1 && !b[0].knapp && w.meldung(b[0]).hasPrefix("Wieder genug Platz in /daten"))
        #expect(w.gruende == [.sicherungPlatzKnapp])

        // Ergebnis: reicht der Platz fuer die Datei und danach noch die Grenze?
        try w.reicht("/daten", bytes: 512 << 20)
        #expect(throws: Platzwache.Mangel.self) { try w.reicht("/daten", bytes: 1600 << 20) }
        do { try w.reicht("/daten", bytes: 1600 << 20) } catch { #expect(error.meldung.code == "platz_knapp") }
        try w.reicht("/unbekannt", bytes: 1 << 40)   // ohne Messung kein Urteil
    }

    @Test func freiBisVorhandenGehtNachOben() async throws {
        try await mitTempVerzeichnis { v in
            #expect(Platzwache.freiBisVorhanden(v + "/gibt/es/nicht") != nil)
            #expect(Platzwache.freiBisVorhanden(v + "/gibt/es/nicht") == Posix.frei(v) || Posix.frei(v) != nil)
        }
    }

    @Test func absturzmarke() async throws {
        try await mitTempVerzeichnis { v in
            #expect(Absturzmarke.setzen(v, jetzt: 1_000) == nil, "erster Start")
            Absturzmarke.entfernen(v)
            #expect(Absturzmarke.setzen(v, jetzt: 2_000) == nil, "sauber beendet")
            // ohne entfernen (Absturz): der naechste Start sieht die alte Marke
            let alt = try #require(Absturzmarke.setzen(v, jetzt: 3_000))
            #expect(alt.hasPrefix("start=\(Zeitformat.iso(2_000)) pid="))
        }
    }

    /// sd_notify an einen echten Datagramm-Socket (wie systemd ihn in NOTIFY_SOCKET nennt).
    @Test func systemdMeldung() throws {
        let pfad = "/tmp/fh-notify-\(getpid())"
        unlink(pfad)
        #if canImport(Glibc)
        let typ = Int32(SOCK_DGRAM.rawValue)
        #else
        let typ = SOCK_DGRAM
        #endif
        let fd = socket(AF_UNIX, typ, 0)
        #expect(fd >= 0)
        defer { close(fd); unlink(pfad) }
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let name = Array(pfad.utf8)
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: name) }
        let r = withUnsafePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(r == 0)
        var zeit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zeit, socklen_t(MemoryLayout<timeval>.size))

        #expect(Systemd.melden("READY=1\nSTATUS=laeuft", socket: pfad))
        var puffer = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &puffer, puffer.count, 0)
        #expect(n > 0 && String(decoding: puffer[0..<max(n, 0)], as: UTF8.self) == "READY=1\nSTATUS=laeuft")

        #expect(!Systemd.melden("WATCHDOG=1", socket: nil), "ohne systemd nichts")
        #expect(!Systemd.melden("WATCHDOG=1", socket: ""))
        #expect(!Systemd.melden("WATCHDOG=1", socket: "/" + String(repeating: "x", count: 200)), "zu lang")
        #expect(!Systemd.melden("WATCHDOG=1", socket: "/tmp/fh-gibt-es-nicht-\(getpid())"))
    }

    /// installieren.sh/aktualisieren.sh erkennen das Binary am Text aus `Systemd.bereit`; kurze
    /// Zeichenketten (bis 15 Bytes) legt Swift nicht lesbar ins Binary.
    @Test func watchdogKennungImSkript() throws {
        let kennung = String(Systemd.bereit.drop { $0 != "," }.dropFirst().drop { $0 == " " })
        #expect(kennung.utf8.count > 15 && Systemd.bereit.hasPrefix("STATUS="))
        let skript = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/linux/gemeinsam.sh")
        let text = try String(contentsOf: skript, encoding: .utf8)
        #expect(text.contains("grep -aq '\(kennung)'"), "gemeinsam.sh sucht \(kennung)")
    }

    @Test func watchdogAbstand() {
        #expect(Systemd.watchdogSekunden([:]) == nil)
        #expect(Systemd.watchdogSekunden(["WATCHDOG_USEC": "60000000"]) == 60)
        #expect(Systemd.watchdogSekunden(["WATCHDOG_USEC": "60000000", "WATCHDOG_PID": "1"], pid: 2) == nil, "gilt einem anderen Prozess")
        #expect(Systemd.watchdogSekunden(["WATCHDOG_USEC": "30000000", "WATCHDOG_PID": "7"], pid: 7) == 30)
        #expect(Systemd.watchdogSekunden(["WATCHDOG_USEC": "0"]) == nil)
    }

    /// Haengt die Datenbank, bleibt das Lebenszeichen aus, und die Pruefung kommt trotzdem zurueck (sonst
    /// greift die Zeitgrenze des Tests; eine Grenze an der Uhr schlug unter Volllast der CI fehl, CI 29305).
    @Test(.timeLimit(.minutes(2))) func lebenszeichen() async {
        // echte Event-Loops wie im Server (eigene Threads, nicht Dispatch: dessen Threads waren in der CI unter
        // Volllast belegt); fertig ist sofort fertig, die grosse Grenze kostet nur im Fehlerfall
        let gruppe = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let loops = gruppe.makeIterator().map { l -> @Sendable (@escaping @Sendable () -> Void) -> Void in { f in l.execute(f) } }
        let schleife = loops[0]
        let gut = await Lebenszeichen.pruefen(schleifen: loops, datenbank: {}, zeitgrenze: 90)
        #expect(gut.ok && gut.haengt.isEmpty)
        let sperre = DispatchSemaphore(value: 0)   // die "Datenbank" wartet, bis der Test sie freigibt
        let schlecht = await Lebenszeichen.pruefen(schleifen: [schleife, { _ in }], datenbank: { sperre.wait() }, zeitgrenze: 0.3)
        sperre.signal()
        #expect(!schlecht.ok && schlecht.haengt.suffix(2) == ["Event-Loop 1", "Datenbank"], "\(schlecht.haengt)")
        try? await gruppe.shutdownGracefully()
    }

    /// `GET /gesundheit` ohne Token: `eingeschraenkt` mit den Gruenden, ohne Grund `ok` ohne `gruende`.
    @Test func gesundheitNenntGruende() async throws {
        let frei = NIOLockedValueBox<Int64>(10 << 30)
        try await HTTPTests.mitServer(anpassen: { d, v in
            d.platzwache = Platzwache(ordner: [.init(pfad: v, grund: .platzKnapp)], mindestens: 1 << 30, frei: { _ in frei.withLockedValue { $0 } })
            d.absturzVorher = true
        }) { u in
            let a = try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false)
            let g = try HTTPTests.decoder.decode(Gesundheit.self, from: Data(a.koerper))
            #expect(a.status == 200 && g.status == "eingeschraenkt" && g.gruende == [.neustartNachAbsturz])
            frei.withLockedValue { $0 = 100 << 20 }
            _ = u.dienste.platzwache?.pruefen()
            let b = try HTTPTests.decoder.decode(Gesundheit.self, from: Data(try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false).koerper))
            #expect(b.gruende == [.platzKnapp, .neustartNachAbsturz])
        }
        try await HTTPTests.mitServer { u in
            let g = try HTTPTests.decoder.decode(Gesundheit.self, from: Data(try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false).koerper))
            #expect(g.status == "ok" && g.gruende == nil)
        }
    }

    /// Umwandler ohne ffmpeg (Server-Sitzung 33): die Abholung mit `kann.arten: []` und `fehlt` kommt sofort
    /// mit 204 zurueck, die Uebersicht nennt den Umwandler, `/gesundheit` den Grund; holt er wieder mit
    /// Werkzeug ab, ist der Grund weg.
    @Test func umwandlerOhneWerkzeugSichtbar() async throws {
        try await HTTPTests.mitServer { u in
            func post(_ text: String) async throws -> HTTPTests.Antwort {
                try await HTTPTests.curl(u, "/api/v1/auftraege/abholen", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", text])
            }
            func gesundheit() async throws -> Gesundheit {
                try HTTPTests.decoder.decode(Gesundheit.self, from: Data(try await HTTPTests.curl(u, "/api/v1/gesundheit", anmelden: false).koerper))
            }
            func uebersicht() async throws -> Auftragsuebersicht {
                try HTTPTests.decoder.decode(Auftragsuebersicht.self, from: Data(try await HTTPTests.curl(u, "/api/v1/auftraege/uebersicht").koerper))
            }
            #expect(try await uebersicht().umwandler == nil)
            let t0 = Posix.jetzt
            let a = try await post(#"{"kann": {"video": [], "audio": [], "arten": []}, "frist": 300, "fehlt": ["ffmpeg"], "umwandler": {"name": "umwandler", "version": "0.3.0"}}"#)
            #expect(a.status == 204 && Posix.jetzt - t0 < 2, "\(a.status)")   // nicht die 2 s Long Poll
            let g = try await gesundheit()
            #expect(g.status == "eingeschraenkt" && g.gruende == [.umwandlerOhneWerkzeug], "\(g)")
            let s = try #require(try await uebersicht().umwandler?.first)
            #expect(s.name == "Test" && s.fehlt == ["ffmpeg"] && s.arten.isEmpty && s.umwandler?.version == "0.3.0", "\(s)")
            // wieder mit Werkzeug: Grund weg, Arten da
            #expect(try await post(#"{"kann": {"arten": ["ton_umwandeln"]}, "frist": 60}"#).status == 204)
            #expect(try await gesundheit().gruende == nil)
            let w = try #require(try await uebersicht().umwandler)
            #expect(w.count == 1 && w[0].fehlt == nil && w[0].arten == [.tonUmwandeln], "\(w)")
            // fehlt nur ein Werkzeug fuer eine Art, die er nicht anbietet (tesseract, Server-Sitzung 34): kein Grund
            #expect(try await post(#"{"kann": {"arten": ["ton_umwandeln", "video_umwandeln"]}, "frist": 60, "fehlt": ["tesseract"]}"#).status == 204)
            #expect(try await gesundheit().gruende == nil)
            let o = try #require(try await uebersicht().umwandler?.first)
            #expect(o.fehlt == ["tesseract"] && o.arten == [.tonUmwandeln, .videoUmwandeln], "\(o)")
            // nach 15 Minuten vergessen
            #expect(u.dienste.katalog.umwandlermeldungen.staende(jetzt: Posix.jetzt + Umwandlermeldungen.gueltig + 1) == nil)
        }
    }
}
