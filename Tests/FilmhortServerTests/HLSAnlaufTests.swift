import FilmhortKern
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import filmhort_server

private let ffmpeg = testWerkzeug("ffmpeg")

/// Anlauf je HLS-Stream (HLS/HLS+Anlauf.swift, Server-Sitzung 46, Auftrag 40 Punkt 2): Vorrang, Ruhe im Hintergrund,
/// Vorlesen, Messung. Uhr und Schlafen sind eingestellt wie in `HintergrundarbeitTests`, nichts haengt an der echten Uhr.
@Suite("HLS-Anlauf", .timeLimit(.minutes(3)))
struct HLSAnlaufTests {
    /// Uhr, die nur weitergeht, wenn jemand schlaeft oder der Test sie stellt.
    final class Uhr: Sendable {
        let t = NIOLockedValueBox(1000.0)
        var jetzt: Double { t.withLockedValue { $0 } }
        func vor(_ s: Double) { t.withLockedValue { $0 += s } }
        func anlauf() -> Anlauf { Anlauf(uhr: { self.jetzt }, schlafen: { s in self.vor(s) }) }
    }

    @Test func anlaufBeginntMitDerErstenAnfrageUndEndetNachDreiSegmentenJeArt() {
        let u = Uhr(), a = u.anlauf()
        #expect(!a.aktiv())
        #expect(a.anfrage("dat-1||1"))
        #expect(a.aktiv() && !a.aktiv(ausser: "dat-1||1"))
        for n in 0..<3 {
            #expect(a.anfrage("dat-1||1", praefix: "v", nummer: n))
            _ = a.geliefert("dat-1||1", praefix: "v", name: "v-\(n).m4s", seit: u.jetzt)
        }
        // Video allein reicht nicht, der Ton gehoert zum Start
        #expect(a.aktiv())
        for n in 0..<3 {
            #expect(a.anfrage("dat-1||1", praefix: "a2", nummer: n))
            _ = a.geliefert("dat-1||1", praefix: "a2", name: "a2-\(n).m4s", seit: u.jetzt)
        }
        #expect(!a.aktiv())
        #expect(!a.anfrage("dat-1||1", praefix: "v", nummer: 3))
        #expect(a.momentaufnahme().anlaeufe == 1 && a.momentaufnahme().aktiv == 0)
    }

    @Test func anlaufEndetSpaetestensNachZehnSekunden() {
        let u = Uhr(), a = u.anlauf()
        a.anfrage("s", praefix: "v", nummer: 0)
        u.vor(Anlauf.sekunden - 0.1)
        #expect(a.aktiv())
        u.vor(0.2)
        #expect(!a.aktiv())
        #expect(!a.anfrage("s", praefix: "v", nummer: 1))
    }

    /// Nach einer Pause von mehr als 20 s und nach einem Sprung (Spulen) beginnt ein neuer Anlauf; der naechste Ton nach
    /// dem Sprung beginnt keinen weiteren.
    @Test func pauseUndSprungBeginnenNeu() {
        let u = Uhr(), a = u.anlauf()
        a.anfrage("s", praefix: "v", nummer: 100)
        a.anfrage("s", praefix: "a2", nummer: 100)
        u.vor(15)
        #expect(!a.anfrage("s", praefix: "v", nummer: 101))
        #expect(!a.anfrage("s", praefix: "v", nummer: 103))     // Player laesst eines aus: kein Sprung
        #expect(a.anfrage("s", praefix: "v", nummer: 300))      // Sprung
        #expect(a.anfrage("s", praefix: "a2", nummer: 300))
        #expect(a.momentaufnahme().anlaeufe == 2)
        u.vor(Anlauf.pause + 1)
        #expect(a.anfrage("s", praefix: "v", nummer: 301))      // nach der Pause wieder Anlauf
        #expect(a.momentaufnahme().anlaeufe == 3)
    }

