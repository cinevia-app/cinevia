import FilmhortMCP
import FilmhortProtokoll

// MARK: - Pruefberichte (GET/PUT /titel/{id}/pruefberichte, Werkzeug pruefbericht_lesen)

extension Katalog {
    /// Berichte eines Titels, neueste zuerst, wahlweise nach Modell und Fassung gefiltert.
    public func pruefberichte(_ titelID: String, modell: String? = nil, dateiId: String? = nil) throws -> [Pruefbericht] {
        guard bestand[titelID] != nil else { throw fehler(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titelID)])) }
        return (berichte[titelID] ?? [])
            .filter { modell == nil || $0.geraet.modell == modell }
            .filter { dateiId == nil || $0.dateiId == dateiId }
            .sorted { $0.geprueftAm > $1.geprueftAm }
    }

    /// Neuester Bericht als Kurzform fuer `Titel.letzte_pruefung`.
    func letztePruefung(_ titelID: String) -> PruefungKurz? {
        (berichte[titelID] ?? []).max { $0.geprueftAm < $1.geprueftAm }?.kurz
    }

    /// `PUT`: legt an oder ersetzt (Schluessel Fassung + Modell + Software + Version). `neu` fuer 201.
    public func meldePruefbericht(_ titelID: String, _ eingang: Pruefbericht) throws -> (bericht: Pruefbericht, neu: Bool) {
        guard let t = bestand[titelID] else { throw fehler(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titelID)])) }
        guard t.fassungen.contains(eingang.dateiId) else {
            throw ungueltig("datei_id", Meldung("datei_nicht_vom_titel", ["datei_id": .text(eingang.dateiId), "titel_id": .text(titelID)]))
        }
        if let w = eingang.widerspruchMeldung { throw fehler(400, .ungueltigeAnfrage, w) }
        var b = eingang
        b.titelId = titelID
        var liste = berichte[titelID] ?? []
        let neu: Bool
        if let i = liste.firstIndex(where: { $0.schluessel == b.schluessel }) {
            b.id = liste[i].id
            liste[i] = b
            neu = false
        } else {
            b.id = neueID("pb")
            liste.append(b)
            neu = true
        }
        berichte[titelID] = liste
        versionen[titelID, default: 1] += 1
        geaendert(uris(titelID))
        melde(.titelGeaendert, ["titel_id": .text(titelID)])
        return (b, neu)
    }

    /// Werkzeug `pruefbericht_lesen`.
    public func lesePruefberichte(_ e: W.PruefberichtLesenEingabe) throws -> W.PruefberichtLesenAusgabe {
        guard bestand[e.titelId] != nil else {
            throw WerkzeugFehler("Titel \(e.titelId) gibt es nicht. Mit titel_suchen die ID ermitteln.")
        }
        return W.PruefberichtLesenAusgabe(titelId: e.titelId,
                                          berichte: try pruefberichte(e.titelId, modell: e.modell, dateiId: e.dateiId),
                                          letztePruefung: letztePruefung(e.titelId))
    }
}

extension Beispieldaten {
    /// Wie `components/examples/PruefberichtAppleTV` in openapi.yaml.
    static let pruefberichte: [String: [Pruefbericht]] = [
        "tit-0001": [
            Pruefbericht(
                id: "pb-0001", titelId: "tit-0001", dateiId: "dat-0001", playlists: [],
                geprueftAm: "2026-11-08T19:42:00Z", pruefplan: "1",
                geraet: .init(geraetId: "ger-wohnzimmer", modell: "Apple TV 4K (3. Generation)", art: .tv,
                              ausgabe: "HDMI, 3840x2160 59.94 Hz, SDR, AV-Receiver"),
                software: .init(name: "Filmhort", version: "1.2.0 (412)", system: "tvOS 26.1", engine: "AVPlayer"),
                ebenen: [.innen, .referenzvergleich], ergebnis: .abweichungen,
                abweichungen: [
                    .init(merkmal: "bildrate", soll: .zahl(23.976), ist: .zahl(59.94), schwere: .soll,
                          meldung: "Ausgabe nicht auf Bildrate des Inhalts umgeschaltet (Bildrate angleichen aus)"),
                    .init(merkmal: "untertitel_zeit", soll: .ganz(0), ist: .zahl(0.48), schwere: .muss, zeit: 1312.5, spur: 3,
                          meldung: "PGS-Untertitel 480 ms zu spaet nach Sprung"),
                ],
                nichtGeprueft: [.init(merkmal: "menue_bdj", grund: "Disc-Menues (BD-J) spielt der Server nicht ab")]),
        ],
    ]
}
