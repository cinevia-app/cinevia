import FilmhortProtokoll
import Foundation

/// Stichprobe fuer S15, S17, S45 und S47 (Server-Sitzung 72, Auftrag 66 Punkt 4 der Liste 72).
///
/// Bis Lauf 64 nahmen diese Punkte die ersten 100 Titel von `GET /titel` ("Stichprobe alt"). Am Pi standen dort nach
/// dem Archivieren nur noch neue Disc-Abbilder: kein Angebot fuer das breite Profil, keine Genres, keine Blu-ray mit
/// H.264 und AC-3 (Lauf 64: S15/S17 abweichend, S45/S47 uebersprungen), obwohl der Katalog all das hat.
///
/// Neu: alle Seiten lesen (Seiten zu 200, hoechstens 10), dann zuerst je ein Titel der Arten (Titel mit Genres, Folge
/// einer Serie, Film ohne DVD-Umwandlung, Extra), danach der Rest gleichmaessig ueber den ganzen Katalog verteilt (jeder
/// n-te), zusammen hoechstens 100. Bei bis zu 100 Titeln sind es alle, nur die Arten stehen vorn. Die Auswahl haengt nur
/// an der Reihenfolge von `GET /titel`, nicht am Zufall: zwei Laeufe gegen denselben Katalog nehmen dieselben Titel.
extension Pruefung {
    public static let stichprobeGroesse = 100
    static let stichprobeSeite = 200
    static let stichprobeSeitenHoechstens = 10

    /// Index der Titel, die die Stichprobe nimmt: zuerst `vorrang` (in dieser Reihenfolge, ohne Doppel), dann
    /// gleichmaessig verteilt ueber `0..<anzahl`, zusammen hoechstens `groesse`.
    public static func stichprobeIndizes(anzahl: Int, vorrang: [Int], groesse: Int = stichprobeGroesse) -> [Int] {
        guard anzahl > 0, groesse > 0 else { return [] }
        var gewaehlt: [Int] = []
        var gesehen = Set<Int>()
        for i in vorrang where (0..<anzahl).contains(i) && !gesehen.contains(i) && gewaehlt.count < groesse {
            gewaehlt.append(i); gesehen.insert(i)
        }
        let rest = groesse - gewaehlt.count
        if anzahl <= groesse {
            for i in 0..<anzahl where !gesehen.contains(i) { gewaehlt.append(i) }
        } else if rest > 0 {
            // jeder n-te, ab dem ersten Titel; Doppel mit dem Vorrang werden mit dem naechsten freien ersetzt
            for j in 0..<rest {
                var i = j * anzahl / rest
                while gesehen.contains(i), i + 1 < anzahl { i += 1 }
                if !gesehen.contains(i) { gewaehlt.append(i); gesehen.insert(i) }
            }
        }
        return gewaehlt
    }

    /// Index der Vorrang-Titel: Genres, Folge, Film ohne DVD-Umwandlung, Extra (je der erste im Katalog).
    public static func stichprobeVorrang(_ titel: [TitelKurz]) -> [(art: String, index: Int)] {
        var v: [(String, Int)] = []
        if let i = titel.firstIndex(where: { !($0.genres ?? []).isEmpty }) { v.append(("genres", i)) }
        if let i = titel.firstIndex(where: { $0.art == .folge || $0.serie != nil }) { v.append(("folge", i)) }
        if let i = titel.firstIndex(where: { $0.art == .film && $0.umwandlung == nil && $0.verfuegbar }) { v.append(("film", i)) }
        if let i = titel.firstIndex(where: { $0.art == .extra }) { v.append(("extra", i)) }
        return v
    }

    /// Die Stichprobe (einmal je Lauf gelesen).
    func stichprobe() async throws -> [TitelKurz] {
        if let s = k.stichprobe { return s }
        let t = try token()
        var alle: [TitelKurz] = []
        var nach: String?
        var seiten = 0
        for _ in 0..<Self.stichprobeSeitenHoechstens {
            let pfad = "/titel?limit=\(Self.stichprobeSeite)" + (nach.map { "&nach=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let a = try await klient.anfrage("GET", pfad, token: t)
            if a.status == 404 { throw Abbruch(grund: "GET /titel fehlt (404)") }
            guard a.status == 200 else { throw Abbruch(grund: "GET /titel (Stichprobe, Seite \(seiten + 1)): Status \(a.status)") }
            let e = try dekodiere(Suchergebnis.self, a, "GET /titel (Stichprobe)")
            alle += e.eintraege
            seiten += 1
            guard let w = e.weiter else { nach = nil; break }
            nach = w
        }
        let vorrang = Self.stichprobeVorrang(alle)
        let s = Self.stichprobeIndizes(anzahl: alle.count, vorrang: vorrang.map(\.index)).map { alle[$0] }
        k.stichprobe = s
        let arten = vorrang.map { "\($0.art) \(alle[$0.index].id)" }.joined(separator: ", ")
        k.hinweise.append("Stichprobe (S15/S17/S45/S47): \(s.count) von \(alle.count) Titeln aus \(seiten) Seite(n)"
            + (nach != nil ? " (danach abgebrochen)" : "") + "; zuerst \(arten.isEmpty ? "keine Art" : arten), dann jeder n-te.")
        return s
    }
}