    /// Lauf 45 am Pi: S71 las nur `master.m3u8`, 18 s spaeter begann der Player (innerhalb der Pause). Ohne Segment und
    /// nach Ablauf des Fensters beginnt die naechste Anfrage einen neuen Anlauf: gemessen ab dem Player, mit Vorrang.
    /// Zwei Zuschauer derselben Datei an verschiedenen Stellen (Soak lokal, Server-Sitzung 49): je ein Stream, kein
    /// "Sprung" bei jeder Anfrage. Unter einem gemeinsamen Schluessel (bis Sitzung 48) begann jede Anfrage neu.
    @Test func zweiZuschauerDerselbenDateiSindZweiStroeme() {
        let s1 = Anlauf.schluessel(datei: "dat-18", playlist: nil, winkel: "1", token: 7, adresse: "192.168.1.20")
        let s2 = Anlauf.schluessel(datei: "dat-18", playlist: nil, winkel: "1", token: 9, adresse: "192.168.1.21")
        #expect(s1 != s2)
        #expect(s1 != Anlauf.schluessel(datei: "dat-18", playlist: nil, winkel: "1", token: 7, adresse: "192.168.1.21"), "gleiches Token, anderes Geraet")
        #expect(s1 == Anlauf.schluessel(datei: "dat-18", playlist: nil, winkel: "1", token: 7, adresse: "192.168.1.20"))
        #expect(s1 != Anlauf.schluessel(datei: "dat-18", playlist: "2", winkel: "1", token: 7, adresse: "192.168.1.20"))
        let u = Uhr(), a = u.anlauf()
        for n in 0..<6 {   // abwechselnd: der eine bei 26 ff., der andere bei 6 ff.
            a.anfrage(s1, praefix: "v", nummer: 26 + n)
            u.vor(1)
            a.anfrage(s2, praefix: "v", nummer: 6 + n)
            u.vor(1)
        }
        #expect(a.momentaufnahme().anlaeufe == 2)
        // zum Vergleich der alte Fall: ein Schluessel fuer beide, jede Anfrage ein Sprung
        let alt = u.anlauf()
        for n in 0..<3 {
            alt.anfrage("dat-18||1", praefix: "v", nummer: 26 + n)
            alt.anfrage("dat-18||1", praefix: "v", nummer: 6 + n)
        }
        #expect(alt.momentaufnahme().anlaeufe == 6)
    }

    @Test func nurMasterVorherBeginntNeuNachDemFenster() throws {
        let u = Uhr(), a = u.anlauf()
        a.anfrage("s")
        _ = a.geliefert("s", praefix: "", name: "master.m3u8", seit: u.jetzt)
        u.vor(5)
        #expect(a.anfrage("s"))                                   // innerhalb des Fensters: derselbe Anlauf
        u.vor(13)
        #expect(!a.aktiv())
        let beginn = u.jetzt
        #expect(a.anfrage("s"))                                   // Player: neuer Anlauf
        #expect(a.aktiv() && a.momentaufnahme().anlaeufe == 2)
        #expect(a.anfrage("s", praefix: "v", nummer: 0))
        u.vor(0.3)
        _ = a.geliefert("s", praefix: "v", name: "v-0.m4s", seit: beginn)
        #expect(a.anfrage("s", praefix: "a2", nummer: 0))
        u.vor(0.2)
        let e = try #require(a.geliefert("s", praefix: "a2", name: "a2-0.m4s", seit: u.jetzt - 0.2))
        #expect(abs(e.sekunden - 0.5) < 0.001)
        #expect(a.momentaufnahme().langsam == 0)
        // Mit Segment im Anlauf bleibt es bei der Pause als Grenze: ein langsamer Anlauf wird nicht neu begonnen
        u.vor(15)
        #expect(!a.anfrage("s", praefix: "v", nummer: 1))
        #expect(a.momentaufnahme().anlaeufe == 2)
    }

    /// Gemessen wird bis zum ersten gelieferten Video- und Tonsegment; ueber 2 s zaehlt der Anlauf als langsam und nennt
    /// die laengste Antwort.
    @Test func messungBisVideoUndTon() throws {
        let u = Uhr(), a = u.anlauf()
        let beginn = u.jetzt
        a.anfrage("s")
        u.vor(0.4)
        #expect(a.geliefert("s", praefix: "", name: "master.m3u8", seit: beginn) == nil)
        let v = u.jetzt
        a.anfrage("s", praefix: "v", nummer: 0)
        u.vor(0.6)
        #expect(a.geliefert("s", praefix: "v", name: "v-0.m4s", seit: v) == nil)
        let t = u.jetzt
        a.anfrage("s", praefix: "a2", nummer: 0)
        u.vor(1.5)
        let e = try #require(a.geliefert("s", praefix: "a2", name: "a2-0.m4s", seit: t))
        #expect(abs(e.sekunden - 2.5) < 0.001 && e.laengste == "a2-0.m4s" && abs(e.laengsteSekunden - 1.5) < 0.001)
        // nur einmal je Anlauf
        #expect(a.geliefert("s", praefix: "v", name: "v-1.m4s", seit: u.jetzt) == nil)
        let s = a.momentaufnahme()
        #expect(s.letzterMs == 2500 && s.hoechstMs == 2500 && s.langsam == 1 && s.gemessen == 1 && s.summeMs == 2500)
    }

