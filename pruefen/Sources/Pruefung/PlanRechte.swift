import FilmhortProtokoll
import Foundation

/// S50: Rechte-Matrix (protokoll/rechte.md). Schickt nur Anfragen, die abgewiesen werden muessen:
/// ohne Token an jede geschuetzte Operation (401) und mit `--token` an jede, deren Recht ihm fehlt
/// (403). Was durchgehen wuerde, schickt die Pruefung nicht, damit sie nichts aendert. Operationen,
/// die der Referenzserver nicht umsetzt, und Pfade, deren Recht vom Objekt abhaengt (eigenes Geraet),
/// bleiben aussen vor.
extension Pruefung {
    func s50() async throws {
        let t = try token()
        let ich = try await klient.anfrage("GET", "/ich", token: t)
        guard pruefe(ich.status == 200, "GET /ich: Status \(ich.status)") else { return }
        let o = (try? JSONSerialization.jsonObject(with: ich.daten)) as? [String: Any]
        let rechte = Set(((o?["rechte"] as? [String]) ?? []).map(Recht.init(rawValue:)))
        var ohne = 0, ohneRecht = 0
        var fehlend: [String] = []
        /// 404 `pfad_unbekannt`: der Server setzt die Operation nicht um (zaehlt nicht als Abweichung).
        func unbekannt(_ a: Antwort) -> Bool {
            a.status == 404 && (try? Protokoll.decoder.decode(Fehler.self, from: a.daten))?.detailCode == "pfad_unbekannt"
        }
        for z in Rechtematrix.zeilen {
            if case .nichtUmgesetzt = z.anmeldung { continue }
            let pfad = z.beispiel()
            let koerper = ["PUT", "POST", "PATCH"].contains(z.methode) ? Data("{}".utf8) : nil
            if z.erwartet(nil) == .status(401) {
                let a = try await klient.anfrage(z.methode, pfad, json: koerper, hoechstens: 4096)
                if unbekannt(a) { fehlend.append("\(z.methode) \(z.pfad)"); continue }
                pruefe(a.status == 401, "\(z.methode) \(pfad) ohne Token: \(a.status) statt 401")
                ohne += 1
            }
            let fehlt: Recht? = switch z.anmeldung {
            case let .recht(r): rechte.contains(r) ? nil : r
            case let .eigenesOderVerwalten(r?): rechte.contains(r) ? nil : r
            default: nil
            }
            if let fehlt {
                let a = try await klient.anfrage(z.methode, pfad, json: koerper, token: t, hoechstens: 4096)
                if unbekannt(a) { fehlend.append("\(z.methode) \(z.pfad)"); continue }
                pruefe(a.status == 403, "\(z.methode) \(pfad) ohne Recht \(fehlt.rawValue): \(a.status) statt 403")
                ohneRecht += 1
            }
        }
        k.hinweise.append("S50: \(ohne) Operationen ohne Token, \(ohneRecht) ohne das noetige Recht (Token mit \(rechte.map(\.rawValue).sorted().joined(separator: ",")))"
                          + (fehlend.isEmpty ? "" : "; nicht umgesetzt (404 pfad_unbekannt): \(fehlend.joined(separator: ", "))"))
    }
}
