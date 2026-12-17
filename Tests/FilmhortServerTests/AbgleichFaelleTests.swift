import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Faelle aus dem zweiundfuenfzigsten Lauf am Pi (Server-Sitzung 55): 39 offene Titel nach dem Neuabgleich, in zwei
/// Klassen. Namen und Kennungen sind ersetzt, der Aufbau (Punkte, Belege, Abstaende) ist der echte.
@Suite("Abgleich: Faelle aus Lauf 52", .timeLimit(.minutes(3)))
struct AbgleichFaelleTests {
    typealias K = Abgleich.Kandidat

    // MARK: Klasse "mehrere gleichwertige": eine Serie ohne Jahr, der einzige mit genau dem Namen

    /// Wie bei 37 Folgen am Pi: die Serie selbst 0,7 (Titel gleich, TMDB), zwei Serien, deren Name nur mit ihm beginnt,
    /// 0,58; ein Film mit demselben Alias 0,3. 0,12 Abstand reichte nicht fuer "eindeutig".
    static let serie = Abgleich.Anfrage(titel: "Querschlaeger", serie: true)
    static func serienKandidaten() -> [K] {
        let k = [
            K(quelle: .wikidata, wikidataId: "Q1001", tmdbSerie: 501, titel: "Querschlaeger", jahr: 2009, serie: true),
            K(quelle: .wikidata, wikidataId: "Q1002", tmdbSerie: 502, titel: "Die Spezialisten", originaltitel: "Querschlaeger der Wissenschaft",
              jahr: 1985, serie: true),
            K(quelle: .wikidata, wikidataId: "Q1003", tmdbSerie: 503, titel: "Querschlaeger & Monster", jahr: 2018, serie: true),
            K(quelle: .wikidata, wikidataId: "Q1004", tmdbId: 504, titel: "Nicht tragbar", originaltitel: "The Querschlaeger", jahr: 1961,
              serie: false, namen: ["Querschlaeger"]),
        ]
        return k.map { var x = $0; x.punkte = Abgleich.punkte($0, serie); return x }.sorted { $0.punkte > $1.punkte }
    }

    @Test func einzigerGleicherNameGewinnt() {
        let k = Self.serienKandidaten()
        #expect(k.map(\.punkte) == [0.7, 0.58, 0.58, 0.3])
        // ohne die Anfrage die alte Regel: 0,12 Abstand ist kein Sieger
        #expect(Abgleich.eindeutig(k) == nil)
        // mit ihr: als einziger der richtigen Art gleich benannt, die anderen beginnen nur so
        #expect(Abgleich.eindeutig(k, Self.serie)?.wikidataId == "Q1001")
        #expect(Abgleich.einzigGleich(k[0], Array(k[1...2]), Self.serie))
    }

    @Test func gleichstandBleibtOffen() {
        // eine zweite Serie mit genau dem Namen (Neuauflage): kein Sieger
        var k = Self.serienKandidaten()
        k.insert(K(quelle: .wikidata, wikidataId: "Q1005", tmdbSerie: 505, titel: "Querschlaeger", jahr: 2019, serie: true, punkte: 0.7), at: 1)
        #expect(Abgleich.eindeutig(k, Self.serie) == nil)
        // ohne TMDB-Kennung reicht der Name allein nicht (0,6 < 0,7)
        let ohne = Self.serienKandidaten().map { var x = $0; x.tmdbSerie = nil; x.tmdbId = nil; x.punkte = Abgleich.punkte(x, Self.serie); return x }
            .sorted { $0.punkte > $1.punkte }
        #expect(ohne.first?.punkte == 0.6 && Abgleich.eindeutig(ohne, Self.serie) == nil)
        // falsche Art: gesucht ist ein Film, der gleich benannte ist eine Serie
        let film = Abgleich.Anfrage(titel: "Querschlaeger", serie: false)
        #expect(!Abgleich.einzigGleich(Self.serienKandidaten()[0], [Self.serienKandidaten()[1]], film))
        // ein naher Kandidat, der ueber einen Alias genau so heisst, ist gleichwertig
        var alias = Self.serienKandidaten()
        alias[1].namen = ["Querschlaeger"]
        alias[1].punkte = Abgleich.punkte(alias[1], Self.serie)
        #expect(Abgleich.eindeutig(alias.sorted { $0.punkte > $1.punkte }, Self.serie) == nil)
    }