    /// Ein laufender Stream laesst einem anlaufenden den Vortritt, bis dessen erste Segmente da sind, hoechstens 2 s.
    @Test func vorrangWartetAufDenAnlaufHoechstensZweiSekunden() async {
        let u = Uhr(), a = u.anlauf()
        a.anfrage("laeuft", praefix: "v", nummer: 0)
        u.vor(15)
        a.anfrage("laeuft", praefix: "v", nummer: 1)   // folgt (5 waere ein Sprung)
        // kein anderer Anlauf: kein Warten
        #expect(await a.vorrang("laeuft") == 0)
        a.anfrage("neu", praefix: "v", nummer: 0)
        // der eigene Anlauf haelt nicht auf
        #expect(await a.vorrang("neu") == 0)
        let w = await a.vorrang("laeuft")
        #expect(w >= Anlauf.vorrangHoechstens && w < Anlauf.vorrangHoechstens + 0.1)
        #expect(a.momentaufnahme().vorrangGewartet == w)
    }

    @Test func vorrangEndetMitDemAnlauf() async {
        let u = Uhr()
        let beginn = u.jetzt
        let geliefert = NIOLockedValueBox(false)
        let box = NIOLockedValueBox<Anlauf?>(nil)
        // der neue Stream liefert nach 0,5 s seine ersten Segmente (waehrend der laufende wartet)
        let a = Anlauf(uhr: { u.jetzt }) { s in
            u.vor(s)
            guard u.jetzt - beginn >= 0.5, !geliefert.withLockedValue({ $0 }), let a = box.withLockedValue({ $0 }) else { return }
            geliefert.withLockedValue { $0 = true }
            for n in 0..<3 {
                _ = a.geliefert("neu", praefix: "v", name: "v-\(n).m4s", seit: beginn)
                _ = a.geliefert("neu", praefix: "a2", name: "a2-\(n).m4s", seit: beginn)
            }
        }
        box.withLockedValue { $0 = a }
        a.anfrage("neu", praefix: "v", nummer: 0)
        let w = await a.vorrang("laeuft")
        #expect(w >= 0.5 && w < 0.6, "\(w)")
    }

    /// Waehrend eines Anlaufs ruht das Lesen im Hintergrund ganz und laeuft danach mit der Rate fuer einen Stream weiter.
    @Test func hintergrundRuhtImAnlauf() async {
        let u = Uhr()
        let anlauf = NIOLockedValueBox(true)
        let b = Lesebremse(rate: 1_048_576, vorlauf: 0, streamLaeuft: { true }, uhr: { u.jetzt }) { s in
            u.vor(s)
            // der Anlauf endet nach 1,5 s
            if u.jetzt >= 1001.5 { anlauf.withLockedValue { $0 = false } }
        }
        b.anlaufAktiv { anlauf.withLockedValue { $0 } }
        let w = await b.gelesen(1 << 20, .technik, folgt: true)
        // 1,5 s Ruhe, dann 1 s fuer 1 MiB mit 1 MiB/s
        #expect(abs(w - 2.5) < 0.01, "\(w)")
        let s = b.momentaufnahme()
        #expect(abs(s.gewartetAnlauf - 1.5) < 0.01 && abs(s.gewartet - 2.5) < 0.01)
        // ohne Anlauf kein Ruhen
        #expect(await b.gelesen(0, .technik, folgt: true) >= 0)
        #expect(abs(b.momentaufnahme().gewartetAnlauf - 1.5) < 0.01)
    }

    /// Ruht hoechstens `Anlauf.sekunden`, auch wenn der Anlauf nicht endet (Frage haengt).
    @Test func hintergrundRuhtHoechstensZehnSekunden() async {
        let u = Uhr()
        let b = Lesebremse(rate: 1_073_741_824, vorlauf: 0, streamLaeuft: { false }, uhr: { u.jetzt }) { s in u.vor(s) }
        b.anlaufAktiv { true }
        let w = await b.gelesen(1, .kopfsumme)
        #expect(w >= Anlauf.sekunden && w < Anlauf.sekunden + 0.3)
    }

