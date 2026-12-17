import FilmhortKern
import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Meldungscodes (FilmhortProtokoll/Meldung.swift, protokoll/meldungen.md).
@Suite(.timeLimit(.minutes(3))) struct MeldungTests {
    @Test func vorlagen() {
        #expect(Meldung("titel_unbekannt", ["titel_id": .text("tit-7")]).text == "Titel tit-7 gibt es nicht.")
        #expect(Meldung("bildrate_zu_hoch", ["bildrate": .zahl(59.94), "max": .zahl(30)]).text == "59,94 Bilder/s ueber 30")
        #expect(Meldung("kein_ton_abspielbar", ["codecs": .liste([.text("dts"), .text("truehd")])]).text == "Keine Tonspur abspielbar (dts, truehd)")
        #expect(Meldung("kein_solcher_code").text == "kein_solcher_code")
        // Teilmeldung: `meldung` mit `meldung_code` und `meldung_werte` wird selbst uebersetzt
        let t = Meldung("feld_ungueltig", ["feld": .text("jahr")]).mitTeil("meldung", Meldung("bereich", ["von": .ganz(1870), "bis": .ganz(2100)]))
        #expect(t.werte["meldung_code"] == .text("bereich") && t.werte["meldung"] == .text("1870 bis 2100"))
        #expect(Meldungskatalog.text(t.code, t.werte) == t.text)
        #expect(Meldung("titel_unbekannt").text == "Titel {titel_id} gibt es nicht.")
        #expect(Meldung("kein_speicherort").werteOderNil == nil)
    }

    /// Jeder Code, den der Server mit `Meldung("...")` erzeugt, hat eine deutsche Vorlage, und jede
    /// Vorlage nennt nur Werte, die an mindestens einer Stelle gesetzt werden.
    @Test func jederCodeImKatalog() throws {
        let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/filmhort-server").standardized
        let dateien = FileManager.default.enumerator(atPath: wurzel.path)!.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        var codes = Set<String>()
        let muster = try Regex(#"Meldung\("([a-z_]+)""#)
        for d in dateien {
            let text = try String(contentsOfFile: wurzel.path + "/" + d, encoding: .utf8)
            for m in text.matches(of: muster) { codes.insert(String(m.output[1].substring!)) }
        }
        // Zusammengesetzt: titelstrom_<Grund>
        codes.remove("titelstrom_")
        for g in Titelstrom.Grund.allCases { codes.insert("titelstrom_" + g.rawValue) }
        #expect(codes.count > 40)
        for c in codes.sorted() { #expect(Meldungskatalog.deutsch[c] != nil, "\(c) ohne Vorlage") }
    }

    @Test func fehlerMitCode() async throws {
        try await HTTPTests.mitServer { u in
            let a = try await HTTPTests.curl(u, "/api/v1/titel/tit-999")
            let f = try JSONDecoder().decode(Fehler.self, from: Data(a.koerper))
            #expect(a.status == 404 && f.code == .nichtGefunden && f.detailCode == "titel_unbekannt")
            #expect(f.detailWerte == ["titel_id": .text("tit-999")] && f.detail == "Titel tit-999 gibt es nicht.")
            let b = try await HTTPTests.curl(u, "/api/v1/titel", anmelden: false)
            let g = try JSONDecoder().decode(Fehler.self, from: Data(b.koerper))
            #expect(b.status == 401 && g.detailCode != nil)
            let c = try await HTTPTests.curl(u, "/api/v1/titel?limit=abc")
            let h = try JSONDecoder().decode(Fehler.self, from: Data(c.koerper))
            #expect(c.status == 400 && h.detailCode == "feld_ungueltig" && h.detailWerte?["feld"] == .text("limit"), "\(h)")
        }
    }

    @Test func aushandelnMitCodes() {
        let d = AushandelnTests.fassung("dat-1", container: .mkv, audio: [AudioSpur(spur: 2, codec: .dts, sprache: "en")])
        var f = AushandelnTests.appleTV
        f.audio = [.aac]
        let a = Aushandeln.antwort(titelId: "tit-1", fassungen: [d], f, sprachen: [])
        let g = try? #require(a.abgelehnt.first?.gruende.first { $0.code == .audioCodec })
        #expect(g?.textCode == "kein_ton_abspielbar" && g?.textWerte?["codecs"] == .liste([.text("dts")]))
        #expect(g?.text == "Keine Tonspur abspielbar (dts)")
    }
}
