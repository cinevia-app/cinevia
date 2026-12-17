import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Auftrag 77: Diagnose und Fehlerbericht ohne Geheimnisse.
@Suite("Diagnose und Bericht")
struct DiagnoseTests {
    @Test func schwaerzen() {
        let s = Diagnose.schwaerzen("""
            Token mh1_AbC-12_x und Authorization: Bearer xyz.abc, Kopplung pai-1: Code 042137, gueltig
            /home/anna/filme und /Users/anna/x, Rechner wohnzimmerpi.local 192.168.178.148, tmdb_schluessel=abcdef
            """, rechner: "wohnzimmerpi")
        #expect(!s.contains("AbC-12") && s.contains("mh1_***"))
        #expect(!s.contains("xyz.abc") && !s.contains("042137"))
        #expect(s.contains("/home/<nutzer>/filme") && s.contains("/Users/<nutzer>/x"))
        #expect(!s.contains("wohnzimmerpi") && s.contains("<rechner>.local"))
        #expect(s.contains("192.x.x.x") && !s.contains("77.148") && !s.contains("abcdef"))
    }

    @Test func ordnerUndQuellen() throws {
        let o = NSTemporaryDirectory() + "diagnose-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: o) }
        try FileManager.default.createDirectory(atPath: o + "/daten", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: o + "/filme/A", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: o + "/filme/A/A (2001).mkv", contents: Data([0]))
        try FileManager.default.createDirectory(atPath: o + "/leer", withIntermediateDirectories: true)
        let lage = Diagnose.Lage(datenverzeichnis: o + "/daten", konfiguration: Konfiguration(), konfigurationsdatei: o + "/k.json",
                                 quellen: [o + "/filme", o + "/leer", o + "/fehlt"], sicherungOrdner: o + "/daten",
                                 laeuftSeit: Posix.jetzt - 5, eingerichtet: false)
        let e = Diagnose.erheben(lage)
        func punkt(_ n: String) -> Diagnose.Punkt? { e.punkte.first { $0.name == n } }
        #expect(punkt("daten")?.stand == .ok)
        #expect(punkt("quelle_1")?.stand == .ok && punkt("quelle_1")?.text.contains("1 Videodateien") == true)
        #expect(punkt("quelle_2")?.stand == .hinweis)
        #expect(punkt("quelle_3")?.stand == .problem && punkt("quelle_3")?.naechsterSchritt != nil)
        #expect(punkt("einrichtung")?.stand == .hinweis && punkt("server")?.stand == .ok)
        #expect(e.probleme == e.punkte.filter { $0.stand == .problem }.count)
        let b = Diagnose.bericht(e, beschreibung: nil)
        #expect(b.contains("| problem | ordner/quelle_3 |") && b.contains("## Umgebung"))
    }

    /// Ohne root (Befehl): Datenverzeichnis nicht beschreibbar, Konfiguration nicht lesbar -> "nicht pruefbar", kein
    /// Problem (Linux-Befund Server-Sitzung 78: vorher "nicht beschreibbar" und "fehlt").
    /// Journal nur seit Boot und Installation (Gegenprobe 4, Server-Sitzung 81).
    @Test func journalNurSeitInstallation() throws {
        let a = Diagnose.journalArgumente(dienst: "cinevia-server", seit: 1_765_800_000)
        #expect(a.contains("-b") && a.contains("@1765800000") && a[a.firstIndex(of: "--since")! + 1] == "@1765800000")
        #expect(!Diagnose.journalArgumente(dienst: "cinevia-server", seit: nil).contains("--since"))
        let seit = try #require(DiagnoseBefehl.installiertSeit())
        #expect(seit > 1_700_000_000 && seit <= Int64(Date().timeIntervalSince1970) + 5)
    }

