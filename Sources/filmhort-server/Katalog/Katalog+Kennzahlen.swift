import FilmhortProtokoll

/// Zahlen fuer `GET /metrics` (Server-Sitzung 24): Titel, Dateien, nicht verfuegbare Titel und
/// Auftraege je Art und Status. Titel kommen aus dem Titelspeicher, der Rest aus zwei Abfragen mit Index
/// bzw. ueber kleine Tabellen; Abfrageplan in `AbfrageplanTests`.
struct Kennzahlen: Sendable, Equatable {
    var titel = 0
    /// Dateien im Katalog, deren Datei da ist bzw. nur noch als Sidecar bekannt ist (`fehlt`).
    var dateienDa = 0
    var dateienFehlt = 0
    /// Nicht verfuegbare Titel je Grund (`verfuegbar_grund` der Titelliste).
    var nichtVerfuegbar: [String: Int] = [:]
    /// Auftraege je Art und Status.
    var auftraege: [String: [String: Int]] = [:]

    static let gruende = ["abbild_fehlt", "wird_kopiert", "quelle_nicht_erreichbar"]
}

extension Katalog {
    func kennzahlen(erreichbar: [String: Bool]) throws -> Kennzahlen {
        try db.mitSperre {
            var k = Kennzahlen()
            for g in Kennzahlen.gruende { k.nichtVerfuegbar[g] = 0 }
            let alle = try zeilen()
            k.titel = alle.count
            for z in alle where !z.quellen.contains(where: { erreichbar[$0] == true }) {
                // wie `verfuegbar_grund` in der Titelliste (Katalog+Titel.swift)
                k.nichtVerfuegbar[z.abbildFehlt ? "abbild_fehlt" : z.wirdKopiert ? "wird_kopiert" : "quelle_nicht_erreichbar", default: 0] += 1
            }
            let d = try db.anweisung("SELECT fehlt IS NOT NULL, count(*) FROM datei GROUP BY 1")
            while try d.zeile() {
                if d.zahl(0) == 0 { k.dateienDa = Int(d.zahl(1)) } else { k.dateienFehlt = Int(d.zahl(1)) }
            }
            let a = try db.anweisung("SELECT art, status, count(*) FROM auftrag GROUP BY art, status")
            while try a.zeile() { k.auftraege[a.text(0), default: [:]][a.text(1)] = Int(a.zahl(2)) }
            return k
        }
    }
}
