import FilmhortProtokoll
import NIOConcurrencyHelpers

/// Welche Umwandler sich zuletzt mit `POST /auftraege/abholen` gemeldet haben, je Token im Speicher
/// (Server-Sitzung 33, Liste 32 Punkt 11). Ein Umwandler ohne ffmpeg meldet sich alle 5 Minuten mit
/// `kann.arten: []` und `fehlt: ["ffmpeg"]`; der Server zeigt ihn in `GET /auftraege/uebersicht` und als
/// Grund `umwandler_ohne_werkzeug` in `GET /gesundheit`. Nach einem Neustart des Servers fehlt die Liste,
/// bis sich die Umwandler wieder melden (hoechstens 5 Minuten).
final class Umwandlermeldungen: Sendable {
    struct Meldung: Sendable, Equatable {
        var name: String
        var umwandler: Programm?
        var zuletzt: Int64
        var arten: [AuftragArt]
        var fehlt: [String]
    }

    /// So lange zaehlt eine Meldung (der Umwandler ohne Werkzeug meldet sich alle 5 Minuten, mit Werkzeug
    /// haelt er die Abholung fast immer offen).
    static let gueltig: Int64 = 15 * 60

    private let innen = NIOLockedValueBox<[Int64: Meldung]>([:])

    /// Merkt die Abholung eines Tokens. Liefert true, wenn sich das Fehlende geaendert hat (fuer das Log).
    @discardableResult
    func melden(token: Int64, name: String, umwandler: Programm?, arten: [AuftragArt], fehlt: [String], jetzt: Int64) -> Bool {
        innen.withLockedValue { m in
            let vorher = m[token]
            m[token] = Meldung(name: name, umwandler: umwandler, zuletzt: jetzt, arten: arten, fehlt: fehlt)
            return (vorher.map { jetzt - $0.zuletzt > Self.gueltig ? [] : $0.fehlt } ?? []) != fehlt
        }
    }

    /// Meldungen der letzten 15 Minuten, nach Name.
    func aktuelle(jetzt: Int64) -> [Meldung] {
        innen.withLockedValue { m in
            m = m.filter { jetzt - $0.value.zuletzt <= Self.gueltig }
            return m.values.sorted { ($0.name, $0.zuletzt) < ($1.name, $1.zuletzt) }
        }
    }

    /// Kann ein Umwandler, der sich zuletzt gemeldet hat, wegen eines fehlenden Werkzeugs gar nichts (`fehlt`
    /// und leere `arten`)? Fehlt nur ein Werkzeug fuer eine Art, die er ohnehin nicht anbietet (tesseract fuer
    /// `untertitel_erkennen`, Server-Sitzung 34), ist das kein Grund in `/gesundheit`.
    func ohneWerkzeug(jetzt: Int64) -> Bool { aktuelle(jetzt: jetzt).contains { !$0.fehlt.isEmpty && $0.arten.isEmpty } }

    func staende(jetzt: Int64) -> [Umwandlerstand]? {
        let a = aktuelle(jetzt: jetzt)
        guard !a.isEmpty else { return nil }
        return a.map { Umwandlerstand(name: $0.name, umwandler: $0.umwandler, zuletzt: Zeitformat.iso($0.zuletzt), arten: $0.arten,
                                      fehlt: $0.fehlt.isEmpty ? nil : $0.fehlt) }
    }
}
