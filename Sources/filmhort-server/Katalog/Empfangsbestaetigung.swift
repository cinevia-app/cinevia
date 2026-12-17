import NIOConcurrencyHelpers

/// Empfangsbestaetigung beim Abholen (Server-Sitzung 52, Auftrag 46 Punkt 2, docs/server.md "Vergabe").
///
/// Ein Umwandler, der beim Abholen `empfang_bestaetigen: true` schickt, bestaetigt einen vergebenen Auftrag mit
/// seiner ersten Meldung an `PUT /auftraege/{id}/fortschritt` innerhalb von `frist` Sekunden (5), gezaehlt ab dem
/// Moment, in dem die Antwort geschrieben war. Bleibt sie aus (er starb in denselben Millisekunden, in denen die
/// Antwort rausging, oder sie kam nie an), stellt der Server den Auftrag sofort wieder auf `wartet`, statt ihn bis zum
/// Ende der Frist (300 bis 600 s) als `laeuft` zu halten. Meldet sich der alte Umwandler danach doch noch, bekommt er
/// `409 auftrag_neu_vergeben` und hoert auf: keine doppelte Arbeit. Ohne `empfang_bestaetigen` (aeltere Umwandler)
/// bleibt alles wie bisher.
///
/// Nur im Speicher: nach einem Neustart des Servers gilt fuer die offenen Bestaetigungen wieder die Frist. Die Liste
/// der entzogenen Auftraege (nur fuer den genauen Fehlercode) haelt hoechstens `entzogenHoechstens` Eintraege; faellt
/// einer heraus, bekommt der alte Umwandler `409 auftrag_nicht_zugeteilt`, was ihn genauso anhalten laesst.
final class Empfangsbestaetigung: Sendable {
    static let entzogenHoechstens = 256

    /// Gruende, aus denen ein eben vergebener Auftrag sofort wieder `wartet` (`filmhort_auftraege_neu_vergeben_total`).
    enum Grund: String, CaseIterable, Sendable {
        /// Empfang nicht bestaetigt.
        case nichtBestaetigt = "nicht_bestaetigt"
        /// Verbindung vor dem Schreiben der Antwort schon geschlossen (Server-Sitzung 51).
        case verbindungZu = "verbindung_zu"
    }

    private struct Innen {
        /// Auftrag -> Token und Zeitpunkt (Sekunden seit 1970), bis zu dem die Bestaetigung kommen muss.
        var offen: [Int64: (token: Int64, bis: Double)] = [:]
        /// Auftrag -> Token, dem er mangels Bestaetigung entzogen wurde, in der Reihenfolge des Entziehens.
        var entzogen: [Int64: Int64] = [:]
        var reihe: [Int64] = []
        var neuVergeben: [Grund: UInt64] = [:]
        var frist: Double
    }

    private let innen: NIOLockedValueBox<Innen>

    init(frist: Double = 5) { innen = NIOLockedValueBox(Innen(frist: frist)) }

    /// Sekunden fuer die Bestaetigung (Beschreibung: 5). Tests setzen kuerzere.
    var frist: Double {
        get { innen.withLockedValue { $0.frist } }
        set { innen.withLockedValue { $0.frist = newValue } }
    }

    /// Nach dem Schreiben der Antwort: Bestaetigung bis `jetzt + frist` erwarten.
    func erwarten(_ auftrag: Int64, token: Int64, jetzt: Double) {
        innen.withLockedValue { $0.offen[auftrag] = (token, jetzt + $0.frist) }
    }

    /// Meldung des Umwandlers zu einem Auftrag: bestaetigt, wenn sie von dem Token kommt, das ihn abgeholt hat.
    func bestaetigen(_ auftrag: Int64, token: Int64) {
        innen.withLockedValue { i in
            if i.offen[auftrag]?.token == token { i.offen[auftrag] = nil }
        }
    }

    /// Ob die Bestaetigung fuer diesen Auftrag und dieses Token noch aussteht; nimmt sie aus der Liste, wenn sie bis
    /// `jetzt` haette kommen muessen (dann entscheidet der Aufrufer, ob er den Auftrag zurueckgibt).
    func faellig(_ auftrag: Int64, token: Int64, jetzt: Double) -> Bool {
        innen.withLockedValue { i in
            guard let o = i.offen[auftrag], o.token == token, o.bis <= jetzt else { return false }
            i.offen[auftrag] = nil
            return true
        }
    }

    /// Alle, deren Zeit um ist (Nachlese beim Abholen und Auflisten, falls ein Zeitgeber nicht lief).
    func alleFaelligen(jetzt: Double) -> [(auftrag: Int64, token: Int64)] {
        innen.withLockedValue { i in
            let f = i.offen.filter { $0.value.bis <= jetzt }
            for k in f.keys { i.offen[k] = nil }
            return f.map { ($0.key, $0.value.token) }.sorted { $0.auftrag < $1.auftrag }
        }
    }

    /// Der Auftrag wurde diesem Token mangels Bestaetigung entzogen.
    func entzogen(_ auftrag: Int64, token: Int64) {
        innen.withLockedValue { i in
            if i.entzogen.updateValue(token, forKey: auftrag) == nil { i.reihe.append(auftrag) }
            while i.reihe.count > Self.entzogenHoechstens { i.entzogen[i.reihe.removeFirst()] = nil }
        }
    }

    /// Dasselbe Token hat den Auftrag wieder abgeholt: der Vermerk "entzogen" gilt nicht mehr.
    func wiederVergeben(_ auftrag: Int64, token: Int64) {
        innen.withLockedValue { i in
            guard i.entzogen[auftrag] == token else { return }
            i.entzogen[auftrag] = nil
            i.reihe.removeAll { $0 == auftrag }
        }
    }

    /// Wurde der Auftrag diesem Token entzogen (fuer `409 auftrag_neu_vergeben` statt `auftrag_nicht_zugeteilt`)?
    func warEntzogen(_ auftrag: Int64, token: Int64) -> Bool {
        innen.withLockedValue { $0.entzogen[auftrag] == token }
    }

    /// Ein Auftrag ging sofort wieder auf `wartet`.
    func neuVergeben(_ grund: Grund) {
        innen.withLockedValue { $0.neuVergeben[grund, default: 0] &+= 1 }
    }

    var neuVergebenStand: [Grund: UInt64] { innen.withLockedValue { $0.neuVergeben } }

    /// Fuer Tests: wie viele Bestaetigungen ausstehen.
    var ausstehend: Int { innen.withLockedValue { $0.offen.count } }
}
