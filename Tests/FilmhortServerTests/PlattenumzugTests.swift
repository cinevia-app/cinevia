import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Umzug einer Quelle auf eine andere Platte (Auftrag 56 Punkt 3): die Dateien verschwinden und tauchen woanders
/// wieder auf, oft nicht im selben Einlesen. Kennung, Fortschritt und Merkliste bleiben, geloescht wird nichts
/// (Katalog+Ablage, Katalog+Umzug). Der Weg mit Link am alten Ort steht in LinkordnerTests.
@Suite("Umzug einer Quelle auf eine andere Platte", .serialized, .timeLimit(.minutes(3)))
struct PlattenumzugTests {
    static func haengt(_ k: Katalog, _ titel: Int64) throws -> (fortschritt: [String], merkliste: [String]) {
        (try k.db.texte("SELECT profil || ':' || position || ':' || coalesce(fassung, 'null') FROM fortschritt WHERE titel = ?", String(titel)),
         try k.db.texte("SELECT liste || ':' || konto FROM liste_eintrag WHERE titel = ?", String(titel)))
    }

    static func merken(_ k: Katalog, _ titel: Int64) throws {
        let f = try ExportTests.fassung(k, titel)
        try k.db.ausfuehren("""
            INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(titel), 1, \(f), 600, 5400, 0, 1);
            INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'tok-1', \(titel), 1)
            """)
        k.vergessen()
    }

