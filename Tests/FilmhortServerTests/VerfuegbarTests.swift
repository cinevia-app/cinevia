import FilmhortProtokoll
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

/// `verfuegbar_grund` vollstaendig (Auftrag 15 Schritt 3): `abbild_fehlt`, `quelle_nicht_erreichbar`,
/// `wird_kopiert`; die Titelliste filtert mit `?verfuegbar=`.
@Suite("Verfuegbarkeit", .serialized, .timeLimit(.minutes(3)))
struct VerfuegbarTests {
    typealias H = HTTPTests

    static func liste(_ k: Katalog, verfuegbar: Bool? = nil) throws -> [TitelKurz] {
        var f = TitelFilter()
        f.verfuegbar = verfuegbar
        return try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, filter: f, limit: 100, ab: 0, erreichbar: k.erreichbarkeit()).eintraege
    }

    @Test func alleGruendeUndFilter() async throws {
        try await mitTempVerzeichnis { v in
            let a = v + "/a", b = v + "/b"
            try schreibe(a + "/Zeta (2006).mkv", [1, 2, 3])
            try schreibe(a + "/Eta (2007).iso", [4, 5, 6, 7])
            try schreibe(b + "/Theta (2008).mkv", [8, 9])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [a, b])
            try await k.einlesen(quellen)
            #expect(try Self.liste(k, verfuegbar: false).isEmpty && Self.liste(k, verfuegbar: true).count == 3)
            // Eta: Abbild weg, Sidecar da
            #expect(k.sidecarsSchreiben(titel: try ExportTests.nummer(k, "eta")) == 1)
            try FileManager.default.removeItem(atPath: a + "/Eta (2007).iso")
            // Theta: Quelle weg (Mount)
            try FileManager.default.moveItem(atPath: b, toPath: v + "/b-weg")
            try await k.einlesen(quellen)

            // Zeta: die Datei waechst, waehrend das Einlesen den zweiten Blick tut. Sie waechst alle 50 ms,
            // bis das Einlesen fertig ist, und zwar auf einem eigenen Thread: ein einzelnes Anhaengen nach
            // 400 ms (Pipeline 29124) und ein Schreiber als Task (29174) kamen unter CI-Last nicht rechtzeitig
            // dran, der kooperative Pool war voll; dann sah das Einlesen keine Aenderung.
            k.zweiterBlickSekunden = 1.5
            try schreibe(a + "/Zeta (2006).mkv", [1, 2, 3, 4])
            let fertig = NIOLockedValueBox(false)
            let schreiber = Thread {
                while !fertig.withLockedValue({ $0 }) {
                    if let h = FileHandle(forWritingAtPath: a + "/Zeta (2006).mkv") {
                        h.seekToEndOfFile(); h.write(Data([5])); try? h.close()
                    }
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            schreiber.start()
            try await Task.sleep(for: .milliseconds(100))
            let e: Katalog.Einlesen
            do { e = try await k.einlesen(quellen) } catch { fertig.withLockedValue { $0 = true }; throw error }
            fertig.withLockedValue { $0 = true }
            #expect(e.nochGeschrieben == 1, "\(e)")
            var t = try Self.liste(k)
            func grund(_ n: String) -> String? { t.first { $0.titel.hasPrefix(n) }?.verfuegbarGrund }
            #expect(grund("Zeta") == "wird_kopiert" && grund("Eta") == "abbild_fehlt" && grund("Theta") == "quelle_nicht_erreichbar",
                    "\(t.map { ($0.titel, $0.verfuegbarGrund ?? "-") })")
            #expect(t.allSatisfy { !$0.verfuegbar })
            #expect(try Self.liste(k, verfuegbar: false).count == 3 && Self.liste(k, verfuegbar: true).isEmpty)

            // Kopie fertig (zweiter Blick sieht keine Aenderung mehr), Mount wieder da
            k.zweiterBlickSekunden = 0
            try FileManager.default.moveItem(atPath: v + "/b-weg", toPath: b)
            try await k.einlesen(quellen)
            t = try Self.liste(k)
            #expect(grund("Zeta") == nil && grund("Theta") == nil && grund("Eta") == "abbild_fehlt")
            #expect(try Self.liste(k, verfuegbar: false).map(\.titel) == ["Eta"])
        }
    }

    /// Liste 22 Punkt 4 (Server-Sitzung 22): eine Kopie ueber eine Datei, die der Katalog kennt, waechst zwischen
    /// zwei Einlesevorgaengen. Der Beobachter sieht die neue Groesse, der Titel ist sofort `wird_kopiert`;
    /// das naechste Einlesen (nach der Ruhezeit, Kopie fertig) hebt es wieder auf.
    @Test func kopieZwischenZweiEinlesen() async throws {
        try await mitTempVerzeichnis { v in
            let a = v + "/a"
            try schreibe(a + "/Iota (2009).mkv", [1, 2, 3])
            try schreibe(a + "/Kappa (2010).mkv", [4, 5])
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.zweiterBlickSekunden = 0
            let quellen = Katalog.quellen(aus: [a])
            try await k.einlesen(quellen)
            let b = try #require(Beobachter(ruhe: 60, logger: .init(label: "test")))
            b.angleichen(quellen)
            defer { b.beenden() }

            // Kopie beginnt ueber der bekannten Datei: abgeschnitten (Ereignis des Kerns), dann waechst sie
            try Data([9]).write(to: URL(fileURLWithPath: a + "/Iota (2009).mkv"))
            b.gemeldetFuerTest()
            #expect(b.taktFuerTest() == [a + "/Iota (2009).mkv"])
            let h = try #require(FileHandle(forWritingAtPath: a + "/Iota (2009).mkv"))
            h.seekToEndOfFile(); h.write(Data(repeating: 7, count: 100)); try h.close()
            // reines Schreiben kurz nach dem letzten Blick: gedrosselt, kommt mit dem naechsten Takt
            b.gemeldetFuerTest(nurGeschrieben: true)
            let gemeldet = b.taktFuerTest()
            #expect(gemeldet == [a + "/Iota (2009).mkv"], "\(gemeldet)")
            #expect(try k.wachsendGemeldet(gemeldet).count == 1)
            // zweites Mal: schon markiert; eine unbekannte Datei: nichts
            #expect(try k.wachsendGemeldet(gemeldet).isEmpty)
            #expect(try k.wachsendGemeldet([a + "/neu.mkv", "/anderswo/x.mkv"]).isEmpty)
            var t = try Self.liste(k)
            #expect(t.first { $0.titel.hasPrefix("Iota") }?.verfuegbarGrund == "wird_kopiert")
            #expect(t.first { $0.titel.hasPrefix("Kappa") }?.verfuegbar == true)
            // gleiche Groesse wie im Katalog (nur die Zeit beruehrt): kein wird_kopiert
            #expect(try k.wachsendGemeldet([a + "/Kappa (2010).mkv"]).isEmpty)

            // Kopie fertig, das Einlesen nach der Ruhezeit sieht sie fertig
            try await k.einlesen(quellen)
            t = try Self.liste(k)
            #expect(t.allSatisfy { $0.verfuegbar }, "\(t.map { ($0.titel, $0.verfuegbarGrund ?? "-") })")
        }
    }

    @Test func gewachsenVergleichtNurDieGroesse() {
        let alt = ["a.mkv": "10|100", "b.mkv": "20|100", "S01": "d", "c.mkv": "5|1"]
        let neu = ["a.mkv": "30|160", "b.mkv": "20|170", "S01": "d", "d.mkv": "1|1"]
        #expect(Beobachter.gewachsen(alt: alt, neu: neu) == ["a.mkv"])
    }

    @Test func ueberHTTP() async throws {
        try await H.mitServer { u in
            let ja = try await H.curl(u, "/api/v1/titel?verfuegbar=true")
            let nein = try await H.curl(u, "/api/v1/titel?verfuegbar=false")
            #expect(ja.status == 200 && nein.status == 200)
            let l = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(ja.koerper))
            let n = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(nein.koerper))
            #expect(!l.eintraege.isEmpty && l.eintraege.allSatisfy(\.verfuegbar) && n.eintraege.isEmpty)
            let f = try await H.curl(u, "/api/v1/titel?verfuegbar=vielleicht")
            #expect(f.status == 400 && String(decoding: f.koerper, as: UTF8.self).contains("verfuegbar"))
        }
    }
}