    /// Der Grund steht beim Sieger (kein stiller Sieger) und kommt ueber kandidaten() aus einer SPARQL-Antwort.
    @Test func grundBeimSieger() async throws {
        func zeile(_ q: String, _ name: String, typ: String = "Q5398426", tmdb: String? = nil, original: String? = nil, beginn: String) -> String {
            var z = #"{"item":{"type":"uri","value":"http://www.wikidata.org/entity/\#(q)"},"itemLabel":{"type":"literal","value":"\#(name)"},"#
            z += #""typ":{"type":"uri","value":"http://www.wikidata.org/entity/\#(typ)"},"beginn":{"type":"literal","value":"\#(beginn)-01-01T00:00:00Z"}"#
            if let t = tmdb { z += #","tmdbSerie":{"type":"literal","value":"\#(t)"}"# }
            if let o = original { z += #","original":{"type":"literal","value":"\#(o)"}"# }
            return z + "}"
        }
        let antwort = #"{"results":{"bindings":["# + [zeile("Q1001", "Querschlaeger", tmdb: "501", beginn: "2009"),
                                                       zeile("Q1002", "Die Spezialisten", tmdb: "502", original: "Querschlaeger der Wissenschaft", beginn: "1985"),
                                                       zeile("Q1003", "Querschlaeger & Monster", tmdb: "503", beginn: "2018")].joined(separator: ",") + "]}}"
        try await mitTempVerzeichnis { v in
            let ablage = try Ablage(verzeichnis: v)
            let netz = Netzersatz([("query.wikidata.org", .init(status: 200, typ: "application/sparql-results+json", koerper: Array(antwort.utf8)))])
            ablage.abrufer = netz.abrufer()
            let k = try await Abgleich(ablage: ablage, tmdbSchluessel: nil).kandidaten(Self.serie)
            #expect(k.map(\.wikidataId) == ["Q1001", "Q1002", "Q1003"])
            #expect(k[0].gruende?.compactMap(\.textCode) == ["kandidat_titel_gleich", "kandidat_tmdb_kennung", "kandidat_einziger_gleicher"])
            #expect(k[0].gruende?.last?.text == "Als einziger gleich benannt; 2 weitere heissen nur aehnlich")
            #expect(k[1].gruende?.contains { $0.textCode == "kandidat_einziger_gleicher" } == false)
            #expect(Abgleich.eindeutig(k, Self.serie)?.wikidataId == "Q1001")
        }
    }

    @Test func folgeWirdVorschlag() {
        // die Folge aus dem Dateinamen (eine davon am Pi von Hand angelegt: Herkunft nutzer bleibt)
        let v = Zuordnung.vorschlag(.init(name: "Querschlaeger S01E01.mkv", dauer: 2739))
        #expect(v.art == .folge && v.identitaet.status == .offen)
        let i = Abgleich.anwenden(Self.serienKandidaten()[0], auf: v.identitaet, art: .folge, dauer: nil)
        #expect(i.serie?.wikidataId == "Q1001" && i.serie?.tmdbId == 501)
        #expect(i.belege.contains { $0.feld == .titel && $0.quelle == .wikidata && $0.passt == true })
        #expect(i.status == .vorschlag && i.status != .bestaetigt && Zuordnung.vertrauen(i) == 0.7)
        var n = v.identitaet
        n.herkunft = .nutzer
        #expect(Abgleich.anwenden(Self.serienKandidaten()[0], auf: n, art: .folge, dauer: nil).herkunft == .nutzer)
    }

    // MARK: Klasse "Disc mit Bestandsliste": deutscher Disc-Titel gegen englischen Bestand

    /// Wie bei zwei Abbildern am Pi: Bestandsliste "Reihe – Englischer Titel" mit Jahr und passender Pruefsumme, Disc-Titel
    /// deutsch, Bezeichnung englisch, Wikidata-Bezeichnung deutsch mit Originaltitel "Reihe Episode VI: Englischer Titel",
    /// Laufzeit der Hauptplaylist 5,2 h (Spielfilm 130 min). Vertrauen 0,3, also offen, obwohl alles zusammenpasst.
    static func discIdentitaet() -> Identitaet {
        let summe = String(repeating: "ab", count: 32)
        return Identitaet(titel: "Sternreich – Return of the Knights", jahr: 1983, status: .offen, belege: [
            Beleg(feld: .titel, quelle: .dateiname, wert: .text("Return Of The Knights"), passt: nil),
            Beleg(feld: .titel, quelle: .bestand, wert: .text("Sternreich – Return of the Knights"), vergleichQuelle: .dateiname,
                  vergleichWert: .text("return-of-the-knights"), passt: true),
            Beleg(feld: .jahr, quelle: .bestand, wert: .ganz(1983), passt: nil),
            Beleg(feld: .discId, quelle: .bestand, wert: .text(summe), vergleichQuelle: .disc, vergleichWert: .text(summe), passt: true),
            Beleg(feld: .discTitel, quelle: .disc, wert: .text("Die Rückkehr der Ritter"), vergleichQuelle: .bestand,
                  vergleichWert: .text("Sternreich – Return of the Knights"), passt: false),
            Beleg(feld: .discTitel, quelle: .disc, wert: .text("RETURN_OF_THE_KNIGHTS"), vergleichQuelle: .bestand,
                  vergleichWert: .text("Sternreich – Return of the Knights"), passt: nil),
            // vom vorigen Abgleich (Stand 8)
            Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(18750.7), vergleichQuelle: .wikidata, vergleichWert: .zahl(7800), toleranz: 180, passt: false),
            Beleg(feld: .titel, quelle: .wikidata, wert: .text("Die Rückkehr der Ritter"), vergleichQuelle: .bestand,
                  vergleichWert: .text("Sternreich – Return of the Knights"), passt: false),
            Beleg(feld: .jahr, quelle: .wikidata, wert: .ganz(1983), vergleichQuelle: .bestand, vergleichWert: .ganz(1983), passt: true),
        ], herkunft: .wikidata)
    }
    static let discKandidat = K(quelle: .wikidata, wikidataId: "Q2001", tmdbId: 601, titel: "Die Rückkehr der Ritter",
                                originaltitel: "Sternreich Episode VI: Return of the Knights", jahr: 1983, dauer: 7800, serie: false)

