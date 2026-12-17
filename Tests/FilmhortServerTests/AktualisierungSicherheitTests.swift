import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias T = AktualisierungTests

/// Sicherheitsdurchsicht der Selbstaktualisierung (Auftrag 29 Punkt 3, SECURITY.md "Self-update"): was eine
/// boese Freigabeliste oder ein boeser Kanal erreichen kann, ohne einen Signaturschluessel zu haben.
@Suite("Selbstaktualisierung: boese Liste und boeses Archiv", .timeLimit(.minutes(3)))
struct AktualisierungSicherheitTests {
    /// Versionen nur in ASCII, ohne Vorzeichen und fuehrende Nullen: sie landen in Dateinamen und im Befehl
    /// des Hinweises (Weg `von_hand`).
    @Test func versionenStreng() {
        for v in ["+1.0.0", "1.+0.0", "01.2.3", "0.03.0", "0.3.0-rc.01", "0.\u{0663}.0", "0.3.0-r\u{00FC}c", "1234567890.0.0",
                  "0.3.0-rc.1/../x", "0.3.0 ", " 0.3.0", "0.3.0-rc.1;rm", "0.3.0\n", "0.3.0-" + String(repeating: "a", count: 60)] {
            #expect(!Version.gueltig(v), "\(v)")
            #expect(!Version.neuer(v, als: "0.3.0"), "\(v)")
        }
        for v in ["0.3.0", "10.20.30", "0.3.0-rc.1", "1.0.0-alpha.beta.1", "0.0.0", "999999999.0.0"] { #expect(Version.gueltig(v), "\(v)") }
    }

    /// Hinweis kurz und ohne Steuerzeichen, Datum nur `JJJJ-MM-TT`; Adresse mit Leer- oder Steuerzeichen und
    /// eine Pruefsumme mit Nicht-ASCII-Ziffern machen die Liste ungueltig.
    @Test func felderDerListe() throws {
        let x = [UInt8](repeating: 1, count: 10)
        let lang = String(repeating: "Ä", count: 2000) + "\u{1B}[31m\nzweite Zeile"
        var l = T.liste([.init(version: "0.4.0", datum: "morgen", hinweis: lang, archive: [T.archiv("0.4.0", "https://a/4", x)])])
        let n = try #require(try Freigabeliste.neueste(l, aktuell: "0.3.0", plattform: T.pl))
        #expect(n.0.datum == nil)
        #expect(n.0.hinweis.map { $0.count <= Freigabeliste.hinweisHoechstens } == true)
        #expect(n.0.hinweis?.unicodeScalars.contains { $0.properties.generalCategory == .control } == false)
        #expect(Freigabeliste.signaturGueltig(n.1, version: "0.4.0", schluessel: [T.schluessel]))
        for url in ["https://a/x y", "https://a/\u{7F}", "file:///etc/passwd", "https://a/" + String(repeating: "x", count: 3000), "https://ä/"] {
            l = T.liste([.init(version: "0.4.0", archive: [T.archiv("0.4.0", url, x)])])
            #expect(throws: Freigabeliste.Fehler.self, "\(url)") { try Freigabeliste.neueste(l, aktuell: "0.3.0", plattform: T.pl) }
        }
        var a = T.archiv("0.4.0", "https://a/4", x)
        a.sha256 = String(repeating: "\u{FF10}", count: 64)  // Vollbreite-Null: isHexDigit, aber kein ASCII
        l = T.liste([.init(version: "0.4.0", archive: [a])])
        #expect(throws: Freigabeliste.Fehler.self) { try Freigabeliste.neueste(l, aktuell: "0.3.0", plattform: T.pl) }
    }

    /// Kanal (nicht signiert) zeigt auf ein Archiv, das groesser ist als die signierte Groesse: Abbruch nach
    /// der signierten Groesse, nicht erst nach 512 MiB; nichts bleibt liegen, nichts wird getauscht.
    @Test func ladenNichtUeberDieSignierteGroesse() async throws {
        try await T.mitLauf(archiv: { try T.baueArchiv("0.9.0", in: $0) },
                            eintrag: { url, inhalt in T.archiv("0.9.0", url, Array(inhalt.prefix(100))) }) { l in
            _ = await l.a.pruefen()
            let (_, t) = try l.a.einspielen(version: "0.9.0", von: "tok-1")
            await t.value
            let e = l.a.stand
            #expect(e.zustand == .fehlgeschlagen && e.grund == .ladenAbgebrochen, "\(e)")
            #expect(e.detail?.contains("100 Bytes") == true, "\(e.detail ?? "")")
            #expect(T.text(l.programm).contains("echo 0.3.0") && Posix.info(l.programm + ".alt") == nil)
            #expect(Posix.eintraege(l.ordner).allSatisfy { !$0.hasSuffix(".tar.gz") }, "\(Posix.eintraege(l.ordner))")
        }
    }

    /// Ein (signiertes) Archiv mit einem Link darin wird nicht eingespielt.
    @Test func archivMitLinkWirdNichtEingespielt() async throws {
        try await T.mitLauf(archiv: { v in
            _ = try T.baueArchiv("0.9.0", in: v)
            let oben = v + "/bau/\(Produkt.kennung)-0.9.0-\(T.pl)"
            symlink("/etc/hosts", oben + "/web/hosts")
            let t = try Aktualisierer.ausfuehren("/usr/bin/tar", ["-czf", v + "/archiv.tar.gz", "-C", v + "/bau", "\(Produkt.kennung)-0.9.0-\(T.pl)"])
            #expect(t.status == 0)
            return try #require(Posix.lesen(v + "/archiv.tar.gz", hoechstens: 1 << 24))
        }) { l in
            _ = await l.a.pruefen()
            let (_, t) = try l.a.einspielen(version: "0.9.0", von: "tok-1")
            await t.value
            let e = l.a.stand
            #expect(e.zustand == .fehlgeschlagen && e.grund == .freigabeUngueltig && e.detail?.contains("web/hosts") == true, "\(e)")
            #expect(T.text(l.programm).contains("echo 0.3.0") && T.text(l.web + "/index.html") == "alt")
        }
    }
}