    /// Kuenstlich langsame Platte: jeder Zugriff wartet. Das Segment fordert seinen Bereich (im Anlauf auch den des
    /// naechsten) an, bevor es das erste Fenster liest.
    final class LangsamePlatte: Bereichsleser, Vorlesbar, @unchecked Sendable {
        let basis: LokaleDatei
        let ereignisse = NIOLockedValueBox<[String]>([])
        let vorgelesen = NIOLockedValueBox<[Range<UInt64>]>([])
        var groesse: UInt64 { basis.groesse }
        init(_ basis: LokaleDatei) { self.basis = basis }
        func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] {
            ereignisse.withLockedValue { $0.append("lies") }
            try await Task.sleep(nanoseconds: 2_000_000)
            return try await basis.lies(bereich)
        }
        func vorlesen(_ bereich: Range<UInt64>) {
            ereignisse.withLockedValue { $0.append("vor") }
            vorgelesen.withLockedValue { $0.append(bereich) }
            basis.vorlesen(bereich)
        }
    }

    @Test(.enabled(if: ffmpeg != nil)) func segmentFordertSeinenBereichVorherAn() async throws {
        let o = try HLSTests.ordner()
        defer { try? FileManager.default.removeItem(atPath: o) }
        let pfad = try await HLSTests.testfilm(o)
        let i = try await HLS.index(try LokaleDatei(pfad: pfad))
        #expect(i.abschnitte.count >= 3)

        let ohne = LangsamePlatte(try LokaleDatei(pfad: pfad))
        let s1 = try await HLS.segmentStrom(i, "v", 1, ohne).ganz()
        #expect(ohne.vorgelesen.withLockedValue { $0 } == [i.abschnitte[1].cluster..<i.abschnitte[1].lesenBis])
        #expect(ohne.ereignisse.withLockedValue { $0.first } == "vor")

        let mit = LangsamePlatte(try LokaleDatei(pfad: pfad))
        let s2 = try await HLS.segmentStrom(i, "a2", 1, mit, vorrat: true).ganz()
        #expect(mit.vorgelesen.withLockedValue { $0 } == [i.abschnitte[1].cluster..<i.abschnitte[1].lesenBis,
                                                         i.abschnitte[2].cluster..<i.abschnitte[2].lesenBis])
        #expect(mit.ereignisse.withLockedValue { Array($0.prefix(2)) } == ["vor", "vor"])
        // Vorlesen aendert nichts am Inhalt
        #expect(s1 == (try await HLS.segmentStrom(i, "v", 1, try LokaleDatei(pfad: pfad)).ganz()))
        #expect(s2 == (try await HLS.segmentStrom(i, "a2", 1, try LokaleDatei(pfad: pfad)).ganz()))
    }

    @Test func metriken() {
        let u = Uhr(), a = u.anlauf()
        let beginn = u.jetzt
        a.anfrage("s", praefix: "v", nummer: 0)
        u.vor(2.25)
        _ = a.geliefert("s", praefix: "v", name: "v-0.m4s", seit: beginn)
        _ = a.geliefert("s", praefix: "a2", name: "a2-0.m4s", seit: beginn)
        var abruf = Messwerte.Abruf(version: "0.3.0", laufzeit: 1, kennzahlen: Kennzahlen(titel: 0, dateienDa: 0, dateienFehlt: 0),
                                    loadavg: nil, iowait: nil, katalogMs: nil, rss: nil)
        abruf.anlauf = a.momentaufnahme()
        var h = Lesebremse.Stand()
        h.gewartetAnlauf = 1.5
        abruf.hintergrund = h
        let w = MetrikenTests.werte(Messwerte.text(Messwerte.Stand(), abruf))
        #expect(w["filmhort_hls_anlauf_total"] == 1 && w["filmhort_hls_anlauf_gemessen_total"] == 1)
        #expect(w["filmhort_hls_anlauf_ms"] == 2250 && w["filmhort_hls_anlauf_ms_hoechstens"] == 2250 && w["filmhort_hls_anlauf_ms_summe"] == 2250)
        #expect(w["filmhort_hls_anlauf_langsam_total"] == 1 && w["filmhort_hls_anlauf_laufend"] == 1)
        #expect(w["filmhort_hls_vorrang_gewartet_sekunden_total"] == 0 && w["filmhort_hintergrund_gewartet_anlauf_sekunden_total"] == 1.5)
    }

    /// `DateiImAbbild` gibt den Hinweis je Abschnitt an den Leser des Abbilds weiter (Lagen im Abbild).
    @Test func abbildGibtDenHinweisJeAbschnittWeiter() throws {
        final class Merker: Bereichsleser, Vorlesbar, @unchecked Sendable {
            let groesse: UInt64 = 1 << 30
            let b = NIOLockedValueBox<[Range<UInt64>]>([])
            func lies(_ bereich: Range<UInt64>) async throws -> [UInt8] { [] }
            func vorlesen(_ bereich: Range<UInt64>) { b.withLockedValue { $0.append(bereich) } }
        }
        let m = Merker()
        let e = Abbildeintrag(name: "00001.m2ts", istVerzeichnis: false, groesse: 300, abschnitte: [.init(position: 10_000, laenge: 100), .init(position: nil, laenge: 100),
                                                                              .init(position: 50_000, laenge: 100)])
        DateiImAbbild(leser: m, eintrag: e).vorlesen(50..<250)
        #expect(m.b.withLockedValue { $0 } == [10_050..<10_100, 50_000..<50_050])
    }
}
