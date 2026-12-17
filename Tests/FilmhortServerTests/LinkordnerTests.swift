import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Links auf Ordner und Dateien in den Quellen (Auftrag 56 Punkt 2, Linkregel.swift). Anlass: am Pi zogen 25
/// Abbild-Ordner auf ein zweites RAID und liessen Links zurueck; der Server folgte ihnen nicht, 75 Dateien und
/// 100 Titel verschwanden aus dem Katalog.
@Suite("Links auf Ordner in Quellen", .serialized, .timeLimit(.minutes(3)))
struct LinkordnerTests {
    static func link(_ ziel: String, _ ort: String) throws {
        try FileManager.default.createDirectory(atPath: Posix.elternordner(ort), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: ort, withDestinationPath: ziel)
    }

    static func ordner(_ p: String) throws { try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }

    static func zeilen(_ k: Katalog) throws -> [String] { try k.orte().map { Posix.dateiname($0.quelle) + ":" + $0.pfad }.sorted() }

    /// Der Fall vom Pi: ein Ordner zieht auf eine zweite Platte ausserhalb aller Quellen, am alten Ort bleibt ein
    /// Link. Dieselben Zeilen, dieselben Titel, Fortschritt und Merkliste bleiben, nichts neu, nichts entfernt;
    /// ausgeliefert wird aus dem Ziel.
    @Test func umzugMitLinkBehaeltAlles() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/raid/archiv", raid2 = v + "/raid2/archiv"
            try schreibe(archiv + "/alpha-2001/Alpha (2001).iso", UmzugTests.gross(1))
            try schreibe(archiv + "/alpha-2001/makemkv.log", [1])
            try schreibe(archiv + "/Beta (2002).mkv", [2, 2])
            try Self.ordner(raid2)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            k.linkGesperrt = [try #require(Posix.echterPfad(v))].map { $0 + "/daten" }
            let quellen = Katalog.quellen(aus: [archiv])
            try await k.einlesen(quellen)
            let alpha = try ExportTests.nummer(k, "alpha")
            let ort = try UmzugTests.ortVon(k, titel: alpha)
            #expect(k.sidecarsSchreiben(titel: alpha) == 1)
            try k.db.ausfuehren("""
                INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(alpha), 1, NULL, 600, 5400, 0, 1);
                INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'tok-1', \(alpha), 1)
                """)
            k.vergessen()
            let vorher = try Self.zeilen(k)

            // Kopieren (neuer Knoten wie auf einer anderen Platte), am alten Ort loeschen, Link setzen
            try FileManager.default.copyItem(atPath: archiv + "/alpha-2001", toPath: raid2 + "/alpha-2001")
            try FileManager.default.removeItem(atPath: archiv + "/alpha-2001")
            try Self.link(raid2 + "/alpha-2001", archiv + "/alpha-2001")
            let e = try await k.einlesen(quellen)
            #expect(e.neu == 0 && e.entfernt == 0 && e.fehlt == 0 && e.titelNeu == 0 && e.titelEntfernt == 0 && e.gesamt == 3, "\(e)")
            #expect(try Self.zeilen(k) == vorher)
            #expect(try UmzugTests.ortVon(k, titel: alpha) == ort)
            let t = try VerwaistTests.titel(k)
            #expect(t.count == 2 && t.allSatisfy(\.verfuegbar), "\(t.map { ($0.titel, $0.verfuegbarGrund ?? "") })")
            #expect(try k.db.texte("SELECT COUNT(*) FROM fortschritt WHERE titel = ?", String(alpha)).first == "1")
            #expect(try k.db.texte("SELECT COUNT(*) FROM liste_eintrag WHERE titel = ?", String(alpha)).first == "1")
            // Der Link steht in der Auskunft und sein Ziel unter den erlaubten Wurzeln; die Datei wird gefunden und geoeffnet
            let echt = try #require(Posix.echterPfad(raid2 + "/alpha-2001"))
            #expect(k.verlinkt[archiv] == [Verlinkt(pfad: "alpha-2001", ziel: echt, ordner: true, grund: nil)])
            #expect(k.erlaubteWurzeln.contains(echt))
            let o = try #require(try k.ort(id: ort))
            let (fd, fehler) = Posix.oeffneInnerhalb(o.vollerPfad, k.erlaubteWurzeln)
            #expect(fd >= 0 && fehler == 0)
            if fd >= 0 { close(fd) }
            let a = try #require(try k.quellenAuskunft().first)
            #expect(a.links == [Quellenlink(pfad: "alpha-2001", ziel: echt, art: .ordner, verfolgt: true)])
            #expect(try k.quellenAuskunft(mitWurzel: false).first?.links?.first?.ziel == nil)
            // Die Sidecar wird durch den Link neben die Datei geschrieben, und ein zweiter Lauf aendert nichts
            #expect(k.sidecarsSchreiben(titel: alpha) == 1)
            #expect(FileManager.default.fileExists(atPath: raid2 + "/alpha-2001/Alpha (2001).iso" + Protokoll.sidecarEndung))
            let ohne = k.einlesenOhneSchreiben
            #expect(try await k.einlesen(quellen).gesamt == 3)
            #expect(k.einlesenOhneSchreiben == ohne + 1)
            // Nach einem Neustart kennt der Katalog die Ziele schon vor dem ersten Einlesen
            let neu = try Katalog(pfad: v + "/katalog.sqlite")
            neu.quellenSetzen(quellen)
            #expect(neu.erlaubteWurzeln.contains(echt) && neu.gefolgteOrdner == [archiv + "/alpha-2001"])
        }
    }

    /// Das Ziel ist gerade nicht da (zweite Platte nicht eingehaengt): die Dateien hinter dem Link bleiben mit Titeln,
    /// Fortschritt und Merkliste im Katalog, `verfuegbar: false` mit `quelle_nicht_erreichbar`; kommt das Ziel wieder,
    /// ist alles wie vorher. Ohne das waeren die Titel beim ersten Start ohne die Platte geloescht.
    @Test func zielFehltDateienBleiben() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv", raid2 = v + "/raid2"
            try schreibe(raid2 + "/gamma/Gamma (2003).mkv", [3, 3, 3])
            try schreibe(q + "/Delta (2004).mkv", [4])
            try Self.link(raid2 + "/gamma", q + "/gamma")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            #expect(try await k.einlesen(quellen).gesamt == 2)
            let gamma = try ExportTests.nummer(k, "gamma")
            try k.db.ausfuehren("INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(gamma), 1, NULL, 60, 5400, 0, 1)")
            k.vergessen()
            let ort = try #require(try k.ort(id: try UmzugTests.ortVon(k, titel: gamma)))
            #expect(k.quelleErreichbar(ort))

            try FileManager.default.moveItem(atPath: raid2, toPath: v + "/ausgehaengt")
            #expect(!k.quelleErreichbar(ort))   // sofort, nicht erst nach dem Einlesen: 503 statt 404
            var e = try await k.einlesen(quellen)
            #expect(e.entfernt == 0 && e.titelEntfernt == 0 && e.fehlt == 0 && e.gesamt == 1, "\(e)")
            #expect(k.verlinkt[q] == [Verlinkt(pfad: "gamma", ziel: raid2 + "/gamma", ordner: true, grund: .zielFehlt)])
            var t = try VerwaistTests.titel(k)
            #expect(t.count == 2)
            #expect(t.first { $0.titel == "Gamma" }.map { ($0.verfuegbar, $0.verfuegbarGrund ?? "") } ?? (true, "") == (false, "quelle_nicht_erreichbar"))
            #expect(t.first { $0.titel == "Delta" }?.verfuegbar == true)
            #expect(try k.db.texte("SELECT COUNT(*) FROM fortschritt WHERE titel = ?", String(gamma)).first == "1")
            // Weitere Laeufe ohne das Ziel aendern nichts und schreiben nichts
            let ohne = k.einlesenOhneSchreiben
            e = try await k.einlesen(quellen)
            #expect(e.entfernt == 0 && k.einlesenOhneSchreiben == ohne + 1, "\(e)")
            #expect(try k.quellenAuskunft().first?.links == [Quellenlink(pfad: "gamma", ziel: raid2 + "/gamma", art: .ordner, verfolgt: false, grund: .zielFehlt)])

            try FileManager.default.moveItem(atPath: v + "/ausgehaengt", toPath: raid2)
            e = try await k.einlesen(quellen)
            #expect(e.neu == 0 && e.entfernt == 0 && e.titelNeu == 0 && e.gesamt == 2, "\(e)")
            t = try VerwaistTests.titel(k)
            #expect(t.count == 2 && t.allSatisfy(\.verfuegbar))
            #expect(try ExportTests.nummer(k, "gamma") == gamma)
        }
    }

    /// Ein Datei-Link, dessen Ziel fehlt, ist eine fehlende Datei: mit Sidecar daneben bleibt der Titel als
    /// `abbild_fehlt`, kommt das Ziel wieder, ist er wieder da.
    @Test func dateiLinkOhneZielIstFehlendeDatei() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek", platte = v + "/platte"
            try schreibe(platte + "/zeta.iso", [6, 6, 6])
            try Self.link(platte + "/zeta.iso", q + "/Zeta (2006).iso")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            #expect(try await k.einlesen(quellen).gesamt == 1)
            let zeta = try ExportTests.nummer(k, "zeta")
            #expect(k.sidecarsSchreiben(titel: zeta) == 1)
            #expect(k.verlinkt[q]?.map(\.ordner) == [false])
            try FileManager.default.moveItem(atPath: platte, toPath: v + "/weg")
            var e = try await k.einlesen(quellen)
            #expect(e.fehlt == 1 && e.entfernt == 0 && e.titelEntfernt == 0, "\(e)")
            #expect(k.verlinkt[q] == [Verlinkt(pfad: "Zeta (2006).iso", ziel: platte + "/zeta.iso", ordner: false, grund: .zielFehlt)])
            #expect(try VerwaistTests.titel(k).map { $0.verfuegbarGrund ?? "" } == ["abbild_fehlt"])
            try FileManager.default.moveItem(atPath: v + "/weg", toPath: platte)
            e = try await k.einlesen(quellen)
            #expect(e.wiederDa == 1 && e.titelNeu == 0, "\(e)")
            #expect(try VerwaistTests.titel(k).map { ($0.id, $0.verfuegbar) }.first ?? ("", false) == (Katalog.titelKennung(zeta), true))
        }
    }

    /// Ein Link auf einen Ordner, den eine andere Quelle schon liest (am Pi: Link in `archiv`, Ziel in der dritten
    /// Quelle): dieselbe Datei auf zwei Wegen ist ein Titel mit zwei Speicherorten, kein zweiter Titel.
    @Test func linkInAndereQuelleIstKeinZweiterTitel() async throws {
        try await mitTempVerzeichnis { v in
            let a = v + "/raid/archiv", b = v + "/raid2/archiv"
            try schreibe(b + "/eps/Epsilon (2005).mkv", [5, 5])
            try Self.ordner(a)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [a, b])
            try await k.einlesen(quellen)
            let eps = try ExportTests.nummer(k, "epsilon")
            try Self.link(b + "/eps", a + "/eps")
            let e = try await k.einlesen(quellen)
            #expect(e.neu == 1 && e.titelNeu == 0 && e.doppel == 1, "\(e)")
            let t = try VerwaistTests.titel(k)
            #expect(t.map(\.id) == [Katalog.titelKennung(eps)])
            let f = try #require(try k.fassungen(titel: eps, erreichbar: k.erreichbarkeit()))
            #expect(f.count == 1 && f[0].speicherorte.map(\.pfad).sorted() == ["eps/Epsilon (2005).mkv", "eps/Epsilon (2005).mkv"])
            #expect(Set(f[0].speicherorte.map(\.quelleId)).count == 2)
            // Link wieder weg: ein Speicherort, der Titel bleibt
            try FileManager.default.removeItem(atPath: a + "/eps")
            #expect(try await k.einlesen(quellen).titelEntfernt == 0)
            #expect(try VerwaistTests.titel(k).map(\.id) == [Katalog.titelKennung(eps)])
            #expect(k.verlinkt.isEmpty)
        }
    }

    /// Schleifen enden: Link auf den eigenen Ordner, auf einen darueber, auf die Quelle, und zwei Ordner ausserhalb,
    /// die aufeinander zeigen. Jede Datei steht hoechstens so oft im Katalog, wie es Wege ohne Schleife gibt.
    @Test func schleifenWerdenNichtVerfolgt() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle", x = v + "/x", y = v + "/y"
            try schreibe(q + "/a/b/Film (2001).mkv", [1])
            try Self.link(q + "/a", q + "/a/b/hoch")          // Ordner darueber
            try Self.link(q + "/a/b", q + "/a/b/selbst")      // der Ordner selbst
            try Self.link(q, q + "/a/wurzel")                 // die Quelle
            try Self.link("..", q + "/a/b/relativ")           // relativ nach oben
            try schreibe(x + "/X (2002).mkv", [2]); try schreibe(y + "/Y (2003).mkv", [3])
            try Self.link(y, x + "/nach-y"); try Self.link(x, y + "/nach-x")
            try Self.link(x, q + "/x")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let e = try await k.einlesen(Katalog.quellen(aus: [q]))
            #expect(try Self.zeilen(k) == ["quelle:a/b/Film (2001).mkv", "quelle:x/X (2002).mkv", "quelle:x/nach-y/Y (2003).mkv"], "\(e)")
            let l = Dictionary(uniqueKeysWithValues: (k.verlinkt[q] ?? []).map { ($0.pfad, $0.grund) })
            #expect(l == ["a/b/hoch": .schleife, "a/b/selbst": .schleife, "a/wurzel": .schleife, "a/b/relativ": .schleife,
                          "x": nil, "x/nach-y": nil, "x/nach-y/nach-x": .schleife], "\(l)")
            // Der Beobachter steigt nur in die verfolgten Links
            let b = Beobachter.ordnerUnter(Katalog.quellen(aus: [q]), hoechstens: 100, gefolgt: k.gefolgteOrdner).ordner.map(\.pfad)
            #expect(b == [q, q + "/a", q + "/x", q + "/a/b", q + "/x/nach-y"], "\(b)")
        }
    }

    /// Die Grenzen (SECURITY.md "Files"): nie ins Datenverzeichnis oder einen Systemordner, auch nicht ueber einen
    /// Ordner, der es enthaelt; mit `linksNachAussen: false` nur Ziele in einer Quelle; die Eigentuemerregel.
    @Test func grenzen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle", zweite = v + "/zweite", daten = v + "/server/daten", aussen = v + "/aussen"
            try schreibe(q + "/Film (2001).mkv", [1])
            try schreibe(zweite + "/ordner/Zwei (2002).mkv", [2])
            try schreibe(daten + "/tls/schluessel.mkv", Array("PRIVATE KEY".utf8))
            try schreibe(aussen + "/Drei (2003).mkv", [3])
            try Self.link(daten, q + "/daten")                       // Datenverzeichnis
            try Self.link(daten + "/tls", q + "/tls")                // darin
            try Self.link(v + "/server", q + "/server")              // enthaelt es
            try Self.link(daten + "/tls/schluessel.mkv", q + "/Schluessel (1999).mkv")
            try Self.link("/etc", q + "/etc")
            try Self.link(aussen, q + "/aussen")
            try Self.link(aussen + "/Drei (2003).mkv", q + "/Drei (2003).mkv")
            try Self.link(zweite + "/ordner", q + "/zweite")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            k.linkGesperrt = [try #require(Posix.echterPfad(daten))]
            let quellen = Katalog.quellen(aus: [q, zweite])
            try await k.einlesen(quellen)
            #expect(try Self.zeilen(k) == ["quelle:Drei (2003).mkv", "quelle:Film (2001).mkv", "quelle:aussen/Drei (2003).mkv",
                                           "quelle:zweite/Zwei (2002).mkv", "zweite:ordner/Zwei (2002).mkv"])
            var l = Dictionary(uniqueKeysWithValues: (k.verlinkt[q] ?? []).map { ($0.pfad, $0.grund) })
            #expect(l == ["daten": .gesperrt, "tls": .gesperrt, "server": .gesperrt, "Schluessel (1999).mkv": .gesperrt, "etc": .gesperrt,
                          "aussen": nil, "Drei (2003).mkv": nil, "zweite": nil], "\(l)")
            #expect(!k.erlaubteWurzeln.contains { $0.hasSuffix("/daten") || $0.hasSuffix("/tls") || $0 == "/etc" || $0 == "/private/etc" })

            // Ausgeschaltet: nur noch das Ziel in der zweiten Quelle; die Dateien hinter den anderen Links gehen aus dem Katalog
            k.linksNachAussen = false
            let e = try await k.einlesen(quellen)
            #expect(e.entfernt == 2, "\(e)")
            #expect(try Self.zeilen(k) == ["quelle:Film (2001).mkv", "quelle:zweite/Zwei (2002).mkv", "zweite:ordner/Zwei (2002).mkv"])
            l = Dictionary(uniqueKeysWithValues: (k.verlinkt[q] ?? []).map { ($0.pfad, $0.grund) })
            #expect(l["aussen"] == .some(.ausserhalb) && l["Drei (2003).mkv"] == .some(.ausserhalb) && l["zweite"] == .some(nil) && l["daten"] == .some(.ausserhalb), "\(l)")
            #expect(k.erlaubteWurzeln.count == 3)   // zwei Quellen und das Ziel in der zweiten

            // Eigentuemer: root, der Server, der Eigentuemer der Quelle; sonst niemand
            #expect(Linkregel.eigentuemerErlaubt(link: 0, server: 999, quelle: 1000))
            #expect(Linkregel.eigentuemerErlaubt(link: 999, server: 999, quelle: 1000))
            #expect(Linkregel.eigentuemerErlaubt(link: 1000, server: 999, quelle: 1000))
            #expect(!Linkregel.eigentuemerErlaubt(link: 1001, server: 999, quelle: 1000))
            #expect(!Linkregel.eigentuemerErlaubt(link: 1001, server: 999, quelle: nil))
            // Die Regel selbst: Systemordner und alles darin, genaue Sammelordner, nicht was darunter liegt
            #expect(Linkregel.systemordner("/etc/ssl") && Linkregel.systemordner("/") && Linkregel.systemordner("/mnt") && Linkregel.systemordner("/home"))
            #expect(!Linkregel.systemordner("/mnt/raid2/film-sicherung/archiv") && !Linkregel.systemordner("/home/pi/filme"))
        }
    }

    /// Ein nach dem Einlesen getauschter Link gilt nicht: weder der Ordner-Link, der jetzt ins Datenverzeichnis zeigt,
    /// noch eine Datei, die jetzt durch einen Link ersetzt ist. Nach dem naechsten Einlesen stehen die Dateien nicht
    /// mehr im Katalog.
    @Test func getauschterOrdnerLinkWirdNichtAusgeliefert() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle", aussen = v + "/aussen", daten = v + "/daten"
            try schreibe(aussen + "/geheim.mkv", [1, 2, 3])
            try schreibe(daten + "/geheim.mkv", Array("PRIVATE KEY".utf8))
            try Self.link(aussen, q + "/ordner")
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            k.linkGesperrt = [try #require(Posix.echterPfad(daten))]
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            let id = try #require(try k.orte().first?.id)
            #expect(try k.ort(id: id) != nil)
            try FileManager.default.removeItem(atPath: q + "/ordner")
            try Self.link(daten, q + "/ordner")
            #expect(try k.ort(id: id) == nil)
            #expect(Posix.oeffneInnerhalb(q + "/ordner/geheim.mkv", k.erlaubteWurzeln).fehler == EACCES)
            let e = try await k.einlesen(quellen)
            #expect(e.entfernt == 1 && e.gesamt == 0, "\(e)")
            #expect(k.verlinkt[q]?.first?.grund == .gesperrt && k.erlaubteWurzeln.count == 1)
        }
    }

    /// Beobachter: ein Link auf einen Ordner zaehlt im Stand des Ordners (neu, weg, anderes Ziel loest ein Einlesen
    /// aus); Inhalt und Scan eines Unterordners gehen durch verfolgte Links.
    @Test func beobachterInhaltUndScan() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/quelle", aussen = v + "/aussen", anders = v + "/anders"
            try schreibe(q + "/Film (2001).mkv", [1])
            try schreibe(aussen + "/tief/Serie S01E01.mkv", [2])
            try Self.ordner(anders)
            let ohne = Beobachter.stand(q)
            try Self.link(aussen, q + "/serie")
            let mit = Beobachter.stand(q)
            #expect(ohne["serie"] == nil && mit["serie"] == "l|" + (Posix.echterPfad(aussen) ?? ""))
            try FileManager.default.removeItem(atPath: q + "/serie")
            try Self.link(anders, q + "/serie")
            #expect(Beobachter.stand(q)["serie"] == "l|" + (Posix.echterPfad(anders) ?? ""))
            #expect(Beobachter.gewachsen(alt: mit, neu: Beobachter.stand(q)).isEmpty)
            try FileManager.default.removeItem(atPath: q + "/serie")
            try Self.link(aussen, q + "/serie")

            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            // Vor dem Einlesen ist der Link nicht verfolgt: kein Unterordner fuer den Scan
            #expect(throws: ScanFehler.self) { try Katalog.unterordner(quellen[0], "serie/tief", gefolgt: k.gefolgteOrdner) }
            try await k.einlesen(quellen)
            #expect(try Katalog.unterordner(quellen[0], "serie/tief", gefolgt: k.gefolgteOrdner) == "serie/tief")
            let inhalt = try k.quelleInhalt(quellen[0], unterordner: nil, medienarten: [], sidecar: nil, limit: 50, ab: 0).eintraege.map(\.pfad)
            #expect(inhalt == ["Film (2001).mkv", "serie/tief/Serie S01E01.mkv"], "\(inhalt)")
            // Scan nur des Unterordners hinter dem Link: der Rest gilt als gesehen, die Links ausserhalb bleiben gemerkt
            try schreibe(aussen + "/tief/Serie S01E02.mkv", [3])
            let e = try await k.einlesen(quellen, nur: quellen[0], unterordner: "serie/tief")
            #expect(e.neu == 1 && e.entfernt == 0, "\(e)")
            #expect(k.verlinkt[q]?.map(\.pfad) == ["serie"])
            #expect(Beobachter.ordnerUnter(quellen, hoechstens: 100, gefolgt: k.gefolgteOrdner).ordner.map(\.pfad) == [q, q + "/serie", q + "/serie/tief"])
        }
    }
}
