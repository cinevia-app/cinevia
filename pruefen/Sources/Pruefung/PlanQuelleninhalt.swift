import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S61 (Server-Sitzung 26): `GET /quellen/{id}/inhalt` liefert die Dateien nach `pfad` sortiert, ueber
    /// Seiten mit `nach` lueckenlos, mit gueltigem `sidecar` und `verfuegbar_grund`; `?sidecar=verwaist`
    /// nennt genau die Sidecars aus `verwaiste_sidecars`. `POST /quellen/{id}/scannen` lehnt eine
    /// unbekannte Quelle (404) und einen `pfad` mit `..` (400) ab, ohne etwas anzulegen. Einen echten Scan
    /// (202, Auftrag `art: scan` bis `fertig`, Location, zweiter Scan 409 oder schon fertig) nur mit
    /// `--scannen`; am Pi wird nichts gescannt.
    func s61() async throws {
        let t = try token()
        let quellen = try dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege
        guard let erste = quellen.first(where: \.erreichbar) else { throw Ueberspringen(grund: "keine erreichbare Quelle") }
        let probe = try await klient.anfrage("GET", "/quellen/\(erste.id)/inhalt?limit=1", token: t)
        if probe.status == 405 || (probe.status == 404 && !String(decoding: probe.daten, as: UTF8.self).contains("quelle_unbekannt")) {
            throw Ueberspringen(grund: "Server kennt GET /quellen/{id}/inhalt nicht (\(probe.status))")
        }
        if probe.status == 403 { throw Ueberspringen(grund: "Token ohne verwalten (inhalt 403)") }
        var hinweise: [String] = []
        for q in quellen where q.erreichbar {
            // Alle Seiten zu je 200
            var alle: [Quelleneintrag] = []
            var nach: String?
            var seiten = 0
            repeat {
                let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?limit=200" + (nach.map { "&nach=\($0)" } ?? ""), token: t)
                guard pruefe(a.status == 200, "GET /quellen/\(q.id)/inhalt: Status \(a.status)") else { break }
                if seiten == 0 { json(a, "GET /quellen/\(q.id)/inhalt") }
                let l = try dekodiere(Quelleninhalt.self, a, "GET /quellen/\(q.id)/inhalt")
                alle += l.eintraege
                nach = l.weiter
                seiten += 1
            } while nach != nil && seiten < 100
            let pfade = alle.map(\.pfad)
            pruefe(pfade == pfade.sorted() && Set(pfade).count == pfade.count, "\(q.id): inhalt nicht nach pfad sortiert oder doppelt (ueber \(seiten) Seiten)")
            pruefe(alle.allSatisfy { Medienart.bekannt.contains($0.medienart) }, "\(q.id): unbekannte medienart")
            pruefe(alle.allSatisfy { $0.sidecar == nil || Quelleneintrag.sidecarWerte.contains($0.sidecar!) }, "\(q.id): unbekannter sidecar-Wert")
            pruefe(alle.allSatisfy { $0.verfuegbarGrund == nil || ["abbild_fehlt", "quelle_nicht_erreichbar", "wird_kopiert"].contains($0.verfuegbarGrund!) },
                   "\(q.id): unbekannter verfuegbar_grund")
            pruefe(alle.allSatisfy { $0.sidecar != "verwaist" || $0.pfad.hasSuffix(Protokoll.sidecarEndung) }, "\(q.id): verwaist an einer Datei, die keine Sidecar ist")
            pruefe(alle.allSatisfy { !$0.pfad.hasPrefix("/") && !$0.pfad.split(separator: "/").contains { $0.hasPrefix(".") && $0 != ".umwandlungen" } },
                   "\(q.id): absoluter oder versteckter Pfad im inhalt")
            let zugeordnet = alle.filter { $0.dateiIds != nil }.count
            pruefe((q.dateien ?? 0) == 0 || zugeordnet > 0, "\(q.id): \(q.dateien ?? 0) Dateien im Katalog, aber keine datei_ids im inhalt")
            // verwaist = verwaiste_sidecars der Quelle
            let v = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?sidecar=verwaist&limit=500", token: t)
            let verwaist = try dekodiere(Quelleninhalt.self, v, "inhalt?sidecar=verwaist").eintraege
            pruefe(verwaist.allSatisfy { $0.sidecar == "verwaist" }, "\(q.id): Filter sidecar=verwaist liefert andere")
            let einzeln = try dekodiere(Quelle.self, try await klient.anfrage("GET", "/quellen/\(q.id)", token: t), "GET /quellen/\(q.id)")
            if let vs = einzeln.verwaisteSidecars {
                let soll = Set(vs.map { $0.pfad + Protokoll.sidecarEndung })
                // Mit den Pfaden (Lauf 41: der Owner hatte eine Datei gerade entfernt; inhalt liest die Platte live,
                // verwaiste_sidecars stammt vom letzten Einlesen nach 60 s Ruhe)
                let ist = Set(verwaist.map(\.pfad))
                let nurInhalt = ist.subtracting(soll).sorted().prefix(3), nurQuelle = soll.subtracting(ist).sorted().prefix(3)
                pruefe(ist == soll, "\(q.id): sidecar=verwaist nennt \(verwaist.count), verwaiste_sidecars \(soll.count)"
                       + (nurInhalt.isEmpty ? "" : "; nur im inhalt: \(nurInhalt.joined(separator: ", "))")
                       + (nurQuelle.isEmpty ? "" : "; nur in verwaiste_sidecars: \(nurQuelle.joined(separator: ", "))")
                       + " (gerade entfernt oder verschoben? Einlesen erst nach 60 s Ruhe)")
            }
            let video = alle.filter { $0.medienart == .video || $0.medienart == .abbild }
            hinweise.append("\(q.id) \(alle.count) Dateien in \(seiten) Seite(n), \(video.count) Video/Abbild (\(video.filter { $0.sidecar == "fehlt" }.count) ohne Sidecar), \(zugeordnet) mit datei_ids, \(verwaist.count) verwaiste Sidecars")
        }
        problem(try await klient.anfrage("GET", "/quellen/\(erste.id)/inhalt?pfad=..", token: t), 400, "ungueltige_anfrage", "inhalt?pfad=..")
        problem(try await klient.anfrage("GET", "/quellen/\(erste.id)/inhalt?sidecar=vielleicht", token: t), 400, "ungueltige_anfrage", "inhalt?sidecar=vielleicht")
        problem(try await klient.anfrage("GET", "/quellen/qu-gibt-es-nicht/inhalt", token: t), 404, "nicht_gefunden", "GET /quellen/qu-gibt-es-nicht/inhalt")
        // Scannen: Fehlerfaelle legen nichts an
        let pfadFalsch = try JSONEncoder().encode(ScanAnfrage(pfad: "../ausserhalb"))
        let f1 = try await klient.anfrage("POST", "/quellen/qu-gibt-es-nicht/scannen", json: Data("{}".utf8), token: t)
        if f1.status == 405 { throw Ueberspringen(grund: "Server kennt POST /quellen/{id}/scannen nicht (405)") }
        problem(f1, 404, "nicht_gefunden", "POST /quellen/qu-gibt-es-nicht/scannen")
        problem(try await klient.anfrage("POST", "/quellen/\(erste.id)/scannen", json: pfadFalsch, token: t), 400, "ungueltige_anfrage", "scannen mit pfad ..")
        guard einstellungen.scannen else {
            k.hinweise.append("S61: " + hinweise.joined(separator: "; ") + "; Scannen nur Fehlerfaelle (404, 400), ohne --scannen kein Einlesen")
            return
        }
        let s = try await klient.anfrage("POST", "/quellen/\(erste.id)/scannen", token: t)
        guard pruefe(s.status == 202, "POST /quellen/\(erste.id)/scannen: Status \(s.status)") else { return }
        let a = try dekodiere(Auftrag.self, s, "scannen")
        pruefe(a.art == .scan && a.quelleId == erste.id, "scannen: art \(a.art.rawValue), quelle_id \(a.quelleId ?? "-")")
        pruefe(s.kopf["location"]?.hasSuffix("/auftraege/\(a.id)") == true, "scannen: Location \(s.kopf["location"] ?? "fehlt")")
        // Gleich danach noch einmal: 409 mit auftrag_id, wenn der erste noch offen ist
        let zweiter = try await klient.anfrage("POST", "/quellen/\(erste.id)/scannen", token: t)
        var doppelt = "zweiter Scan \(zweiter.status)"
        if zweiter.status == 409 {
            let f = try dekodiere(Fehler.self, zweiter, "scannen 409")
            pruefe(f.code == .scanLaeuft && f.auftragId == a.id, "409: code \(f.code.rawValue), auftrag_id \(f.auftragId ?? "-") statt \(a.id)")
        } else if pruefe(zweiter.status == 202, "zweiter Scan: Status \(zweiter.status)") {
            doppelt += " (erster schon fertig)"
            _ = try await warteAufScan(try dekodiere(Auftrag.self, zweiter, "zweiter Scan").id, t)
        }
        let fertig = try await warteAufScan(a.id, t)
        pruefe(fertig.status == .fertig, "Scan \(a.id): \(fertig.status.rawValue) \(fertig.meldung ?? "")")
        pruefe(fertig.fortschritt == 1 && fertig.beendetAm != nil, "Scan \(a.id): fortschritt \(fertig.fortschritt ?? -1), beendet_am \(fertig.beendetAm ?? "-")")
        k.hinweise.append("S61: " + hinweise.joined(separator: "; ") + "; Scan \(a.id) \(fertig.status.rawValue): \(fertig.meldung ?? "-"); \(doppelt)")
    }

    /// Auftrag lesen, bis er `fertig` oder `fehler` ist (hoechstens 120 s).
    func warteAufScan(_ id: String, _ t: String) async throws -> Auftrag {
        for _ in 0..<240 {
            let a = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(id)", token: t), "GET /auftraege/\(id)")
            if a.status == .fertig || a.status == .fehler { return a }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Abbruch(grund: "Scan \(id) nach 120 s nicht fertig")
    }
}
