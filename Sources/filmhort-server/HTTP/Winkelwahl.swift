import FilmhortProtokoll

/// `?winkel=` an Titelstrom, Kapiteln, Untertiteln und HLS (Server-Sitzung 29, Liste 29 Punkt 7):
/// Winkel ab 1, ohne Angabe der erste. Wieviele es gibt, steht in `technik.playlist.winkel`; ein Wert
/// ausserhalb davon (auch keine Zahl, oder ueberhaupt ein anderer als 1 bei Dateien ohne Winkel) ist
/// ein `400` mit `feld_ungueltig` fuer `winkel` und dem Bereich.
struct Winkelwahl: Error, Sendable, Equatable {
    /// Wieviele Winkel es gibt (mindestens 1).
    var anzahl: Int

    /// Der Wert aus der Abfrage; keine Zahl wird 0 und scheitert dann an `pruefen`.
    static func lesen(_ abfrage: Abfrage) -> Int { abfrage.erster("winkel").map { Int($0) ?? 0 } ?? 1 }

    /// Wirft, wenn `winkel` nicht zwischen 1 und `anzahl` liegt (nil: 1 Winkel).
    static func pruefen(_ winkel: Int, anzahl: Int?) throws {
        let n = max(anzahl ?? 1, 1)
        guard (1...n).contains(winkel) else { throw Winkelwahl(anzahl: n) }
    }

    var meldung: Meldung { Meldung("bereich", ["von": .ganz(1), "bis": .ganz(anzahl)]) }
}
