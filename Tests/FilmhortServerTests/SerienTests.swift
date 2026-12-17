import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

@Suite("Serien: GET /serien und /serien/{id}/folgen", .timeLimit(.minutes(3)))
struct SerienTests {
    @Test func kennung() {
        #expect(Katalog.serienKennung(SerienBezug(tmdbId: 1408, wikidataId: "Q23558", titel: "Dr. House", staffel: 1, folge: 1)) == "ser-1408")
        #expect(Katalog.serienKennung(SerienBezug(wikidataId: "Q23558", titel: "Dr. House", staffel: 1, folge: 1)) == "ser-Q23558")
        #expect(Katalog.serienKennung(SerienBezug(titel: "Ein Colt für alle Fälle", staffel: 1, folge: 1)) == "ser-n-ein-colt-fuer-alle-faelle")
        #expect(Katalog.serienKennung(SerienBezug(titel: "24", staffel: 1, folge: 1)) == "ser-n-24")
        // im JSON als `id` mitgeschrieben, beim Lesen nicht beachtet
        let json = String(decoding: try! JSONEncoder().encode(SerienBezug(tmdbId: 1408, titel: "Dr. House", staffel: 1, folge: 1)), as: UTF8.self)
        #expect(json.contains("\"id\":\"ser-1408\""))
        let gelesen = try! JSONDecoder().decode(SerienBezug.self, from: Data(#"{"id":"ser-1","titel":"Misfits","staffel":1,"folge":2}"#.utf8))
        #expect(gelesen.id == "ser-n-misfits" && gelesen == SerienBezug(titel: "Misfits", staffel: 1, folge: 2))
        #expect(Katalog.namensteil(" ... ") == "unbenannt")
    }

    /// Vier Folgen, zwei Staffeln, eine Serie ohne TMDB; Fortschritt bestimmt die naechste Folge.
    @Test func ausDemKatalog() async throws {
        try await mitTempVerzeichnis { v in
            let q = v + "/serien"
            for n in ["a", "b", "c", "d", "m", "film"] { try schreibe(q + "/\(n).mkv", [1]) }
            let k = try Katalog(pfad: v + "/k.sqlite")
            try await k.einlesen(Katalog.quellen(aus: [q]))
            let alle = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            func nummer(_ name: String) throws -> Int64 {
                let t = try #require(alle.first { $0.titel == name })
                return try #require(Zugang.nummer(t.id, praefix: "tit-"))
            }
            let folgen: [(String, Int, Int)] = [("a", 2, 1), ("b", 1, 2), ("c", 1, 1), ("d", 2, 2)]
            for (name, staffel, folge) in folgen {
                let bezug = SerienBezug(tmdbId: 1408, titel: "Dr. House", staffel: staffel, folge: folge)
                guard case .geaendert = try k.identitaetAendern(try nummer(name), IdentitaetAenderung(art: .folge, serie: .setzen(bezug)),
                                                                wennGleich: nil, von: "test", jetzt: 1) else { Issue.record("\(name)"); return }
            }
            _ = try k.identitaetAendern(try nummer("m"), IdentitaetAenderung(art: .folge, serie: .setzen(SerienBezug(titel: "Misfits", staffel: 1, folge: 1))),
                                        wennGleich: nil, von: "test", jetzt: 1)
            var l = try k.serien(limit: 10, ab: 0, erreichbar: [:])
            #expect(l.gesamt == 2 && l.eintraege.map(\.id) == ["ser-1408", "ser-n-misfits"])
            // GET /titel?serie= mit der id aus /serien (Sitzung 4, Punkt 6)
            func zahl(_ kennung: String) throws -> Int? {
                try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, serienKennung: kennung, limit: 10, ab: 0, erreichbar: [:]).gesamt
            }
            #expect(try zahl("ser-1408") == 4 && zahl("ser-n-misfits") == 1 && zahl("ser-999") == 0)
            var h = l.eintraege[0]
            #expect(h.titel == "Dr. House" && h.tmdbId == 1408 && h.folgen == 4 && h.gesehen == 0)
            #expect(h.staffeln == [.init(nummer: 1, folgen: 2), .init(nummer: 2, folgen: 2)])
            #expect(h.ersteFolge.titel == "c" && h.naechsteFolge?.titel == "c" && h.poster == nil && !h.verfuegbar)
            let f = try #require(try k.serienFolgen("ser-1408", staffel: nil, limit: 10, ab: 0, erreichbar: [:]))
            #expect(f.eintraege.map(\.titel) == ["c", "b", "a", "d"] && f.gesamt == 4)
            let s2 = try #require(try k.serienFolgen("ser-1408", staffel: 2, limit: 1, ab: 0, erreichbar: [:]))
            #expect(s2.eintraege.map(\.titel) == ["a"] && s2.weiter == "s1" && s2.gesamt == 2)
            #expect(try k.serienFolgen("ser-1", staffel: nil, limit: 10, ab: 0, erreichbar: [:]) == nil)

            // b gesehen: weiter mit a (die naechste nach b); dann a angefangen: a; dann d gesehen: Ende
            func stand(_ n: String, gesehen: Bool, _ t: Int64) throws {
                _ = try k.fortschrittSetzen(titel: try nummer(n), profil: try k.wirksamesProfil(nil).nummer, FortschrittMeldung(position: 10, dauer: 100, gesehen: gesehen, geaendertAm: Zeitformat.iso(t)),
                                            geaendert: t, fassung: nil, geraet: nil)
            }
            try stand("b", gesehen: true, 100)
            h = try k.serien(limit: 10, ab: 0, erreichbar: [:]).eintraege[0]
            #expect(h.naechsteFolge?.titel == "a" && h.gesehen == 1)
            try stand("a", gesehen: false, 200)
            #expect(try k.serien(limit: 10, ab: 0, erreichbar: [:]).eintraege[0].naechsteFolge?.titel == "a")
            try stand("d", gesehen: true, 300)
            h = try k.serien(limit: 10, ab: 0, erreichbar: [:]).eintraege[0]
            #expect(h.naechsteFolge == nil && h.gesehen == 2)
            l = try k.serien(limit: 1, ab: 1, erreichbar: [:])
            #expect(l.eintraege.map(\.titel) == ["Misfits"] && l.weiter == nil)
        }
    }
}
