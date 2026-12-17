import FilmhortProtokoll
import Foundation

// Gleiche Filme fuer die Pruefliste (`gleiche_filme`) und `POST /pruefen/gleiche-filme`, wie der echte Server
// (protokoll/openapi.yaml). Die Gruppen kommen aus dem Demo-Katalog; der Beispielkatalog selbst hat keine.
extension Katalog {
    /// Gruppen, deren Titel alle noch da sind; mit `titel` nur Gruppen, die einen davon enthalten.
    func gleicheFilme(titel filter: [String] = []) -> [GleicheFilme] {
        gleicheGruppen.compactMap { g in
            let t = g.titel.compactMap { bestand[$0] }
            guard t.count == g.titel.count, t.count > 1 else { return nil }
            if !filter.isEmpty, !g.titel.contains(where: filter.contains) { return nil }
            // Grund mit Code wie am Server (Server-Sitzung 48); die Demo-Daten nennen nur die TMDB-ID
            guard let id = g.tmdb_id else { return GleicheFilme(titel: t.map { kurz($0) }, tmdbId: nil, grund: g.grund) }
            let m = Meldung("gleiche_id_anderer_name", ["ids": .liste([.text("TMDB-ID \(id)")])])
            return GleicheFilme(titel: t.map { kurz($0) }, tmdbId: id, grund: m.text, grundCode: m.code, grundWerte: m.werteOderNil)
        }
    }

    /// `zusammenlegen`: der erste Titel bleibt und bekommt die Fassungen und den Fortschritt der anderen;
    /// `getrennt`: die Gruppe faellt weg. Beides nur fuer Titel einer bekannten Gruppe.
    func entscheideGleiche(_ e: GleicheFilmeEntscheidung) throws -> GleicheFilmeErgebnis {
        guard e.entscheidung.istBekannt else {
            throw ungueltig("entscheidung", Meldung("eins_von_nicht", ["werte": .liste([.text("zusammenlegen"), .text("getrennt")]), "wert": .text(e.entscheidung.rawValue)]))
        }
        guard e.titel.count > 1 else { throw ungueltig("titel", Meldung("mindestens_zwei_titel")) }
        for id in e.titel where bestand[id] == nil { throw fehler(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
        for id in e.titel where bestand[id]?.art != .film {
            throw fehler(409, .nichtVertraeglich, Meldung("kein_film_ohne_serie", ["titel_id": .text(id)]))
        }
        guard let n = gleicheGruppen.firstIndex(where: { Set($0.titel) == Set(e.titel) }) else {
            throw fehler(409, .nichtVertraeglich, "\(e.titel.joined(separator: ", ")) stehen nicht als gleiche Filme in der Pruefliste.")
        }
        let gruppe = gleicheGruppen.remove(at: n)
        switch e.entscheidung {
        case .zusammenlegen:
            let bleibt = gruppe.titel[0]
            let weg = Array(gruppe.titel.dropFirst())
            for id in weg {
                guard let t = bestand[id] else { continue }
                bestand[bleibt]?.fassungen += t.fassungen
                for d in t.fassungen { dateien[d]?.titelId = bleibt }
                if fortschritte[bleibt] == nil, let f = fortschritte[id] { fortschritte[bleibt] = f; fortschritte[bleibt]?.titelId = bleibt }
                fortschritte[id] = nil
                bestand[id] = nil
                reihenfolge.removeAll { $0 == id }
            }
            return GleicheFilmeErgebnis(entscheidung: .zusammenlegen, bleibt: bleibt, entfernt: weg)
        default:
            return GleicheFilmeErgebnis(entscheidung: e.entscheidung, bleibt: nil, entfernt: nil)
        }
    }
}