    @Test func gleichesWerk() {
        #expect(Abgleich.gleichesWerk("Sternreich Episode VI: Return of the Knights", "Sternreich – Return of the Knights"))
        #expect(Abgleich.gleichesWerk("Rogue Two: A Sternreich Story - Blu-ray™", "Sternreich – Rogue Two: A Sternreich Story"))
        #expect(Abgleich.gleichesWerk("The Force Wakes - BLU-RAY™", "Sternreich – The Force Wakes"))
        #expect(Abgleich.gleichesWerk("RETURN OF THE KNIGHTS", "Sternreich – Return of the Knights"))
        // nicht: ein anderes Werk der Reihe, ein kurzer Rest, ein Name, der nur mit dem Titel beginnt
        #expect(!Abgleich.gleichesWerk("Sternreich Episode V: The Empire Strikes", "Sternreich – Return of the Knights"))
        #expect(!Abgleich.gleichesWerk("Die Rückkehr der Ritter", "Sternreich – Return of the Knights"))
        #expect(!Abgleich.gleichesWerk("Reihe Teil 2: Der Ring", "Reihe – Ring"))
        #expect(Abgleich.suchtexte("Solo: A Sternreich Story - Blu-ray™") == ["Solo: A Sternreich Story", "A Sternreich Story"])
    }

