import FilmhortProtokoll
import Foundation
import Testing
@testable import filmhort_server

private typealias H = HTTPTests

private func json(_ u: H.Umgebung, _ methode: String, _ pfad: String, _ text: String, token: String? = nil) async throws -> H.Antwort {
    var a = ["-X", methode, "-H", "content-type: application/json", "--data-binary", text]
    if let t = token { a += ["-H", "Authorization: Bearer \(t)"] }
    return try await H.curl(u, pfad, a, anmelden: token == nil)
}

/// Auftrag 14 Schritt 3: `GET /auftraege?status=fehler` mit `meldung_code`, `POST /auftraege/{id}/wiederholen`.
@Suite("Auftraege wiederholen", .serialized, .timeLimit(.minutes(3)))
struct AuftragWiederholenTests {
    @Test func wiederholenNachAbbruchUndFehler() async throws {
        try await H.mitServer { u in
            let dat = try #require(u.ids["klein.mkv"])
            // Technik wie bei einem 25-fps-Film (die Attrappe hat keine lesbare)
            let technik = #"{"container":"mkv","video":{"codec":"h264","breite":320,"hoehe":240,"bildrate":25,"hdr":["sdr"]},"audio":[],"untertitel":[],"dauer":10}"#
            let k = u.dienste.katalog
            try k.db.ausfuehren("UPDATE fassung SET technik = '\(technik)' WHERE id = \(try #require(Zugang.nummer(dat, praefix: "dat-")))")
            k.vergessen()

            let a = try await json(u, "POST", "/api/v1/auftraege", #"{"art": "glaetten", "datei_id": "\#(dat)", "parameter": {"bildrate": 50}}"#)
            #expect(a.status == 201, "\(u.mitschrift.alle.suffix(3))")
            let erst = try Protokoll.decoder.decode(Auftrag.self, from: Data(a.koerper))
            // offen: nicht wiederholbar
            let offen = try await json(u, "POST", "/api/v1/auftraege/\(erst.id)/wiederholen", "")
            #expect(offen.status == 409 && String(decoding: offen.koerper, as: UTF8.self).contains("auftrag_nicht_wiederholbar"))
            #expect(try await json(u, "DELETE", "/api/v1/auftraege/\(erst.id)", "").status == 200)

            // ohne pflegen: 403; unbekannt: 404
            let (_, lesen) = try u.dienste.zugang.anlegen(name: "Nur lesen", rechte: [.lesen], jetzt: Posix.jetzt)
            #expect(try await json(u, "POST", "/api/v1/auftraege/\(erst.id)/wiederholen", "", token: lesen).status == 403)
            #expect(try await json(u, "POST", "/api/v1/auftraege/auf-99999/wiederholen", "").status == 404)
            #expect(try await json(u, "GET", "/api/v1/auftraege/\(erst.id)/wiederholen", "").status == 405)

            // abgebrochen: neu angelegt, gleiche Anlage, Location auf den neuen
            let w = try await json(u, "POST", "/api/v1/auftraege/\(erst.id)/wiederholen", "")
            #expect(w.status == 201)
            let neu = try Protokoll.decoder.decode(Auftrag.self, from: Data(w.koerper))
            #expect(neu.id != erst.id && neu.status == .wartet && neu.art == .glaetten && neu.dateiId == dat)
            #expect(neu.parameter?["bildrate"] == 50 && neu.ziel == erst.ziel && w.kopf["location"] == "/api/v1/auftraege/\(neu.id)")
            // noch einmal: der gleiche ist schon offen, 200 mit ihm
            let nochmal = try await json(u, "POST", "/api/v1/auftraege/\(erst.id)/wiederholen", "")
            #expect(try nochmal.status == 200 && (try Protokoll.decoder.decode(Auftrag.self, from: Data(nochmal.koerper)).id) == neu.id)

            // fehler mit Code: in der Liste mit meldung_code, wiederholbar
            let n = try #require(Zugang.nummer(neu.id, praefix: "auf-"))
            try k.db.ausfuehren("UPDATE auftrag SET status = 'fehler', meldung = 'Platz knapp', meldung_code = 'platz_knapp', beendet = 1 WHERE id = \(n)")
            let liste = try await H.curl(u, "/api/v1/auftraege?status=fehler")
            let fehler = try Protokoll.decoder.decode(Liste<Auftrag>.self, from: Data(liste.koerper)).eintraege
            #expect(fehler.map(\.id) == [neu.id] && fehler.first?.meldungCode == "platz_knapp")
            #expect(String(decoding: liste.koerper, as: UTF8.self).contains(#""meldung_code":"platz_knapp""#))
            let dritter = try await json(u, "POST", "/api/v1/auftraege/\(neu.id)/wiederholen", "")
            #expect(dritter.status == 201)

            // fertig: nicht wiederholbar
            try k.db.ausfuehren("UPDATE auftrag SET status = 'fertig', beendet = 1 WHERE id = \(n)")
            #expect(try await json(u, "POST", "/api/v1/auftraege/\(neu.id)/wiederholen", "").status == 409)

            let audit = u.dienste.audit.eintraege(limit: 50).filter { $0.art == "auftrag_wiederholt" }
            #expect(audit.count == 3 && audit.contains { $0.ziel == erst.id && $0.text == "neu als \(neu.id)" })
        }
    }
}
