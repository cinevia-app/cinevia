import FilmhortProtokoll

/// Ton- und Untertitel-Versatz je Datei (openapi.yaml `/dateien/{datei_id}/versatz`), fuer alle
/// Geraete gemeinsam; der zuletzt angekommene Wert gilt. Nur im Speicher.
extension Katalog {
    /// `nil`, wenn es die Datei nicht gibt; nie gesetzt: 0 und 0 ohne `geaendert_am`.
    public func versatz(_ datei: String) -> Versatz? {
        guard dateien[datei] != nil else { return nil }
        return versaetze[datei] ?? Versatz(dateiId: datei)
    }

    /// Fehlende Felder behalten den Wert; meldet `versatz.geaendert`.
    public func setzeVersatz(_ datei: String, _ m: VersatzMeldung, geraet: String?) -> Versatz? {
        guard dateien[datei] != nil else { return nil }
        let alt = versaetze[datei]
        let v = Versatz(dateiId: datei, tonMs: m.tonMs ?? alt?.tonMs ?? 0, untertitelMs: m.untertitelMs ?? alt?.untertitelMs ?? 0,
                        geaendertAm: jetzt(), geraetId: geraet)
        versaetze[datei] = v
        if let d = try? JSONWert.aus(v).objekt { melde(.versatzGeaendert, d) }
        return v
    }
}
