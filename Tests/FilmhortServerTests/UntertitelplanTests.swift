import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Server-Sitzung 59 (Owner 13.11.2026): Untertitel nachts von selbst erkennen. Der Server legt im Nachtfenster
/// `untertitel_erkennen` fuer Bildspuren an (Sehverlauf, Merkliste, dann alles; je Nacht begrenzt; abschaltbar) und
/// vergibt die selbst angelegten nur im Fenster.
@Suite("Untertitel nachts von selbst", .timeLimit(.minutes(3)))
struct UntertitelplanTests {
    static let ohneFenster = Nachtfenster(Katalog.untertitelFensterStandard)!

    /// 02:00 und 12:00 Ortszeit des heutigen (bzw. letzten) Fensterbeginns 01:00.
    static var nachts: Int64 { Nachtfenster.tagesbeginn(Posix.jetzt, ohneFenster) + 3600 }
    static var mittags: Int64 { nachts + 10 * 3600 }

    static func technik(_ untertitel: String, container: String = "mkv", dauer: Double? = 100) -> String {
        let d = dauer.map { #","dauer":\#($0)"# } ?? ""
        return #"{"container":"\#(container)","video":{"codec":"h264","breite":720,"hoehe":576,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[\#(untertitel)]\#(d)}"#
    }

    /// WebVTT mit `n` Eintraegen, je einer alle 10 Sekunden.
    static func vtt(_ n: Int) -> [UInt8] {
        func z(_ s: Int) -> String { String(format: "%02d:%02d:%02d.000", s / 3600, s / 60 % 60, s % 60) }
        return Array(("WEBVTT\n" + (0..<n).map { "\n\(z($0 * 10 + 1)) --> \(z($0 * 10 + 3))\nZeile \($0)\n" }.joined()).utf8)
    }

    /// Legt einen Auftrag fuer `spur` an (von Hand), vergibt ihn und liefert `n` Eintraege als Ergebnis.
    static func erkennen(_ k: Katalog, _ fassung: Int64, spur: Int, eintraege n: Int) throws -> (Auftrag, pfad: String, zusatz: String) {
        let (a, _) = try k.auftragAnlegen(AuftragAnlage(art: .untertitelErkennen, dateiId: Katalog.dateiKennung(fassung), parameter: ["spur": .ganz(spur)]), jetzt: mittags)
        let geholt = try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: mittags)
        #expect(geholt?.id == a.id)
        return try k.untertitelAnnehmen(try #require(Zugang.nummer(a.id, praefix: "auf-")), text: vtt(n), token: 7, jetzt: mittags + 60)
    }

    /// Katalog mit `klein.mkv` und `gross.mkv` (zwei Titel), Bildspuren nach Wunsch.
    static func mitKatalog(_ arbeit: (Katalog, _ quelle: String, _ dateien: [String: Int64]) async throws -> Void) async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle"
            try schreibe(q + "/klein.mkv", Array(repeating: 1, count: 100))
            try schreibe(q + "/gross.mkv", Array(repeating: 2, count: 200))
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            var dateien: [String: Int64] = [:]
            for (pfad, id) in try k.fassungKennungen() { dateien[pfad] = Zugang.nummer(id, praefix: "dat-") }
            try await arbeit(k, q, dateien)
        }
    }

    static func setzeTechnik(_ k: Katalog, _ fassung: Int64, _ t: String) throws {
        try k.db.ausfuehren("UPDATE fassung SET technik = '\(t)' WHERE id = \(fassung)")
        k.vergessen()
    }

    static func titel(_ k: Katalog, _ fassung: Int64) throws -> Int64 {
        try k.db.mitSperre {
            let s = try k.db.anweisung("SELECT titel FROM fassung WHERE id = ?")
            s.binde(1, fassung)
            _ = try s.zeile()
            return s.zahl(0)
        }
    }

    static func umwandlerMelden(_ k: Katalog, jetzt: Int64, arten: [AuftragArt] = [.untertitelErkennen]) {
        k.umwandlermeldungen.melden(token: 7, name: "Pi", umwandler: nil, arten: arten, fehlt: [], jetzt: jetzt)
    }

    @Test func spurenDieInFrageKommen() throws {
        let t = try JSONDecoder().decode(Technik.self, from: Data(Self.technik("""
            {"spur":3,"format":"pgs","sprache":"ger","erzwungen":true},{"spur":4,"format":"pgs","sprache":"ger"},
            {"spur":5,"format":"pgs","sprache":"ger"},{"spur":6,"format":"srt","sprache":"eng"},{"spur":7,"format":"pgs","sprache":"eng"},
            {"spur":8,"format":"vobsub","sprache":"fre"},{"spur":9,"format":"pgs","sprache":"spa","sdh":true}
            """).utf8))
        // ger: die erste nicht erzwungene; eng hat eine Textspur; fre nur, wenn gewuenscht; SDH nie
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger", "eng"], vergeben: []).map(\.spur) == [4])
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger", "fre", "spa"], vergeben: []).map(\.spur) == [4, 8])
        // schon vergeben (gleich mit welchem Ausgang): keine weitere Spur dieser Sprache
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger", "fre"], vergeben: [4]).map(\.spur) == [8])
        // Abbilder nie (die Datei daneben gilt nur fuer eine Datei)
        let iso = try JSONDecoder().decode(Technik.self, from: Data(Self.technik(#"{"spur":4,"format":"pgs","sprache":"ger"}"#, container: "iso").utf8))
        #expect(Katalog.erkennbareSpuren(iso, sprachen: ["ger"], vergeben: []).isEmpty)
    }

    /// Zwangsuntertitel (Server-Sitzung 71, Owner 26.11.2026): Schwelle 4 Eintraege je zwei Minuten Laufzeit.
    @Test func schwelleDerZwangsuntertitel() {
        // 20 min = 10 mal zwei Minuten: 39 Eintraege sind 3,9 (erzwungen), 40 sind 4,0 (nicht)
        #expect(Katalog.nurEinblendungen(eintraege: 39, dauer: 1200))
        #expect(!Katalog.nurEinblendungen(eintraege: 40, dauer: 1200))
        // ohne bekannte Laufzeit nie
        #expect(!Katalog.nurEinblendungen(eintraege: 1, dauer: nil))
        #expect(!Katalog.nurEinblendungen(eintraege: 1, dauer: 0))
        #expect(!Katalog.nurEinblendungen(eintraege: 1, dauer: .nan))
        #expect(Katalog.erzwungenText(eintraege: 7, dauer: 97 * 60 + 10) == "erzwungen: 7 Eintraege in 97 min")
        #expect(Katalog.erzwungenText(eintraege: 1, dauer: 84 * 60) == "erzwungen: 1 Eintrag in 84 min")
    }

    @Test func zwangsuntertitelAblegen() async throws {
        try await Self.mitKatalog { k, q, d in
            let klein = try #require(d["klein.mkv"]), gross = try #require(d["gross.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            try Self.setzeTechnik(k, gross, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            // 3,9 je zwei Minuten: als erzwungen abgelegt, am Auftrag vermerkt
            let (a, pfad, zusatz) = try Self.erkennen(k, klein, spur: 3, eintraege: 39)
            #expect(pfad == q + "/klein.de.forced.ocr.vtt" && zusatz == "erzwungen: 39 Eintraege in 20 min")
            #expect(a.status == .fertig && a.ergebnis == Auftrag.Ergebnis(erzwungen: true, eintraege: 39))
            #expect(a.meldungWerte?["datei"]?.text == "klein.de.forced.ocr.vtt")
            let datei = try #require(Untertiteldateien.finden(video: q + "/klein.mkv").first)
            #expect(datei.erzwungen && datei.erkannt && datei.sprache == "ger")
            // ueber das Lesen aus der Tabelle (Liste der Auftraege) dasselbe
            #expect(try k.auftrag(try #require(Zugang.nummer(a.id, praefix: "auf-")), jetzt: Self.mittags)?.ergebnis?.erzwungen == true)
            // 4,0: volle Spur
            let (b, pfadB, zusatzB) = try Self.erkennen(k, gross, spur: 3, eintraege: 40)
            #expect(pfadB == q + "/gross.de.ocr.vtt" && zusatzB.isEmpty)
            #expect(b.ergebnis == Auftrag.Ergebnis(erzwungen: false, eintraege: 40))
            // ohne bekannte Laufzeit nie erzwungen
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"eng"}"#, dauer: nil))
            let (c, pfadC, _) = try Self.erkennen(k, klein, spur: 4, eintraege: 1)
            #expect(pfadC == q + "/klein.en.ocr.vtt" && c.ergebnis?.erzwungen == false)
        }
    }

    @Test func erzwungenVersorgtDieSpracheNicht() throws {
        let t = try JSONDecoder().decode(Technik.self, from: Data(Self.technik("""
            {"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"ger"},{"spur":5,"format":"pgs","sprache":"ger"},
            {"spur":6,"format":"srt","sprache":"eng","erzwungen":true},{"spur":7,"format":"pgs","sprache":"eng"}
            """).utf8))
        // eine eingebettete erzwungene Textspur versorgt Englisch nicht
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger", "eng"], vergeben: []).map(\.spur) == [3, 7])
        // die erste ger war erzwungen: die zweite kommt
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger"], vergeben: [3], erzwungen: [3]).map(\.spur) == [4])
        // auch die zweite erzwungen: keine dritte
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger"], vergeben: [3, 4], erzwungen: [3, 4]).isEmpty)
        // die erste voll (oder gescheitert): keine weitere
        #expect(Katalog.erkennbareSpuren(t, sprachen: ["ger"], vergeben: [3]).isEmpty)
    }

    @Test func zweiteSpurNachErzwungenerDritteNicht() async throws {
        try await Self.mitKatalog { k, q, d in
            let klein = try #require(d["klein.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik("""
                {"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"ger"},{"spur":5,"format":"pgs","sprache":"ger"}
                """, dauer: 1200))
            k.untertitelSprachen = ["ger"]
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.spur) == [3])
            // die erste ergibt nur Einblendungen: die erzwungene Datei daneben versorgt nicht, die zweite kommt
            _ = try Self.erkennen(k, klein, spur: 3, eintraege: 2)
            #expect(FileManager.default.fileExists(atPath: q + "/klein.de.forced.ocr.vtt"))
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.spur) == [4])
            // eine von Hand gelegte erzwungene Datei versorgt ebenfalls nicht (die Spur 4 bleibt dran)
            try schreibe(q + "/klein.de.forced.srt", Array("1\n00:00:01,000 --> 00:00:02,000\nx\n".utf8))
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.spur) == [4])
            // auch die zweite erzwungen: keine dritte
            let (_, pfad, _) = try Self.erkennen(k, klein, spur: 4, eintraege: 3)
            #expect(pfad == q + "/klein.de.forced.ocr-2.vtt")
            #expect(try k.untertitelVorschlaege(hoechstens: 5).isEmpty)
        }
    }

    @Test func zweiteSpurNachVollerNicht() async throws {
        try await Self.mitKatalog { k, q, d in
            let klein = try #require(d["klein.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            k.untertitelSprachen = ["ger"]
            let (_, pfad, _) = try Self.erkennen(k, klein, spur: 3, eintraege: 100)
            #expect(pfad == q + "/klein.de.ocr.vtt")
            #expect(try k.untertitelVorschlaege(hoechstens: 5).isEmpty)
        }
    }

    /// `untertitel nachziehen` (Teil 3): Dateien von vor der Regel, Probe und Ausfuehren an einem Wegwerf-Ordner.
    @Test func nachziehenProbeUndAusfuehren() async throws {
        try await Self.mitKatalog { k, q, d in
            let klein = try #require(d["klein.mkv"]), gross = try #require(d["gross.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            try Self.setzeTechnik(k, gross, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            k.untertitelSprachen = ["ger"]
            // wie vor der Regel: beide als .de.ocr.vtt, ohne ergebnis
            let (a, _, _) = try Self.erkennen(k, klein, spur: 3, eintraege: 7)
            _ = try Self.erkennen(k, gross, spur: 3, eintraege: 40)
            try Posix.umbenennen(q + "/klein.de.forced.ocr.vtt", q + "/klein.de.ocr.vtt")
            chmod(q + "/klein.de.ocr.vtt", 0o644)
            try k.db.ausfuehren(#"UPDATE auftrag SET ergebnis_info = NULL, meldung = 'Untertitel erkannt: klein.de.ocr.vtt', meldung_werte = '{"datei":"klein.de.ocr.vtt"}' WHERE fassung = \#(klein)"#)
            try k.db.ausfuehren("UPDATE auftrag SET ergebnis_info = NULL WHERE fassung = \(gross)")
            // nach altem Stand ist Deutsch bei klein versorgt
            #expect(try k.untertitelVorschlaege(hoechstens: 5).isEmpty)
            // eine fremde Datei auf dem naechstliegenden Namen wird nie ueberschrieben
            try schreibe(q + "/klein.de.forced.ocr.vtt", Array("fremd".utf8))

            // Probe: nur die Liste, nichts geaendert
            let probe = try k.untertitelNachziehen(ausfuehren: false)
            #expect(probe.map(\.art) == [.umbenennen, .unveraendert])
            #expect(probe[0].eintraege == 7 && probe[0].dauer == 1200 && probe[0].neu == q + "/klein.de.forced.ocr-2.vtt")
            #expect(probe[0].zeile.contains("7 Eintraege in 20 min, 0.70 je 2 min") && probe[0].zeile.hasSuffix("-> klein.de.forced.ocr-2.vtt"))
            #expect(probe[1].eintraege == 40 && probe[1].neu == nil)
            #expect(FileManager.default.fileExists(atPath: q + "/klein.de.ocr.vtt"))
            #expect(try k.auftrag(try #require(Zugang.nummer(a.id, praefix: "auf-")), jetzt: Self.mittags)?.ergebnis == nil)

            // Ausfuehren: umbenannt (Rechte bleiben), ergebnis und Meldung am Auftrag, die fremde Datei unberuehrt
            let r = try k.untertitelNachziehen(ausfuehren: true)
            #expect(r.map(\.art) == [.umbenennen, .unveraendert])
            #expect(!FileManager.default.fileExists(atPath: q + "/klein.de.ocr.vtt"))
            var st = stat()
            #expect(stat(q + "/klein.de.forced.ocr-2.vtt", &st) == 0 && st.st_mode & 0o777 == 0o644)
            #expect(String(decoding: try Data(contentsOf: URL(fileURLWithPath: q + "/klein.de.forced.ocr.vtt")), as: UTF8.self) == "fremd")
            let nr = try #require(Zugang.nummer(a.id, praefix: "auf-"))
            let neu = try #require(try k.auftrag(nr, jetzt: Self.mittags))
            #expect(neu.ergebnis == Auftrag.Ergebnis(erzwungen: true, eintraege: 7) && neu.meldungWerte?["datei"]?.text == "klein.de.forced.ocr-2.vtt")
            // danach ist die zweite deutsche Spur dran; ein zweiter Lauf findet nichts mehr
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.spur) == [4])
            #expect(try k.untertitelNachziehen(ausfuehren: true).isEmpty)
        }
    }

    @Test func nachziehenFehlendeDateiUndUmbenennenOhneUeberschreiben() async throws {
        try await Self.mitKatalog { k, q, d in
            let klein = try #require(d["klein.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#, dauer: 1200))
            _ = try Self.erkennen(k, klein, spur: 3, eintraege: 7)
            try k.db.ausfuehren("UPDATE auftrag SET ergebnis_info = NULL")
            Posix.loeschen(q + "/klein.de.forced.ocr.vtt")
            #expect(try k.untertitelNachziehen(ausfuehren: true).map(\.art) == [.fehlt])
            try schreibe(q + "/a", [1]); try schreibe(q + "/b", [2])
            #expect(throws: (any Error).self) { try Katalog.umbenennenOhneUeberschreiben(q + "/a", q + "/b") }
            #expect(try Data(contentsOf: URL(fileURLWithPath: q + "/b")) == Data([2]))
            try Katalog.umbenennenOhneUeberschreiben(q + "/a", q + "/c")
            #expect(!FileManager.default.fileExists(atPath: q + "/a") && FileManager.default.fileExists(atPath: q + "/c"))
        }
    }

    @Test func nachtsMitUmwandlerBisZurGrenze() async throws {
        try await Self.mitKatalog { k, _, d in
            let klein = try #require(d["klein.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"},{"spur":5,"format":"vobsub","sprache":"fre"}"#))
            k.untertitelSprachen = ["ger", "fre"]
            // nachts ohne Umwandler nichts, mittags auch mit Umwandler nichts, eine Meldung von vor zwei Stunden zaehlt nicht
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.isEmpty)
            Self.umwandlerMelden(k, jetzt: Self.mittags)
            #expect(try k.untertitelPlanen(jetzt: Self.mittags).neu.isEmpty)
            Self.umwandlerMelden(k, jetzt: Self.nachts - 7200)
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.isEmpty)
            // ein Umwandler ohne tesseract zaehlt nicht
            Self.umwandlerMelden(k, jetzt: Self.nachts, arten: [.tonUmwandeln])
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.isEmpty)
            Self.umwandlerMelden(k, jetzt: Self.nachts)
            // Grenze 1 je Nacht: erst ger, dann nichts mehr in dieser Nacht
            k.untertitelEinstellen(automatisch: true, jeTag: 1)
            let erste = try k.untertitelPlanen(jetzt: Self.nachts)
            #expect(erste.neu.count == 1 && erste.fehler.isEmpty)
            let a = try #require(erste.neu.first)
            #expect(a.art == .untertitelErkennen && a.dateiId == Katalog.dateiKennung(klein))
            #expect(a.parameter?["spur"] == .ganz(3) && a.parameter?["sprache"] == .text("ger") && a.parameter?["automatisch"] == .bool(true))
            #expect(a.parameter?["tesseract_sprache"] == .text("deu"))
            #expect(try k.untertitelPlanen(jetzt: Self.nachts + 300).neu.isEmpty)
            // naechste Nacht: fre
            Self.umwandlerMelden(k, jetzt: Self.nachts + 86400)
            let zweite = try k.untertitelPlanen(jetzt: Self.nachts + 86400)
            #expect(zweite.neu.map { $0.parameter?["spur"] } == [.ganz(5)])
            // danach ist alles vergeben, auch ohne Grenze kommt nichts doppelt
            k.untertitelEinstellen(automatisch: true, jeTag: nil)
            #expect(try k.untertitelPlanen(jetzt: Self.nachts + 86400 + 300).neu.isEmpty)
        }
    }

    @Test func abgeschaltetLegtNichtsAn() async throws {
        try await Self.mitKatalog { k, _, d in
            try Self.setzeTechnik(k, try #require(d["klein.mkv"]), Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#))
            Self.umwandlerMelden(k, jetzt: Self.nachts)
            k.untertitelEinstellen(automatisch: false, jeTag: 10)
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.isEmpty)
            k.untertitelEinstellen(automatisch: true, jeTag: 10)
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.count == 1)
        }
    }

    @Test func textDateiDanebenGenuegt() async throws {
        try await Self.mitKatalog { k, q, d in
            try Self.setzeTechnik(k, try #require(d["klein.mkv"]), Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"},{"spur":4,"format":"pgs","sprache":"eng"}"#))
            // eine (auch erkannte) deutsche Textdatei neben dem Film: nur Englisch bleibt
            try schreibe(q + "/klein.de.ocr.vtt", Array("WEBVTT\n\n00:00.000 --> 00:01.000\nHallo\n".utf8))
            Self.umwandlerMelden(k, jetzt: Self.nachts)
            #expect(try k.untertitelPlanen(jetzt: Self.nachts).neu.map { $0.parameter?["sprache"] } == [.text("eng")])
        }
    }

    @Test func reihenfolgeSehverlaufMerklisteRest() async throws {
        try await Self.mitKatalog { k, _, d in
            let klein = try #require(d["klein.mkv"]), gross = try #require(d["gross.mkv"])
            let spur = Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#)
            try Self.setzeTechnik(k, klein, spur)
            try Self.setzeTechnik(k, gross, spur)
            let tk = try Self.titel(k, klein), tg = try Self.titel(k, gross)
            // ohne Verlauf: nach Jahr bzw. Anlage; mit Merkliste geht gross vor
            try k.db.ausfuehren("INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'standard', \(tg), 100)")
            k.vergessen()
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.titel) == [tg, tk])
            // Sehverlauf schlaegt die Merkliste
            try k.db.ausfuehren("INSERT INTO fortschritt (profil, titel, position, dauer, gesehen, geaendert) VALUES (1, \(tk), 10, 100, 0, 50)")
            k.vergessen()
            #expect(try k.untertitelVorschlaege(hoechstens: 5).map(\.titel) == [tk, tg])
            #expect(try k.untertitelVorschlaege(hoechstens: 1).map(\.titel) == [tk])
        }
    }

    @Test func selbstAngelegteNurImFenster() async throws {
        try await Self.mitKatalog { k, _, d in
            let klein = try #require(d["klein.mkv"]), gross = try #require(d["gross.mkv"])
            try Self.setzeTechnik(k, klein, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#))
            try Self.setzeTechnik(k, gross, Self.technik(#"{"spur":3,"format":"pgs","sprache":"ger"}"#))
            Self.umwandlerMelden(k, jetzt: Self.nachts)
            k.untertitelEinstellen(automatisch: true, jeTag: 1)
            let auto = try #require(try k.untertitelPlanen(jetzt: Self.nachts).neu.first)
            let n = try #require(Zugang.nummer(auto.id, praefix: "auf-"))
            // mittags: wartet auf das Nachtfenster und wird nicht vergeben
            #expect(try k.auftrag(n, jetzt: Self.mittags)?.meldungCode == "wartet_auf_nachtfenster")
            #expect(try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: Self.mittags) == nil)
            // ein von Hand angelegter fuer die andere Datei geht auch mittags
            let hand = AuftragAnlage(art: .untertitelErkennen, dateiId: auto.dateiId == Katalog.dateiKennung(klein) ? Katalog.dateiKennung(gross) : Katalog.dateiKennung(klein),
                                     parameter: ["spur": .ganz(3)])
            let (h, _) = try k.auftragAnlegen(hand, jetzt: Self.mittags)
            #expect(h.parameter?["automatisch"] == nil)
            #expect(try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: Self.mittags)?.id == h.id)
            // nachts der selbst angelegte
            #expect(try k.auftragAbholen(kann: .init(arten: [.untertitelErkennen]), frist: 600, bearbeiter: "u", token: 7, jetzt: Self.nachts + 600)?.id == auto.id)
        }
    }

    @Test func einstellungenMitUntertiteln() throws {
        // Aenderung: null bei untertitel_automatisch ist ungueltig, untertitel_je_tag null heisst ohne Grenze
        let a = try JSONDecoder().decode(EinstellungenAenderung.self, from: Data(#"{"untertitel_automatisch": false, "untertitel_je_tag": null}"#.utf8))
        #expect(a.untertitelAutomatisch == false && a.untertitelJeTag == .loeschen && !a.leer)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(EinstellungenAenderung.self, from: Data(#"{"untertitel_automatisch": null}"#.utf8)) }
        let falsch = EinstellungenAenderung(untertitelJeTag: .setzen(0))
        #expect(Einstellungen.fehler(falsch)?.feld == "untertitel_je_tag")
        #expect(Einstellungen.aenderbar.contains("untertitel_automatisch") && Einstellungen.aenderbar.contains("untertitel_je_tag"))
    }

    @Test func einstellungsablageSchaltetDenKatalog() async throws {
        try await mitTempVerzeichnis { v in
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let e = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: v + "/einstellungen.json", katalog: k)
            var gelesen = e.lesen()
            #expect(gelesen.untertitelAutomatisch == true && gelesen.untertitelJeTag == 30 && gelesen.herkunft["untertitel_automatisch"] == "standard")
            let geaendert = try e.aendern(EinstellungenAenderung(untertitelAutomatisch: false, untertitelJeTag: .loeschen))
            #expect(Set(geaendert) == ["untertitel_automatisch", "untertitel_je_tag"])
            gelesen = e.lesen()
            #expect(gelesen.untertitelAutomatisch == false && gelesen.untertitelJeTag == nil && gelesen.herkunft["untertitel_je_tag"] == "api")
            #expect(k.db.mitSperre { (k.untertitelAutomatisch, k.untertitelJeTag) } == (false, nil))
            // ueber einen Neustart (einstellungen.json)
            let k2 = try Katalog(pfad: v + "/katalog2.sqlite")
            _ = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: v + "/einstellungen.json", katalog: k2)
            #expect(k2.db.mitSperre { k2.untertitelAutomatisch } == false)
            // konfiguration.json
            var konf = Konfiguration()
            konf.untertitelAutomatisch = false
            konf.untertitelJeTag = 3
            let k3 = try Katalog(pfad: v + "/katalog3.sqlite")
            let e3 = Einstellungsablage(konfiguration: konf, ausDatei: ["untertitelAutomatisch", "untertitelJeTag"], pfad: nil, katalog: k3)
            #expect(e3.lesen().untertitelJeTag == 3 && e3.lesen().herkunft["untertitel_je_tag"] == "konfiguration")
            #expect(k3.db.mitSperre { k3.untertitelAutomatisch } == false)
        }
    }

}
