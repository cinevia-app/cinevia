import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S73 (Server-Sitzung 41): Dateien in Bewegung. Nur lokal, mit `--bewegen ORDNER` (ein Ordner in einer Quelle
    /// des Servers, in dem die Pruefung einen eigenen Unterordner anlegen, darin umbenennen und loeschen darf),
    /// `--testmedien` und `--scannen`. Ablauf: ein Testmedium hineinkopieren und den Unterordner scannen; Stream
    /// und HLS gehen; Fortschritt und Merkliste setzen. Dann umbenennen: sofort `503 datei_in_bewegung` mit
    /// `Retry-After` (Stream, HLS, Kapitel); nach dem Scan dieselbe `dat-` am neuen Pfad, derselbe Titel mit
    /// Fortschritt und Merkliste. Dann loeschen: wieder 503, nach dem Scan 404. Am Ende raeumt die Pruefung
    /// ihren Unterordner weg und scannt noch einmal; am Pi nie (dort gibt es kein `--bewegen`).
    func s73() async throws {
        guard let ordner = einstellungen.bewegen else {
            throw Ueberspringen(grund: "ohne --bewegen ORDNER (Ordner in einer Quelle, in dem die Pruefung Dateien anlegen, umbenennen und loeschen darf)")
        }
        guard let medien = einstellungen.testmedien else { throw Ueberspringen(grund: "ohne --testmedien (Medium zum Kopieren)") }
        guard einstellungen.scannen else { throw Ueberspringen(grund: "ohne --scannen (der Unterordner muss eingelesen werden)") }
        let t = try token()
        let quellen = try dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege
        func echt(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        let voll = echt(ordner)
        guard let q = quellen.first(where: { q in q.wurzel.map { voll == echt($0) || voll.hasPrefix(echt($0) + "/") } ?? false }),
              let wurzel = q.wurzel.map(echt) else {
            throw Ueberspringen(grund: "\(voll) liegt in keiner Quelle des Servers (\(quellen.compactMap(\.wurzel).joined(separator: ", ")))")
        }
        let medium = medien + "/h264-1080p23976-sdr.mkv"
        guard FileManager.default.fileExists(atPath: medium) else { throw Ueberspringen(grund: "\(medium) fehlt (pruefen/testmedien.sh)") }

        let fm = FileManager.default
        let unter = "s73-" + UUID().uuidString.prefix(8).lowercased()
        let dir = voll + "/" + unter
        let rel = String(dir.dropFirst(wurzel.count + 1))
        let a = dir + "/S73 Bewegung (2026).mkv", b = dir + "/S73 Bewegung umbenannt (2026).mkv"
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        try fm.copyItem(atPath: medium, toPath: a)

        func scan(_ pfad: String? = nil) async throws {
            let pfad = pfad ?? rel
            let json = try JSONSerialization.data(withJSONObject: pfad.isEmpty ? [:] : ["pfad": pfad])
            let s = try await klient.anfrage("POST", "/quellen/\(q.id)/scannen", json: json, token: t)
            guard s.status == 202 else { throw Abbruch(grund: "POST /quellen/\(q.id)/scannen: Status \(s.status)") }
            let f = try await warteAufScan(try dekodiere(Auftrag.self, s, "scannen").id, t)
            guard f.status == .fertig else { throw Abbruch(grund: "Scan: \(f.status.rawValue) \(f.meldung ?? "")") }
        }
        func dateiId(_ name: String) async throws -> String? {
            let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?pfad=\(rel.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? rel)&limit=500", token: t)
            let l = try dekodiere(Quelleninhalt.self, a, "GET /quellen/{id}/inhalt")
            return l.eintraege.first { $0.pfad.hasSuffix("/" + name) }?.dateiIds?.first
        }
        /// Erwartet 503 datei_in_bewegung mit Retry-After; gibt Retry-After zurueck.
        func inBewegung(_ pfad: String, _ was: String) async throws -> Int? {
            let r = try await klient.anfrage("GET", pfad, kopf: ["Range": "bytes=0-1023"], token: t)
            guard pruefe(r.status == 503, "\(was): Status \(r.status) statt 503") else { return nil }
            let f = try dekodiere(Fehler.self, r, was)
            pruefe(f.code.rawValue == "datei_in_bewegung" && f.detailCode == "datei_in_bewegung", "\(was): code \(f.code.rawValue), detail_code \(f.detailCode ?? "-")")
            let s = Int(r.kopfzeile("retry-after") ?? "")
            pruefe((s ?? 0) >= 1, "\(was): Retry-After \(r.kopfzeile("retry-after") ?? "fehlt")")
            return s
        }

        // 1. Einlesen, abspielbar, Fortschritt und Merkliste
        try await scan()
        guard let id = try await dateiId("S73 Bewegung (2026).mkv") else { throw Abbruch(grund: "kopierte Datei nach dem Scan nicht im Quelleninhalt") }
        let datei = try dekodiere(Datei.self, try await klient.anfrage("GET", "/dateien/\(id)", token: t), "GET /dateien/{id}")
        let titelId = datei.titelId
        let r0 = try await klient.anfrage("GET", "/dateien/\(id)/stream", kopf: ["Range": "bytes=0-1023"], token: t)
        pruefe(r0.status == 206 && r0.daten.count == 1024, "Stream vor der Bewegung: Status \(r0.status), \(r0.daten.count) Bytes")
        let hls = "/dateien/\(id)/hls/master.m3u8"
        let h0 = try await klient.anfrage("GET", hls, token: t)
        pruefe(h0.status == 200, "HLS vor der Bewegung: Status \(h0.status)")
        let fort = try JSONSerialization.data(withJSONObject: ["position": 42.5, "datei_id": id, "geaendert_am": ISO8601DateFormatter().string(from: Date())] as [String: Any])
        let fp = try await klient.anfrage("PUT", "/fortschritt/\(titelId)", json: fort, token: t)
        pruefe((200..<300).contains(fp.status), "PUT /fortschritt: Status \(fp.status)")
        let ml = try await klient.anfrage("PUT", "/listen/merkliste/\(titelId)", token: t)
        pruefe((200..<300).contains(ml.status), "PUT /listen/merkliste: Status \(ml.status)")

        // 2. Umbenennen: 503 bis zum Einlesen, danach dieselbe Kennung
        try fm.moveItem(atPath: a, toPath: b)
        let retry = try await inBewegung("/dateien/\(id)/stream", "Stream nach dem Umbenennen")
        _ = try await inBewegung(hls, "HLS nach dem Umbenennen")
        _ = try await inBewegung("/dateien/\(id)/kapitel", "Kapitel nach dem Umbenennen")
        try await scan()
        let neu = try await dateiId("S73 Bewegung umbenannt (2026).mkv")
        pruefe(neu == id, "nach dem Scan: \(neu ?? "keine Kennung") statt \(id) (Umzug)")
        let r1 = try await klient.anfrage("GET", "/dateien/\(id)/stream", kopf: ["Range": "bytes=0-1023"], token: t)
        pruefe(r1.status == 206 && r1.daten == r0.daten, "Stream nach dem Umzug: Status \(r1.status)")
        pruefe(try await klient.anfrage("GET", hls, token: t).status == 200, "HLS nach dem Umzug")
        let d1 = try dekodiere(Datei.self, try await klient.anfrage("GET", "/dateien/\(id)", token: t), "GET /dateien/{id}")
        pruefe(d1.titelId == titelId, "Titel nach dem Umzug \(d1.titelId) statt \(titelId)")
        let f1 = try await klient.anfrage("GET", "/fortschritt/\(titelId)", token: t)
        let pos = (try? JSONSerialization.jsonObject(with: f1.daten) as? [String: Any])?["position"] as? Double
        pruefe(f1.status == 200 && pos == 42.5, "Fortschritt nach dem Umzug: Status \(f1.status), Position \(pos.map { "\($0)" } ?? "-")")
        let liste = try dekodiere(Titel.self, try await klient.anfrage("GET", "/titel/\(titelId)", token: t), "GET /titel/{id}")
        pruefe(liste.gemerkt == true, "Merkliste nach dem Umzug: gemerkt \(liste.gemerkt.map { "\($0)" } ?? "-")")

        // 3. Loeschen: 503, nach dem Scan 404
        try fm.removeItem(atPath: b)
        _ = try await inBewegung("/dateien/\(id)/stream", "Stream nach dem Loeschen")
        try await scan()
        let r2 = try await klient.anfrage("GET", "/dateien/\(id)/stream", kopf: ["Range": "bytes=0-1023"], token: t)
        pruefe(r2.status == 404 && r2.kopfzeile("retry-after") == nil, "Stream nach Loeschen und Scan: Status \(r2.status) statt 404")

        // Aufraeumen: Merkliste, eigener Unterordner (mit Sidecar), Scan
        _ = try await klient.anfrage("DELETE", "/listen/merkliste/\(titelId)", token: t)
        _ = try await klient.anfrage("DELETE", "/fortschritt/\(titelId)", token: t)
        try? fm.removeItem(atPath: dir)
        // Der Ordner darueber, damit das Einlesen den entfernten Unterordner sieht (ein Scan des fehlenden
        // Unterordners selbst liesse die Zeile mit `fehlt` stehen)
        try? await scan(voll == wurzel ? "" : String(voll.dropFirst(wurzel.count + 1)))
        k.hinweise.append("S73: \(q.id)/\(rel), \(id) (\(titelId)): umbenannt 503 mit Retry-After \(retry.map(String.init) ?? "-") s, nach dem Scan dieselbe Kennung mit Fortschritt und Merkliste; geloescht 503, nach dem Scan \(r2.status); Unterordner entfernt")
    }
}
