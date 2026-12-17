import FilmhortProtokoll

// MARK: Dateien in Bewegung (Server-Sitzung 41, Auftrag 35 Punkt 3)
//
// Wird eine Datei verschoben, umbenannt oder geloescht, waehrend jemand sie abspielt, erfaehrt der Katalog
// das erst beim Einlesen nach der Ruhezeit des Beobachters (Umzug: gleiche Groesse und Kopfsumme, die Zeile
// zieht mit Kennung, Fortschritt und Merkliste an den neuen Pfad; sonst `fehlt` oder weg). Bis dahin liefe
// jede Anfrage auf `ENOENT`. Ein `404 datei_fehlt` klingt endgueltig, und ein Player gibt auf, obwohl die
// Datei in einer Minute unter derselben Kennung wieder abspielbar ist. Deshalb in diesem Fenster
// `503 datei_in_bewegung` mit `Retry-After` (Sekunden bis zum Einlesen). Was schon offen ist, laeuft weiter:
// Range-Stream und HLS-Segment lesen ueber den geoeffneten Deskriptor zu Ende (unter Linux und macOS bleibt
// eine umbenannte oder geloeschte Datei bis zum Schliessen lesbar); wird sie kuerzer, endet die Antwort
// mit Abbruch der Verbindung (`AuslieferungsFehler.kuerzer`), der Client haengt nicht.
//
// Ohne Beobachter (Netzlaufwerk, Beobachter aus) kommt kein Einlesen in absehbarer Zeit: dann wie bisher 404.

extension Katalog {
    /// Der Beobachter hat Aenderungen in diesen Quellen (Pfade) gemeldet; ihr Einlesen ist angestossen.
    func angestossen(_ quellen: Set<String>) {
        let t = Anfragegrenze.uhr()
        angestossenStand.withLockedValue { for q in quellen { $0[q] = t } }
    }

    /// Ein Einlesen ab `start` ist fertig: was vorher angestossen war (fuer `nur` oder alle), ist erledigt.
    func angestossenErledigt(_ quellen: [Quelle], nur: Quelle?, start: Double) {
        let pfade = nur.map { [$0.pfad] } ?? quellen.map(\.pfad)
        angestossenStand.withLockedValue { a in
            for p in pfade where (a[p] ?? .infinity) <= start { a[p] = nil }
        }
    }

    /// Die Datei `o` fehlt an ihrem Pfad, ihre Quelle ist da. Kann das Einlesen gleich klaeren, ob sie nur
    /// verschoben wurde, die Sekunden bis dahin (fuer `Retry-After`); nil, wenn der Katalog es schon weiss
    /// (Zeile `fehlt`) oder kein Einlesen absehbar ist.
    func inBewegung(_ o: Ort) -> Int? {
        let bekannt = (try? db.mitSperre { () throws -> Bool in
            let s = try db.anweisung("SELECT fehlt IS NOT NULL FROM datei WHERE id = ?")
            s.binde(1, o.id)
            return try s.zeile() ? s.zahl(0) != 0 : true
        }) ?? true
        if bekannt { return nil }
        if angestossenStand.withLockedValue({ $0[o.quellpfad] != nil }) || einlesestand.withLockedValue({ $0.laeuftSeit != nil }) {
            return 10
        }
        return ausstehend?(o.quellpfad, o.vollerPfad).map { Int($0) + 2 }
    }

    /// Fehler fuer eine Datei, die an ihrem Pfad fehlt: `inBewegung` oder `dateiFehlt`.
    func fehltFehler(_ o: Ort) -> AuslieferungsFehler {
        inBewegung(o).map { .inBewegung(sekunden: $0) } ?? .dateiFehlt
    }
}
