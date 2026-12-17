/// Hauptplaylist einer Blu-ray neu waehlen (docs/spike-2-udf.md, Hauptplaylist). Bis 09.11.2026 nahm der
/// Kern die laengste Playlist; Verwirr-Playlists (ein kurzer Clip hundertfach) und Bonus-Sammlungen waren
/// dann laenger als der Film. Fassungen und Sidecars tragen diese Wahl als `playlist` weiter.
extension Katalog {
    static let hauptplaylistStand = "2"

    /// Einmal: Abbilder mit genau einer Blu-ray-Fassung neu lesen lassen (ohne Sperre, aus `init`).
    /// Das Umstellen selbst macht `nachziehen` beim naechsten Einlesen.
    func hauptplaylistNeuWaehlen() throws {
        guard try db.texte("SELECT wert FROM meta WHERE schluessel = ?", "hauptplaylist").first != Self.hauptplaylistStand else { return }
        try db.transaktion {
            try db.ausfuehren("""
                UPDATE datei SET technik_stand = NULL
                WHERE (lower(pfad) LIKE '%.iso' OR lower(pfad) LIKE '%.img')
                  AND id IN (SELECT ort FROM fassung GROUP BY ort HAVING count(*) = 1 AND max(lower(playlist)) LIKE '%.mpls')
                """)
            let n = db.geaenderteZeilen
            let m = try db.anweisung("INSERT OR REPLACE INTO meta VALUES ('hauptplaylist', ?)")
            m.binde(1, Self.hauptplaylistStand)
            try m.fertig()
            if n > 0 { logger.info("Hauptplaylist: \(n) Blu-ray-Abbilder werden beim naechsten Einlesen neu bewertet") }
        }
    }

    /// Die neue Hauptplaylist, wenn `playlist` nach der alten Regel gewaehlt war (die laengste der
    /// Disc, auf Sekunden) und die neue Regel eine andere nimmt; sonst nil. Eine Playlist, die
    /// jemand anders gewaehlt hat (Sidecar von Hand, Serien-Folge), ist fast nie die laengste.
    static func alteHauptwahl(_ playlist: String, _ disc: Technikleser.Dischinweis?) -> String? {
        guard let disc, let haupt = disc.haupt, haupt != playlist,
              let jetzt = disc.stuecke.first(where: { $0.name == playlist }) else { return nil }
        let laengste = disc.stuecke.map { Int($0.dauer) }.max() ?? 0
        return Int(jetzt.dauer) == laengste ? haupt : nil
    }
}
