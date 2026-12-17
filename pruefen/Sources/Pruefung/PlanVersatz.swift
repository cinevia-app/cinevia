import FilmhortProtokoll
import Foundation

/// S46: Ton- und Untertitel-Versatz je Fassung (`GET`/`PUT /dateien/{id}/versatz`). Setzt einen Wert,
/// liest ihn zurueck, prueft die Grenze und stellt den Wert von vorher wieder her (nur
/// `geaendert_am` und `geraet_id` bleiben neu).
extension Pruefung {
    func s46() async throws {
        let t = try token(), id = try await datei()
        let pfad = "/dateien/\(id)/versatz"
        let a = try await klient.anfrage("GET", pfad, token: t)
        if a.status == 404, (try? Protokoll.decoder.decode(Fehler.self, from: a.daten))?.detailCode == "pfad_unbekannt" {
            throw Ueberspringen(grund: "Server kennt /dateien/{id}/versatz nicht")
        }
        guard pruefe(a.status == 200, "GET \(pfad): Status \(a.status) statt 200") else { return }
        json(a, "GET \(pfad)")
        let alt = try dekodiere(Versatz.self, a, "GET \(pfad)")
        let g = Versatz.grenzeMs
        pruefe(alt.dateiId == id, "datei_id \(alt.dateiId) statt \(id)")
        pruefe((-g...g).contains(alt.tonMs) && (-g...g).contains(alt.untertitelMs), "Versatz ausserhalb von -\(g) bis \(g): \(alt.tonMs), \(alt.untertitelMs)")
        if alt.geaendertAm == nil { pruefe(alt.tonMs == 0 && alt.untertitelMs == 0, "nie gesetzt, aber \(alt.tonMs)/\(alt.untertitelMs)") }

        // nur ton_ms: untertitel_ms bleibt
        let neu = alt.tonMs == -40 ? 40 : -40
        let b = try await klient.anfrage("PUT", pfad, json: Data(#"{"ton_ms": \#(neu)}"#.utf8), token: t)
        if b.status == 403 { throw Ueberspringen(grund: "Token ohne Recht abspielen") }
        guard pruefe(b.status == 200, "PUT \(pfad): Status \(b.status) statt 200") else { return }
        let gesetzt = try dekodiere(Versatz.self, b, "PUT \(pfad)")
        pruefe(gesetzt.tonMs == neu && gesetzt.untertitelMs == alt.untertitelMs,
               "PUT ton_ms \(neu): Antwort \(gesetzt.tonMs)/\(gesetzt.untertitelMs) statt \(neu)/\(alt.untertitelMs) (fehlendes Feld behaelt den Wert)")
        pruefe(gesetzt.geaendertAm != nil, "PUT: geaendert_am fehlt")
        let c = try await klient.anfrage("GET", pfad, token: t)
        if let gelesen = try? Protokoll.decoder.decode(Versatz.self, from: c.daten) {
            pruefe(gelesen == gesetzt, "GET nach PUT: \(gelesen.tonMs)/\(gelesen.untertitelMs) statt \(gesetzt.tonMs)/\(gesetzt.untertitelMs)")
        } else { pruefe(false, "GET nach PUT: Status \(c.status), kein Versatz") }
        // Grenze: 5001 gibt 400 feld_ungueltig, der Wert bleibt
        let d = try await klient.anfrage("PUT", pfad, json: Data(#"{"untertitel_ms": \#(g + 1)}"#.utf8), token: t)
        let f = try? Protokoll.decoder.decode(Fehler.self, from: d.daten)
        pruefe(d.status == 400 && f?.code == .ungueltigeAnfrage, "PUT untertitel_ms \(g + 1): Status \(d.status) statt 400 ungueltige_anfrage")
        pruefe(f?.detailCode == "feld_ungueltig" && f?.detailWerte?["feld"] == .text("untertitel_ms"),
               "PUT untertitel_ms \(g + 1): detail_code \(f?.detailCode ?? "-") statt feld_ungueltig mit feld untertitel_ms")
        // zurueck
        let z = try await klient.anfrage("PUT", pfad, json: Data(#"{"ton_ms": \#(alt.tonMs), "untertitel_ms": \#(alt.untertitelMs)}"#.utf8), token: t)
        if pruefe(z.status == 200, "PUT zum Wiederherstellen: Status \(z.status)") {
            k.hinweise.append("S46: Versatz von \(id) wiederhergestellt (\(alt.tonMs)/\(alt.untertitelMs) ms)")
        }
    }
}
