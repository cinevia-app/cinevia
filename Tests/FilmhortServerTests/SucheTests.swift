import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

/// Tolerante und geordnete Suche ueber HTTP (Server-Sitzung 30): Reihenfolge nach Guete, `treffer_grund`,
/// Umlaute, Artikel, Jahr als Filter, Besetzung. Leere Dateien genuegen (wie im Lasttest).
@Suite("Suche ueber HTTP", .serialized, .timeLimit(.minutes(3)))
struct SucheTests {
    static let filme = ["Mann (2000)", "Mannheim Story (2001)", "Der Mann im Mond (2002)", "Herr Lehmann (2003)",
                        "The Running Man (1987)", "The Running Man (2025)", "Main Street (2004)", "Der Herr der Ringe (2005)",
                        "Hängebrücke (2006)", "Blade Runner (1982)", "Blade Runner 2049 (2017)"]

    static func quelle(_ q: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: q + "/suche", withIntermediateDirectories: true)
        for (n, f) in filme.enumerated() {
            let pfad = q + "/suche/\(f).mkv"
            fm.createFile(atPath: pfad, contents: nil)
            _ = truncate(pfad, off_t(5000 + n))   // eigene Groesse je Datei (Umzugserkennung)
        }
    }

    /// Besetzung fuer "The Running Man" (1987).
    static func besetzung(_ d: inout Dienste, _: String) throws {
        let k = d.katalog
        try k.db.mitSperre {
            let s = try k.db.anweisung("SELECT id FROM titel WHERE identitaet LIKE '%Running Man%' AND identitaet LIKE '%1987%'")
            guard try s.zeile() else { Issue.record("Running Man 1987 fehlt"); return }
            var m = Metadatensatz()
            m.besetzung = ["Arnold Schwarzenegger", "Thomas Mann"]
            m.regie = ["Paul Michael Glaser"]
            let w = try k.db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, ?, ?, ?)")
            w.binde(1, s.zahl(0)); w.binde(2, "test"); w.binde(3, try Katalog.json(m)); w.binde(4, Posix.jetzt)
            try w.fertig()
        }
        k.vergessen()
    }

    static func suche(_ u: HTTPTests.Umgebung, _ text: String) async throws -> [TitelKurz] {
        let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
        let a = try await H.curl(u, "/api/v1/titel?suche=\(q)&limit=50")
        #expect(a.status == 200, "\(text)")
        return try Protokoll.decoder.decode(Suchergebnis.self, from: Data(a.koerper)).eintraege
    }

    @Test func reihenfolgeUndGrund() async throws {
        try await H.mitServer(quelle: Self.quelle, anpassen: Self.besetzung) { u in
            let mann = try await Self.suche(u, "mann")
            let ist = mann.map { "\($0.titel) \($0.jahr ?? 0): \($0.trefferGrund?.rawValue ?? "-")" }
            #expect(ist == [
                "Mann 2000: titel",
                "Mannheim Story 2001: titel_anfang",       // gleich gut wie "Der Mann im Mond", aber kuerzer
                "Der Mann im Mond 2002: titel_anfang",     // Artikel zaehlt nicht
                "Herr Lehmann 2003: titel_teilwort",
                "The Running Man 1987: besetzung",
                "Main Street 2004: tippfehler",
                "The Running Man 2025: tippfehler",
            ], "\(ist)")
            #expect(zip(mann, mann.dropFirst()).allSatisfy { ($0.relevanz ?? 0) >= ($1.relevanz ?? 0) })

            // Artikel und Satzzeichen
            #expect(try await Self.suche(u, "Herr der Ringe!").first.map { "\($0.titel): \($0.trefferGrund!.rawValue)" } == "Der Herr der Ringe: titel")
            // ä = ae = a
            for s in ["hängebrücke", "haengebruecke", "hangebrucke", "HAENGEBRÜCKE"] {
                #expect(try await Self.suche(u, s).map(\.trefferGrund) == [.titel], "\(s)")
            }
            #expect(try await Self.suche(u, "brucke").map(\.trefferGrund) == [.titelTeilwort])
            // Jahr als Filter
            #expect(try await Self.suche(u, "Running Man 1987").map { "\($0.jahr ?? 0) \($0.trefferGrund!.rawValue)" } == ["1987 titel"])
            #expect(try await Self.suche(u, "running 2025").map(\.jahr) == [2025])
            #expect(try await Self.suche(u, "2003").map(\.titel) == ["Herr Lehmann"])
            // Besetzung und Regie, auch mit Tippfehler
            #expect(try await Self.suche(u, "schwarzenegger").map(\.trefferGrund) == [.besetzung])
            #expect(try await Self.suche(u, "schwarzeneger").map(\.trefferGrund) == [.besetzung])
            #expect(try await Self.suche(u, "glaser").map(\.trefferGrund) == [.regie])
            #expect(try await Self.suche(u, "running schwarzenegger").map(\.jahr) == [1987])
            // Zusammengeschrieben und mit Zahlen (Liste 32/33)
            #expect(try await Self.suche(u, "bladerunner").map { "\($0.jahr ?? 0) \($0.trefferGrund!.rawValue)" } == ["1982 titel", "2017 titel_anfang"])
            #expect(try await Self.suche(u, "bladerunner2049").map { "\($0.jahr ?? 0) \($0.trefferGrund!.rawValue)" } == ["2017 titel"])
            #expect(try await Self.suche(u, "BladeRunner 1982").map(\.jahr) == [1982])
            #expect(try await Self.suche(u, "runningman").map(\.trefferGrund) == [.titel, .titel])
            // Ohne Suche kein Grund
            let alle = try Protokoll.decoder.decode(Suchergebnis.self, from: Data(try await H.curl(u, "/api/v1/titel?limit=50").koerper)).eintraege
            #expect(alle.allSatisfy { $0.trefferGrund == nil && $0.relevanz == nil })
        }
    }
}
