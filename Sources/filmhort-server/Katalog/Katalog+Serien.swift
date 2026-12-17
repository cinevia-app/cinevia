import FilmhortProtokoll

/// Serien aus den Folgen im Katalog (`GET /serien`, `GET /serien/{id}/folgen`). Eine Serie ist,
/// was die Folgen in `identitaet.serie` tragen: zusammengefasst ueber die TMDB-ID, ohne sie ueber
/// die Wikidata-ID, sonst ueber den Namen (docs/offen.md, Nachtrag b).
extension Katalog {
    /// Gruppenschluessel und Kennung einer Folge (die Regel steht bei `SerienBezug.id`).
    static func serienKennung(_ s: SerienBezug) -> String { s.id }

    static func namensteil(_ s: String) -> String { SerienBezug.namensteil(s) }

    /// Folgen je Serie in Spielreihenfolge (Staffel, Folge, Titelnummer). Ohne Sperre.
    /// Folgen, die das Profil nicht sieht, fehlen; Serien ohne sichtbare Folge auch.
    private func serienFolgen(_ profil: ProfilZeile?) throws -> [(kennung: String, folgen: [TitelZeile])] {
        var gruppen: [String: [TitelZeile]] = [:]
        for z in try zeilen() {
            guard let s = z.identitaet.serie else { continue }
            if let profil, !profil.sieht(fsk: z.fsk) { continue }
            gruppen[Self.serienKennung(s), default: []].append(z)
        }
        return gruppen.map { k, f in
            (k, f.sorted { a, b in
                let x = a.identitaet.serie!, y = b.identitaet.serie!
                return (x.staffel, x.folge, a.id) < (y.staffel, y.folge, b.id)
            })
        }.sorted { a, b in
            (Suche.sortierung(a.folgen[0].identitaet.serie!.titel), a.kennung) < (Suche.sortierung(b.folgen[0].identitaet.serie!.titel), b.kennung)
        }
    }

    /// Fortschritt der Titel: gesehen und Aenderungszeit. Ohne Sperre.
    private func fortschrittStand(profil: Int64) throws -> [Int64: (gesehen: Bool, geaendert: Int64)] {
        var r: [Int64: (Bool, Int64)] = [:]
        let s = try db.anweisung("SELECT titel, gesehen, geaendert FROM fortschritt WHERE profil = ?")
        s.binde(1, profil)
        while try s.zeile() { r[s.zahl(0)] = (s.zahl(1) != 0, s.zahl(2)) }
        return r
    }

    /// Wo es weitergeht (siehe `Serie.naechsteFolge`).
    static func naechste(_ folgen: [TitelZeile], _ stand: [Int64: (gesehen: Bool, geaendert: Int64)]) -> TitelZeile? {
        let zuletzt = folgen.indices.filter { stand[folgen[$0].id] != nil }
            .max { (stand[folgen[$0].id]!.geaendert, $0) < (stand[folgen[$1].id]!.geaendert, $1) }
        guard let i = zuletzt else { return folgen.first }
        if stand[folgen[i].id]!.gesehen == false { return folgen[i] }
        return folgen[(i + 1)...].first { stand[$0.id]?.gesehen != true }
    }

