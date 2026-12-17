import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Verwaiste Sidecars (Auftrag 14 Schritt 2): Abbild weg, Sidecar da. Der Katalog haelt die Titel fest
/// (`verfuegbar: false`, `abbild_fehlt`), `aufraeumen` verschiebt die Sidecars nach `.verwaist/`, ausser
/// an einem Titel haengt Fortschritt oder Merkliste; kommt das Abbild zurueck, greift die Sidecar wieder.
@Suite("Verwaiste Sidecars", .serialized, .timeLimit(.minutes(3)))
struct VerwaistTests {
    typealias H = HTTPTests

    static func titel(_ k: Katalog) throws -> [TitelKurz] {
        try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 100, ab: 0, erreichbar: k.erreichbarkeit()).eintraege
    }

    @Test func festhaltenAufraeumenZurueckholen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek", weg = v + "/anderswo"
            try schreibe(q + "/Alpha (2001).iso", [1, 2, 3])
            try schreibe(q + "/Beta (2002).iso", [4, 5, 6, 7])
            try schreibe(q + "/Gamma (2003).mkv", [8])
            try FileManager.default.createDirectory(atPath: weg, withIntermediateDirectories: true)
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            let alpha = try ExportTests.nummer(k, "alpha"), beta = try ExportTests.nummer(k, "beta")
            // Sidecars wie nach einer Zuordnung
            let geschrieben: [Int] = [k.sidecarsSchreiben(titel: alpha), k.sidecarsSchreiben(titel: beta)]
            #expect(geschrieben == [1, 1])
            // Technik wie bei echten DVDs (die Attrappen haben keine lesbare IFO)
            let mpeg2 = #"{"container":"iso","video":{"codec":"mpeg2"},"dauer":5400}"#
            try k.db.ausfuehren("UPDATE fassung SET art = 'iso', technik = '\(mpeg2)' WHERE ort IN (SELECT id FROM datei WHERE pfad LIKE '%.iso')")
            k.vergessen()
            // Beta steht auf einer Merkliste
            try k.db.ausfuehren("INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'tok-1', \(beta), 1)")

            // Owner raeumt um: beide Abbilder weg, Sidecars bleiben
            try FileManager.default.moveItem(atPath: q + "/Alpha (2001).iso", toPath: weg + "/Alpha (2001).iso")
            try FileManager.default.moveItem(atPath: q + "/Beta (2002).iso", toPath: weg + "/Beta (2002).iso")
            let e = try await k.einlesen(quellen)
            #expect(e.fehlt == 2 && e.entfernt == 0 && e.titelEntfernt == 0, "\(e)")
            var t = try Self.titel(k)
            #expect(t.count == 3)
            for id in [alpha, beta] {
                let x = try #require(t.first { $0.id == Katalog.titelKennung(id) })
                #expect(!x.verfuegbar && x.verfuegbarGrund == "abbild_fehlt" && x.umwandlung == nil, "\(x)")
            }
            #expect(t.first { $0.titel.hasPrefix("Gamma") }?.verfuegbarGrund == nil)
            #expect(try k.quellenAuskunft().first?.dateien == 1)
            // Ein zweites Einlesen aendert nichts (fehlt bleibt, kein neues "fehlt")
            #expect(try await k.einlesen(quellen).fehlt == 0)

            let quelle = try #require(k.quelle("qu-mediathek"))
            let auskunft = try k.verwaisteAuskunft(quelle)
            #expect(auskunft.map(\.pfad) == ["Alpha (2001).iso", "Beta (2002).iso"], "\(auskunft)")
            #expect(auskunft.allSatisfy { $0.fehltSeit != nil && $0.titel.count == 1 && $0.titel[0].imKatalog })
            #expect(auskunft[1].titel[0].haengt == ["merkliste"] && auskunft[0].titel[0].haengt == nil)

            // Einreihen: die beiden Titel stehen je Titel unter uebersprungen
            let ein = try await k.einreihen(Einreihen(probe: true), jetzt: 1_800_000_000)
            #expect(ein.moeglich == 0)
            let fehlt = (ein.uebersprungen ?? []).filter { $0.grundCode == "uebersprungen_abbild_fehlt" }
            #expect(Set(fehlt.compactMap(\.titelId)) == [Katalog.titelKennung(alpha), Katalog.titelKennung(beta)] && fehlt.allSatisfy { $0.pfad == nil },
                    "\(ein.uebersprungen ?? [])")

            // Probe: zaehlt, aendert nichts
            let probe = try k.aufraeumen(quelle, probe: true)
            #expect(probe.verschoben == ["Alpha (2001).iso"] && probe.titelEntfernt == [Katalog.titelKennung(alpha)], "\(probe)")
            #expect(probe.bleibt.map(\.pfad) == ["Beta (2002).iso"] && probe.bleibt.first?.grundCode == "aufraeumen_haengt")
            #expect(probe.meldungCode == "aufraeumen_probe")
            #expect(FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + Protokoll.sidecarEndung))
            #expect(try Self.titel(k).count == 3)

            let a = try k.aufraeumen(quelle, probe: false)
            #expect(a.verschoben == ["Alpha (2001).iso"] && a.titelEntfernt == [Katalog.titelKennung(alpha)] && a.fehler == nil, "\(a)")
            let verwaist = q + "/.verwaist/Alpha (2001).iso" + Protokoll.sidecarEndung
            #expect(FileManager.default.fileExists(atPath: verwaist))
            #expect(!FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + Protokoll.sidecarEndung))
            #expect(FileManager.default.fileExists(atPath: q + "/Beta (2002).iso" + Protokoll.sidecarEndung))
            t = try Self.titel(k)
            #expect(t.count == 2 && !t.contains { $0.id == Katalog.titelKennung(alpha) })
            #expect(try k.verwaisteAuskunft(quelle).map(\.pfad) == ["Beta (2002).iso"])
            // .verwaist/ wird nicht eingelesen
            let nach = try await k.einlesen(quellen)
            #expect(nach.neu == 0 && nach.gesamt == 1 && nach.fehlt == 0, "\(nach)")

            // Alpha kommt zurueck: die Sidecar aus .verwaist/ greift (Titel aus der Sidecar, nicht aus dem Dateinamen)
            var sc = try #require(try SidecarJeDatei.lesen(zu: q + "/.verwaist/Alpha (2001).iso"))
            sc.titel[0].identitaet.titel = "Alpha Echt"
            try sc.schreiben(zu: q + "/.verwaist/Alpha (2001).iso")
            try FileManager.default.moveItem(atPath: weg + "/Alpha (2001).iso", toPath: q + "/Alpha (2001).iso")
            _ = try await k.einlesen(quellen)
            #expect(FileManager.default.fileExists(atPath: q + "/Alpha (2001).iso" + Protokoll.sidecarEndung))
            #expect(!FileManager.default.fileExists(atPath: verwaist))
            t = try Self.titel(k)
            #expect(t.contains { $0.titel == "Alpha Echt" && $0.verfuegbar }, "\(t.map(\.titel))")

            // Beta kommt zurueck: derselbe Titel, wieder verfuegbar, Merkliste noch da
            try FileManager.default.moveItem(atPath: weg + "/Beta (2002).iso", toPath: q + "/Beta (2002).iso")
            let zurueck = try await k.einlesen(quellen)
            #expect(zurueck.wiederDa == 1 && zurueck.fehlt == 0, "\(zurueck)")
            let b = try #require(try Self.titel(k).first { $0.id == Katalog.titelKennung(beta) })
            #expect(b.verfuegbar && b.verfuegbarGrund == nil)
            #expect(try k.db.texte("SELECT COUNT(*) FROM liste_eintrag WHERE titel = ?", String(beta)).first == "1")
            #expect(try k.verwaisteAuskunft(quelle).isEmpty)
        }
    }

    /// Eine Sidecar in `.verwaist/` mit anderer Groesse bleibt dort (andere Datei gleichen Namens).
    /// `.verwaist` als Link auf einen Ordner ausserhalb der Quelle: Aufraeumen schreibt nicht hinaus.
    @Test func verwaistAlsLinkAbgewiesen() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/mediathek", draussen = v + "/draussen"
            try FileManager.default.createDirectory(atPath: q, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: draussen, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: q + "/" + Katalog.verwaistOrdner, withDestinationPath: draussen)
            #expect(throws: PosixFehler.self) { try Katalog.ordnerKette(q, Katalog.verwaistOrdner + "/Filme/Alpha.iso") }
            #expect(Posix.eintraege(draussen).isEmpty)
            // ohne Link wie bisher
            try FileManager.default.removeItem(atPath: q + "/" + Katalog.verwaistOrdner)
            try Katalog.ordnerKette(q, Katalog.verwaistOrdner + "/Filme/Alpha.iso")
            #expect(Posix.info(q + "/" + Katalog.verwaistOrdner + "/Filme")?.istVerzeichnis == true)
        }
    }

    @Test func zurueckholenNurBeiGleicherGroesse() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/q"
            try schreibe(q + "/Delta (2004).iso", [1, 2, 3])
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [q])
            try await k.einlesen(quellen)
            #expect(k.sidecarsSchreiben(titel: try ExportTests.nummer(k, "delta")) == 1)
            try FileManager.default.removeItem(atPath: q + "/Delta (2004).iso")
            _ = try await k.einlesen(quellen)
            let quelle = try #require(k.quelle("qu-q"))
            #expect(try k.aufraeumen(quelle, probe: false).verschoben == ["Delta (2004).iso"])
            try schreibe(q + "/Unterordner/Delta (2004).iso", [9, 9, 9, 9, 9])
            _ = try await k.einlesen(quellen)
            #expect(FileManager.default.fileExists(atPath: q + "/.verwaist/Delta (2004).iso" + Protokoll.sidecarEndung))
            // gleicher Name in anderem Ordner und gleiche Groesse: kommt dorthin zurueck
            try? FileManager.default.removeItem(atPath: q + "/Unterordner/Delta (2004).iso" + Protokoll.sidecarEndung)
            try FileManager.default.removeItem(atPath: q + "/Unterordner/Delta (2004).iso")
            _ = try await k.einlesen(quellen)
            try schreibe(q + "/Unterordner/Delta (2004).iso", [1, 2, 3])
            _ = try await k.einlesen(quellen)
            #expect(!FileManager.default.fileExists(atPath: q + "/.verwaist/Delta (2004).iso" + Protokoll.sidecarEndung))
            #expect(FileManager.default.fileExists(atPath: q + "/Unterordner/Delta (2004).iso" + Protokoll.sidecarEndung))
        }
    }

    /// Ueber HTTP: `GET /quellen/{id}` mit `verwaiste_sidecars`, `aufraeumen` braucht `pflegen`,
    /// Stream, Kapitel, Inhalt, Untertitel und HLS einer fehlenden Datei geben 404 `datei_fehlt`.
    @Test func ueberHTTP() async throws {
        try await H.mitServer(quelle: { q in try schreibe(q + "/Epsilon (2005).iso", [1, 2, 3]) }) { u in
            let q = u.basis + "/quelle"
            let datei = try #require(u.ids["Epsilon (2005).iso"])
            #expect(u.dienste.katalog.sidecarsSchreiben(titel: try ExportTests.nummer(u.dienste.katalog, "epsilon")) == 1)
            try FileManager.default.removeItem(atPath: q + "/Epsilon (2005).iso")
            _ = try await u.dienste.katalog.einlesen(Katalog.quellen(aus: [q]))
            let s = try await H.curl(u, "/api/v1/dateien/\(datei)/stream")
            #expect(s.status == 404 && String(decoding: s.koerper, as: UTF8.self).contains("datei_fehlt"), "\(s.status)")
            // Kapitel und Abbild-Inhalt ebenso, nicht 500 datei_nicht_lesbar (zwanzigster Lauf am Pi, Sitzung 23);
            // Untertitel und HLS auch vor der Formatpruefung, nicht 406/501 (zweiundzwanzigster Lauf, Sitzung 25)
            for pfad in ["kapitel", "inhalt/", "untertitel/0?format=bilder", "hls/master.m3u8"] {
                let r = try await H.curl(u, "/api/v1/dateien/\(datei)/\(pfad)")
                #expect(r.status == 404 && String(decoding: r.koerper, as: UTF8.self).contains("datei_fehlt"), "\(pfad): \(r.status) \(String(decoding: r.koerper, as: UTF8.self))")
            }
            let g = try await H.curl(u, "/api/v1/quellen/qu-quelle")
            #expect(g.status == 200)
            let quelle = try Protokoll.decoder.decode(FilmhortProtokoll.Quelle.self, from: Data(g.koerper))
            #expect(quelle.verwaisteSidecars?.map(\.pfad) == ["Epsilon (2005).iso"] && quelle.verwaisteSidecars?.first?.titel.first?.imKatalog == true)
            let liste = try await H.curl(u, "/api/v1/quellen")
            #expect(!String(decoding: liste.koerper, as: UTF8.self).contains("verwaiste_sidecars"))
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/quellen/qu-quelle/aufraeumen?probe=1", ["-X", "POST", "-H", "Authorization: Bearer \(lesen)"], anmelden: false).status == 403)
            let p = try await H.curl(u, "/api/v1/quellen/qu-quelle/aufraeumen?probe=1", ["-X", "POST"])
            let probe = try Protokoll.decoder.decode(Aufraeumen.self, from: Data(p.koerper))
            #expect(p.status == 200 && probe.probe && probe.verschoben == ["Epsilon (2005).iso"] && probe.titelEntfernt.count == 1)
            let a = try await H.curl(u, "/api/v1/quellen/qu-quelle/aufraeumen", ["-X", "POST"])
            #expect(a.status == 200 && FileManager.default.fileExists(atPath: q + "/.verwaist/Epsilon (2005).iso" + Protokoll.sidecarEndung))
            #expect(try await H.curl(u, "/api/v1/quellen/qu-unbekannt/aufraeumen", ["-X", "POST"]).status == 404)
            #expect(String(decoding: try await H.curl(u, "/api/v1/audit").koerper, as: UTF8.self).contains("aufraeumen"))
        }
    }
}
