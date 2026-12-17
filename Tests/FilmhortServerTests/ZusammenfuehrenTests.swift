import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

/// Gleicher Film als MKV und als Abbild: ein Titel mit zwei Fassungen.
@Suite("Zusammenfuehren gleicher Filme", .timeLimit(.minutes(3)))
struct ZusammenfuehrenTests {
    @Test func stamm() {
        #expect(Katalog.dateistamm("Blade Runner 2049 (2017).mkv") == "bladerunner2049")
        #expect(Katalog.dateistamm("blade-runner-2049/blade-runner-2049.img") == "bladerunner2049")
        #expect(Katalog.dateistamm("Alien Covenant (2017).mkv") == Katalog.dateistamm("alien-covenant/alien-covenant.img"))
        #expect(Katalog.dateistamm("Deadpool 2 Super Duper Cut (2018).mkv") != Katalog.dateistamm("deadpool-2/deadpool-2.img"))
        #expect(Katalog.dateistamm("Film [Director's Cut] (1999).mkv") == "filmdirectorscut")
        #expect(Katalog.dateistamm("1917.mkv") == "1917")
    }

    static func film(_ id: Int64, _ titel: String, jahr: Int? = nil, tmdb: Int? = nil, status: Zuordnungsstatus = .vorschlag, stamm: String,
                     fortschritt: Int64? = nil) -> Katalog.Filmzeile {
        Katalog.Filmzeile(id: id, identitaet: Identitaet(tmdbId: tmdb, titel: titel, jahr: jahr, status: status), staemme: [stamm], fortschritt: fortschritt)
    }

    @Test func gruppen() {
        let g = Katalog.gleicheFilme([
            Self.film(30, "Blade Runner 2049", jahr: 2017, tmdb: 335984, status: .bestaetigt, stamm: "bladerunner2049"),
            Self.film(299, "Blade Runner 2049", jahr: 2017, tmdb: 335984, stamm: "bladerunner2049"),
            // gleiche ID, anderer Stamm, keiner bestaetigt: bleiben getrennt
            Self.film(39, "Deadpool 2", tmdb: 383498, stamm: "deadpool2"),
            Self.film(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stamm: "deadpool2superdupercut"),
            Self.film(307, "Deadpool 2", tmdb: 383498, stamm: "deadpool2", fortschritt: 5),
            // gleicher Stamm, anderes Jahr: Neuverfilmung
            Self.film(80, "Dune", jahr: 1984, stamm: "dune"),
            Self.film(81, "Dune", jahr: 2021, stamm: "dune"),
            // bestaetigt mit gleicher ID trotz anderem Stamm
            Self.film(29, "Blade Runner", tmdb: 78, status: .bestaetigt, stamm: "bladerunner"),
            Self.film(300, "Blade Runner", tmdb: 78, stamm: "bladerunnerfinalcut"),
        ])
        #expect(g.map { $0.map(\.id) } == [[29, 300], [30, 299], [307, 39]])
    }