    @Test(.enabled(if: !Posix.istRoot)) func ohneRechtNichtPruefbar() throws {
        let o = NSTemporaryDirectory() + "diagnose-\(UUID().uuidString)"
        let fm = FileManager.default
        try fm.createDirectory(atPath: o + "/daten", withIntermediateDirectories: true)
        fm.createFile(atPath: o + "/k.json", contents: Data("{}".utf8))
        chmod(o + "/daten", 0o500); chmod(o + "/k.json", 0)
        defer { chmod(o + "/daten", 0o700); chmod(o + "/k.json", 0o600); try? fm.removeItem(atPath: o) }
        var lage = Diagnose.Lage(datenverzeichnis: o + "/daten", konfiguration: Konfiguration(), konfigurationsdatei: o + "/k.json",
                                 quellen: [], sicherungOrdner: nil)
        lage.ohneRecht = true
        let e = Diagnose.erheben(lage)
        let ordner = e.punkte.filter { $0.bereich == "ordner" }
        #expect(ordner.allSatisfy { $0.stand == .hinweis && $0.text.contains("nicht pruefbar") }, "\(ordner)")
        #expect(Set(ordner.map(\.name)) == ["daten", "konfiguration", "quellen", "sicherung"])
        lage.ohneRecht = false
        #expect(Diagnose.erheben(lage).punkte.contains { $0.name == "daten" && $0.stand == .problem })
    }

    @Test func warnspeicherBegrenzt() {
        for i in 0..<(Diagnose.warnspeicherGroesse + 5) { Diagnose.merken("warning", "Test \(i)") }
        let l = Diagnose.warnspeicher.withLockedValue { $0 }
        #expect(l.count == Diagnose.warnspeicherGroesse && l.last?.hasSuffix("Test \(Diagnose.warnspeicherGroesse + 4)") == true)
    }
}

/// Schreibrecht fuer Ergebnisse von Umwandlern (Server-Sitzung 85: am Pi 500 beim Abliefern, Archivwurzel 755 eines anderen
/// Nutzers).
@Suite("Ziel fuer Umwandler-Ergebnisse beschreibbar")
struct UmwandlungszielTests {
    @Test(.enabled(if: !Posix.istRoot)) func zielUndDiagnose() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/Filme"
            try schreibe(q + "/Film (2020)/Film (2020).iso", [1, 2, 3])
            #expect(Katalog.zielNichtBeschreibbar(quellpfad: q, original: "Film (2020)/Film (2020).iso", begleitton: true) == nil)
            #expect(Katalog.zielNichtBeschreibbar(quellpfad: q, original: "Film (2020)/Film (2020).iso", begleitton: false) == nil)
            #expect(Diagnose.umwandlungsziele(q).0 == .ok)
            // Wurzel ohne Schreibrecht: Umwandlungen (.umwandlungen entsteht dort) nicht, Begleitton im Unterordner schon
            chmod(q, 0o555)
            defer { chmod(q, 0o755); chmod(q + "/Film (2020)", 0o755) }
            #expect(Katalog.zielNichtBeschreibbar(quellpfad: q, original: "Film (2020)/Film (2020).iso", begleitton: false) == q)
            #expect(Katalog.zielNichtBeschreibbar(quellpfad: q, original: "Film (2020)/Film (2020).iso", begleitton: true) == nil)
            chmod(q + "/Film (2020)", 0o555)
            #expect(Katalog.zielNichtBeschreibbar(quellpfad: q, original: "Film (2020)/Film (2020).iso", begleitton: true) == q + "/Film (2020)")
            let (stand, text, schritt) = Diagnose.umwandlungsziele(q)
            #expect(stand == .hinweis && text.contains("2 von 2") && schritt?.contains(q) == true, "\(text) \(schritt ?? "-")")

            // Auftrag anlegen: abgelehnt, bevor gerechnet wird
            let k = try Katalog(pfad: v + "/k.sqlite")
            chmod(q, 0o755); chmod(q + "/Film (2020)", 0o755)
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let id = try #require(k.fassungKennungen()["Film (2020)/Film (2020).iso"])
            chmod(q, 0o555)
            do {
                _ = try k.auftragAnlegen(AuftragAnlage(art: .tonUmwandeln, dateiId: id, ziel: Umwandlungsziel(audio: .eac3)), jetzt: Posix.jetzt)
                Issue.record("Auftrag angelegt, obwohl das Ziel nicht beschreibbar ist")
            } catch let AuftragsFehler.ungueltig(_, m) {
                #expect(m.code == "ziel_nicht_beschreibbar" && m.werte["pfad"] == .text(q), "\(m)")
            }
        }
    }
}
