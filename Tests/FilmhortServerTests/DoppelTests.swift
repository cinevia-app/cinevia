import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Hardlinks und Links: eine Datei mit mehreren Speicherorten (docs/offen.md, Nachtrag e).
@Suite("Doppel: Hardlink im Archiv und in der Mediathek", .timeLimit(.minutes(3)))
struct DoppelTests {
    func titel(_ k: Katalog) throws -> [TitelKurz] {
        try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 50, ab: 0, erreichbar: [:]).eintraege
    }

    @Test func hardlinkWirdSpeicherort() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/archiv", mediathek = v + "/mediathek"
            try schreibe(archiv + "/gattaca/gattaca.img", [1, 2, 3])
            try schreibe(archiv + "/dune/dune.img", [4, 5])
            try schreibe(mediathek + "/Arrival (2016).iso", [6, 7])  // noch eine eigene Datei, anderer Name
            let fm = FileManager.default
            try fm.createDirectory(atPath: mediathek, withIntermediateDirectories: true)
            try fm.linkItem(atPath: archiv + "/gattaca/gattaca.img", toPath: mediathek + "/Gattaca (1997).iso")
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [archiv, mediathek])
            var e = try await k.einlesen(quellen)
            #expect(e.gesamt == 4 && e.doppel == 1)
            var t = try titel(k)
            #expect(t.count == 3, "\(t.map(\.titel))")
            let g = try #require(t.first { $0.titel.lowercased().contains("gattaca") })
            let n = try #require(Zugang.nummer(g.id, praefix: "tit-"))
            var f = try #require(try k.fassungen(titel: n, erreichbar: [:]))
            #expect(f.count == 1 && f[0].speicherorte.map(\.pfad).sorted() == ["Gattaca (1997).iso", "gattaca/gattaca.img"])

            // Die eigene Datei wird nachtraeglich zum Hardlink: die zwei Titel werden einer
            try fm.removeItem(atPath: mediathek + "/Arrival (2016).iso")
            try fm.linkItem(atPath: archiv + "/dune/dune.img", toPath: mediathek + "/Arrival (2016).iso")
            e = try await k.einlesen(quellen)
            #expect(e.doppel == 1 && e.titelEntfernt == 1)
            t = try titel(k)
            #expect(t.count == 2, "\(t.map(\.titel))")

            // Das Abbild im Archiv faellt weg: der Titel bleibt, mit dem Link als Ort
            try fm.removeItem(atPath: archiv + "/gattaca")
            e = try await k.einlesen(quellen)
            #expect(e.entfernt == 1 && e.titelEntfernt == 0)
            f = try #require(try k.fassungen(titel: n, erreichbar: [:]))
            #expect(f.count == 1 && f[0].speicherorte.map(\.pfad) == ["Gattaca (1997).iso"])
            #expect(try titel(k).count == 2)
        }
    }

    /// `?speicherort=` (Nachtrag der App-Sitzung): genau dieser Ort; ohne den ersten erreichbaren.
    @Test func speicherortWaehlen() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/archiv", mediathek = v + "/mediathek"
            try schreibe(archiv + "/gattaca/gattaca.img", [1, 2, 3])
            try FileManager.default.createDirectory(atPath: mediathek, withIntermediateDirectories: true)
            try FileManager.default.linkItem(atPath: archiv + "/gattaca/gattaca.img", toPath: mediathek + "/Gattaca (1997).iso")
            let k = try Katalog(pfad: v + "/k.sqlite")
            _ = try await k.einlesen(Katalog.quellen(aus: [archiv, mediathek]))
            let t = try #require(try titel(k).first)
            let tn = try #require(Zugang.nummer(t.id, praefix: "tit-"))
            let alle = try #require(try k.fassungen(titel: tn, erreichbar: [:]))
            let f = try #require(alle.first)
            let n = try #require(Zugang.nummer(f.id, praefix: "dat-"))
            #expect(try k.ort(fassung: n)?.pfad == "gattaca/gattaca.img")
            let link = try #require(f.speicherorte.first { $0.pfad == "Gattaca (1997).iso" })
            #expect(try k.ort(fassung: n, speicherort: link.id)?.vollerPfad == mediathek + "/Gattaca (1997).iso")
            #expect(try k.ort(fassung: n, speicherort: "ort-999") == nil)
            // Archiv weg (Laufwerk ab): ohne Angabe der Link
            try FileManager.default.moveItem(atPath: archiv, toPath: v + "/archiv-ab")
            #expect(try k.ort(fassung: n)?.pfad == "Gattaca (1997).iso")
        }
    }

    /// Akte X am Pi (docs/offen.md 38): neben dem Mediathek-Link lag eine alte Sidecar mit `film`.
    /// Nach dem Zusammenlegen schreibt der Server die Sidecar auch dorthin; ein Neuaufbau nur aus
    /// der Mediathek findet dann die Folge statt des Films.
    @Test func sidecarNebenDemLink() async throws {
        try await mitTempVerzeichnis { v in
            let archiv = v + "/archiv", mediathek = v + "/mediathek"
            try schreibe(archiv + "/akte-x-s01e01-e04/akte-x-s01e01-e04.img", [1, 2, 3])
            let fm = FileManager.default
            try fm.createDirectory(atPath: mediathek, withIntermediateDirectories: true)
            let link = mediathek + "/Akte X S01E01-E04.iso"
            try fm.linkItem(atPath: archiv + "/akte-x-s01e01-e04/akte-x-s01e01-e04.img", toPath: link)
            let alt = SidecarJeDatei(datei: .init(art: .iso, groesse: 3, pfade: ["Akte X S01E01-E04.iso"]),
                                     titel: [.init(titelId: "tit-7", art: .film, identitaet: Identitaet(titel: "Akte X S01E01-E04", status: .offen,
                                                                                                         herkunft: .dateiname))],
                                     geschriebenAm: "2026-11-08T12:00:00Z")
            try alt.schreiben(zu: link)
            // Das Archiv wird zuerst gelesen und ist Hauptdatei; so war es am Pi
            let k = try Katalog(pfad: v + "/k.sqlite")
            let e = try await k.einlesen(Katalog.quellen(aus: [archiv, mediathek]))
            #expect(e.doppel == 1)
            let t = try titel(k)
            #expect(t.map(\.art) == [.folge], "\(t.map { "\($0.titel) \($0.art.rawValue)" })")
            let neben = try #require(try SidecarJeDatei.lesen(zu: link))
            #expect(neben.titel.map(\.art) == [.folge] && neben.datei.pfade.count == 2)
            // Neuaufbau nur aus der Mediathek
            let k2 = try Katalog(pfad: v + "/k2.sqlite")
            try await k2.einlesen(Katalog.quellen(aus: [mediathek]))
            #expect(try titel(k2).map(\.art) == [.folge])
        }
    }

    /// Am Pi (Server-Sitzung 56): eine DVD-ISO (8,1 GB) wurde geloescht, ein neues Blu-ray-Abbild (48 GB) bekam ihre
    /// Inode-Nummer. Gleiche Nummer bei anderer Groesse ist kein Hardlink: weder ziehen die Fassungen der alten Datei zur
    /// neuen, noch wird eine bleibende Datei anderer Groesse zum Doppel, noch uebernimmt die neue eine Sidecar anderer
    /// Groesse. Die Wiedervergabe der Nummer stellt der Test nach, indem er die Spalte `knoten` setzt.
    @Test func neuVergebeneInodeNummerIstKeinDoppel() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv"
            try schreibe(q + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            try schreibe(q + "/Andere (2001).mkv", Array(repeating: 2, count: 12))
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            let quellen = Katalog.quellen(aus: [q])
            _ = try await k.einlesen(quellen)
            #expect(try titel(k).count == 2)

            // Die ISO verschwindet, ein neues Abbild anderer Groesse bekommt ihre Nummer
            try FileManager.default.removeItem(atPath: q + "/Klinik S01E17-E20.iso")
            try schreibe(q + "/rueckkehr/rueckkehr.img", Array(repeating: 3, count: 20))
            let neu = try #require(Posix.info(q + "/rueckkehr/rueckkehr.img")?.knoten)
            try k.db.ausfuehren("UPDATE datei SET knoten = '\(neu)' WHERE pfad = 'Klinik S01E17-E20.iso'")
            let e = try await k.einlesen(quellen)
            #expect(e.doppel == 0)
            let t = try titel(k)
            #expect(!t.contains { $0.titel.contains("Klinik") }, "\(t.map(\.titel))")
            let r = try #require(t.first { $0.titel.lowercased().contains("rueckkehr") })
            let rn = try #require(Zugang.nummer(r.id, praefix: "tit-"))
            #expect(try k.fassungen(titel: rn, erreichbar: [:])?.flatMap { $0.speicherorte.map(\.pfad) } == ["rueckkehr/rueckkehr.img"])

            // Eine bleibende Datei anderer Groesse mit derselben Nummer wird kein Doppel
            try k.db.ausfuehren("UPDATE datei SET knoten = '\(neu)' WHERE pfad = 'Andere (2001).mkv'")
            #expect(try await k.einlesen(quellen).doppel == 0)
            #expect(try titel(k).count == 2)
        }
    }

    @Test func sidecarAndererGroesseZaehltNicht() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv"
            try schreibe(q + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            _ = try await k.einlesen(quellen)
            let alt = try #require(try titel(k).first)
            let n = try #require(Zugang.nummer(alt.id, praefix: "tit-"))
            _ = k.sidecarsSchreiben(titel: n)
            let sidecar = q + "/Klinik S01E17-E20.iso.mediathek.json"
            #expect(FileManager.default.fileExists(atPath: sidecar))
            // Die Sidecar liegt nun neben einem anderen Abbild anderer Groesse (wie am Pi nach dem Doppel-Fehler)
            try schreibe(q + "/rueckkehr.img", Array(repeating: 3, count: 20))
            try FileManager.default.copyItem(atPath: sidecar, toPath: q + "/rueckkehr.img.mediathek.json")
            _ = try await k.einlesen(quellen)
            let t = try titel(k)
            #expect(t.count == 2 && t.contains { $0.titel.lowercased().contains("rueckkehr") }, "\(t.map(\.titel))")
        }
    }

    // MARK: Reparatur falscher Doppel (Server-Sitzung 57)

    /// Stellt den Zustand am Pi nach: die Fassungen der fehlenden Datei `alt` haengen an der fremden Datei `fremd`,
    /// die Zeile der fehlenden ist weg, der eigene Titel der fremden auch.
    func verbiegen(_ k: Katalog, alt: String, fremd: String) throws {
        let a = try #require(Int64(try k.db.texte("SELECT id FROM datei WHERE pfad = ?", alt).first ?? ""))
        let f = try #require(Int64(try k.db.texte("SELECT id FROM datei WHERE pfad = ?", fremd).first ?? ""))
        try k.db.ausfuehren("""
            DELETE FROM fassung WHERE ort = \(f);
            UPDATE fassung SET ort = \(f), playlist = '0080' || id || '.mpls' WHERE ort = \(a);
            DELETE FROM datei WHERE id = \(a);
            DELETE FROM titel WHERE id NOT IN (SELECT titel FROM fassung)
            """)
        k.vergessen()
    }

    /// Fall Dr. House am Pi: die Folgen einer geloeschten DVD-ISO haengen an einem Blu-ray-Abbild anderer Groesse, die
    /// Sidecar der ISO liegt noch am alten Ort. Ohne Schalter bleibt alles; mit Schalter gehen die Fassungen zurueck an
    /// die fehlende Datei (`abbild_fehlt`, gleiche Kennung), das Abbild bekommt seinen eigenen Titel, die Sidecar mit
    /// den fremden Titeln daneben kommt nach `.verwaist/`; einmal.
    @Test func reparaturMitVerwaisterSidecar() async throws {
        try await mitTempVerzeichnis { v in
            let mediathek = v + "/mediathek", archiv = v + "/archiv"
            try schreibe(mediathek + "/Klinik S01E17-E20.iso", Array(repeating: 1, count: 8))
            try schreibe(archiv + "/rueckkehr/rueckkehr.img", Array(repeating: 3, count: 20))
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [mediathek, archiv])
            _ = try await k.einlesen(quellen)
            let klinik = try #require(try VerwaistTests.titel(k).first { $0.titel.contains("Klinik") })
            let n = try #require(Zugang.nummer(klinik.id, praefix: "tit-"))
            #expect(k.sidecarsSchreiben(titel: n) == 1)
            try k.db.ausfuehren("INSERT INTO fortschritt (titel, profil, fassung, position, dauer, gesehen, geaendert) VALUES (\(n), 1, NULL, 60, 2500, 0, 1)")
            // Im ungestoerten Katalog findet die Suche nichts
            let waisen0 = quellen.map { ($0, [String]()) }
            #expect(try k.falscheDoppelSuchen(waisen0).isEmpty)
            let fm = FileManager.default
            try fm.removeItem(atPath: mediathek + "/Klinik S01E17-E20.iso")
            // wie am Pi: die Sidecar mit den fremden Titeln liegt auch neben dem Abbild
            try? fm.removeItem(atPath: archiv + "/rueckkehr/rueckkehr.img.mediathek.json")
            try fm.copyItem(atPath: mediathek + "/Klinik S01E17-E20.iso.mediathek.json", toPath: archiv + "/rueckkehr/rueckkehr.img.mediathek.json")
            try verbiegen(k, alt: "Klinik S01E17-E20.iso", fremd: "rueckkehr/rueckkehr.img")
            var t = try VerwaistTests.titel(k)
            #expect(t.count == 1 && t[0].id == klinik.id && t[0].verfuegbar, "\(t.map(\.titel))")

            // Ohne Schalter: nichts aendert sich
            var e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 0)
            t = try VerwaistTests.titel(k)
            #expect(t.count == 1 && t[0].verfuegbar)
            #expect(try k.db.meta(Katalog.doppelReparaturMeta) == nil)

            // Hat der Titel noch eine Fassung an der fehlenden Datei, ist die vorhandene kein falsches Doppel
            let waisen = [(quellen[0], ["Klinik S01E17-E20.iso"]), (quellen[1], [])]
            #expect(try k.falscheDoppelSuchen(waisen).map(\.grund) == ["sidecar_andere_groesse"])
            try k.db.ausfuehren("""
                INSERT INTO datei (quelle, pfad, groesse, geaendert, gesehen, fehlt) VALUES ('\(mediathek)', 'x.iso', 8, 0, 0, 1);
                INSERT INTO fassung (titel, ort, playlist, rolle, art, technik) SELECT \(n), (SELECT id FROM datei WHERE pfad = 'x.iso'), 'p', rolle, art, technik FROM fassung WHERE titel = \(n) LIMIT 1
                """)
            #expect(try k.falscheDoppelSuchen(waisen).isEmpty)
            try k.db.ausfuehren("DELETE FROM fassung WHERE playlist = 'p'; DELETE FROM datei WHERE pfad = 'x.iso'")

            k.doppelReparaturAn = true
            e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 1 && e.titelEntfernt == 0, "\(e)")
            t = try VerwaistTests.titel(k)
            let wieder = try #require(t.first { $0.id == klinik.id })
            #expect(!wieder.verfuegbar && wieder.verfuegbarGrund == "abbild_fehlt")
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["Klinik S01E17-E20.iso"])
            #expect(try k.db.texte("SELECT COUNT(*) FROM fortschritt WHERE titel = ?", String(n)).first == "1")
            // die Playlist wieder wie in der Sidecar der fehlenden Datei (an der fremden war sie umgestellt)
            #expect(try k.db.texte("SELECT playlist FROM fassung WHERE titel = ?", String(n)) == [""])
            let eigen = try #require(t.first { $0.titel.lowercased().contains("rueckkehr") })
            #expect(t.count == 2 && eigen.verfuegbar && eigen.id != klinik.id, "\(t.map(\.titel))")
            // die Sidecar neben dem Abbild nennt jetzt dessen eigenen Titel
            let neben = try SidecarJeDatei.lesen(zu: archiv + "/rueckkehr/rueckkehr.img")
            #expect(neben == nil || neben?.titel.map(\.titelId) == [eigen.id])
            #expect(fm.fileExists(atPath: archiv + "/.verwaist/rueckkehr/rueckkehr.img.mediathek.json"))
            #expect(try k.db.meta(Katalog.doppelReparaturMeta) == Katalog.doppelReparaturStand)

            // Weitere Laeufe: nichts mehr, der Titel bleibt festgehalten (Sidecar am alten Ort)
            e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 0 && e.titelEntfernt == 0 && e.entfernt == 0, "\(e)")
            #expect(try VerwaistTests.titel(k).count == 2)
        }
    }

    /// Fall Akte X am Pi: die Fassung haengt an einer Textdatei. Liegt am alten Ort keine Sidecar mehr, wird die neben
    /// der Textdatei (sie beschreibt die ISO) zum Anker am alten Namen; ohne jede Sidecar bleibt alles, wie es ist.
    @Test func reparaturDateiOhneMedienendung() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv"
            try schreibe(q + "/Akte (1999).iso", Array(repeating: 1, count: 8))
            try schreibe(q + "/Ohne (2000).iso", Array(repeating: 2, count: 9))
            try schreibe(q + "/testfilme/QUELLEN.txt", Array("Quellen".utf8))
            try schreibe(q + "/testfilme/LIESMICH.txt", Array("Lies".utf8))
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.doppelReparaturAn = true
            let quellen = Katalog.quellen(aus: [q])
            var e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 0)
            let akte = try #require(try VerwaistTests.titel(k).first { $0.titel.contains("Akte") })
            let ohne = try #require(try VerwaistTests.titel(k).first { $0.titel.contains("Ohne") })
            let n = try #require(Zugang.nummer(akte.id, praefix: "tit-"))
            #expect(k.sidecarsSchreiben(titel: n) == 1)
            let fm = FileManager.default
            try fm.moveItem(atPath: q + "/Akte (1999).iso.mediathek.json", toPath: q + "/testfilme/QUELLEN.txt.mediathek.json")
            try fm.removeItem(atPath: q + "/Akte (1999).iso")
            try fm.removeItem(atPath: q + "/Ohne (2000).iso")
            try verbiegen(k, alt: "Akte (1999).iso", fremd: "testfilme/QUELLEN.txt")
            try k.db.ausfuehren("""
                UPDATE fassung SET ort = (SELECT id FROM datei WHERE pfad = 'testfilme/LIESMICH.txt') WHERE ort = (SELECT id FROM datei WHERE pfad = 'Ohne (2000).iso');
                DELETE FROM datei WHERE pfad = 'Ohne (2000).iso';
                DELETE FROM meta WHERE schluessel = '\(Katalog.doppelReparaturMeta)'
                """)
            k.vergessen()

            e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 1 && e.titelEntfernt == 0, "\(e)")
            let t = try VerwaistTests.titel(k)
            let wieder = try #require(t.first { $0.id == akte.id })
            #expect(!wieder.verfuegbar && wieder.verfuegbarGrund == "abbild_fehlt")
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["testfilme/Akte (1999).iso"])
            #expect(!fm.fileExists(atPath: q + "/testfilme/QUELLEN.txt.mediathek.json"))
            #expect(fm.fileExists(atPath: q + "/testfilme/Akte (1999).iso.mediathek.json"))
            // ohne Sidecar der fehlenden Datei: unveraendert an der Textdatei
            #expect(try k.fassungen(titel: try #require(Zugang.nummer(ohne.id, praefix: "tit-")), erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["testfilme/LIESMICH.txt"])
            e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 0 && e.titelEntfernt == 0, "\(e)")
            #expect(try VerwaistTests.titel(k).contains { $0.id == akte.id })
        }
    }

    /// Auftrag 52 Punkt 4 (am Pi `Sol Levante (2020) - HDR10.mkv.sha256` mit sieben Folgen King of Queens, entstanden vor
    /// d17988e): eine Datei ohne Medienendung ist nie Doppel einer Mediendatei, auch nicht bei gleicher Nummer, Groesse
    /// und Zeit. Weder ziehen die Fassungen einer verschwundenen Datei zu ihr, noch wird sie Hauptdatei eines Hardlinks.
    @Test func dateiOhneMedienendungIstKeinDoppel() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/archiv"
            try schreibe(q + "/King of Queens S01E08-E14.iso", Array(repeating: 1, count: 8))
            try schreibe(q + "/testfilme/Sol Levante (2020) - HDR10.mkv.sha256", Array(repeating: 2, count: 8))
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            let quellen = Katalog.quellen(aus: [q])
            _ = try await k.einlesen(quellen)
            let koq = try #require(try titel(k).first { $0.titel.contains("King") })
            let n = try #require(Zugang.nummer(koq.id, praefix: "tit-"))

            // Die ISO verschwindet; die Pruefsummendatei hat (nachgestellt) dieselbe Nummer, Groesse und Zeit
            try FileManager.default.removeItem(atPath: q + "/King of Queens S01E08-E14.iso")
            let sha = try #require(Posix.info(q + "/testfilme/Sol Levante (2020) - HDR10.mkv.sha256"))
            try k.db.ausfuehren("UPDATE datei SET knoten = '\(sha.knoten)', groesse = \(sha.groesse), geaendert = \(sha.geaendert) WHERE pfad = 'King of Queens S01E08-E14.iso'")
            _ = try await k.einlesen(quellen)
            let orte = try k.fassungen(titel: n, erreichbar: [:])?.flatMap { $0.speicherorte.map(\.pfad) } ?? []
            #expect(!orte.contains { $0.hasSuffix(".sha256") }, "\(orte)")
            let nachher = try titel(k).map(\.titel)
            #expect(!nachher.contains { $0.contains("King") }, "\(nachher)")

            // Echter Hardlink: die Mediendatei bleibt Hauptdatei und wird gelesen, auch wenn die andere aelter ist
            let fm = FileManager.default
            try schreibe(q + "/a-pruefsumme.txt", Array(repeating: 4, count: 6))
            _ = try await k.einlesen(quellen)
            try fm.linkItem(atPath: q + "/a-pruefsumme.txt", toPath: q + "/Gattaca (1997).mkv")
            let e = try await k.einlesen(quellen)
            #expect(e.doppel == 0, "\(e)")
            let alle = try titel(k).map(\.titel)
            #expect(alle.contains { $0.contains("Gattaca") }, "\(alle)")
            let doppel = try k.db.texte("SELECT pfad FROM datei WHERE doppel_von IS NOT NULL AND quelle <> ?", "")
            #expect(doppel.isEmpty, "\(doppel)")
        }
    }

    /// Fall Fight Club an der Kopie des Pi-Katalogs (Server-Sitzung 58): neben der fremden Datei liegt eine Sidecar
    /// gleicher Groesse mit dem fremden Titel (nach dem Fehler neu geschrieben). Bleibt sie liegen (Sidecars aus,
    /// Quelle nur lesbar), darf das Neulesen der fremden Datei den reparierten Titel nicht wieder aufnehmen. Vorher
    /// zeigt die Probe nur, was geschaehe.
    @Test func reparaturOhneSidecarsNimmtFremdenTitelNichtWieder() async throws {
        try await mitTempVerzeichnis { v in
            let mediathek = v + "/mediathek", archiv = v + "/archiv"
            try schreibe(mediathek + "/Faust (1999).iso", Array(repeating: 1, count: 8))
            try schreibe(archiv + "/pazifik/pazifik.img", Array(repeating: 3, count: 20))
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [mediathek, archiv])
            _ = try await k.einlesen(quellen)
            let faust = try #require(try VerwaistTests.titel(k).first { $0.titel.contains("Faust") })
            let n = try #require(Zugang.nummer(faust.id, praefix: "tit-"))
            #expect(k.sidecarsSchreiben(titel: n) == 1)
            try FileManager.default.removeItem(atPath: mediathek + "/Faust (1999).iso")
            try verbiegen(k, alt: "Faust (1999).iso", fremd: "pazifik/pazifik.img")
            // Die Sidecar neben dem Abbild nennt Faust mit der Groesse des Abbilds (vom Server nach dem Fehler geschrieben)
            k.sidecarsAn = true
            #expect(k.sidecarsSchreiben(titel: n) == 1)
            let neben = try #require(try SidecarJeDatei.lesen(zu: archiv + "/pazifik/pazifik.img"))
            #expect(neben.datei.groesse == 20 && neben.titel.map(\.titelId) == [faust.id])
            k.sidecarsAn = false

            // Probe: nichts aendert sich, einmal je Start
            k.doppelReparaturProbe = true
            var e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 0 && !k.doppelReparaturProbe)
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["pazifik/pazifik.img"])
            #expect(try k.db.meta(Katalog.doppelReparaturMeta) == nil)

            k.doppelReparaturAn = true
            e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 1, "\(e)")
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["Faust (1999).iso"])
            let t = try VerwaistTests.titel(k)
            #expect(t.count == 2 && t.contains { $0.titel.lowercased().contains("pazifik") }, "\(t.map(\.titel))")
            #expect(FileManager.default.fileExists(atPath: archiv + "/pazifik/pazifik.img.mediathek.json"))
            // auch nach einem Neustart (Katalog neu geoeffnet, Technik der fremden Datei neu gelesen) nicht
            try k.db.ausfuehren("UPDATE datei SET technik_stand = NULL WHERE pfad = 'pazifik/pazifik.img'")
            try k.db.ausfuehren("DELETE FROM fassung WHERE ort = (SELECT id FROM datei WHERE pfad = 'pazifik/pazifik.img')")
            k.vergessen()
            _ = try await k.einlesen(quellen)
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["Faust (1999).iso"])
        }
    }

    /// Lauf 60 am Pi (Server-Sitzung 66): nach der Reparatur hing Fight Club wieder an der fehlenden ISO, behielt aber
    /// Laufzeit (52 min) und Spuren der Pacific-Folge und blieb `vorschlag_unpassend`. Jetzt bleibt von der Technik nur
    /// der Container, und der Laufzeit-Beleg der Disc faellt weg; ein Katalog, an dem die alte Reparatur schon lief,
    /// wird einmal nachgezogen. Lauf 61: die Art blieb die der fremden Datei (`mkv` an einer `.iso`); jetzt nach der
    /// Endung der fehlenden Datei, auch dort, wo das Nachziehen mit Stand "1" schon lief.
    @Test func reparaturVergisstFremdeTechnik() async throws {
        try await mitTempVerzeichnis { v in
            let mediathek = v + "/mediathek", archiv = v + "/archiv"
            try schreibe(mediathek + "/Faust (1999).iso", Array(repeating: 1, count: 8))
            try schreibe(archiv + "/pazifik/pazifik.img", Array(repeating: 3, count: 20))
            let k = try Katalog(pfad: v + "/k.sqlite")
            let quellen = Katalog.quellen(aus: [mediathek, archiv])
            _ = try await k.einlesen(quellen)
            let faust = try #require(try VerwaistTests.titel(k).first { $0.titel.contains("Faust") })
            let n = try #require(Zugang.nummer(faust.id, praefix: "tit-"))
            #expect(k.sidecarsSchreiben(titel: n) == 1)
            try FileManager.default.removeItem(atPath: mediathek + "/Faust (1999).iso")
            try verbiegen(k, alt: "Faust (1999).iso", fremd: "pazifik/pazifik.img")
            // Technik und Beleg wie am Pi: aus der fremden Datei gelesen
            func fremdMachen() throws {
                let technik = Technik(dauer: 3124.8, container: .img, audio: [AudioSpur(spur: 4352, codec: .init(rawValue: "dtshd"), sprache: "eng")])
                try k.db.mitSperre {
                    guard var (i, _, _) = try k.titelRoh(n) else { return }
                    i.belege.removeAll { $0.feld == .laufzeit }
                    i.belege.append(Beleg(feld: .laufzeit, quelle: .disc, wert: .zahl(3124.8), vergleichQuelle: .wikidata, vergleichWert: .zahl(8340), passt: false))
                    let s = try k.db.anweisung("UPDATE titel SET identitaet = ? WHERE id = ?")
                    s.binde(1, try Katalog.json(i)); s.binde(2, n); try s.fertig()
                    let f = try k.db.anweisung("UPDATE fassung SET technik = ?, art = 'mkv' WHERE titel = ?")
                    f.binde(1, try Katalog.json(technik)); f.binde(2, n); try f.fertig()
                }
                k.vergessen()
            }
            func technik() throws -> [Technik] {
                try k.db.texte("SELECT technik FROM fassung WHERE titel = ?", String(n)).map { try Katalog.ausJSON(Technik.self, $0) }
            }
            func art() throws -> [String] { try k.db.texte("SELECT art FROM fassung WHERE titel = ?", String(n)) }
            func version() throws -> String? { try k.db.texte("SELECT version FROM titel WHERE id = ?", String(n)).first }
            func laufzeitBelege() throws -> [Beleg] {
                try k.db.mitSperre { try k.titelRoh(n)?.0.belege.filter { $0.feld == .laufzeit } ?? [] }
            }
            try fremdMachen()
            #expect(try laufzeitBelege().map(\.passt) == [false])
            // Ohne gelaufene Reparatur zieht der Start nichts nach
            #expect(try k.fremdeTechnikNachziehen().isEmpty)
            #expect(try k.db.meta(Katalog.doppelTechnikMeta) == nil)

            k.doppelReparaturAn = true
            let e = try await k.einlesen(quellen)
            #expect(e.doppelRepariert == 1, "\(e)")
            #expect(try k.fassungen(titel: n, erreichbar: k.erreichbarkeit())?.flatMap { $0.speicherorte.map(\.pfad) } == ["Faust (1999).iso"])
            var t = try technik()
            #expect(t.count == 1 && t[0].dauer == nil && t[0].audio.isEmpty && t[0].video == nil, "\(t)")
            #expect(t.first?.container == .iso, "\(t)")
            #expect(try art() == ["iso"])
            #expect(try laufzeitBelege().isEmpty)

            // Katalog, an dem die alte Reparatur lief: einmal nachziehen, dann nicht mehr
            try fremdMachen()
            #expect(try k.fremdeTechnikNachziehen() == [n])
            t = try technik()
            #expect(t.count == 1 && t[0].dauer == nil && t[0].audio.isEmpty && t[0].container == .iso, "\(t)")
            #expect(try art() == ["iso"])
            #expect(try laufzeitBelege().isEmpty)
            #expect(try k.db.meta(Katalog.doppelTechnikMeta) == "2")
            try fremdMachen()
            #expect(try k.fremdeTechnikNachziehen().isEmpty)

            // Wie am Pi nach Sitzung 66: Technik schon leer (Stand "1"), aber die Art der fremden Datei
            try k.db.mitSperre {
                try k.db.ausfuehren("UPDATE fassung SET art = 'mkv', technik = '{\"audio\":[],\"container\":\"mkv\",\"untertitel\":[]}' WHERE titel = \(n)")
                try k.db.ausfuehren("UPDATE meta SET wert = '1' WHERE schluessel = '\(Katalog.doppelTechnikMeta)'")
            }
            k.vergessen()
            let vorher = try version()
            #expect(try k.fremdeTechnikNachziehen() == [n])
            #expect(try art() == ["iso"])
            #expect(try technik().first?.container == .iso)
            #expect(try version() != vorher)
            #expect(try k.db.meta(Katalog.doppelTechnikMeta) == "2")
            #expect(try k.fremdeTechnikNachziehen().isEmpty)
            // Der eigene Titel des Abbilds behaelt seine Technik
            let eigen = try #require(try VerwaistTests.titel(k).first { $0.titel.lowercased().contains("pazifik") })
            #expect(try k.fassungen(titel: try #require(Zugang.nummer(eigen.id, praefix: "tit-")), erreichbar: k.erreichbarkeit())?.count == 1)
        }
    }
}