    @Test func discMitDeutschemTitelWirdVorschlag() {
        let alt = Self.discIdentitaet()
        #expect(Zuordnung.vertrauen(alt) == 0.3 && alt.status == .offen)
        // Abgleich ueber die bekannte Kennung (wie am Pi): Titelbeleg passt ueber den Originaltitel, die Disc-Titel
        // passen ueber den Kandidaten (deutsch) bzw. dasselbe Werk (Bezeichnung); die Laufzeit bleibt ein Gegenbeleg
        let i = Abgleich.anwenden(Self.discKandidat, auf: alt, art: .film, dauer: nil)
        #expect(i.belege.contains { $0.feld == .titel && $0.quelle == .wikidata && $0.passt == true })
        let disc = i.belege.filter { $0.feld == .discTitel }
        #expect(disc.count == 2 && disc.allSatisfy { $0.passt == true })
        #expect(disc[0].vergleichQuelle == .wikidata && disc[0].vergleichWert == .text("Die Rückkehr der Ritter"))
        #expect(disc[1].vergleichQuelle == .bestand)
        #expect(i.belege.contains { $0.feld == .laufzeit && $0.passt == false })
        #expect(i.status == .vorschlag && Zuordnung.vertrauen(i) == 0.8)
        // zweimal angewendet: gleich
        #expect(Abgleich.anwenden(Self.discKandidat, auf: i, art: .film, dauer: nil) == i)
    }

    @Test func discTitelBleibtGegenbelegBeiFremdemKandidaten() {
        // ein Kandidat, dessen Titel nicht zum Bestand passt, macht den Disc-Titel nicht passend, auch wenn er so heisst
        var fremd = Self.discKandidat
        fremd.originaltitel = "Knights of Somewhere Else"
        let i = Abgleich.anwenden(fremd, auf: Self.discIdentitaet(), art: .film, dauer: nil)
        #expect(i.belege.contains { $0.feld == .titel && $0.quelle == .wikidata && $0.passt == false })
        #expect(i.belege.contains { $0.feld == .discTitel && $0.passt == false })
        #expect(i.status == .offen)
    }

    @Test func englischeBezeichnungAlsName() throws {
        // Wikidata: deutsche Bezeichnung, Originaltitel (P1476) abgeschnitten, englische Bezeichnung (rdfs:label en) ganz
        let antwort = #"{"results":{"bindings":[{"item":{"type":"uri","value":"http://www.wikidata.org/entity/Q2002"},"#
            + #""itemLabel":{"type":"literal","value":"Das Reich schlaegt zurueck"},"typ":{"type":"uri","value":"http://www.wikidata.org/entity/Q11424"},"#
            + #""original":{"type":"literal","value":"Sternreich: Episode V"},"englisch":{"type":"literal","value":"The Realm Strikes Back"}}]}}"#
        let k = try #require(try Abgleich.kandidaten(sparql: antwort).first)
        #expect(k.titel == "Das Reich schlaegt zurueck" && k.namen == ["The Realm Strikes Back"])
        #expect(Abgleich.sparql(wikidataId: "Q2002").contains(#"BIND(COALESCE(?en, ?mul) AS ?englisch)"#))
        var alt = Self.discIdentitaet()
        alt.titel = "Sternreich – The Realm Strikes Back"
        alt.belege = alt.belege.map { b in
            var x = b
            if case .text("Sternreich – Return of the Knights")? = b.vergleichWert { x.vergleichWert = .text("Sternreich – The Realm Strikes Back") }
            if case .text("Die Rückkehr der Ritter") = b.wert { x.wert = .text("Das Reich schlaegt zurueck") }
            if case .text("RETURN_OF_THE_KNIGHTS") = b.wert { x.wert = .text("REALM_STRIKES_BACK") }
            return x
        }
        var mit = k
        mit.jahr = 1980
        let i = Abgleich.anwenden(mit, auf: alt, art: .film, dauer: nil)
        #expect(i.belege.contains { $0.feld == .titel && $0.quelle == .wikidata && $0.passt == true })
        // der deutsche Disc-Titel passt ueber den Kandidaten; die Bezeichnung ohne Artikel bleibt ohne Gegenbeleg
        #expect(i.belege.contains { $0.feld == .discTitel && $0.passt == true && $0.vergleichQuelle == .wikidata })
        #expect(!i.belege.contains { $0.feld == .discTitel && $0.passt == false })
        #expect(i.status == .vorschlag)
        // ohne die englische Bezeichnung bliebe es offen (wie am Pi in Lauf 52)
        var ohne = mit
        ohne.namen = nil
        #expect(Abgleich.anwenden(ohne, auf: alt, art: .film, dauer: nil).status == .offen)
    }

