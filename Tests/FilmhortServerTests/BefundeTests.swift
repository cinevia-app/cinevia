import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// `GET /quellen/{id}/befunde` (Server-Sitzung 34, Auftrag 28 Punkt 3): je verwaiste Sidecar ein Befund mit
/// Grund, Kandidat und Vorschlag; nur lesend.
@Suite("Befunde einer Quelle", .serialized, .timeLimit(.minutes(3)))
struct BefundeTests {
    typealias H = HTTPTests

    @Test func vorschlaegeJeFall() async throws {
        try await mitTempVerzeichnis { v in
            let m = v + "/mediathek", a = v + "/archiv"
            let mib = 1 << 20
            try schreibe(m + "/Alpha (2001).iso", [1, 2, 3])
            try schreibe(a + "/alpha/Alpha (2001).iso", [9, 9, 9])          // Kopie: gleicher Name, gleiche Groesse
            try schreibe(m + "/Beta (2002).iso", [4, 5, 6, 7])
            try schreibe(a + "/Beta (2002).iso", [4, 5])                      // gleicher Name, andere Groesse
            try schreibe(m + "/Gamma (2003).iso", [8, 8])                     // weg, an der Merkliste
            try schreibe(m + "/Delta (2004).iso", [7])                        // weg, nichts
            try schreibe(m + "/Epsilon (2005).iso", [UInt8](repeating: 1, count: 2 * mib))
            try schreibe(a + "/umbenannt.iso", [UInt8](repeating: 2, count: 2 * mib))   // nur gleiche Groesse
            let k = try Katalog(pfad: v + "/katalog.sqlite")
            let quellen = Katalog.quellen(aus: [m, a])
            try await k.einlesen(quellen)
            for name in ["alpha", "beta", "gamma", "delta", "epsilon"] {
                let t = try ExportTests.nummer(k, name)
                #expect(k.sidecarsSchreiben(titel: t) >= 1, "\(name)")
            }
            let gamma = try ExportTests.nummer(k, "gamma")
            try k.db.ausfuehren("INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES ('merkliste', 'tok-1', \(gamma), 1)")
            // Sidecar ohne Titel im Katalog (Datei verschwand, bevor der Katalog sie festhielt)
            try FileManager.default.copyItem(atPath: m + "/Delta (2004).iso" + Protokoll.sidecarEndung,
                                             toPath: m + "/Zeta (2006).iso" + Protokoll.sidecarEndung)
            for n in ["Alpha (2001)", "Beta (2002)", "Gamma (2003)", "Delta (2004)", "Epsilon (2005)"] {
                try FileManager.default.removeItem(atPath: m + "/\(n).iso")
            }
            try await k.einlesen(quellen)
            let q = try #require(k.quelle("qu-mediathek"))
            let vorher = try String(contentsOfFile: m + "/Alpha (2001).iso" + Protokoll.sidecarEndung, encoding: .utf8)

            let b = try k.befunde(q, jetzt: 1_800_000_000)
            let je = Dictionary(uniqueKeysWithValues: b.befunde.map { ($0.pfad, $0) })
            #expect(b.befunde.map(\.pfad) == ["Alpha (2001).iso", "Beta (2002).iso", "Delta (2004).iso", "Epsilon (2005).iso",
                                              "Gamma (2003).iso", "Zeta (2006).iso"], "\(b.befunde.map(\.pfad))")
            let alpha = try #require(je["Alpha (2001).iso"])
            #expect(alpha.vorschlag == "verschieben" && alpha.vorschlagCode == "befund_verschieben" && alpha.grund == "abbild_fehlt")
            #expect(alpha.kandidat?.quelleId == "qu-archiv" && alpha.kandidat?.pfad == "alpha/Alpha (2001).iso" && alpha.kandidat?.passt == "name_und_groesse")
            #expect(alpha.kandidat?.dateiIds?.count == 1 && alpha.kandidaten == 1)
            #expect(alpha.vorschlagText.contains("qu-archiv:alpha/Alpha (2001).iso") && alpha.fehltSeit != nil)
            #expect(je["Beta (2002).iso"]?.vorschlag == "neu_rechnen" && je["Beta (2002).iso"]?.kandidat?.passt == "name")
            #expect(je["Epsilon (2005).iso"]?.vorschlag == "neu_rechnen" && je["Epsilon (2005).iso"]?.kandidat?.pfad == "umbenannt.iso"
                    && je["Epsilon (2005).iso"]?.kandidat?.passt == "groesse")
            let g = try #require(je["Gamma (2003).iso"])
            #expect(g.vorschlag == "behalten" && g.kandidat == nil && g.kandidaten == 0 && g.titel.first?.haengt == ["merkliste"])
            #expect(je["Delta (2004).iso"]?.vorschlag == "sidecar_verwaisen" && je["Delta (2004).iso"]?.grund == "abbild_fehlt")
            let z = try #require(je["Zeta (2006).iso"])
            #expect(z.grund == "sidecar_verwaist" && z.vorschlag == "sidecar_verwaisen" && z.titel.allSatisfy { !$0.imKatalog } && z.fehltSeit == nil)
            #expect(b.abbildFehlt == 5 && b.sidecarVerwaist == 1 && b.titelImKatalog == 5 && b.mitKandidat == 3, "\(b)")
            #expect(b.vorschlaege == ["verschieben": 1, "neu_rechnen": 2, "behalten": 1, "sidecar_verwaisen": 2])
            #expect(b.gelesenAm == "2027-01-15T08:00:00Z")
            // Nur lesend: Sidecars und Katalog unveraendert
            #expect(try String(contentsOfFile: m + "/Alpha (2001).iso" + Protokoll.sidecarEndung, encoding: .utf8) == vorher)
            #expect(!FileManager.default.fileExists(atPath: m + "/.verwaist"))
            #expect(try k.verwaisteAuskunft(q).count == 6)
            // Leere Quelle: keine Befunde
            let leer = try k.befunde(try #require(k.quelle("qu-archiv")))
            #expect(leer.befunde.isEmpty && leer.vorschlaege.isEmpty && leer.mitKandidat == 0)
        }
    }

    @Test func http() async throws {
        try await H.mitServer { u in
            let k = u.dienste.katalog
            let q = try #require(k.quellen.first)
            let r = try await H.curl(u, "/api/v1/quellen/\(q.id)/befunde")
            #expect(r.status == 200)
            let b = try Protokoll.decoder.decode(Quellenbefunde.self, from: Data(r.koerper))
            #expect(b.quelleId == q.id && b.befunde.allSatisfy { Quellenbefund.vorschlagWerte.contains($0.vorschlag) })
            #expect(try await H.curl(u, "/api/v1/quellen/qu-gibtesnicht/befunde").status == 404)
            // Recht verwalten, nicht pflegen; nur GET
            let (_, pflegen) = try u.dienste.zugang.anlegen(name: "pflegen", rechte: [.lesen, .pflegen], jetzt: Posix.jetzt)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/befunde", ["-H", "Authorization: Bearer \(pflegen)"], anmelden: false).status == 403)
            #expect(try await H.curl(u, "/api/v1/quellen/\(q.id)/befunde", ["-X", "POST"]).status == 405)
        }
    }
}
