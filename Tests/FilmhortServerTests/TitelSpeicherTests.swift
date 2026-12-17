import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Titelliste im Speicher: nach Aenderungen ersetzt der Katalog nur die betroffenen Zeilen
/// (`zeilenErneuern`). Das Ergebnis muss dem Neuaufbau aus der Datenbank gleichen.
@Suite("Titelliste inkrementell", .timeLimit(.minutes(3)))
struct TitelSpeicherTests {
    /// Vergleichbare Form einer Zeile (Mengen sortiert, die Reihenfolge der Liste zaehlt mit).
    static func form(_ z: [TitelZeile]) -> [String] {
        z.map { r in
            [String(r.id), r.art.rawValue, r.sortierung, r.identitaet.titel, r.identitaet.jahr.map(String.init) ?? "-",
             r.identitaet.status.rawValue, r.identitaet.serie.map { "\($0.titel) \($0.staffel ?? -1)/\($0.folge ?? -1)" } ?? "-",
             r.quellen.sorted().joined(separator: ","), String(r.poster), r.serienPoster ?? "-", String(r.angelegt),
             r.genres.map(\.id).joined(separator: ","), r.familien.joined(separator: ","), r.sonstige.joined(separator: ","),
             r.laufzeit.map { String($0) } ?? "-", r.fsk.map(String.init) ?? "-", r.jahr.map(String.init) ?? "-",
             r.ziel.schluessel].joined(separator: "|")
        }
    }

    /// Speicher wie er ist gegen einen Neuaufbau.
    static func pruefeGleich(_ k: Katalog, _ wo: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (jetzt, neu) = try k.db.mitSperre { () throws -> ([TitelZeile]?, [TitelZeile]) in
            let jetzt = k.titelSpeicher
            k.titelSpeicher = nil
            return (jetzt, try k.zeilen())
        }
        let ist = try #require(jetzt, "\(wo): Speicher leer, also neu aufgebaut statt erneuert", sourceLocation: sourceLocation)
        #expect(form(ist) == form(neu), "\(wo)", sourceLocation: sourceLocation)
    }

    static func nummer(_ k: Katalog, _ suche: String) throws -> Int64 {
        let t = try #require(try k.titelSuchen(suche: suche, status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
        return try #require(Zugang.nummer(t.id, praefix: "tit-"))
    }

    @Test func gleichDemNeuaufbau() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/filme"
            try schreibe(q + "/Gattaca (1997).mkv", [1])
            try schreibe(q + "/Arrival (2016).mkv", [2])
            try schreibe(q + "/Blade Runner 2049 (2017).mkv", [3])
            try schreibe(q + "/Zodiac (2007).mkv", [4])
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            _ = try k.db.mitSperre { try k.zeilen() }

            // Identitaet: neuer Name verschiebt die Zeile in der Reihenfolge
            let gattaca = try Self.nummer(k, "gattaca")
            guard case .geaendert = try k.identitaetAendern(gattaca, IdentitaetAenderung(wikidataId: .setzen("Q491800"), titel: "Aaa Gattaca"),
                                                             wennGleich: nil, von: "test", jetzt: 1) else { Issue.record("Identitaet"); return }
            try Self.pruefeGleich(k, "Identitaet")
            #expect(try k.db.mitSperre { try k.zeilen() }.first?.id == gattaca)

            // Metadaten (wie nach einem Stapel): Genres, Laufzeit, Suchwoerter
            let arrival = try Self.nummer(k, "arrival")
            var m = Metadatensatz()
            m.genres = [.init(id: "Q471839", name: ["de": "Science-Fiction-Film", "en": "science fiction film"]),
                        .init(id: "Q99999999", name: ["de": "Unbekanntes Genre"])]
            m.laufzeit = 6960
            m.regie = ["Denis Villeneuve"]
            try k.db.mitSperre {
                let s = try k.db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, 'x', ?, 1)")
                s.binde(1, arrival); s.binde(2, try Katalog.json(m)); try s.fertig()
            }
            k.vergessen(titel: [arrival])
            try Self.pruefeGleich(k, "Metadaten")
            #expect(try k.titelSuchen(suche: "villeneuve", status: [], art: nil, serie: nil, limit: 5, ab: 0, erreichbar: [:]).gesamt == 1)

            // Poster aus dem Abgleich
            try k.db.mitSperre {
                try k.db.ausfuehren("INSERT OR REPLACE INTO abgleich (titel, stand, kandidaten, poster, geprueft) VALUES (\(arrival), 'x', '[]', 'https://example.org/p.jpg', 1)")
            }
            k.vergessen(titel: [arrival])
            try Self.pruefeGleich(k, "Poster")

            // Neue Datei: Einlesen legt einen Titel an, die Zeile kommt an ihre Stelle
            try schreibe(q + "/Memento (2000).mkv", [5])
            try await k.einlesen(Katalog.quellen(aus: [q]))
            try Self.pruefeGleich(k, "neuer Titel")

            // Geloeschter Titel faellt weg, unbekannte Nummer aendert nichts
            let zodiac = try Self.nummer(k, "zodiac")
            try k.db.mitSperre { try k.db.ausfuehren("DELETE FROM titel WHERE id = \(zodiac)") }
            k.vergessen(titel: [zodiac, 999_999])
            try Self.pruefeGleich(k, "geloescht")
            #expect(try k.db.mitSperre { try k.zeilen() }.contains { $0.id == zodiac } == false)
        }
    }

    @Test func einfuegestelle() {
        func zeile(_ id: Int64, _ name: String) -> TitelZeile {
            TitelZeile(id: id, art: .film, identitaet: Identitaet(titel: name, status: .vorschlag), sortierung: Suche.sortierung(name),
                       ziel: Titelsuche.Suchform(titel: name), quellen: [])
        }
        let z = [zeile(1, "Alien"), zeile(5, "Brazil"), zeile(3, "Brazil"), zeile(2, "Casablanca")].sorted(by: Katalog.vor)
        #expect(z.map(\.id) == [1, 3, 5, 2])
        #expect(Katalog.einfuegestelle(z, zeile(4, "Brazil")) == 2)
        #expect(Katalog.einfuegestelle(z, zeile(9, "Aaa")) == 0)
        #expect(Katalog.einfuegestelle(z, zeile(9, "Zz")) == 4)
        #expect(Katalog.einfuegestelle([], zeile(9, "Zz")) == 0)
    }
}