    @Test func imKatalog() async throws {
        try await mitTempVerzeichnis { v in
            let m = v + "/mediathek", a = v + "/archiv"
            try schreibe(m + "/Blade Runner 2049 (2017).mkv", [1])
            try schreibe(a + "/blade-runner-2049/blade-runner-2049.img", [2, 3])
            try schreibe(m + "/Arrival (2016).mkv", [4])
            let k = try Katalog(pfad: v + "/k.sqlite")
            let e = try await k.einlesen(Katalog.quellen(aus: [m, a]))
            #expect(e.zusammengefuehrt == 1 && e.titelEntfernt == 1)
            let t = try k.titelSuchen(suche: nil, status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            #expect(t.count == 2, "\(t.map(\.titel))")
            let b = try #require(t.first { $0.titel.lowercased().contains("blade") })
            let n = try #require(Zugang.nummer(b.id, praefix: "tit-"))
            let f = try #require(try k.fassungen(titel: n, erreichbar: [:]))
            #expect(f.count == 2)
            // ein zweiter Lauf aendert nichts
            #expect(try await k.einlesen(Katalog.quellen(aus: [m, a])).zusammengefuehrt == 0)
        }
    }

    @Test func moeglicherweiseGleich() {
        let filme = [
            Self.film(29, "Blade Runner", tmdb: 78, stamm: "bladerunner"),
            Self.film(300, "Blade Runner", tmdb: 78, stamm: "bladerunnerfinalcut"),
            Self.film(39, "Deadpool 2", tmdb: 383498, stamm: "deadpool2"),
            Self.film(40, "Deadpool 2 Super Duper Cut", tmdb: 383498, stamm: "deadpool2superdupercut"),
            // gleiche ID, aber Jahre widersprechen sich
            Self.film(50, "Dune", jahr: 1984, tmdb: 841, stamm: "dune"),
            Self.film(51, "Dune", jahr: 2021, tmdb: 841, stamm: "dune2021"),
            Self.film(60, "Arrival", stamm: "arrival"),
        ]
        #expect(Katalog.moeglichGleicheFilme(filme, getrennt: []).map { $0.map(\.id) } == [[29, 300], [39, 40]])
        let getrennt: Set = [Katalog.Paar(300, 29)]
        #expect(Katalog.moeglichGleicheFilme(filme, getrennt: getrennt).map { $0.map(\.id) } == [[39, 40]])
        // getrennt haelt auch gegen die Bestaetigung
        let bestaetigt = [Self.film(29, "Blade Runner", tmdb: 78, status: .bestaetigt, stamm: "bladerunner"), filme[1]]
        #expect(Katalog.gleicheFilme(bestaetigt).count == 1)
        #expect(Katalog.gleicheFilme(bestaetigt, getrennt: getrennt).isEmpty)
    }

    @Test func entscheidenImKatalog() async throws {
        try await mitTempVerzeichnis { v in
            let m = v + "/mediathek"
            try schreibe(m + "/Blade Runner (1982).mkv", [1])
            try schreibe(m + "/Blade Runner Final Cut (1982).mkv", [2])
            try schreibe(m + "/Arrival (2016).mkv", [3])
            let k = try Katalog(pfad: v + "/k.sqlite")
            k.sidecarsAn = false
            try await k.einlesen(Katalog.quellen(aus: [m]))
            let t = try k.titelSuchen(suche: "blade", status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            let nummern = try t.map { try #require(Zugang.nummer($0.id, praefix: "tit-")) }.sorted()
            #expect(nummern.count == 2)
            for n in nummern {
                _ = try k.identitaetAendern(n, IdentitaetAenderung(tmdbId: .setzen(78)), wennGleich: nil, von: "test", jetzt: 1)
            }
            #expect(try k.gleicheFilmeVorschlaege().map(\.titel.count) == [2])
            #expect(try k.gleicheFilmeVorschlaege().first?.tmdbId == 78)
            // getrennt: kein Vorschlag mehr, auch nach Bestaetigung und Einlesen getrennt
            guard case .getrennt = try k.gleicheFilmeEntscheiden(nummern, zusammenlegen: false) else { Issue.record("nicht getrennt"); return }
            #expect(try k.gleicheFilmeVorschlaege().isEmpty)
            _ = try k.identitaetAendern(nummern[0], IdentitaetAenderung(status: .bestaetigt), wennGleich: nil, von: "test", jetzt: 2)
            #expect(try await k.einlesen(Katalog.quellen(aus: [m])).zusammengefuehrt == 0)
            // zusammenlegen: der bestaetigte bleibt, mit beiden Fassungen
            guard case let .zusammengelegt(bleibt, weg) = try k.gleicheFilmeEntscheiden(nummern, zusammenlegen: true) else {
                Issue.record("nicht zusammengelegt"); return
            }
            #expect(bleibt == nummern[0] && weg == [nummern[1]])
            #expect(try k.fassungen(titel: bleibt, erreichbar: [:])?.count == 2)
            #expect(try k.identitaet(nummern[1]) == nil)
            // Arrival mit anderem Jahr: widerspricht sich
            let arrival = try #require(try k.titelSuchen(suche: "arrival", status: [], art: nil, serie: nil, limit: 1, ab: 0, erreichbar: [:]).eintraege.first)
            let a = try #require(Zugang.nummer(arrival.id, praefix: "tit-"))
            guard case .nichtVertraeglich = try k.gleicheFilmeEntscheiden([bleibt, a], zusammenlegen: true) else {
                Issue.record("Jahre 1982 und 2016 zusammengelegt"); return
            }
            guard case .nichtGefunden = try k.gleicheFilmeEntscheiden([bleibt, 9999], zusammenlegen: true) else {
                Issue.record("9999 gefunden"); return
            }
        }
    }

    @Test func ueberHTTP() async throws {
        try await HTTPTests.mitServer(quelle: { q in
            try schreibe(q + "/Blade Runner (1982).mkv", [1])
            try schreibe(q + "/Blade Runner Final Cut (1982).mkv", [2])
        }) { u in
            let k = u.dienste.katalog
            let t = try k.titelSuchen(suche: "blade", status: [], art: nil, serie: nil, limit: 10, ab: 0, erreichbar: [:]).eintraege
            for n in try t.map({ try #require(Zugang.nummer($0.id, praefix: "tit-")) }) {
                _ = try k.identitaetAendern(n, IdentitaetAenderung(tmdbId: .setzen(78)), wennGleich: nil, von: "test", jetzt: 1)
            }
            func liste(_ q: String = "") async throws -> Pruefliste {
                try Protokoll.decoder.decode(Pruefliste.self, from: Data(try await HTTPTests.curl(u, "/api/v1/pruefen" + q).koerper))
            }
            func post(_ text: String) async throws -> HTTPTests.Antwort {
                try await HTTPTests.curl(u, "/api/v1/pruefen/gleiche-filme", ["-X", "POST", "-H", "content-type: application/json", "--data-binary", text])
            }
            let g = try #require(try await liste().gleicheFilme?.first)
            #expect(g.tmdbId == 78 && g.titel.count == 2 && g.grund.contains("78"))
            #expect(try await liste("?titel=\(g.titel[1].id)").gleicheFilme?.count == 1)
            #expect(try await liste("?titel=tit-999").gleicheFilme?.isEmpty == true)
            let ids = g.titel.map { "\"\($0.id)\"" }.joined(separator: ",")
            #expect(try await post(#"{"titel": [\#(ids)], "entscheidung": "vielleicht"}"#).status == 400)
            #expect(try await post(#"{"titel": ["\#(g.titel[0].id)"], "entscheidung": "getrennt"}"#).status == 400)
            #expect(try await post(#"{"titel": ["\#(g.titel[0].id)", "tit-999"], "entscheidung": "getrennt"}"#).status == 404)
            #expect(try await HTTPTests.curl(u, "/api/v1/pruefen/gleiche-filme").status == 405)
            #expect(try await post(#"{"titel": [\#(ids)], "entscheidung": "getrennt"}"#).status == 200)
            #expect(try await liste().gleicheFilme?.isEmpty == true)
            let z = try await post(#"{"titel": [\#(ids)], "entscheidung": "zusammenlegen"}"#)
            #expect(z.status == 200)
            let e = try Protokoll.decoder.decode(GleicheFilmeErgebnis.self, from: Data(z.koerper))
            #expect(e.bleibt == g.titel[0].id && e.entfernt == [g.titel[1].id])
            #expect(try await HTTPTests.curl(u, "/api/v1/titel/\(g.titel[1].id)").status == 404)
        }
    }
}
