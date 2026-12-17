import FilmhortProtokoll

/// `GET/PATCH /einstellungen` und `GET /auftraege/uebersicht` wie am Server (Server-Sitzung 19), nur im
/// Speicher. Der Beispielserver hat keinen Umwandler: die Werte werden gehalten und gezeigt, aber nicht
/// angewandt; die Uebersicht zaehlt nur (ohne Messung, Restzeit und Platz).
extension Katalog {
    static let einstellungenStandard: [String: String] = Dictionary(uniqueKeysWithValues: Einstellungen.aenderbar.map { ($0, "standard") })

    public func einstellungen() -> Einstellungen {
        var e = einstellungenWerte
        e.einlesen = EinlesenStand(zuletzt: gestartet, zuletztSekunden: 0, zuletztTechnik: 0)
        return e
    }

    /// Wie `PATCH /einstellungen`: gibt die neuen Werte und die geaenderten Felder zurueck.
    public func einstellungenAendern(_ a: EinstellungenAenderung) throws -> (Einstellungen, [String]) {
        if let (feld, m) = Einstellungen.fehler(a) { throw ungueltig(feld, m) }
        typealias K = Einstellungen.CodingKeys
        let alt = einstellungenWerte
        var e = a.zuruecksetzen == true ? Einstellungen(herkunft: Self.einstellungenStandard) : alt
        switch a.umwandlungNachtfenster {
        case .bleibt: break
        case .loeschen: e.umwandlungNachtfenster = nil; e.herkunft[K.umwandlungNachtfenster.rawValue] = "api"
        case let .setzen(f): e.umwandlungNachtfenster = f; e.herkunft[K.umwandlungNachtfenster.rawValue] = "api"
        }
        if let r = a.umwandlungReihenfolge { e.umwandlungReihenfolge = r; e.herkunft[K.umwandlungReihenfolge.rawValue] = "api" }
        if a.umwandlungGleichzeitig != .bleibt {
            e.umwandlungGleichzeitig = a.umwandlungGleichzeitig.wert; e.herkunft[K.umwandlungGleichzeitig.rawValue] = "api"
        }
        if a.umwandlungenJeTag != .bleibt { e.umwandlungenJeTag = a.umwandlungenJeTag.wert; e.herkunft[K.umwandlungenJeTag.rawValue] = "api" }
        if a.sicherungTaeglich != .bleibt { e.sicherungTaeglich = a.sicherungTaeglich.wert; e.herkunft[K.sicherungTaeglich.rawValue] = "api" }
        // Den Schluessel haelt der Beispielserver nicht (er gleicht nicht ab); er merkt sich nur, dass einer gesetzt ist
        if a.zuruecksetzen == true { e.tmdbSchluesselGesetzt = false }
        if a.tmdbSchluessel != .bleibt {
            e.tmdbSchluesselGesetzt = a.tmdbSchluessel.wert != nil; e.herkunft[EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue] = "api"
        }
        e.nachtfensterOffen = e.umwandlungNachtfenster == nil ? nil : false
        einstellungenWerte = e
        var geaendert: [String] = []
        if alt.umwandlungNachtfenster != e.umwandlungNachtfenster { geaendert.append(K.umwandlungNachtfenster.rawValue) }
        if alt.umwandlungReihenfolge != e.umwandlungReihenfolge { geaendert.append(K.umwandlungReihenfolge.rawValue) }
        if alt.umwandlungGleichzeitig != e.umwandlungGleichzeitig { geaendert.append(K.umwandlungGleichzeitig.rawValue) }
        if alt.umwandlungenJeTag != e.umwandlungenJeTag { geaendert.append(K.umwandlungenJeTag.rawValue) }
        if alt.sicherungTaeglich != e.sicherungTaeglich { geaendert.append(K.sicherungTaeglich.rawValue) }
        if alt.tmdbSchluesselGesetzt != e.tmdbSchluesselGesetzt { geaendert.append(EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue) }
        return (einstellungen(), geaendert)
    }

    public func auftragsuebersicht() -> Auftragsuebersicht {
        var u = Auftragsuebersicht()
        var jeArt: [String: [String: Int]] = [:]
        for a in auftraege where a.art != .scan {
            u.anzahl[a.status.rawValue, default: 0] += 1
            jeArt[a.art.rawValue, default: [:]][a.status.rawValue, default: 0] += 1
            if a.art == .videoUmwandeln { u.video[a.status.rawValue, default: 0] += 1 }
        }
        let e = einstellungenWerte
        u.nachtfenster = e.umwandlungNachtfenster
        u.nachtfensterOffen = e.nachtfensterOffen
        u.gleichzeitig = e.umwandlungGleichzeitig
        u.jeTag = e.umwandlungenJeTag
        u.filmSekunden = auftraege.filter { $0.art == .videoUmwandeln && [.wartet, .laeuft].contains($0.status) }
            .compactMap { $0.parameter?["dauer"]?.zahl }.reduce(0, +)
        let m = Auftragsuebersicht.zusammenfassung(wartet: u.video["wartet"] ?? 0, laeuft: u.video["laeuft"] ?? 0, fertig: u.video["fertig"] ?? 0,
                                                   filmSekunden: u.filmSekunden, geschwindigkeit: nil, restzeit: nil, andere: jeArt)
        u.meldung = m.text; u.meldungCode = m.code; u.meldungWerte = m.werte
        u.umwandler = umwandlerStaende()
        return u
    }
}
