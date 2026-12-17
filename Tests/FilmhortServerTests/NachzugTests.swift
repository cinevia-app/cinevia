import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Nachzug verschwundener Kennungen (Auftrag 57 Punkt 2): Titel, die vor der Ablage aus dem Katalog gingen und
/// unter neuer Kennung wiederkamen, bekommen Fortschritt, Merkliste, Versatz und Bestaetigung aus einem aelteren
/// Export desselben Servers (Katalog+Nachzug). Der Fall vom Pi, 12. bis 14.11.2026.
@Suite("Nachzug verschwundener Kennungen", .serialized, .timeLimit(.minutes(3)))
struct NachzugTests {
    /// Katalog mit vier Titeln, an denen etwas haengt; dann der Export von damals und der Umweg ohne Ablage: die
    /// Ordner gehen auf eine Platte, die keine Quelle ist, die Titel verschwinden, die Ablage ist leer (Stand vor
    /// 1d90169), die Platte kommt als Quelle dazu. Alpha zieht mit Sidecar, Gamma und Delta ohne.
    static func umweg(_ v: String) async throws -> (k: Katalog, e: Katalogexport, alt: [String: Int64], profil: Int64, kinder: ProfilZeile, quellen: [Katalog.Quelle]) {
        let archiv = v + "/raid/archiv", raid2 = v + "/raid2/archiv"
        try schreibe(archiv + "/alpha/Alpha (2001).iso", UmzugTests.gross(1))
        try schreibe(archiv + "/Beta (2002).mkv", [2, 2])
        try schreibe(archiv + "/gamma/Gamma (2003).iso", UmzugTests.gross(3))
        try schreibe(archiv + "/delta/Delta (2004).iso", UmzugTests.gross(4))
        try LinkordnerTests.ordner(raid2)
        let k = try Katalog(pfad: v + "/katalog.sqlite")
        try await k.einlesen(Katalog.quellen(aus: [archiv]))
        _ = try await k.kopfsummenNachtragen()
        var alt: [String: Int64] = [:]
        for n in ["alpha", "beta", "gamma", "delta"] { alt[n] = try ExportTests.nummer(k, n) }
        let profil = try k.wirksamesProfil(nil).nummer
        guard case let .ok(kinder) = try k.profilAnlegen(ProfilAnlage(name: "Kinder"), jetzt: 1_700_000_050) else { throw KatalogFehler.sqlite("Profil") }
        // Alpha: Fortschritt in zwei Profilen, Merkliste, Versatz
        _ = try k.fortschrittSetzen(titel: alt["alpha"]!, profil: profil, FortschrittMeldung(position: 600, dauer: 5400, geaendertAm: "2026-11-01T20:00:00Z"),
                                    geaendert: 1_762_027_200, fassung: try ExportTests.fassung(k, alt["alpha"]!), geraet: nil)
        _ = try k.fortschrittSetzen(titel: alt["alpha"]!, profil: kinder.nummer, FortschrittMeldung(position: 0, gesehen: true, geaendertAm: "2026-11-02T20:00:00Z"),
                                    geaendert: 1_762_113_600, fassung: nil, geraet: nil)
        _ = try k.listeAufnehmen("merkliste", konto: kinder.konto, titel: alt["alpha"]!, jetzt: 1_762_000_500)
        _ = try k.versatzSetzen(fassung: try ExportTests.fassung(k, alt["alpha"]!), profil: profil, VersatzMeldung(tonMs: -120, untertitelMs: 400), jetzt: 1_762_000_000, geraet: nil)
        // Gamma: von einem Menschen unter anderem Namen bestaetigt
        guard case .geaendert = try k.identitaetAendern(alt["gamma"]!, IdentitaetAenderung(tmdbId: .setzen(4711), titel: "Gamma, lange Fassung", status: .bestaetigt),
                                                         wennGleich: nil, von: "test", jetzt: 1_700_000_100) else { throw KatalogFehler.sqlite("Identitaet") }
        // Delta: falsches Doppel von damals (nur ein Vorschlag unter fremdem Namen), mit Fortschritt
        guard case .geaendert = try k.identitaetAendern(alt["delta"]!, IdentitaetAenderung(titel: "Ganz anderer Film", status: .vorschlag),
                                                         wennGleich: nil, von: "test", jetzt: 1_700_000_100) else { throw KatalogFehler.sqlite("Identitaet") }
        _ = try k.fortschrittSetzen(titel: alt["delta"]!, profil: profil, FortschrittMeldung(position: 77, dauer: 5400, geaendertAm: "2026-11-03T20:00:00Z"),
                                    geaendert: 1_762_200_000, fassung: nil, geraet: nil)
        #expect(k.sidecarsSchreiben(titel: alt["alpha"]!) == 1)
        let e = try Katalogexport.aus(try k.exportieren(jetzt: 1_762_300_000).text())
        #expect(e.titel.first { $0.nr == alt["alpha"] }?.fassungen?.first?.kopf != nil)

        for n in ["alpha", "gamma", "delta"] { try FileManager.default.moveItem(atPath: archiv + "/" + n, toPath: raid2 + "/" + n) }
        for n in ["gamma/Gamma (2003).iso", "delta/Delta (2004).iso"] { try? FileManager.default.removeItem(atPath: raid2 + "/" + n + Protokoll.sidecarEndung) }
        #expect(try await k.einlesen(Katalog.quellen(aus: [archiv])).titelEntfernt == 3)
        try k.db.ausfuehren("DELETE FROM titel_ablage; DELETE FROM fortschritt_ablage; DELETE FROM liste_ablage")
        let quellen = Katalog.quellen(aus: [archiv, raid2])
        #expect(try await k.einlesen(quellen).titelNeu == 3)
        _ = try await k.kopfsummenNachtragen()
        return (k, e, alt, profil, kinder, quellen)
    }

