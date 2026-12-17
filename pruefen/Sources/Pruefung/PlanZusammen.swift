import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S66 (Server-Sitzung 33, Auftrag 27 Punkt 3), nur lesend:
    /// - Suche zusammengeschrieben: ein Film aus `GET /titel` mit mindestens zwei Woertern; alle Woerter ohne
    ///   Leerzeichen treffen ihn als `titel`, die ersten beiden zusammen mit dem Rest als Anfang (`titel` oder
    ///   `titel_anfang`, bei zwei Woertern `titel`). Ohne passenden Film uebersprungen.
    /// - Umwandler ohne Werkzeug: `GET /auftraege/uebersicht` nennt in `umwandler` je Eintrag `name`,
    ///   lesbares `zuletzt` (nicht aelter als 15 Minuten) und `arten`; hat einer `fehlt` und leere `arten` (kann
    ///   gar nichts), ist `GET /gesundheit` `eingeschraenkt` mit `umwandler_ohne_werkzeug`, sonst fehlt der Grund.
    ///   `fehlt` mit `arten` (nur ein optionales Werkzeug wie tesseract fehlt, Server-Sitzung 34) ist kein Grund.
    ///   Aeltere Server ohne das Feld: nur der Hinweis.
    func s66() async throws {
        let t = try token()
        // Suche ohne Leerzeichen
        let a = try await klient.anfrage("GET", "/titel?limit=200", token: t)
        guard pruefe(a.status == 200, "GET /titel: \(a.status)") else { return }
        let alle = try dekodiere(Suchergebnis.self, a, "GET /titel").eintraege
        func woerter(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        func ascii(_ w: String) -> Bool { w.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)) } }
        var notiz: [String] = []
        if let film = alle.first(where: { e in e.art == .film && woerter(e.titel).count >= 2 && woerter(e.titel).allSatisfy(ascii) }) {
            let w = woerter(film.titel).map { $0.lowercased() }
            func suche(_ text: String) async throws -> TrefferGrund? {
                let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
                let r = try await klient.anfrage("GET", "/titel?suche=\(q)&limit=200", token: t)
                guard pruefe(r.status == 200, "suche=\(text): \(r.status)") else { return nil }
                return try dekodiere(Suchergebnis.self, r, "GET /titel?suche").eintraege.first { $0.id == film.id }?.trefferGrund
            }
            let ganz = w.joined()
            let g1 = try await suche(ganz)
            pruefe(g1 == .titel, "suche=\(ganz): \(g1?.rawValue ?? "fehlt") statt titel fuer \(film.id) \"\(film.titel)\"")
            let halb = w.prefix(2).joined() + (w.count > 2 ? " " + w.dropFirst(2).joined(separator: " ") : "")
            let g2 = try await suche(halb)
            pruefe(g2 == .titel || g2 == .titelAnfang, "suche=\(halb): \(g2?.rawValue ?? "fehlt") statt titel oder titel_anfang")
            notiz.append("\(film.id) \"\(film.titel)\": \(ganz) \(g1?.rawValue ?? "-"), \(halb) \(g2?.rawValue ?? "-")")
        } else {
            notiz.append("kein Film mit zwei Woertern aus Buchstaben und Ziffern unter \(alle.count) Titeln")
        }
        // Umwandler in der Uebersicht und in /gesundheit
        let u = try await klient.anfrage("GET", "/auftraege/uebersicht", token: t)
        guard pruefe(u.status == 200, "GET /auftraege/uebersicht: \(u.status)") else { return }
        let ue = try dekodiere(Auftragsuebersicht.self, u, "GET /auftraege/uebersicht")
        let g = try dekodiere(Gesundheit.self, try await klient.anfrage("GET", "/gesundheit"), "GET /gesundheit")
        let ohneWerkzeug = g.gruende?.contains(.umwandlerOhneWerkzeug) == true
        if let liste = ue.umwandler {
            for w in liste {
                pruefe(!w.name.isEmpty, "umwandler: Eintrag ohne name")
                if let z = try? Date(w.zuletzt, strategy: .iso8601) {
                    pruefe(Date().timeIntervalSince(z) < 15 * 60 + 120, "umwandler \(w.name): zuletzt \(w.zuletzt) aelter als 15 Minuten")
                } else {
                    pruefe(false, "umwandler \(w.name): zuletzt \(w.zuletzt) unlesbar")
                }
            }
            let fehlt = liste.contains { !($0.fehlt ?? []).isEmpty && $0.arten.isEmpty }
            pruefe(fehlt == ohneWerkzeug, "uebersicht: Umwandler ohne Werkzeug \(fehlt), /gesundheit nennt umwandler_ohne_werkzeug \(ohneWerkzeug)")
            notiz.append("Umwandler: " + liste.map { "\($0.name) " + $0.arten.map(\.rawValue).joined(separator: ",") + (($0.fehlt ?? []).isEmpty ? "" : " fehlt " + ($0.fehlt ?? []).joined(separator: ",")) }.joined(separator: "; "))
        } else {
            pruefe(!ohneWerkzeug, "/gesundheit nennt umwandler_ohne_werkzeug, die Uebersicht keinen Umwandler")
            notiz.append("Uebersicht ohne umwandler (keiner gemeldet oder Server aelter als Sitzung 33)")
        }
        notiz.append("gesundheit \(g.status)\(g.gruende.map { " " + $0.map(\.rawValue).joined(separator: ",") } ?? "")")
        k.hinweise.append("S66: " + notiz.joined(separator: "; "))
    }
}
