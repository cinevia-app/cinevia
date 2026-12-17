import Foundation
import FilmhortProtokoll
@testable import filmhort_server
import Testing

/// Server-Sitzung 59: Ordner und Staende der Sicherung ueber `PATCH /einstellungen` (Owner 13.11.: Sicherung auf das RAID,
/// 14 Staende, Einrichtung im Browser bietet den Ordner an).
@Suite("Sicherungsordner ueber die API", .timeLimit(.minutes(2)))
struct SicherungOrdnerTests {
    @Test func aenderungPruefen() throws {
        let a = try JSONDecoder().decode(EinstellungenAenderung.self, from: Data(#"{"sicherung_ordner": "/mnt/raid/s", "sicherung_behalten": 14}"#.utf8))
        #expect(a.sicherungOrdner == .setzen("/mnt/raid/s") && a.sicherungBehalten == .setzen(14) && !a.leer)
        #expect(Einstellungen.fehler(a) == nil)
        for falsch in ["relativ/x", "/mnt/../etc", "/mnt/./x", "/mnt/a\u{0}b", "/mnt/a\nb"] {
            #expect(Einstellungen.fehler(EinstellungenAenderung(sicherungOrdner: .setzen(falsch)))?.meldung.code == "pfad_absolut", "\(falsch)")
        }
        #expect(Einstellungen.fehler(EinstellungenAenderung(sicherungBehalten: .setzen(2)))?.feld == "sicherung_behalten")
        #expect(Einstellungen.fehler(EinstellungenAenderung(sicherungBehalten: .setzen(91)))?.feld == "sicherung_behalten")
        #expect(Einstellungen.aenderbar.contains("sicherung_ordner") && Einstellungen.aenderbar.contains("sicherung_behalten"))
        // Rundweg mit null
        let n = try JSONDecoder().decode(EinstellungenAenderung.self, from: Data(#"{"sicherung_ordner": null}"#.utf8))
        #expect(n.sicherungOrdner == .loeschen)
        let e = try JSONDecoder().decode(EinstellungenAenderung.self, from: JSONEncoder().encode(a))
        #expect(e == a)
    }

    @Test func ordnerNurAnErlaubtenOrten() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten"
            try Posix.ordnerAnlegen(daten)
            let standard = daten + "/sicherungen"
            // im Datenverzeichnis: legt den letzten Teil an
            #expect(Sicherung.ordnerTauglich(daten + "/andere", daten: daten, konfiguriert: standard) == nil)
            #expect(Posix.info(daten + "/andere")?.istVerzeichnis == true)
            // ausserhalb der Laufwerke und des Datenverzeichnisses
            #expect(Sicherung.ordnerTauglich("/etc/filmhort-sicherung", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_ort")
            #expect(Sicherung.ordnerTauglich(v + "/daneben", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_ort")
            #expect(Sicherung.ordnerTauglich("/mnt", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_ort")
            // Elternordner fehlt (Platte nicht eingehaengt): nichts anlegen
            #expect(Sicherung.ordnerTauglich(daten + "/fehlt/s", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_fehlt")
            #expect(Posix.info(daten + "/fehlt") == nil)
            // Link aus dem Datenverzeichnis hinaus
            try Posix.ordnerAnlegen(v + "/draussen")
            #expect(symlink(v + "/draussen", daten + "/link") == 0)
            #expect(Sicherung.ordnerTauglich(daten + "/link/s", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_ort")
            // eine Datei statt eines Ordners
            try Zertifikat.schreibe("x", nach: daten + "/datei", rechte: 0o600)
            #expect(Sicherung.ordnerTauglich(daten + "/datei", daten: daten, konfiguriert: standard)?.code == "kein_ordner")
            // der Ordner aus konfiguration.json gilt immer (der Owner hat ihn gesetzt)
            #expect(Sicherung.ordnerTauglich(v + "/draussen", daten: daten, konfiguriert: v + "/draussen") == nil)
            // ohne Schreibrecht (als root greift chmod nicht)
            if !Posix.istRoot {
                try Posix.ordnerAnlegen(daten + "/zu")
                chmod(daten + "/zu", 0o500)
                defer { chmod(daten + "/zu", 0o700) }
                #expect(Sicherung.ordnerTauglich(daten + "/zu", daten: daten, konfiguriert: standard)?.code == "sicherung_ordner_schreiben")
            }
        }
    }

    @Test func ablageMitOrdnerUndStaenden() async throws {
        try await mitTempVerzeichnis { v in
            let daten = v + "/daten"
            try Posix.ordnerAnlegen(daten)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let e = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: daten + "/einstellungen.json", katalog: k, daten: daten)
            var g = e.lesen()
            #expect(g.sicherungOrdner == Posix.absolut(daten) + "/sicherungen" && g.sicherungBehalten == 7)
            #expect(g.herkunft["sicherung_ordner"] == "standard" && g.herkunft["sicherung_behalten"] == "standard")
            // ausserhalb: 400 mit Meldung, nichts gespeichert
            #expect(throws: Einstellungsablage.Fehler.self) { try e.aendern(EinstellungenAenderung(sicherungOrdner: .setzen("/etc/x"))) }
            #expect(e.lesen().herkunft["sicherung_ordner"] == "standard")
            let geaendert = try e.aendern(EinstellungenAenderung(sicherungOrdner: .setzen(daten + "/raid"), sicherungBehalten: .setzen(14)))
            #expect(Set(geaendert) == ["sicherung_ordner", "sicherung_behalten"])
            g = e.lesen()
            #expect(g.sicherungOrdner == Posix.absolut(daten) + "/raid" && g.sicherungBehalten == 14 && g.herkunft["sicherung_ordner"] == "api")
            #expect(e.sicherungZiel.ordner == Posix.absolut(daten) + "/raid" && e.sicherungZiel.behalten == 14)
            // ueber einen Neustart
            let e2 = Einstellungsablage(konfiguration: Konfiguration(), ausDatei: [], pfad: daten + "/einstellungen.json", katalog: k, daten: daten)
            #expect(e2.sicherungZiel.behalten == 14)
            // null: wieder konfiguration.json
            var konf = Konfiguration()
            konf.sicherungBehalten = 21
            konf.sicherungOrdner = daten + "/konf"
            let e3 = Einstellungsablage(konfiguration: konf, ausDatei: ["sicherungOrdner", "sicherungBehalten"], pfad: daten + "/einstellungen.json",
                                        katalog: k, daten: daten)
            #expect(e3.lesen().sicherungBehalten == 14)
            try e3.aendern(EinstellungenAenderung(sicherungOrdner: .loeschen, sicherungBehalten: .loeschen))
            g = e3.lesen()
            #expect(g.sicherungOrdner == daten + "/konf" && g.sicherungBehalten == 21 && g.herkunft["sicherung_behalten"] == "konfiguration")
        }
    }

    @Test func platzwacheFolgtDemOrdner() {
        let w = Platzwache(ordner: [.init(pfad: "/alt", grund: .sicherungPlatzKnapp)], mindestens: 100, frei: { $0 == "/neu" ? 10 : 1000 })
        #expect(w.pruefen().isEmpty)
        w.umlenken(.sicherungPlatzKnapp, nach: "/neu")
        #expect(w.pruefen().first?.pfad == "/neu" && w.istKnapp(.sicherungPlatzKnapp))
    }
}