    /// Die haeufigste Angabe (bei Gleichstand die kleinste im Text).
    static func haeufigste<T: Hashable>(_ w: [T]) -> T? {
        Dictionary(w.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, "\($1.key)") < ($1.value, "\($0.key)") }?.key
    }

    static func serienPosterPfad(_ kennung: String) -> String { "/api/\(Produkt.apiVersion)/serien/\(kennung)/bilder/poster" }

    /// Ohne Sperre: Poster-Adressen der abgeglichenen Serien.
    func serienPoster() throws -> [String: String] {
        var r: [String: String] = [:]
        let s = try db.anweisung("SELECT serie, poster FROM serienabgleich WHERE poster IS NOT NULL")
        while try s.zeile() { r[s.text(0)] = s.text(1) }
        return r
    }

    func serienPosterAdresse(_ kennung: String) throws -> String? { try db.mitSperre { try serienPoster()[kennung] } }

    /// Ohne Sperre. Querformat-Bild der Serie aus ihrem Abgleich.
    func serienHintergrund(_ kennung: String) throws -> String? {
        let s = try db.anweisung("SELECT hintergrund FROM serienabgleich WHERE serie = ?")
        s.binde(1, kennung)
        return try s.zeile() ? s.textOderNil(0) : nil
    }

    /// Ohne Sperre. Serien mit Hintergrund.
    func serienHintergruende() throws -> Set<String> {
        var r = Set<String>()
        let s = try db.anweisung("SELECT serie FROM serienabgleich WHERE hintergrund IS NOT NULL")
        while try s.zeile() { r.insert(s.text(0)) }
        return r
    }

    func serienHintergrundAdresse(_ kennung: String) throws -> String? { try db.mitSperre { try serienHintergrund(kennung) } }

    static func serienHintergrundPfad(_ kennung: String) -> String { "/api/\(Produkt.apiVersion)/serien/\(kennung)/bilder/hintergrund" }

    /// Mit Profil: dessen Altersfreigabe und Fortschritt; ohne das Standardprofil ohne Filter.
    func serien(limit: Int, ab: Int, erreichbar: [String: Bool], profil: ProfilZeile? = nil) throws -> Serienliste {
        let (gruppen, stand, plakate, hintergruende, logos) = try db.mitSperre {
            (try serienFolgen(profil), try fortschrittStand(profil: try profil?.nummer ?? standardNummerRoh() ?? 0), try serienPoster(), try serienHintergruende(),
             try logoBekannt())
        }
        let seite = gruppen.dropFirst(ab).prefix(limit)
        let eintraege = seite.map { k, f -> Serie in
            // Name und IDs: die haeufigste Angabe der Folgen
            func haeufigste<T: Hashable>(_ w: [T]) -> T? { Self.haeufigste(w) }
            let bezuege = f.compactMap(\.identitaet.serie)
            var staffeln: [Int: Int] = [:]
            for b in bezuege { staffeln[b.staffel, default: 0] += 1 }
            var s = Serie(id: k, titel: haeufigste(bezuege.map(\.titel)) ?? "", tmdbId: haeufigste(bezuege.compactMap(\.tmdbId)),
                         wikidataId: haeufigste(bezuege.compactMap(\.wikidataId)),
                         staffeln: staffeln.sorted { $0.key < $1.key }.map { Serie.Staffel(nummer: $0.key, folgen: $0.value) },
                         folgen: f.count, gesehen: f.filter { stand[$0.id]?.gesehen == true }.count,
                         ersteFolge: Self.kurz(f[0], erreichbar: erreichbar),
                         naechsteFolge: Self.naechste(f, stand).map { Self.kurz($0, erreichbar: erreichbar) },
                         poster: plakate[k] != nil ? Self.serienPosterPfad(k) : f.first(where: \.poster).map { Self.posterPfad($0.id) },
                         hintergrund: hintergruende.contains(k) ? Self.serienHintergrundPfad(k) : nil,
                         verfuegbar: f.contains { $0.quellen.contains { erreichbar[$0] == true } })
            if let t = s.tmdbId, logos.contains("tv:\(t)") { s.logo = Self.serienLogoPfad(k) }
            return s
        }
        let n = ab + eintraege.count
        return Serienliste(eintraege: eintraege, weiter: n < gruppen.count ? "s\(n)" : nil, gesamt: gruppen.count)
    }

    /// Folgen einer Serie in Spielreihenfolge, wahlweise nur einer Staffel; nil, wenn es die Serie nicht gibt.
    func serienFolgen(_ kennung: String, staffel: Int?, limit: Int, ab: Int, erreichbar: [String: Bool], profil: ProfilZeile? = nil) throws -> Suchergebnis? {
        let (gruppen, auftraege) = try db.mitSperre { (try serienFolgen(profil), try offeneVideoauftraege()) }
        guard let f = gruppen.first(where: { $0.kennung == kennung })?.folgen else { return nil }
        let auswahl = staffel.map { s in f.filter { $0.identitaet.serie?.staffel == s } } ?? f
        let seite = auswahl.dropFirst(ab).prefix(limit).map { Self.kurz($0, erreichbar: erreichbar, auftraege: auftraege) }
        let n = ab + seite.count
        return Suchergebnis(eintraege: Array(seite), weiter: n < auswahl.count ? "s\(n)" : nil, gesamt: auswahl.count)
    }

    // MARK: Abgleich der Serie selbst (Poster)

    /// Stand eines Serien-Abgleichs: aendern sich IDs oder TMDB-Schluessel, laeuft die Serie neu.
    static func serienStand(wikidataId: String?, tmdbId: Int?, tmdb: Bool) -> String {
        "4|\(wikidataId ?? "")|\(tmdbId.map(String.init) ?? "")|\(tmdb ? "t" : "")"
    }

    /// Serien mit Wikidata- oder TMDB-ID abgleichen: das Objekt der Serie selbst, Poster aus TMDB
    /// (mit Schluessel), P3383, P18, sonst das Logo P154. Serien ohne ID nicht: die Namenssuche ist
    /// dieselbe wie bei ihren Folgen und hat dort nichts Eindeutiges gefunden. Liefert die Zahl der
    /// gepruefen Serien; bricht wie `abgleichen` nach drei Fehlern in Folge ab.
    @discardableResult
    func serienAbgleichen(_ a: Abgleich) async -> Int {
        struct Offen { var kennung: String; var titel: String; var wikidataId: String?; var tmdbId: Int?; var stand: String }
        let offen: [Offen]
        do {
            offen = try db.mitSperre {
                var staende: [String: String] = [:]
                let s = try db.anweisung("SELECT serie, stand FROM serienabgleich")
                while try s.zeile() { staende[s.text(0)] = s.text(1) }
                return try serienFolgen(nil).compactMap { k, f -> Offen? in
                    let b = f.compactMap(\.identitaet.serie)
                    let w = Self.haeufigste(b.compactMap(\.wikidataId)), t = Self.haeufigste(b.compactMap(\.tmdbId))
                    guard w != nil || t != nil else { return nil }
                    let stand = Self.serienStand(wikidataId: w, tmdbId: t, tmdb: a.tmdbSchluessel != nil)
                    guard staende[k] != stand else { return nil }
                    return Offen(kennung: k, titel: Self.haeufigste(b.map(\.titel)) ?? "", wikidataId: w, tmdbId: t, stand: stand)
                }
            }
        } catch {
            logger.error("Serien-Abgleich: \(error)")
            return 0
        }
        var geprueft = 0, inFolge = 0, mitPoster = 0
        for o in offen {
            let k: [Abgleich.Kandidat]
            do {
                k = try await a.kandidaten(Abgleich.Anfrage(titel: o.titel, jahr: nil, serie: true, dauer: nil, wikidataId: o.wikidataId,
                                                            tmdbId: o.wikidataId == nil ? o.tmdbId : nil))
            } catch {
                inFolge += 1
                logger.warning("Serien-Abgleich \(o.kennung) (\(o.titel)): \(error)\(inFolge >= 3 ? ", Lauf unterbrochen" : "")")
                if inFolge >= 3 { break }
                continue
            }
            inFolge = 0
            geprueft += 1
            var bester = k.first { ($0.wikidataId != nil && $0.wikidataId == o.wikidataId) || ($0.tmdbSerie != nil && $0.tmdbSerie == o.tmdbId) } ?? k.first
            // Stand 4 (Server-Sitzung 64): ein Bild aus P18 nur, wenn es Plakat oder Schriftzug ist (wie bei den Titeln)
            if let b = bester { bester = await a.bewertet(b).kandidat }
            var poster = await a.poster(bester?.poster)
            if poster == nil { poster = await a.poster(bester?.logo) }
            if poster != nil { mitPoster += 1 }
            let hintergrund = await a.hintergrund(bester)
            do {
                try db.mitSperre {
                    let s = try db.anweisung("INSERT OR REPLACE INTO serienabgleich (serie, stand, kandidat, poster, geprueft, hintergrund) VALUES (?, ?, ?, ?, ?, ?)")
                    s.binde(1, o.kennung); s.binde(2, o.stand); s.binde(3, try bester.map { try Self.json($0) }); s.binde(4, poster)
                    s.binde(5, Posix.jetzt); s.binde(6, hintergrund)
                    try s.fertig()
                    do { try zeilenErneuern(serie: o.kennung) } catch { titelSpeicher = nil }
                }
            } catch { logger.error("Serien-Abgleich \(o.kennung): \(error)") }
        }
        if geprueft > 0 { logger.info("Serien-Abgleich: \(geprueft) Serien geprueft, \(mitPoster) mit Poster") }
        return geprueft
    }
}
