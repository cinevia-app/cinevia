import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Server-Sitzung 59 (Owner 13.11.2026): Laufzeit-Abgleich (a) alle Werte von P2047, verglichen wird mit dem naechsten;
/// (b) bis 8 % laenger mit zweitem Beleg (Pruefsumme oder Titel und Jahr der Bestandsliste, Bezeichnung der Disc) ein
/// neutraler Beleg mit Hinweis `laufzeit_andere_fassung` statt `passt: false`.
///
/// Nachgestellt aus der Kopie des Pi-Katalogs vom 12.11. (30 Titel `vorschlag_unpassend`, davon 30 mit Laufzeit-Gegenbeleg):
/// Laufzeiten der Dateien und alle P2047-Werte aus den zwischengespeicherten Antworten von Wikidata; Titel ersetzt.
@Suite("Abgleich: Laufzeit mit mehreren Werten und anderer Fassung", .timeLimit(.minutes(3)))
struct AbgleichLaufzeitTests {
    typealias K = Abgleich.Kandidat

    enum Zweiter { case keiner, bestandTitelJahr, pruefsumme, bezeichnung }
    enum Erwartet: Equatable { case passt(Double), hinweis(Double, minuten: Int, prozent: Int), unpassend(Double) }

    struct Fall: CustomStringConvertible {
        var pi: String
        var ist: Double
        var minuten: [Double]
        var zweiter: Zweiter
        var erwartet: Erwartet
        /// PAL-DVD (25 Bilder/s): die Datei laeuft 4 % schneller als die Kinolaufzeit (Server-Sitzung 60).
        var pal = false
        var description: String { pi }
    }