    /// Der Fall vom Pi mit Luecke: der Ordner zieht auf eine Platte, die noch keine Quelle ist. Das Einlesen sieht die
    /// Dateien samt Sidecars verschwinden, die Titel gehen aus dem Katalog. Tage spaeter kommt die Platte als Quelle
    /// dazu: dieselben Kennungen, Fortschritt und Merkliste wie vorher.
    @Test func erstWegDannWoandersWiederDa() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/raid/archiv", raid2 = v + "/raid2/archiv"
            try schreibe(archiv + "/alpha/Alpha (2001).iso", UmzugTests.gross(1))
            try schreibe(archiv + "/Beta (2002).mkv", [2, 2])
            try LinkordnerTests.ordner(raid2)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [archiv]))
            let alpha = try ExportTests.nummer(k, "alpha"), beta = try ExportTests.nummer(k, "beta")
            #expect(k.sidecarsSchreiben(titel: alpha) == 1)
            try Self.merken(k, alpha)

            try FileManager.default.moveItem(atPath: archiv + "/alpha", toPath: raid2 + "/alpha")
            var e = try await k.einlesen(Katalog.quellen(aus: [archiv]))
            #expect(e.entfernt == 1 && e.titelEntfernt == 1 && e.fehlt == 0, "\(e)")
            #expect(try VerwaistTests.titel(k).map(\.id) == [Katalog.titelKennung(beta)])
            #expect(try k.ablageAnzahl() == 1)
            #expect(try Self.haengt(k, alpha) == ([], []))

            // Inzwischen kommt ein anderer Titel dazu: die Kennung des entfernten wird nicht neu vergeben
            try schreibe(archiv + "/Gamma (2003).mkv", [3])
            try await k.einlesen(Katalog.quellen(aus: [archiv]))
            #expect(try ExportTests.nummer(k, "gamma") > alpha)

            e = try await k.einlesen(Katalog.quellen(aus: [archiv, raid2]))
            #expect(e.neu == 1 && e.titelNeu == 1 && e.titelEntfernt == 0, "\(e)")
            #expect(try ExportTests.nummer(k, "alpha") == alpha)
            let h = try Self.haengt(k, alpha)
            #expect(h.fortschritt == ["1:600.0:null"] && h.merkliste == ["merkliste:tok-1"], "\(h)")
            #expect(try k.ablageAnzahl() == 0)
            let t = try #require(try VerwaistTests.titel(k).first { $0.id == Katalog.titelKennung(alpha) })
            #expect(t.verfuegbar && t.titel == "Alpha" && t.jahr == 2001)
            // und ein weiterer Lauf legt nichts doppelt an
            e = try await k.einlesen(Katalog.quellen(aus: [archiv, raid2]))
            #expect(e.titelNeu == 0 && e.neu == 0, "\(e)")
            #expect(try VerwaistTests.titel(k).count == 3)
        }
    }

    /// Die Quelle wird in der Konfiguration durch die neue Platte ersetzt, der alte Ordner ist weg (Platte abgezogen).
    /// Auch ohne Sidecars erkennt der Server den Umzug an Groesse und Kopfsumme: die Zeile zieht um, nichts faellt weg.
    @Test func quelleErsetztOhneSidecars() async throws {
        try await mitTempVerzeichnis { v in
            let alt = v + "/platte-alt/filme", neu = v + "/platte-neu/filme"
            try schreibe(alt + "/Alpha (2001).iso", UmzugTests.gross(1))
            try schreibe(alt + "/Beta (2002).iso", UmzugTests.gross(2))
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [alt]))
            let alpha = try ExportTests.nummer(k, "alpha"), beta = try ExportTests.nummer(k, "beta")
            let ort = try UmzugTests.ortVon(k, titel: alpha)
            try Self.merken(k, alpha)
            let fassung = try ExportTests.fassung(k, alpha)

            try LinkordnerTests.ordner(v + "/platte-neu")
            try FileManager.default.copyItem(atPath: alt, toPath: neu)
            try FileManager.default.removeItem(atPath: v + "/platte-alt")
            let e = try await k.einlesen(Katalog.quellen(aus: [neu]))
            #expect(e.umgezogen == 2 && e.neu == 0 && e.entfernt == 0 && e.titelNeu == 0 && e.titelEntfernt == 0, "\(e)")
            #expect(try UmzugTests.zeile(k, ort).quelle == neu)
            #expect(try ExportTests.nummer(k, "alpha") == alpha && ExportTests.nummer(k, "beta") == beta)
            // Die Fassung ist dieselbe, der Fortschritt haengt weiter an ihr
            let h = try Self.haengt(k, alpha)
            #expect(h.fortschritt == ["1:600.0:\(fassung)"] && h.merkliste == ["merkliste:tok-1"], "\(h)")
            #expect(try k.ablageAnzahl() == 0)
            #expect(try VerwaistTests.titel(k).allSatisfy(\.verfuegbar))
        }
    }

    /// Die Ablage gibt eine Kennung nur zurueck, wenn Kennung und Name passen: die Sidecar eines anderen Servers (oder
    /// eine umgeschriebene) bekommt eine neue Kennung und keinen fremden Fortschritt. Alte Eintraege gehen nach
    /// `ablageTage`.
    @Test func ablageNurBeiGleicherKennungUndGleichemNamen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle", weg = v + "/weg"
            try schreibe(q + "/Alpha (2001).iso", UmzugTests.gross(1))
            try schreibe(q + "/Beta (2002).iso", UmzugTests.gross(2))
            try LinkordnerTests.ordner(weg)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            let alpha = try ExportTests.nummer(k, "alpha"), beta = try ExportTests.nummer(k, "beta")
            #expect(k.sidecarsSchreiben(titel: alpha) == 1 && k.sidecarsSchreiben(titel: beta) == 1)
            try Self.merken(k, alpha)
            for n in ["Alpha (2001).iso", "Beta (2002).iso"] {
                try FileManager.default.moveItem(atPath: q + "/" + n, toPath: weg + "/" + n)
                try FileManager.default.moveItem(atPath: q + "/" + n + Protokoll.sidecarEndung, toPath: weg + "/" + n + Protokoll.sidecarEndung)
            }
            #expect(try await k.einlesen(quellen).titelEntfernt == 2)
            #expect(try k.ablageAnzahl() == 2)

            // Alpha kommt mit einer Sidecar zurueck, die unter derselben Kennung einen anderen Namen nennt
            var sc = try #require(try SidecarJeDatei.lesen(zu: weg + "/Alpha (2001).iso"))
            sc.titel[0].identitaet.titel = "Ganz anderer Film"
            try FileManager.default.moveItem(atPath: weg + "/Alpha (2001).iso", toPath: q + "/Alpha (2001).iso")
            try sc.schreiben(zu: q + "/Alpha (2001).iso")
            #expect(try await k.einlesen(quellen).titelNeu == 1)
            let fremd = try ExportTests.nummer(k, "ganz anderer")
            #expect(fremd != alpha && fremd > beta)
            #expect(try Self.haengt(k, fremd) == ([], []))
            #expect(try k.ablageAnzahl() == 2)

            // Nach einem Jahr geht der Eintrag: Beta kommt danach mit neuer Kennung
            try k.db.ausfuehren("UPDATE titel_ablage SET entfernt = entfernt - \((Katalog.ablageTage + 1) * 86400) WHERE titel = \(beta)")
            try FileManager.default.removeItem(atPath: q + "/Alpha (2001).iso")
            try FileManager.default.removeItem(atPath: q + "/Alpha (2001).iso" + Protokoll.sidecarEndung)
            #expect(try await k.einlesen(quellen).titelEntfernt == 1)   // legt "Ganz anderer Film" ab und raeumt Beta
            #expect(try k.db.texte("SELECT titel FROM titel_ablage WHERE titel > ? ORDER BY titel", "0").map { Int64($0) } == [alpha, fremd])
            #expect(try k.db.texte("SELECT count(*) FROM fortschritt_ablage WHERE titel = ?", String(alpha)).first == "1")
            try FileManager.default.moveItem(atPath: weg + "/Beta (2002).iso", toPath: q + "/Beta (2002).iso")
            try FileManager.default.moveItem(atPath: weg + "/Beta (2002).iso" + Protokoll.sidecarEndung, toPath: q + "/Beta (2002).iso" + Protokoll.sidecarEndung)
            #expect(try await k.einlesen(quellen).titelNeu == 1)
            #expect(try ExportTests.nummer(k, "beta") > fremd)
        }
    }
}