    @Test func fortschrittMerklisteVersatzUndBestaetigung() async throws {
        try await mitTempVerzeichnis { v in
            let (k, e, alt, profil, kinder, _) = try await Self.umweg(v)
            let alpha = try ExportTests.nummer(k, "alpha"), gamma = try ExportTests.nummer(k, "gamma"), delta = try ExportTests.nummer(k, "delta")
            #expect(alpha != alt["alpha"] && gamma != alt["gamma"] && delta != alt["delta"], "neue Kennungen erwartet")
            #expect(try ExportTests.nummer(k, "beta") == alt["beta"])
            #expect(try k.fortschritt(titel: alpha, profil: profil) == nil)

            // Probe: zaehlt, schreibt nichts
            let probe = try k.kennungenNachziehen(e, probe: true, jetzt: 1_762_400_000)
            #expect(probe.probe && probe.verschwunden == 3 && probe.zugeordnet == 2 && probe.ueberName == 0, "\(probe.zeilen)")
            #expect(probe.fortschritte == 2 && probe.listen == 1 && probe.versaetze == 1 && probe.bestaetigungen == 1 && probe.behalten == 0, "\(probe.zeilen)")
            #expect(probe.zeilen.last == "Probelauf: nichts geschrieben")
            #expect(try k.fortschritt(titel: alpha, profil: profil) == nil)
            #expect(try k.listenEintrag("merkliste", konto: kinder.konto, titel: alpha) == nil)
            #expect(try k.identitaet(gamma)?.0.status != .bestaetigt)

            let r = try k.kennungenNachziehen(e, jetzt: 1_762_400_000)
            #expect(r.verschwunden == 3 && r.zugeordnet == 2 && r.fortschritte == 2 && r.listen == 1 && r.versaetze == 1 && r.bestaetigungen == 1, "\(r.zeilen)")
            #expect(r.uebertragen.count == 2 && r.uebertragen[0].hasPrefix("tit-\(alt["alpha"]!) (Alpha) -> tit-\(alpha): Fortschritt 2, Merkliste 1, Versatz 1"), "\(r.zeilen)")
            // Alpha: beide Profile, Merkliste, Versatz an der heutigen Fassung
            let f = try #require(try k.fortschritt(titel: alpha, profil: profil))
            #expect(f.position == 600 && f.dauer == 5400 && !f.gesehen && f.geaendertAm == Zeitformat.iso(1_762_027_200))
            #expect(try k.fortschritt(titel: alpha, profil: kinder.nummer)?.gesehen == true)
            #expect(try k.listenEintrag("merkliste", konto: kinder.konto, titel: alpha)?.hinzugefuegtAm == Zeitformat.iso(1_762_000_500))
            let vs = try #require(try k.versatz(fassung: try ExportTests.fassung(k, alpha), profil: profil))
            #expect(vs.tonMs == -120 && vs.untertitelMs == 400)
            // Gamma: die Bestaetigung des Menschen gilt wieder, die Kennung von heute bleibt, die Sidecar nennt sie
            let (i, _) = try #require(try k.identitaet(gamma))
            #expect(i.status == .bestaetigt && i.titel == "Gamma, lange Fassung" && i.tmdbId == 4711 && i.gesperrt)
            let sc = try #require(try SidecarJeDatei.lesen(zu: v + "/raid2/archiv/gamma/Gamma (2003).iso"))
            #expect(sc.titel.map(\.titelId) == [Katalog.titelKennung(gamma)] && sc.titel.first?.identitaet.status == .bestaetigt)
            // Delta: damals ein Vorschlag unter fremdem Namen; sein Fortschritt geht nicht an den Titel von heute
            #expect(try k.fortschritt(titel: delta, profil: profil) == nil)
            #expect(r.offen.count == 1 && r.offen[0].contains("Ganz anderer Film") && r.offen[0].contains("anderer Name (heute tit-\(delta)"), "\(r.offen)")
            // Beta war nie weg und bleibt, wie es ist; alte Kennungen kommen nicht zurueck
            #expect(try VerwaistTests.titel(k).count == 4)
            #expect(try k.identitaet(alt["alpha"]!) == nil)

            // Ein zweiter Lauf aendert nichts
            let r2 = try k.kennungenNachziehen(e, jetzt: 1_762_500_000)
            #expect(r2.fortschritte == 0 && r2.listen == 0 && r2.versaetze == 0 && r2.bestaetigungen == 0 && r2.behalten == 2 && r2.geaendert.isEmpty, "\(r2.zeilen)")
            #expect(try k.fortschritt(titel: alpha, profil: profil)?.position == 600)
        }
    }

