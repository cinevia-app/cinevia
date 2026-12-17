import Foundation
import Testing
import FilmhortProtokoll
@testable import filmhort_server

/// Schutz vor Dauerfeuer und Lastspitzen (Server-Sitzung 17): Anfragegrenze, `last` in `/server`,
/// Einlesen waehrend Kopiervorgaengen und Streams.
@Suite("Anfragegrenze und Last", .serialized, .timeLimit(.minutes(3)))
struct AnfragegrenzeTests {
    @Test func eimerFuelltSichUndMeldetEinmal() {
        let g = Anfragegrenze(jeSekunde: 2, spitze: 3, meldeAbstand: 60)
        #expect(g.pruefen("a", jetzt: 100) == .frei)
        #expect(g.pruefen("a", jetzt: 100) == .frei)
        #expect(g.pruefen("a", jetzt: 100) == .frei)
        // Eimer leer: eine Marke kommt nach 0,5 s, Retry-After mindestens 1
        #expect(g.pruefen("a", jetzt: 100) == .abgewiesen(warten: 1, melden: true, zuvor: 0))
        #expect(g.pruefen("a", jetzt: 100.1) == .abgewiesen(warten: 1, melden: false, zuvor: 0))
        // anderer Schluessel hat seinen eigenen Eimer
        #expect(g.pruefen("b", jetzt: 100.1) == .frei)
        #expect(g.pruefen("a", jetzt: 100.6) == .frei)
        // schwere Anfrage (Gewicht 3) wartet, bis drei Marken da sind
        #expect(g.pruefen("a", gewicht: 3, jetzt: 100.6) == .abgewiesen(warten: 2, melden: false, zuvor: 0))
        // nach dem Meldeabstand gilt die naechste Ueberschreitung als neu, mit der Zahl der vorigen
        for _ in 0..<3 { _ = g.pruefen("a", jetzt: 200) }
        #expect(g.pruefen("a", jetzt: 200) == .abgewiesen(warten: 1, melden: true, zuvor: 3))
        #expect(Anfragegrenze.gewicht(limit: nil) == 1 && Anfragegrenze.gewicht(limit: 50) == 1)
        #expect(Anfragegrenze.gewicht(limit: 51) == 2 && Anfragegrenze.gewicht(limit: 200) == 4)
    }

    @Test func cpuZaehlerAusProcStat() {
        let z = Laststand.cpuZaehler("cpu  100 0 50 800 40 5 5 0 0 0\ncpu0 1 2 3 4 5\n")
        #expect(z?.gesamt == 1000 && z?.iowait == 40)
        #expect(Laststand.cpuZaehler("intr 1 2 3") == nil)
    }

    @Test func katalogroutenBekommen429MedienNicht() async throws {
        // Die Uhr der Grenze steht: unter Last (voller Lauf, 42 s statt 2 s) fuellte sich der Eimer
        // zwischen den curl-Aufrufen sonst wieder auf, und es kam kein 429
        try await HTTPTests.mitServer(anpassen: { d, _ in d.anfragegrenze = Anfragegrenze(jeSekunde: 1, spitze: 3, uhr: { 1000 }) }) { u in
            // curl je Anfrage eine neue Verbindung: es zaehlt das Token
            var status: [Int] = []
            var abgewiesen: HTTPTests.Antwort?
            for _ in 0..<6 {
                let a = try await HTTPTests.curl(u, "/api/v1/titel?limit=1")
                status.append(a.status)
                if a.status == 429, abgewiesen == nil { abgewiesen = a }
            }
            #expect(status == [200, 200, 200, 429, 429, 429])
            let a = try #require(abgewiesen)
            #expect(Int(a.kopf["retry-after"] ?? "") ?? 0 >= 1)
            let f = try JSONSerialization.jsonObject(with: Data(a.koerper)) as? [String: Any]
            #expect(f?["code"] as? String == "zu_viele_anfragen" && f?["detail_code"] as? String == "anfragegrenze")
            #expect((f?["detail_werte"] as? [String: Any])?["je_sekunde"] as? Int == 1)
            // Stream, Bilder und Ereignisse zaehlen nicht
            let dat = try #require(u.ids["klein.mkv"])
            for _ in 0..<5 {
                #expect(try await HTTPTests.curl(u, "/api/v1/dateien/\(dat)/stream", ["-r", "0-9"]).status == 206)
            }
            // eine Ueberschreitung, eine Audit-Zeile und eine Logzeile
            let audit = u.dienste.audit.eintraege(limit: 50).filter { $0.art == "anfragegrenze" }
            #expect(audit.count == 1 && audit.first?.von.hasPrefix("token:tok-") == true)
            #expect(u.mitschrift.alle.filter { $0.contains("Anfragegrenze:") }.count == 1)
            // Last: der Stream eben zaehlt als laufend
            let s = try HTTPTests.decoder.decode(ServerAuskunft.self, from: Data(try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).koerper))
            #expect(s.last?.loadavg?.count == 3 && s.last?.kerne ?? 0 >= 1 && s.last?.streamLaeuft == true)
            #expect(s.last?.katalogMs != nil)
            #if os(Linux)
            #expect(s.last?.iowaitProzent != nil)
            #endif
        }
    }

    @Test func ohneTokenZaehltDieVerbindung() async throws {
        try await HTTPTests.mitServer(anpassen: { d, _ in d.anfragegrenze = Anfragegrenze(jeSekunde: 1, spitze: 2, uhr: { 1000 }) }) { u in
            // drei Anfragen auf einer Verbindung (curl mit mehreren URLs haelt sie offen)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "--http1.1", "-k", "-w", "%{http_code}\n"]
                + (0..<4).flatMap { _ in ["-o", "/dev/null", u.url("/api/v1/server")] }
            let aus = Pipe()
            p.standardOutput = aus
            try await p.laufenLassen()
            let codes = String(decoding: aus.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            #expect(codes == ["200", "200", "429", "429"])
            #expect(u.dienste.audit.eintraege(limit: 50).first { $0.art == "anfragegrenze" }?.von.hasPrefix("adresse:") == true)
            // eine neue Verbindung hat ihren eigenen Eimer
            #expect(try await HTTPTests.curl(u, "/api/v1/server", anmelden: false).status == 200)
        }
    }

    @Test func wachsendeDateiBleibtOhneTechnik() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            try schreibe(q + "/fertig.mkv", (0..<1000).map { UInt8($0 % 256) })
            try schreibe(q + "/kopie.mkv", [0x1A, 0x45, 0xDF, 0xA3])
            // rsync schreibt in einen versteckten Tempnamen und benennt am Ende um
            try schreibe(q + "/.Film.mkv.Xa81bQ", [0x1A, 0x45, 0xDF, 0xA3])
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            katalog.zweiterBlickSekunden = 0.4
            // Kopie laeuft: alle 50 ms ein Stueck mehr
            let schreiber = Task.detached {
                let h = try FileHandle(forWritingTo: URL(fileURLWithPath: q + "/kopie.mkv"))
                while !Task.isCancelled {
                    h.seekToEndOfFile(); h.write(Data(repeating: 0, count: 4096))
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try h.close()
            }
            let e = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            schreiber.cancel()
            _ = await schreiber.result
            #expect(e.gesamt == 2 && e.nochGeschrieben == 1)
            #expect(try katalog.fassungKennungen().keys.sorted() == ["fertig.mkv"])
            // Kopie fertig: beim naechsten Lauf kommt sie dazu
            let e2 = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            #expect(e2.nochGeschrieben == 0)
            #expect(try katalog.fassungKennungen().keys.sorted() == ["fertig.mkv", "kopie.mkv"])
        }
    }
}
