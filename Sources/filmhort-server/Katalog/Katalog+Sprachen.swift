import FilmhortProtokoll

/// Sprachcodes der Spuren in ISO 639-2/B (openapi.yaml, Konventionen "Sprachcodes"; protokoll/abgleich.md
/// Q1). MKV traegt B- oder T-Form oder BCP 47, MP4 die T-Form, Blu-ray und DVD je nach Authoring; der
/// Katalog speichert einheitlich die B-Form (`ger`, `fre`, `dut`). HLS nimmt fuer `LANGUAGE` weiter
/// BCP 47 aus der Spur selbst.
extension Technik {
    func sprachenInBForm() -> Technik {
        var t = self
        for i in t.audio.indices { t.audio[i].sprache = t.audio[i].sprache.flatMap(Sprachcode.normalisiere) }
        for i in t.untertitel.indices { t.untertitel[i].sprache = t.untertitel[i].sprache.flatMap(Sprachcode.normalisiere) }
        return t
    }
}

extension Katalog {
    static let sprachcodeStand = "639-2/B"

    /// Bestehende Technik einmal umschreiben (ohne Sperre, aus `init`).
    func sprachcodesUmschreiben() throws {
        guard try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "sprachcodes").first != Self.sprachcodeStand else { return }
        let s = try db.anweisung("SELECT id, technik FROM fassung")
        var neu: [(Int64, String)] = []
        while try s.zeile() {
            guard let t = try? Self.ausJSON(Technik.self, s.text(1)) else { continue }
            let b = t.sprachenInBForm()
            if b != t { neu.append((s.zahl(0), try Self.json(b))) }
        }
        try db.transaktion {
            for (id, text) in neu {
                let u = try db.anweisung("UPDATE fassung SET technik = ? WHERE id = ?")
                u.binde(1, text); u.binde(2, id)
                try u.fertig()
            }
            let m = try db.anweisung("INSERT OR REPLACE INTO meta VALUES ('sprachcodes', ?)")
            m.binde(1, Self.sprachcodeStand)
            try m.fertig()
        }
        if !neu.isEmpty { logger.info("Sprachcodes: \(neu.count) Fassungen auf ISO 639-2/B umgeschrieben") }
    }
}