    /// Wer den wiedergekommenen Titel inzwischen weitergeschaut hat, behaelt den Stand von heute; ein Profil, das es
    /// nicht mehr gibt (oder das jetzt anders heisst), bekommt nichts; ohne Kopfsumme im Export zaehlen Dateiname
    /// und Groesse; eine Datei gleichen Namens mit anderer Kopfsumme ist nicht dieselbe.
    @Test func heutigerStandBleibtUndGrenzen() async throws {
        try await mitTempVerzeichnis { v in
            var (k, e, alt, profil, kinder, quellen) = try await Self.umweg(v)
            let alpha = try ExportTests.nummer(k, "alpha")
            _ = try k.fortschrittSetzen(titel: alpha, profil: profil, FortschrittMeldung(position: 1800, dauer: 5400, geaendertAm: "2026-11-14T20:00:00Z"),
                                        geaendert: 1_763_150_400, fassung: nil, geraet: nil)
            try k.db.ausfuehren("UPDATE profil SET name = 'Gaeste' WHERE id = \(kinder.nummer)")
            k.db.mitSperre { k.profilSpeicher = nil }
            var r = try k.kennungenNachziehen(e, jetzt: 1_763_200_000)
            #expect(r.fortschritte == 0 && r.behalten == 1 && r.listen == 0 && r.versaetze == 1, "\(r.zeilen)")
            #expect(try k.fortschritt(titel: alpha, profil: profil)?.position == 1800)
            #expect(try k.fortschritt(titel: alpha, profil: kinder.nummer) == nil)

            // Export ohne Kopfsummen (Version 3 und aelter): Dateiname, Groesse, Playlist
            try k.db.ausfuehren("DELETE FROM versatz")
            for n in e.titel.indices { e.titel[n].fassungen = nil }
            r = try k.kennungenNachziehen(e, probe: true)
            #expect(r.zugeordnet == 2 && r.ueberName == 2 && r.versaetze == 1, "\(r.zeilen)")

            // Gleicher Name, gleiche Groesse, anderer Inhalt: kein Treffer ueber die Kopfsumme und keiner ueber den Namen
            let (k2, e2, alt2, _, _, _) = try await Self.umweg(v + "/zwei")
            try schreibe(v + "/zwei/raid2/archiv/alpha/Alpha (2001).iso", UmzugTests.gross(9))
            try await k2.einlesen(Katalog.quellen(aus: [v + "/zwei/raid/archiv", v + "/zwei/raid2/archiv"]))
            _ = try await k2.kopfsummenNachtragen()
            let r2 = try k2.kennungenNachziehen(e2, probe: true)
            #expect(r2.zugeordnet == 1 && r2.offen.contains { $0.hasPrefix("tit-\(alt2["alpha"]!) (Alpha): Datei oder Playlist nicht im Katalog") }, "\(r2.zeilen)")
            _ = (alt, quellen)
        }
    }

    /// Ein Export eines anderen Servers (oder ein neuerer als der Katalog) richtet nichts an: Titel, deren Kennung
    /// es hier gibt, werden nicht angesehen; eine fremde Datei ist kein Export.
    @Test func nurVerschwundeneKennungen() async throws {
        try await mitTempVerzeichnis { v in
            let (k, _, _, profil, _, _) = try await Self.umweg(v)
            let heute = try k.exportieren()
            let r = try k.kennungenNachziehen(heute)
            #expect(r.verschwunden == 0 && r.zugeordnet == 0 && r.uebertragen.isEmpty && r.offen.isEmpty, "\(r.zeilen)")
            #expect(try k.fortschritt(titel: try ExportTests.nummer(k, "alpha"), profil: profil) == nil)
            var fremd = heute
            fremd.format = "etwas-anderes"
            #expect(throws: ImportFehler.self) { try k.kennungenNachziehen(fremd) }
        }
    }
}
