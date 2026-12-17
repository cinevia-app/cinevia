import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Pruefung {
    /// S60 (Server-Sitzung 24): `GET /gesundheit` ohne Token mit genau Status, Version, Laufzeit und
    /// `katalog_bereit` (keine Katalogdaten); `GET /metrics` ohne Token 401, mit dem Pruef-Token 403
    /// (ohne Recht `messen`) oder 200 im Prometheus-Textformat. Liest nur.
    func s60() async throws {
        let g = try await klient.anfrage("GET", "/gesundheit")
        if g.status == 404 { throw Ueberspringen(grund: "Server kennt /gesundheit nicht (404)") }
        guard pruefe(g.status == 200, "GET /gesundheit ohne Token: Status \(g.status) statt 200") else { return }
        json(g, "GET /gesundheit")
        let x = try dekodiere(Gesundheit.self, g, "GET /gesundheit")
        pruefe(x.status == "ok" || (x.status == "eingeschraenkt" && !(x.gruende ?? []).isEmpty),
               "GET /gesundheit: status \(x.status) statt ok (oder eingeschraenkt mit gruende)")
        if let gr = x.gruende, !gr.isEmpty { k.hinweise.append("S60: eingeschraenkt: \(gr.map(\.rawValue).joined(separator: ", "))") }
        pruefe(x.laufzeitSekunden >= 0, "GET /gesundheit: laufzeit_sekunden negativ")
        let felder = Set(((try? JSONSerialization.jsonObject(with: g.daten)) as? [String: Any])?.keys.map { $0 } ?? [])
        // dazu die beschriebenen Felder aus spaeteren Sitzungen: aktualisierung_verfuegbar (32), sicherung_geprueft (44, ohne Pfade und Zahlen)
        let erlaubt: Set<String> = ["status", "version", "laufzeit_sekunden", "katalog_bereit", "einrichtung", "gruende",
                                    "aktualisierung_verfuegbar", "sicherung_geprueft"]
        pruefe(felder.isSubset(of: erlaubt), "GET /gesundheit ohne Token nennt mehr als Status, Version und Laufzeit: \(felder.subtracting(erlaubt).sorted().joined(separator: ", "))")
        if let s = try? Protokoll.decoder.decode(ServerAuskunft.self, from: try await klient.anfrage("GET", "/server").daten).software?.version {
            pruefe(s == x.version, "GET /gesundheit: version \(x.version), /server nennt \(s)")
        }

        let ohne = try await klient.anfrage("GET", "/metrics")
        if ohne.status == 404 {
            k.hinweise.append("S60: \(x.version), \(x.laufzeitSekunden) s, Katalog \(x.katalogBereit ? "bereit" : "noch nicht eingelesen"); /metrics fehlt (404)")
            return
        }
        problem(ohne, 401, "nicht_angemeldet", "GET /metrics ohne Token")
        let m = try await klient.anfrage("GET", "/metrics", token: try token())
        var stand = "Pruef-Token ohne messen (403)"
        if m.status == 200 {
            pruefe(m.inhaltstyp == "text/plain", "GET /metrics: Content-Type \(m.kopfzeile("content-type") ?? "fehlt") statt text/plain")
            var werte: [String: String] = [:], falsch: [String] = []
            for zeile in m.text.split(separator: "\n") where !zeile.hasPrefix("#") {
                guard let leer = zeile.lastIndex(of: " "), Double(zeile[zeile.index(after: leer)...]) != nil,
                      zeile.first.map({ $0.isLetter || $0 == "_" }) == true else { falsch.append(String(zeile.prefix(80))); continue }
                werte[String(zeile[..<leer])] = String(zeile[zeile.index(after: leer)...])
            }
            pruefe(falsch.isEmpty, "GET /metrics: \(falsch.count) Zeilen nicht im Textformat (\(falsch.prefix(2).joined(separator: " | ")))")
            pruefe(werte.keys.contains { $0.hasPrefix("filmhort_info{") }, "GET /metrics: filmhort_info fehlt")
            stand = "\(werte.count) Werte, Titel \(werte["filmhort_katalog_titel"] ?? "-"), Streams \(werte["filmhort_streams_laufend"] ?? "-"), RSS \(werte["filmhort_speicher_rss_bytes"].flatMap { Double($0) }.map { "\(Int($0 / 1_000_000)) MB" } ?? "-")"
        } else {
            problem(m, 403, "recht_fehlt", "GET /metrics mit dem Pruef-Token (ohne messen)")
        }
        k.hinweise.append("S60: \(x.version), \(x.laufzeitSekunden) s, Katalog \(x.katalogBereit ? "bereit" : "noch nicht eingelesen"); /metrics: \(stand)")
    }
}