    @Test func laufzeitAlsGanzeZahl() throws {
        // aus der Datenbank kommt 8352.0 als .ganz(8352) zurueck: der Beleg der Disc wird verglichen, kein zweiter dazu
        var v = Zuordnung.vorschlag(.init(name: "Stadtgeschichten (2008).mkv", dauer: 8352)).identitaet
        v = try JSONDecoder().decode(Identitaet.self, from: JSONEncoder().encode(v))
        #expect(v.belege.contains { $0.feld == .laufzeit && $0.wert == .ganz(8352) })
        let k = K(quelle: .wikidata, wikidataId: "Q3001", titel: "Stadtgeschichten", jahr: 2008, dauer: 8700, serie: false)
        for dauer in [8352, nil] as [Double?] {
            let i = Abgleich.anwenden(k, auf: v, art: .film, dauer: dauer, pal: true)
            let l = i.belege.filter { $0.feld == .laufzeit }
            #expect(l.count == 1 && l[0].wert == .zahl(8352) && l[0].passt == true, "\(l)")
            #expect(Abgleich.anwenden(k, auf: i, art: .film, dauer: dauer, pal: true) == i)
        }
        // mehrere Dateien (zwei Disc-Belege): verglichen wird der der Hauptfassung, nicht der erste
        var zwei = v
        zwei.belege.insert(Beleg(feld: .laufzeit, quelle: .disc, wert: .ganz(13067), passt: nil), at: 0)
        let z = Abgleich.anwenden(k, auf: zwei, art: .film, dauer: 8352, pal: true).belege.filter { $0.feld == .laufzeit }
        #expect(z.count == 2 && z[0].passt == nil && z[1].passt == true)
    }

    @Test func discTitelAndererSpracheBeimEinlesen() throws {
        // Disc mit deutschem und englischem Titel, Bestand englisch: der englische passt, also kein Gegenbeleg
        let b = try Zuordnung.Bestand.lesen(text: "kurzname;titel;format\nrotk;Sternreich – Return of the Knights (1983);Blu-ray\n")
        let d = Technikleser.Dischinweis(bezeichnung: "RETURN_OF_THE_KNIGHTS",
                                         metaTitel: ["ger": "Die Rückkehr der Ritter", "eng": "Return of the Knights - Blu-ray™"], stuecke: [], haupt: nil)
        let v = Zuordnung.vorschlag(.init(name: "rotk.img", bestand: b, disc: d))
        let disc = v.identitaet.belege.filter { $0.feld == .discTitel }
        #expect(disc.count == 2 && disc.allSatisfy { $0.passt == true })
        // nur der deutsche: Gegenbeleg wie bisher (erst der Abgleich klaert es)
        let nurDe = Technikleser.Dischinweis(bezeichnung: "BDROM", metaTitel: ["ger": "Die Rückkehr der Ritter"], stuecke: [], haupt: nil)
        let w = Zuordnung.vorschlag(.init(name: "rotk.img", bestand: b, disc: nurDe))
        #expect(w.identitaet.belege.contains { $0.feld == .discTitel && $0.passt == false })
    }
}
