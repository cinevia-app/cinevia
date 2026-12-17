import FilmhortProtokoll

/// Logos je TMDB-Eintrag (Server-Sitzung 73): `logo` haelt je Film (`movie`) und Serie (`tv`) die Adresse des Schriftzugs
/// oder NULL (TMDB hat keins), mit dem Zeitpunkt der Pruefung. Gefuellt nach jedem Abgleich (`logosNachholen`) und beim
/// ersten Abruf von `GET /titel/{id}/bilder/logo`; Listen lesen nur die Tabelle. Eine Folge zeigt das Logo ihrer Serie.
extension Katalog {
    /// Nach so vielen Tagen prueft der Server einen Eintrag ohne Logo neu (wie die Daten im Zwischenspeicher).
    static let logoNeuTage: Int64 = 30

    /// Ohne Sperre. (Art, TMDB-ID) des Titels: ein Film seine, eine Folge die ihrer Serie.
    func logoSchluessel(_ n: Int64) throws -> (art: String, id: Int)? {
        guard let (i, _, _) = try titelRoh(n) else { return nil }
        if let s = i.serie { return s.tmdbId.map { ("tv", $0) } }
        return i.tmdbId.map { ("movie", $0) }
    }

    /// Ohne Sperre. Eintrag der Tabelle: `nil` = ungeprueft, `.some(nil)` = kein Logo.
    func logoEintrag(_ art: String, _ id: Int) throws -> String?? {
        let s = try db.anweisung("SELECT adresse FROM logo WHERE art = ? AND tmdb = ?")
        s.binde(1, art); s.binde(2, Int64(id))
        guard try s.zeile() else { return nil }
        return .some(s.textOderNil(0))
    }

    func logoMerken(_ art: String, _ id: Int, adresse: String?, sprache: String?, jetzt: Int64) throws {
        try db.mitSperre {
            let s = try db.anweisung("INSERT OR REPLACE INTO logo (art, tmdb, adresse, sprache, geprueft) VALUES (?, ?, ?, ?, ?)")
            s.binde(1, art); s.binde(2, Int64(id)); s.binde(3, adresse); s.binde(4, sprache); s.binde(5, jetzt)
            try s.fertig()
        }
    }

    /// Adresse des Logos eines Titels (nur bekannte; `GET .../bilder/logo` fragt vorher `logoPruefen`).
    func logoAdresse(_ n: Int64) throws -> String? {
        try db.mitSperre { try logoSchluessel(n).flatMap { try logoEintrag($0.art, $0.id) ?? nil } }
    }

    /// Serie `ser-<tmdb>`: ihr Logo.
    func serienLogoAdresse(_ kennung: String) throws -> String? {
        guard kennung.hasPrefix("ser-"), let id = Int(kennung.dropFirst(4)) else { return nil }
        return try db.mitSperre { try logoEintrag("tv", id) ?? nil }
    }

    /// Ohne Sperre. Alle bekannten Logos: (Art, TMDB-ID).
    func logoBekannt() throws -> Set<String> {
        var r = Set<String>()
        let s = try db.anweisung("SELECT art, tmdb FROM logo WHERE adresse IS NOT NULL")
        while try s.zeile() { r.insert("\(s.text(0)):\(s.zahl(1))") }
        return r
    }

    /// Ungeprueftes Logo eines Titels oder einer Serie jetzt bei TMDB nachsehen (beim Abruf des Bildes).
    func logoPruefen(_ abgleich: Abgleich, art: String, id: Int, jetzt: Int64) async throws {
        guard abgleich.tmdbSchluessel != nil, try db.mitSperre({ try logoEintrag(art, id) }) == nil else { return }
        let l = try await abgleich.tmdbLogo(id, serie: art == "tv")
        try logoMerken(art, id, adresse: l?.adresse, sprache: l?.sprache, jetzt: jetzt)
        if l != nil { db.mitSperre { titelSpeicher = nil } }
    }

    /// Nach dem Abgleich: bis zu `hoechstens` TMDB-Eintraege der Titel ohne Pruefung (oder ohne Logo seit `logoNeuTage`)
    /// bei TMDB nachsehen. Ohne Schluessel nichts. Liefert die Zahl der neuen Logos.
    @discardableResult
    func logosNachholen(_ abgleich: Abgleich, hoechstens: Int = 200, jetzt: Int64 = Posix.jetzt) async -> Int {
        guard abgleich.tmdbSchluessel != nil else { return 0 }
        let offen: [(String, Int)]
        do {
            offen = try db.mitSperre { () throws -> [(String, Int)] in
                var geprueft = Set<String>()
                let s = try db.anweisung("SELECT art, tmdb FROM logo WHERE adresse IS NOT NULL OR geprueft >= ?")
                s.binde(1, jetzt - Self.logoNeuTage * 86400)
                while try s.zeile() { geprueft.insert("\(s.text(0)):\(s.zahl(1))") }
                var r: [(String, Int)] = [], gesehen = Set<String>()
                for z in try zeilen() {
                    let k: (String, Int)? = z.identitaet.serie.map { s in s.tmdbId.map { ("tv", $0) } } ?? z.identitaet.tmdbId.map { ("movie", $0) }
                    guard let k, !geprueft.contains("\(k.0):\(k.1)"), gesehen.insert("\(k.0):\(k.1)").inserted else { continue }
                    r.append(k)
                    if r.count >= hoechstens { break }
                }
                return r
            }
        } catch { return 0 }
        var neu = 0
        for (art, id) in offen {
            guard let l = try? await abgleich.tmdbLogo(id, serie: art == "tv") as (adresse: String, sprache: String?)?? else { continue }
            if (try? logoMerken(art, id, adresse: l?.adresse, sprache: l?.sprache, jetzt: jetzt)) != nil, l != nil { neu += 1 }
        }
        if neu > 0 { db.mitSperre { titelSpeicher = nil } }
        return neu
    }
}