    /// Bestandsliste mit Titel und Jahr; je nach Fall dazu Pruefsumme der Disc oder Disc-Bezeichnung (wie am Pi: MKV
    /// mit Titel und Jahr, Abbilder mit Pruefsumme und Bezeichnung). `ist`: Laufzeit-Beleg der Datei ohne Vergleich, wie
    /// ihn das Einlesen anlegt.
    static func identitaet(_ zweiter: Zweiter, ist: Double? = nil, titel: String = "Klingenlaeufer", jahr: Int = 1982) -> Identitaet {
        let summe = String(repeating: "cd", count: 32)
        var b = [Beleg(feld: .titel, quelle: .dateiname, wert: .text(titel), passt: nil)]
        if zweiter != .keiner {
            b.append(Beleg(feld: .titel, quelle: .bestand, wert: .text(titel), vergleichQuelle: .dateiname,
                           vergleichWert: .text(Zuordnung.normal(titel)), passt: true))
        }
        if zweiter == .bestandTitelJahr { b.append(Beleg(feld: .jahr, quelle: .bestand, wert: .ganz(jahr), passt: nil)) }
        if zweiter == .pruefsumme {
            b.append(Beleg(feld: .discId, quelle: .bestand, wert: .text(summe), vergleichQuelle: .disc, vergleichWert: .text(summe), passt: true))
        }
        if zweiter == .bezeichnung {
            b.append(Beleg(feld: .discTitel, quelle: .disc, wert: .text(titel.uppercased().replacing(" ", with: "_")),
                           vergleichQuelle: .dateiname, vergleichWert: .text(titel), passt: true))
        }
        if let ist { b.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl((ist * 10).rounded() / 10), passt: nil)) }
        return Identitaet(titel: titel, jahr: jahr, status: .vorschlag, belege: b, herkunft: zweiter == .keiner ? .dateiname : .bestand)
    }

    static func kandidat(_ minuten: [Double], titel: String = "Klingenlaeufer", jahr: Int = 1982) -> K {
        var k = K(quelle: .wikidata, wikidataId: "Q9001", titel: titel, jahr: jahr, dauer: minuten.first.map { $0 * 60 }, serie: false)
        if minuten.count > 1 { k.dauern = minuten.map { $0 * 60 } }
        return k
    }

    /// Die 13 Faelle aus Liste 58 Punkt 5 (je MKV und Abbild, wo der Pi beide hat) und die, die unpassend bleiben.
    static let faelle: [Fall] = [
        // (a) eine weitere Laufzeit bei Wikidata passt
        Fall(pi: "tit-29 (MKV)", ist: 7056.9, minuten: [112, 116], zweiter: .bestandTitelJahr, erwartet: .passt(6960)),
        Fall(pi: "tit-300 (Abbild)", ist: 7056.8, minuten: [112, 116], zweiter: .pruefsumme, erwartet: .passt(6960)),
        Fall(pi: "tit-221 (MKV)", ist: 8087.4, minuten: [130, 134], zweiter: .bestandTitelJahr, erwartet: .passt(8040)),
        Fall(pi: "tit-446 (Abbild)", ist: 8087.4, minuten: [130, 134], zweiter: .pruefsumme, erwartet: .passt(8040)),
        Fall(pi: "tit-391 (Abbild, kuerzer als der erste Wert)", ist: 10177.2, minuten: [182, 169], zweiter: .pruefsumme, erwartet: .passt(10140)),
        // (b) bis 8 % laenger, zweiter Beleg
        Fall(pi: "tit-188", ist: 5590.9, minuten: [88], zweiter: .bestandTitelJahr, erwartet: .hinweis(5280, minuten: 5, prozent: 6)),
        Fall(pi: "tit-216", ist: 8469.9, minuten: [131], zweiter: .bestandTitelJahr, erwartet: .hinweis(7860, minuten: 10, prozent: 8)),
        Fall(pi: "tit-218", ist: 5960.1, minuten: [95], zweiter: .bestandTitelJahr, erwartet: .hinweis(5700, minuten: 4, prozent: 5)),
        Fall(pi: "tit-219 (MKV)", ist: 7484.7, minuten: [121], zweiter: .bestandTitelJahr, erwartet: .hinweis(7260, minuten: 4, prozent: 3)),
        Fall(pi: "tit-269 (Abbild)", ist: 7484.7, minuten: [121], zweiter: .pruefsumme, erwartet: .hinweis(7260, minuten: 4, prozent: 3)),
        Fall(pi: "tit-225 (MKV, naechster von zwei Werten)", ist: 7641.6, minuten: [122, 124], zweiter: .bestandTitelJahr,
             erwartet: .hinweis(7440, minuten: 3, prozent: 3)),
        Fall(pi: "tit-356 (Abbild)", ist: 7641.6, minuten: [122, 124], zweiter: .bezeichnung, erwartet: .hinweis(7440, minuten: 3, prozent: 3)),
        Fall(pi: "tit-228 (MKV)", ist: 8170.9, minuten: [133], zweiter: .bestandTitelJahr, erwartet: .hinweis(7980, minuten: 3, prozent: 2)),
        Fall(pi: "tit-477 (Abbild)", ist: 8170.9, minuten: [133], zweiter: .pruefsumme, erwartet: .hinweis(7980, minuten: 3, prozent: 2)),
        Fall(pi: "tit-262", ist: 7383.7, minuten: [116], zweiter: .bestandTitelJahr, erwartet: .hinweis(6960, minuten: 7, prozent: 6)),
        // bleiben unpassend: mehr als 8 % laenger, kuerzer, halbe Disc, falsches Doppel, ohne zweiten Beleg
        Fall(pi: "tit-40 (Super Duper Cut, 12,6 %)", ist: 8039.6, minuten: [119], zweiter: .bestandTitelJahr, erwartet: .unpassend(7140)),
        Fall(pi: "tit-255 (kuerzer)", ist: 6527.6, minuten: [113], zweiter: .bestandTitelJahr, erwartet: .unpassend(6780)),
        Fall(pi: "tit-261 (kuerzer)", ist: 5660.7, minuten: [106], zweiter: .bestandTitelJahr, erwartet: .unpassend(6360)),
        // Sitzung 59 hatte tit-248 ohne PAL nachgestellt und als "eine von zwei Discs" unpassend gezaehlt; es ist die
        // Kinofassung als PAL-DVD (720x576, 25 Bilder/s): 179 min * 24/25 liegt 24 s neben der Datei (Server-Sitzung 60)
        Fall(pi: "tit-248 (Kinofassung, PAL)", ist: 10324.5, minuten: [235, 179, 223], zweiter: .bestandTitelJahr, erwartet: .passt(10740), pal: true),
        // eine von zwei Discs der Extended Edition (PAL): bleibt unpassend, erst beide zusammen ergeben 228 min * 24/25
        Fall(pi: "tit-244 (Disc 1 von 2, PAL)", ist: 6078.8, minuten: [178, 208, 228], zweiter: .bestandTitelJahr, erwartet: .unpassend(10680), pal: true),
        Fall(pi: "tit-90 (falsches Doppel)", ist: 3124.8, minuten: [139], zweiter: .bezeichnung, erwartet: .unpassend(8340)),
        Fall(pi: "tit-188 ohne Bestand", ist: 5590.9, minuten: [88], zweiter: .keiner, erwartet: .unpassend(5280)),
    ]

    @Test(arguments: faelle) func piFall(_ f: Fall) throws {
        let i = Abgleich.anwenden(Self.kandidat(f.minuten), auf: Self.identitaet(f.zweiter, ist: f.ist), art: .film, dauer: f.ist, pal: f.pal,
                                  dauern: [f.ist])
        let l = i.belege.filter { $0.feld == .laufzeit }
        try #require(l.count == 1, "\(l)")
        let b = l[0]
        #expect(b.vergleichQuelle == .wikidata && b.toleranz == 180)
        switch f.erwartet {
        case let .passt(soll):
            #expect(b.passt == true && b.vergleichWert == .zahl(soll) && b.hinweisCode == nil)
            #expect(i.laufzeitSoll == soll)
        case let .hinweis(soll, minuten, prozent):
            #expect(b.passt == nil && b.vergleichWert == .zahl(soll) && b.hinweisCode == "laufzeit_andere_fassung")
            #expect(b.hinweisWerte == ["minuten": .ganz(minuten), "prozent": .ganz(prozent)])
            #expect(b.hinweis == "Andere Fassung moeglich: die Datei laeuft \(minuten) min (\(prozent) %) laenger")
            #expect(MCPWerkzeuge.unpassend(i).isEmpty)
        case let .unpassend(soll):
            #expect(b.passt == false && b.vergleichWert == .zahl(soll) && b.hinweisCode == nil)
        }
        // zweimal angewendet: gleich (der Hinweis entsteht neu, er bleibt nicht vom vorigen Lauf haengen)
        #expect(Abgleich.anwenden(Self.kandidat(f.minuten), auf: i, art: .film, dauer: f.ist, pal: f.pal, dauern: [f.ist]) == i)
    }

    @Test func zaehlungWieAmPi() {
        // Von den 22 nachgestellten Faellen: 6 passen ueber (a) (davon tit-248 mit PAL), 10 werden Hinweis (b), 6 bleiben
        // unpassend (darunter die Teil-Disc tit-244)
        var a = 0, b = 0, u = 0
        for f in Self.faelle {
            switch f.erwartet { case .passt: a += 1; case .hinweis: b += 1; case .unpassend: u += 1 }
        }
        #expect((a, b, u) == (6, 10, 6))
    }

    @Test func widersprechendesJahrVerhindertHinweis() {
        // Bestand und Disc passen, aber der Kandidat ist ein Werk aus einem anderen Jahr: kein zweiter Beleg fuer dieses Werk
        let i = Abgleich.anwenden(Self.kandidat([88], jahr: 1990), auf: Self.identitaet(.pruefsumme), art: .film, dauer: 5590.9, dauern: [5590.9])
        #expect(i.belege.contains { $0.feld == .laufzeit && $0.passt == false && $0.hinweisCode == nil })
        // Titel des Kandidaten passt nicht (Namensvetter): ebenso
        let j = Abgleich.anwenden(Self.kandidat([88], titel: "Ganz anders"), auf: Self.identitaet(.pruefsumme), art: .film, dauer: 5590.9, dauern: [5590.9])
        #expect(j.belege.contains { $0.feld == .laufzeit && $0.passt == false })
        // Jahr der Bestandsliste ohne Titelvergleich gegen den Bestand: Titel und Jahr reichen nur zusammen
        var ohneTitel = Self.identitaet(.bestandTitelJahr)
        ohneTitel.belege.removeAll { $0.feld == .titel && $0.quelle == .bestand }
        let k = Abgleich.anwenden(Self.kandidat([88]), auf: ohneTitel, art: .film, dauer: 5590.9, dauern: [5590.9])
        #expect(k.belege.contains { $0.feld == .laufzeit && $0.passt == false })
    }

    @Test func grenzen() {
        let belege = Self.identitaet(.pruefsumme).belege + [Beleg(feld: .titel, quelle: .wikidata, wert: .text("Klingenlaeufer"), passt: true)]
        let k = Self.kandidat([100])
        // 3 Minuten passt ohnehin; knapp darueber Hinweis; 8 % genau noch, darueber nicht
        #expect(Abgleich.andereFassung(ist: 6180, soll: 6000, belege: belege, kandidat: k) == nil)
        #expect(Abgleich.andereFassung(ist: 6181, soll: 6000, belege: belege, kandidat: k)?.code == "laufzeit_andere_fassung")
        #expect(Abgleich.andereFassung(ist: 6480, soll: 6000, belege: belege, kandidat: k) != nil)
        #expect(Abgleich.andereFassung(ist: 6481, soll: 6000, belege: belege, kandidat: k) == nil)
        #expect(Abgleich.andereFassung(ist: 5700, soll: 6000, belege: belege, kandidat: k) == nil)
    }

    @Test func naechsteDauer() {
        var k = Self.kandidat([130, 134])
        #expect(Abgleich.naechsteDauer(k, ist: 8087.4, pal: false) == 8040)
        #expect(Abgleich.naechsteDauer(k, ist: 7700, pal: false) == 7800)
        // PAL: die erste passende zaehlt, auch ueber 24/25
        #expect(Abgleich.naechsteDauer(k, ist: 7745, pal: true) == 7800)
        k.dauer = nil
        k.dauern = nil
        #expect(Abgleich.naechsteDauer(k, ist: 7745, pal: false) == nil)
        // TMDB ersetzt `dauer`, die Werte von Wikidata bleiben im Vergleich
        var t = Self.kandidat([130, 134])
        t.dauer = 7920
        #expect(Abgleich.naechsteDauer(t, ist: 8200, pal: false) == 8040 && Abgleich.naechsteDauer(t, ist: 7900, pal: false) == 7920)
    }

    @Test func punkteUndGruendeMitDerNaechstenLaufzeit() {
        let a = Abgleich.Anfrage(titel: "Klingenlaeufer", jahr: 1982, serie: false, dauer: 8087.4)
        let zwei = Self.kandidat([130, 134]), eine = Self.kandidat([130])
        #expect(Abgleich.punkte(eine, a) == 0.8 && Abgleich.punkte(zwei, a) == 1)
        #expect(Abgleich.gruende(zwei, a).map(\.code).contains("kandidat_laufzeit_passt"))
        #expect(Abgleich.gruende(zwei, a).first { $0.code == "kandidat_laufzeit_passt" }?.werte["minuten"] == .ganz(134))
    }

    @Test func sparqlLiefertAlleLaufzeiten() throws {
        func zeile(_ q: String, _ dauer: String, typ: String = "Q11424") -> String {
            """
            {"item":{"type":"uri","value":"http://www.wikidata.org/entity/\(q)"},"itemLabel":{"type":"literal","value":"Film \(q)"},
             "typ":{"type":"uri","value":"http://www.wikidata.org/entity/\(typ)"},
             "dauer":{"type":"literal","value":"\(dauer)"}}
            """
        }
        // Zeilen kommen mehrfach (Kreuzprodukt mit Aliassen): jeder Wert einmal, in der Reihenfolge der Antwort
        let json = "{\"results\":{\"bindings\":[" + [zeile("Q1", "130"), zeile("Q1", "134"), zeile("Q1", "130"), zeile("Q2", "95"), zeile("Q2", "95")]
            .joined(separator: ",") + "]}}"
        let k = try Abgleich.kandidaten(sparql: json)
        #expect(k.count == 2)
        #expect(k[0].dauer == 7800 && k[0].dauern == [7800, 8040])
        #expect(k[1].dauer == 5700 && k[1].dauern == nil)
    }

    @Test func belegMitHinweisAlsJSON() throws {
        let b = Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(5590.9), vergleichQuelle: .wikidata, vergleichWert: .ganz(5280),
                      toleranz: 180, passt: nil, hinweis: Meldung("laufzeit_andere_fassung", ["minuten": .ganz(5), "prozent": .ganz(6)]))
        let text = String(decoding: try JSONEncoder().encode(b), as: UTF8.self)
        #expect(text.contains("\"hinweis_code\":\"laufzeit_andere_fassung\"") && text.contains("\"hinweis_werte\""))
        #expect(try JSONDecoder().decode(Beleg.self, from: Data(text.utf8)) == b)
        // alte Belege ohne Hinweis lesen sich wie vorher, und ein Beleg ohne Hinweis schreibt keinen
        let alt = try JSONDecoder().decode(Beleg.self, from: Data(#"{"feld":"laufzeit","quelle":"disc","wert":1,"passt":true}"#.utf8))
        #expect(alt.hinweis == nil && alt.hinweisCode == nil)
        #expect(!String(decoding: try JSONEncoder().encode(alt), as: UTF8.self).contains("hinweis"))
    }

    /// Kandidaten aus dem Zwischenspeicher eines frueheren Stands (ohne `dauern`) lesen sich weiter.
    @Test func alterKandidatOhneDauern() throws {
        let alt = #"{"quelle":"wikidata","wikidataId":"Q1","titel":"X","dauer":7800,"serie":false,"punkte":0.9}"#
        let k = try JSONDecoder().decode(K.self, from: Data(alt.utf8))
        #expect(k.dauern == nil && k.dauer == 7800)
    }
}
