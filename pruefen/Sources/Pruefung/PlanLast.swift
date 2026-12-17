import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Pruefung {
    /// S55 (Server-Sitzung 17): Anfragegrenze und Last. Schnelle Anfragen `GET /titel?limit=1` mit
    /// demselben Token, bis `429` kommt (hoechstens 200): dann `zu_viele_anfragen` mit `Retry-After`
    /// in Sekunden, ein Stream laeuft trotzdem, nach dem Warten geht es wieder. Ohne Grenze nur ein
    /// Hinweis (sie ist erlaubt, nicht verlangt). `GET /server` mit `last`, wenn vorhanden.
    func s55() async throws {
        let t = try token()
        // Last
        let s = try await klient.anfrage("GET", "/server", wiederholen: false)
        if s.status == 200, let a = try? Protokoll.decoder.decode(ServerAuskunft.self, from: s.daten) {
            if let l = a.last {
                if let la = l.loadavg { pruefe(la.count == 3 && la.allSatisfy { $0 >= 0 }, "GET /server: last.loadavg \(la) (drei Werte ab 0)") }
                if let w = l.iowaitProzent { pruefe((0...100).contains(w), "GET /server: last.iowait_prozent \(w) ausserhalb 0 bis 100") }
                if let m = l.katalogMs { pruefe(m >= 0, "GET /server: last.katalog_ms \(m) negativ") }
                k.hinweise.append("S55: last loadavg \(l.loadavg.map { "\($0)" } ?? "-"), kerne \(l.kerne.map(String.init) ?? "-"), iowait \(l.iowaitProzent.map { "\($0) %" } ?? "-"), katalog \(l.katalogMs.map { "\($0) ms" } ?? "-"), stream \(l.streamLaeuft.map { $0 ? "laeuft" : "keiner" } ?? "-")")
            } else {
                k.hinweise.append("S55: GET /server ohne last")
            }
        }

        // Grenze: 20 parallel je Runde, bis 429 oder 200 Anfragen
        let start = Date()
        var gesendet = 0
        var abgewiesen: Antwort?
        while gesendet < 200, abgewiesen == nil {
            let runde = await withTaskGroup(of: Antwort?.self) { g -> [Antwort] in
                for _ in 0..<20 { g.addTask { try? await self.klient.anfrage("GET", "/titel?limit=1", token: t, wiederholen: false) } }
                var r: [Antwort] = []
                for await a in g { if let a { r.append(a) } }
                return r
            }
            gesendet += 20
            let fremd = runde.filter { $0.status != 200 && $0.status != 429 }
            guard pruefe(fremd.isEmpty, "GET /titel?limit=1 unter Last: Status \(Set(fremd.map(\.status)).sorted())") else { return }
            abgewiesen = runde.first { $0.status == 429 }
        }
        let dauer = Date().timeIntervalSince(start)
        guard let a = abgewiesen else {
            k.hinweise.append("S55: keine Anfragegrenze (\(gesendet) Anfragen in \(String(format: "%.1f", dauer)) s ohne 429)")
            return
        }
        problem(a, 429, "zu_viele_anfragen", "GET /titel?limit=1 nach \(gesendet) schnellen Anfragen")
        let warten = Int(a.kopfzeile("retry-after") ?? "")
        pruefe((warten ?? 0) >= 1, "429 ohne Retry-After in ganzen Sekunden (\(a.kopfzeile("retry-after") ?? "fehlt"))")
        if let f = try? Protokoll.decoder.decode(Fehler.self, from: a.daten), f.detailCode != "anfragegrenze" {
            k.hinweise.append("S55: 429 mit detail_code \(f.detailCode ?? "ohne") (Referenz-Server: anfragegrenze)")
        }
        // Medien zaehlen nicht: ein Stream mitten in der Sperre
        if let d = try? await datei() {
            let st = try await klient.anfrage("GET", "/dateien/\(d)/stream", kopf: ["Range": "bytes=0-0"], token: t, hoechstens: 1, wiederholen: false)
            if st.status == 403 {
                k.hinweise.append("S55: Stream ohne Recht abspielen nicht pruefbar")
            } else {
                pruefe(st.status == 206 || st.status == 200, "GET /dateien/\(d)/stream waehrend der Anfragegrenze: Status \(st.status) (Medien sollen nicht zaehlen)")
            }
        }
        // Mit verwalten: eine Audit-Zeile
        if let ich = try? Protokoll.decoder.decode(Ich.self, from: try await klient.anfrage("GET", "/ich", token: t).daten), ich.rechte.contains(.verwalten) {
            let au = try await klient.anfrage("GET", "/audit?limit=50", token: t)
            if au.status == 200 {
                let text = String(decoding: au.daten, as: UTF8.self)
                pruefe(text.contains("\"anfragegrenze\""), "GET /audit: keine Zeile anfragegrenze nach der Ueberschreitung")
            }
        }
        // Nach Retry-After wieder frei
        try? await Task.sleep(for: .seconds(Double(min(10, warten ?? 1)) + 0.3))
        let danach = try await klient.anfrage("GET", "/titel?limit=1", token: t, wiederholen: false)
        pruefe(danach.status == 200, "GET /titel?limit=1 nach Retry-After \(warten ?? 0) s: Status \(danach.status) statt 200")
        k.hinweise.append("S55: 429 nach \(gesendet) Anfragen in \(String(format: "%.1f", dauer)) s, Retry-After \(warten.map(String.init) ?? "-")")
    }
}
