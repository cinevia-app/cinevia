import Foundation
import Testing
import FilmhortKern
import FilmhortProtokoll
import NIOConcurrencyHelpers
@testable import filmhort_server

/// Lesen im Hintergrund, solange ein Stream laeuft (Server-Sitzung 36, Auftrag 30 Punkt 3).
@Suite("Lesebremse", .serialized, .timeLimit(.minutes(2)))
struct LesebremseTests {
    /// Uhr, die nur beim Schlafen weiterlaeuft.
    final class Uhr: Sendable {
        let zeit = NIOLockedValueBox(1000.0)
        let geschlafen = NIOLockedValueBox(0.0)
        var jetzt: Double { zeit.withLockedValue { $0 } }
        func bremse(rate: Double, suchkosten: Double = 0, vorlauf: Double = 0, stream: NIOLockedValueBox<Bool>) -> Lesebremse {
            Lesebremse(rate: rate, suchkosten: suchkosten, vorlauf: vorlauf, streamLaeuft: { stream.withLockedValue { $0 } },
                       uhr: { self.jetzt }, schlafen: { s in
                           self.zeit.withLockedValue { $0 += s }
                           self.geschlafen.withLockedValue { $0 += s }
                       })
        }
    }

    @Test func ohneStreamWartetNichtsUndZaehlt() async {
        let u = Uhr(), stream = NIOLockedValueBox(false)
        let b = u.bremse(rate: 1_000_000, suchkosten: 500_000, stream: stream)
        for _ in 0..<100 { #expect(await b.gelesen(1 << 20, .technik) == 0) }
        #expect(u.geschlafen.withLockedValue { $0 } == 0)
        let s = b.momentaufnahme()
        #expect(s.bytes[.technik] == 100 << 20 && s.zugriffe[.technik] == 100 && s.gewartet == 0)
    }

    @Test func mitStreamHaeltDieRate() async {
        let u = Uhr(), stream = NIOLockedValueBox(true)
        let b = u.bremse(rate: 1_048_576, stream: stream)   // 1 MiB/s, keine Suchkosten, kein Vorlauf
        let start = u.jetzt
        for _ in 0..<10 { await b.gelesen(1 << 20, .pruefsumme, folgt: true) }
        // 10 MiB bei 1 MiB/s: 10 s
        #expect(abs(u.jetzt - start - 10) < 1e-9)
        #expect(abs(b.momentaufnahme().gewartet - 10) < 1e-9)
    }

    @Test func suchkostenNurBeiSprung() async {
        let u = Uhr(), stream = NIOLockedValueBox(true)
        let b = u.bremse(rate: 1000, suchkosten: 1000, stream: stream)
        #expect(abs(await b.gelesen(1000, .technik, folgt: true) - 1) < 1e-9)
        #expect(abs(await b.gelesen(1000, .technik, folgt: false) - 2) < 1e-9)
        // 64 kleine Zugriffe quer durch die Datei kosten vor allem die Kopfbewegung
        let vorher = u.jetzt
        for _ in 0..<64 { await b.gelesen(10, .technik) }
        #expect(abs(u.jetzt - vorher - 64 * 1.01) < 1e-6)
    }

    @Test func vorlaufLaesstKleineZugriffeDurch() async {
        let u = Uhr(), stream = NIOLockedValueBox(true)
        let b = u.bremse(rate: 1000, vorlauf: 0.5, stream: stream)
        #expect(await b.gelesen(400, .technik) == 0)   // 0,4 s Vorsprung
        #expect(abs(await b.gelesen(400, .technik) - 0.3) < 1e-9)   // 0,8 s, davon 0,5 frei
    }

    @Test func streamEndetSchuldVerfaellt() async {
        let u = Uhr(), stream = NIOLockedValueBox(true)
        let b = u.bremse(rate: 1000, stream: stream)
        #expect(await b.gelesen(5000, .technik) > 4.9)
        stream.withLockedValue { $0 = false }
        #expect(await b.gelesen(5000, .technik) == 0)
        // Stream wieder da: es zaehlt nur, was ab jetzt gelesen wird
        stream.withLockedValue { $0 = true }
        #expect(abs(await b.gelesen(1000, .technik) - 1) < 1e-9)
    }

    /// Start: die Bremse zaehlt schon beim ersten Einlesen, bremst aber erst mit der nachgereichten Stream-Abfrage.
    @Test func streamAbfrageNachgereicht() async {
        let b = Lesebremse(rate: 1, suchkosten: 1_000_000, uhr: { 0 }, schlafen: { _ in })
        #expect(await b.gelesen(1 << 20, .technik) == 0)
        b.streamLaeuft { true }
        #expect(await b.gelesen(1, .technik) > 0)
        #expect(b.momentaufnahme().zugriffe[.technik] == 2 && b.momentaufnahme().bytes[.technik] == (1 << 20) + 1)
    }

    /// Soak Server-Sitzung 37: die Stream-Frage wuchs bei jedem `gelesen` um zwei Thunks (Closure direkt im
    /// `NIOLockedValueBox`), nach einigen tausend MiB Pruefsumme lief der Stapel ueber (SIGBUS). Jetzt bleibt sie
    /// gleich tief, egal wie oft gefragt wird.
    @Test func streamFrageWaechstNichtMitJedemZugriff() async {
        let gefragt = NIOLockedValueBox(0)
        let b = Lesebremse(rate: 1e12, suchkosten: 0, vorlauf: 1e9, streamLaeuft: { gefragt.withLockedValue { $0 += 1 }; return true },
                           uhr: { 0 }, schlafen: { _ in })
        for _ in 0..<200_000 { await b.gelesen(1, .pruefsumme, folgt: true) }
        #expect(gefragt.withLockedValue { $0 } == 200_000)
        b.streamLaeuft { false }
        for _ in 0..<200_000 { await b.gelesen(1, .pruefsumme, folgt: true) }
        #expect(b.momentaufnahme().zugriffe[.pruefsumme] == 400_000)
    }

    @Test func gebremsterLeserErkenntFortlaufendesLesen() async throws {
        let u = Uhr(), stream = NIOLockedValueBox(true)
        let b = u.bremse(rate: 1000, suchkosten: 1000, stream: stream)
        let l = GebremsterLeser(Speicherleser(Array(repeating: 7, count: 10_000)), bremse: b, art: .technik)
        #expect(l.groesse == 10_000)
        #expect(try await l.lies(0..<1000).count == 1000)      // erster Zugriff: Sprung, 2 s
        _ = try await l.lies(1000..<2000)                      // fortlaufend, 1 s
        _ = try await l.lies(5000..<6000)                      // Sprung, 2 s
        #expect(abs(u.geschlafen.withLockedValue { $0 } - 5) < 1e-9)
        #expect(b.momentaufnahme().bytes[.technik] == 3000 && b.momentaufnahme().zugriffe[.technik] == 3)
    }

    /// Ersetzt "einlesenGedrosseltWaehrendEinesStreams" (Pause je Datei bis Server-Sitzung 35).
    @Test func einlesenWaehrendEinesStreamsGebremstMitMesswerten() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            for i in 0..<4 { try schreibe(q + "/film\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            // Echte Uhr: jeder Zugriff kostet mindestens 0,25 s (1000 Bytes Suchkosten bei 4000 B/s)
            let bremse = Lesebremse(rate: 4000, suchkosten: 1000, vorlauf: 0, streamLaeuft: { true })
            katalog.lesebremse = bremse
            let start = Date()
            let e = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            #expect(e.technikGelesen == 4 && e.gebremst == 4)
            #expect(Date().timeIntervalSince(start) >= 1.0)
            let s = bremse.momentaufnahme()
            #expect((s.bytes[.technik] ?? 0) > 0 && s.gewartet >= 1.0)
            // Kopfsumme: 1000 Bytes vorn, hinten nichts mehr
            #expect(s.bytes[.kopfsumme] == 4000)
            let st = katalog.einlesestand.withLockedValue { $0 }
            #expect(st.laeufe == 1 && st.technikGesamt == 4 && st.letzteTechnik == 4 && st.letzteGebremst == 4)
            #expect(st.laeuftSeit == nil && (st.letzteSekunden ?? 0) >= 1.0)
        }
    }

    /// `einlesen` in `GET /einstellungen` (Server-Sitzung 45): Schritt, Technik n von m und Bremse waehrend des Laufs,
    /// danach der letzte Lauf. Die Bremse schlaeft nicht wirklich, sie schaut nur nach, was der Stand gerade sagt.
    @Test func einlesenStandWaehrendUndNachDemLauf() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            for i in 0..<3 { try schreibe(q + "/film\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            #expect(katalog.einlesenStand() == EinlesenStand())
            let k = NIOLockedValueBox<Katalog?>(nil)
            let gesehen = NIOLockedValueBox<[EinlesenStand]>([])
            let bremse = Lesebremse(rate: 1_000_000, suchkosten: 1_000_000, vorlauf: 0, streamLaeuft: { true }, lastHoch: { true },
                                    schlafen: { _ in
                                        if let s = k.withLockedValue({ $0 })?.einlesenStand() { gesehen.withLockedValue { $0.append(s) } }
                                    })
            k.withLockedValue { $0 = katalog }
            katalog.lesebremse = bremse
            let e = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            #expect(e.technikGelesen == 3)
            let alle = gesehen.withLockedValue { $0 }
            let technik = alle.filter { $0.schritt == "technik" }
            #expect(!technik.isEmpty)
            #expect(technik.allSatisfy { $0.technikGesamt == 3 && ($0.technikFertig ?? 9) < 3 && $0.bremse == "stream_und_last" && $0.laeuftSeit != nil })
            #expect(Set(technik.compactMap(\.technikFertig)) == [0, 1, 2])
            // Kopfsummen nach der Technik: Schritt abschluss, ohne Zahlen der Technik
            #expect(alle.contains { $0.schritt == "abschluss" && $0.technikGesamt == nil })
            let danach = katalog.einlesenStand()
            #expect(danach.laeuftSeit == nil && danach.schritt == nil && danach.bremse == nil)
            #expect(danach.zuletzt != nil && danach.zuletztTechnik == 3 && (danach.zuletztSekunden ?? -1) >= 0)
        }
    }

    @Test func einlesenOhneStreamUngebremst() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            for i in 0..<4 { try schreibe(q + "/film\(i).mkv", (0..<1000).map { UInt8(($0 + i) % 256) }) }
            let katalog = try Katalog(pfad: v + "/katalog.sqlite")
            let bremse = Lesebremse(rate: 1, suchkosten: 1_000_000, streamLaeuft: { false })
            katalog.lesebremse = bremse
            let e = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            #expect(e.technikGelesen == 4 && e.gebremst == 0)
            #expect(bremse.momentaufnahme().gewartet == 0)
            // Zweiter Lauf: die Koepfe sind kaputt (kein Matroska), also liest er sie noch einmal; ein Lauf mehr
            let e2 = try await katalog.einlesen(Katalog.quellen(aus: [q]))
            let st = katalog.einlesestand.withLockedValue { $0 }
            #expect(st.laeufe == 2 && st.technikGesamt == UInt64(4 + e2.technikGelesen) && st.letzteTechnik == e2.technikGelesen)
        }
    }

    @Test func metrikenDesEinlesens() {
        var a = Messwerte.Abruf(version: "0.3.0", laufzeit: 10)
        a.jetzt = 500
        a.einlesen = Katalog.Einlesestand(laeufe: 3, sekundenGesamt: 12.5, technikGesamt: 146, letzteSekunden: 2.25,
                                          letzteTechnik: 7, letzteGebremst: 2, laeuftSeit: 480)
        var h = Lesebremse.Stand()
        h.bytes[.technik] = 1234; h.zugriffe[.technik] = 5; h.bytes[.pruefsumme] = 1 << 30; h.gewartet = 3.5
        a.hintergrund = h
        let t = Messwerte.text(Messwerte.Stand(), a)
        for z in ["filmhort_einlesen_laeufe_total 3", "filmhort_einlesen_sekunden_total 12.5",
                  "filmhort_einlesen_technik_dateien_total 146", "filmhort_einlesen_letzter_lauf_sekunden 2.25",
                  "filmhort_einlesen_letzter_lauf_technik_dateien 7", "filmhort_einlesen_letzter_lauf_gebremst_dateien 2",
                  "filmhort_einlesen_laeuft_sekunden 20",
                  "filmhort_hintergrund_gelesen_bytes_total{art=\"technik\"} 1234",
                  "filmhort_hintergrund_gelesen_bytes_total{art=\"kopfsumme\"} 0",
                  "filmhort_hintergrund_gelesen_bytes_total{art=\"pruefsumme\"} 1073741824",
                  "filmhort_hintergrund_zugriffe_total{art=\"technik\"} 5",
                  "filmhort_hintergrund_gewartet_sekunden_total 3.5"] {
            #expect(t.contains(z + "\n"), "fehlt: \(z)")
        }
        // Vor dem ersten fertigen Lauf: keine Werte des letzten Laufs
        a.einlesen = Katalog.Einlesestand()
        let t2 = Messwerte.text(Messwerte.Stand(), a)
        #expect(!t2.contains("filmhort_einlesen_letzter_lauf_sekunden") && t2.contains("filmhort_einlesen_laeuft_sekunden 0\n"))
    }
}

/// Faellige Sicherung waehrend eines Streams (Server-Sitzung 36).
@Suite("Sicherung wartet auf den Stream")
struct SicherungAufschubTests {
    @Test func wartetHoechstensDreiStunden() {
        #expect(!Sicherung.aufschieben(streamLaeuft: false, wartetSeit: nil, jetzt: 1000))
        #expect(!Sicherung.aufschieben(streamLaeuft: false, wartetSeit: 500, jetzt: 1000))
        #expect(Sicherung.aufschieben(streamLaeuft: true, wartetSeit: nil, jetzt: 1000))
        #expect(Sicherung.aufschieben(streamLaeuft: true, wartetSeit: 1000, jetzt: 1000 + 3 * 3600 - 1))
        #expect(!Sicherung.aufschieben(streamLaeuft: true, wartetSeit: 1000, jetzt: 1000 + 3 * 3600))
    }
}
