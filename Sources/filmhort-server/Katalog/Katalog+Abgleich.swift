#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Abgleich der Titel mit Wikidata/TMDB (Tabelle `abgleich`: je Titel Stand, Kandidaten, Poster).
/// Ein Titel laeuft erneut, wenn sich Suchtext, Jahr, Art oder IDs aendern. Die Identitaet aendert
/// sich nur bei unberuehrten Titeln (nicht gesperrt, nicht bestaetigt, ohne ID von Hand) und nur,
/// wenn der beste Kandidat eindeutig ist; sonst bleiben die Kandidaten fuer `GET /pruefen`.
extension Katalog {
    static func posterPfad(_ n: Int64) -> String { "/api/\(Produkt.apiVersion)/titel/\(titelKennung(n))/bilder/poster" }

    /// Stand 10 (Server-Sitzung 56): Originaltitel nach der Originalsprache, veraltete Laufzeiten der Disc weg; der Server
    /// gleicht danach jeden Titel einmal neu ab (wie bei 8 und 9). Stand 11 (Server-Sitzung 59): alle Laufzeiten aus
    /// Wikidata, die naechste zaehlt; bis 8 % laenger mit zweitem Beleg ein Hinweis statt `passt: false`. Die Antworten von
    /// Wikidata liegen im Zwischenspeicher (`abruf`), der Lauf fragt also kaum neu an. Stand 12 (Server-Sitzung 60): der
    /// Kandidat der Zuordnung bekommt den Nachweis seines Bildes (Commons: Lizenz und Urheber, eine Abfrage je Bild).
    /// Stand 13 (Server-Sitzung 64): ein Bild aus Wikidata P18 wird am Kandidaten der Zuordnung bewertet
    /// (`Abgleich.bildUrteil`); ein Foto oder sachfremdes Bild ist kein Poster mehr, der Titel nennt `poster_grund`.
    /// Stand 14 (Server-Sitzung 65): Teile einer Fassung (Disc 1/2) zusammen gegen die Laufzeit (die Summe steht im Stand,
    /// kommt ein Teil dazu, gleicht der Server neu ab), Fassungswort im Namen bis 25 % laenger.
    static func abgleichStand(_ a: Abgleich.Anfrage, tmdb: Bool) -> String {
        "14|\(Zuordnung.normal(a.titel))|\(a.jahr.map(String.init) ?? "")|\(a.serie ? "s" : "f")|\(a.wikidataId ?? "")|\(a.tmdbId.map(String.init) ?? "")|\(tmdb ? "t" : "")" + (a.teile.map { "|teile\($0.anzahl):\(Int($0.summe.rounded()))" } ?? "")
    }

    /// Teile einer Fassung (Server-Sitzung 65): Filme, deren Dateinamen sich nur in der Teil-Angabe unterscheiden ("disc1",
    /// "disc2"), mit demselben Titel und Jahr. Je Teil zaehlt die erste Datei (MKV und Abbild desselben Teils nur einmal);
    /// erst ab zwei verschiedenen Teilen. Liefert je Titel die Teile seiner Gruppe.
    static func teilGruppen(_ filme: [(titel: Int64, name: String, dauer: Double, i: Identitaet)]) -> [Int64: Abgleich.Teile] {
        var gruppen: [String: [(titel: Int64, teil: String, dauer: Double)]] = [:]
        for f in filme {
            guard let a = Abgleich.teilAngabe(f.name) else { continue }
            let stamm = a.stamm, teil = a.teil
            let schluessel = "\(stamm)|\(Zuordnung.normal(f.i.titel))|\(f.i.jahr.map(String.init) ?? "")"
            gruppen[schluessel, default: []].append((f.titel, teil, f.dauer))
        }
        var r: [Int64: Abgleich.Teile] = [:]
        for (_, g) in gruppen {
            var jeTeil: [String: Double] = [:]
            for x in g where jeTeil[x.teil] == nil { jeTeil[x.teil] = x.dauer }
            guard jeTeil.count > 1 else { continue }
            let t = Abgleich.Teile(anzahl: jeTeil.count, summe: (jeTeil.values.reduce(0, +) * 10).rounded() / 10)
            for x in g { r[x.titel] = t }
        }
        return r
    }

    /// Ohne Sperre. Eine Folge ohne eigenes Poster erbt das ihrer Serie.
    func posterQuelle(_ n: Int64) throws -> String? {
        let s = try db.anweisung("SELECT poster FROM abgleich WHERE titel = ?")
        s.binde(1, n)
        if try s.zeile(), let p = s.textOderNil(0) { return p }
        guard let (i, _, _) = try titelRoh(n), let b = i.serie else { return nil }
        return try serienPoster()[Self.serienKennung(b)]
    }

    func posterAdresse(_ n: Int64) throws -> String? { try db.mitSperre { try posterQuelle(n) } }

    /// Ohne Sperre. Querformat-Bild des Titels; eine Folge ohne eigenes erbt das ihrer Serie.
    func hintergrundQuelle(_ n: Int64) throws -> String? {
        let s = try db.anweisung("SELECT hintergrund FROM abgleich WHERE titel = ?")
        s.binde(1, n)
        if try s.zeile(), let h = s.textOderNil(0) { return h }
        guard let (i, _, _) = try titelRoh(n), let b = i.serie else { return nil }
        return try serienHintergrund(Self.serienKennung(b))
    }

    /// Bedingung an einen Kandidaten `k` (aus `json_each(a.kandidaten)`) des Titels `t`: er ist der der Zuordnung
    /// (gleiche Wikidata-ID, ohne sie gleiche TMDB-ID eines Films), der Titel ist `vorschlag` oder `bestaetigt`, und
    /// der Kandidat hat ein Bild (Poster oder Logo, wie `kandidatBildQuelle`). Eine Bedingung fuer die Liste und den
    /// einzelnen Titel, damit beide dasselbe sagen.
    static let kandidatPosterBedingung = """
        json_extract(t.identitaet, '$.status') IN ('vorschlag', 'bestaetigt') \
        AND (json_extract(k.value, '$.poster') IS NOT NULL OR json_extract(k.value, '$.logo') IS NOT NULL) \
        AND (json_extract(k.value, '$.wikidataId') = json_extract(t.identitaet, '$.wikidata_id') \
        OR (json_extract(t.identitaet, '$.wikidata_id') IS NULL AND json_extract(k.value, '$.serie') = 0 \
        AND json_extract(k.value, '$.tmdbId') = json_extract(t.identitaet, '$.tmdb_id')))
        """

    /// Ohne Sperre. Bild des Kandidaten der Zuordnung als Poster-Rueckfall (Server-Sitzung 60, Auftrag 54 Punkt 2): nach
    /// dem Plakat aus dem Abgleich und dem Vorschaubild. Adresse wie `kandidatBildQuelle`, dazu sein Nachweis.
    func kandidatPoster(_ n: Int64) throws -> (adresse: String, nachweis: BildNachweis?)? {
        let s = try db.anweisung("""
            SELECT coalesce(json_extract(k.value, '$.poster'), json_extract(k.value, '$.logo')), json_extract(k.value, '$.bildNachweis') \
            FROM abgleich a JOIN titel t ON t.id = a.titel, json_each(a.kandidaten) k WHERE a.titel = ? AND \(Self.kandidatPosterBedingung) LIMIT 1
            """)
        s.binde(1, n)
        guard try s.zeile() else { return nil }
        return (s.text(0), try s.textOderNil(1).map { try Self.ausJSON(BildNachweis.self, $0) })
    }

    func kandidatPosterAdresse(_ n: Int64) throws -> String? { try db.mitSperre { try kandidatPoster(n)?.adresse } }

    /// Ohne Sperre. Titel, deren Poster nur das Bild des Kandidaten der Zuordnung ist (Titelliste).
    func titelMitKandidatPoster() throws -> Set<Int64> {
        let s = try db.anweisung("""
            SELECT DISTINCT a.titel FROM abgleich a JOIN titel t ON t.id = a.titel, json_each(a.kandidaten) k \
            WHERE a.poster IS NULL AND \(Self.kandidatPosterBedingung)
            """)
        var r = Set<Int64>()
        while try s.zeile() { r.insert(s.zahl(0)) }
        return r
    }

    /// Ohne Sperre. Nachweis des Plakats aus dem Abgleich: der des Kandidaten, dessen Bild es ist.
    func abgleichPosterNachweis(_ n: Int64, _ adresse: String) throws -> BildNachweis? {
        try abgleichKandidatenRoh(n)?.first { Self.kandidatBildQuelle($0) == adresse }?.bildNachweis
    }

    /// Ohne Sperre. `bilder` der Detailansicht: nur Bildarten, deren Quelle bekannt ist. `poster_herkunft` und
    /// `poster_nachweis` in der Reihenfolge, in der `GET /titel/{id}/bilder/poster` sucht.
    func bilder(_ n: Int64) throws -> Titel.Bilder? {
        let h = try hintergrundQuelle(n)
        var b = Titel.Bilder(hintergrund: h == nil ? nil : Self.hintergrundPfad(n))
        if let h {
            b.hintergrundNachweis = try hintergrundNachweis(n, h)
            b.hintergrundHerkunft = try eigenerHintergrund(n) != nil ? "abgleich" : "serie"
        } else if try hatHintergrundbild(n) {
            // Standbild aus der eigenen Fassung (Server-Sitzung 73)
            b.hintergrund = Self.hintergrundPfad(n); b.hintergrundHerkunft = "standbild"; b.hintergrundNachweis = BildNachweis(quelle: "umwandler")
        }
        if let k = try logoSchluessel(n), (try logoEintrag(k.art, k.id) ?? nil) != nil {
            b.logo = Self.logoPfad(n); b.logoNachweis = .tmdb
        }
        if let a = try eigenesPoster(n) {
            b.poster = Self.posterPfad(n); b.posterHerkunft = "abgleich"; b.posterNachweis = try abgleichPosterNachweis(n, a)
        } else if try posterQuelle(n) != nil {
            b.poster = Self.posterPfad(n); b.posterHerkunft = "serie"
        } else if try hatVorschaubild(n) {
            b.poster = Self.posterPfad(n); b.posterHerkunft = "vorschaubild"; b.posterNachweis = BildNachweis(quelle: "umwandler")
        } else if let k = try kandidatPoster(n) {
            b.poster = Self.posterPfad(n); b.posterHerkunft = "kandidat"
            b.posterNachweis = k.nachweis ?? (Abgleich.commonsDatei(k.adresse) != nil ? BildNachweis(quelle: "commons")
                                              : k.adresse.hasPrefix("https://image.tmdb.org/") ? .tmdb : nil)
        } else if let g = try kandidatBildGrund(n) {
            b.posterGrund = "bild_" + g
        }
        // TMDB verlangt die Nennung bei jedem Bild; Nachweise aus aelteren Laeufen tragen sie noch nicht (Server-Sitzung 65)
        if b.posterNachweis?.quelle == "tmdb" { b.posterNachweis = .tmdb }
        return b.poster == nil && b.hintergrund == nil && b.posterGrund == nil && b.logo == nil ? nil : b
    }

    /// Ohne Sperre. Nachweis des Querformat-Bildes (Server-Sitzung 66): TMDB mit Nennung; aus Commons der Nachweis eines
    /// Kandidaten des Titels zu derselben Datei (Lizenz, Urheber), sonst nur Quelle und Dateiseite (dort steht die
    /// Lizenz). Ohne Abruf: der Nachweis entsteht beim Abgleich mit dem Bild des Kandidaten.
    func hintergrundNachweis(_ n: Int64, _ adresse: String) throws -> BildNachweis? {
        if adresse.hasPrefix("https://image.tmdb.org/") { return .tmdb }
        guard let name = Abgleich.commonsDatei(adresse) else { return nil }
        let seite = "https://commons.wikimedia.org/wiki/File:" + name
        if let k = try abgleichKandidatenRoh(n)?.first(where: { $0.bildNachweis?.seite == seite }), let b = k.bildNachweis { return b }
        return BildNachweis(quelle: "commons", seite: seite)
    }

    /// Ohne Sperre. Warum das Bild des Kandidaten der Zuordnung kein Poster wurde (`Abgleich.Kandidat.bildGrund`), wenn
    /// er sonst keins hat; Bedingung an Titel und Kandidat wie `kandidatPosterBedingung`.
    func kandidatBildGrund(_ n: Int64) throws -> String? {
        let s = try db.anweisung("""
            SELECT json_extract(k.value, '$.bildGrund') FROM abgleich a JOIN titel t ON t.id = a.titel, json_each(a.kandidaten) k \
            WHERE a.titel = ? AND json_extract(t.identitaet, '$.status') IN ('vorschlag', 'bestaetigt') \
            AND json_extract(k.value, '$.bildGrund') IS NOT NULL \
            AND (json_extract(k.value, '$.wikidataId') = json_extract(t.identitaet, '$.wikidata_id') \
            OR (json_extract(t.identitaet, '$.wikidata_id') IS NULL AND json_extract(k.value, '$.serie') = 0 \
            AND json_extract(k.value, '$.tmdbId') = json_extract(t.identitaet, '$.tmdb_id'))) LIMIT 1
            """)
        s.binde(1, n)
        return try s.zeile() ? s.textOderNil(0) : nil
    }

    /// Ohne Sperre. Plakat aus dem Abgleich des Titels selbst (ohne das der Serie).
    func eigenesPoster(_ n: Int64) throws -> String? {
        let s = try db.anweisung("SELECT poster FROM abgleich WHERE titel = ?")
        s.binde(1, n)
        return try s.zeile() ? s.textOderNil(0) : nil
    }

    func hintergrundAdresse(_ n: Int64) throws -> String? { try db.mitSperre { try hintergrundQuelle(n) } }

    /// Ohne Sperre. Querformat-Bild aus dem Abgleich des Titels selbst (ohne das der Serie).
    func eigenerHintergrund(_ n: Int64) throws -> String? {
        let s = try db.anweisung("SELECT hintergrund FROM abgleich WHERE titel = ?")
        s.binde(1, n)
        return try s.zeile() ? s.textOderNil(0) : nil
    }

    static func logoPfad(_ n: Int64) -> String { "/api/\(Produkt.apiVersion)/titel/\(titelKennung(n))/bilder/logo" }
    static func serienLogoPfad(_ kennung: String) -> String { "/api/\(Produkt.apiVersion)/serien/\(kennung)/bilder/logo" }

    static func hintergrundPfad(_ n: Int64) -> String { "/api/\(Produkt.apiVersion)/titel/\(titelKennung(n))/bilder/hintergrund" }

    func abgleichKandidaten(_ n: Int64) throws -> [Abgleich.Kandidat]? {
        try db.mitSperre { try abgleichKandidatenRoh(n) }
    }

    /// Ohne Sperre.
    func abgleichKandidatenRoh(_ n: Int64) throws -> [Abgleich.Kandidat]? {
        let s = try db.anweisung("SELECT kandidaten FROM abgleich WHERE titel = ?")
        s.binde(1, n)
        return try s.zeile() ? try Self.ausJSON([Abgleich.Kandidat].self, s.text(0)) : nil
    }

    /// Fuer die Pruefliste: Kandidaten mit Punkten, beste zuerst, dazu Quelle, Originaltitel, Bild ueber den
    /// Server und Gruende (Server-Sitzung 54; Gruende erst nach einem Abgleich mit Stand 8).
    func pruefKandidaten(_ n: Int64) throws -> [PruefEintrag.Kandidat]? {
        guard let k = try abgleichKandidaten(n), !k.isEmpty else { return nil }
        return k.prefix(5).map { x in
            PruefEintrag.Kandidat(tmdbId: x.serie ? x.tmdbSerie : x.tmdbId, wikidataId: x.wikidataId, titel: x.titel, jahr: x.jahr,
                                  punkte: x.punkte, quelle: x.quelle, originaltitel: x.originaltitel,
                                  bild: Self.kandidatBildQuelle(x) == nil ? nil : Self.kandidatBildPfad(n, x),
                                  gruende: x.gruende?.map { g in g.textCode.map { .init(Meldung($0, g.textWerte ?? [:])) } ?? g })
        }
    }

    /// Kennung eines Kandidaten im Pfad: die Wikidata-ID, sonst `tmdb-<id>` (Film) oder `tmdb-serie-<id>`.
    static func kandidatKennung(_ k: Abgleich.Kandidat) -> String? {
        if let w = k.wikidataId { return w }
        if k.serie { return k.tmdbSerie.map { "tmdb-serie-\($0)" } }
        return k.tmdbId.map { "tmdb-\($0)" }
    }

    /// Poster, sonst Logo (Serien ohne Poster). Ob es hochkant ist, prueft der Server hier nicht: zum Unterscheiden
    /// taugt auch ein queres Bild.
    static func kandidatBildQuelle(_ k: Abgleich.Kandidat) -> String? { k.poster ?? k.logo }

    static func kandidatBildPfad(_ n: Int64, _ k: Abgleich.Kandidat) -> String? {
        kandidatKennung(k).map { "/api/\(Produkt.apiVersion)/titel/\(titelKennung(n))/kandidaten/\(Abruf.kodiert($0))/bild" }
    }

    /// Adresse des Bildes eines Kandidaten: `.unbekannt`, wenn der Titel keinen solchen Kandidaten hat.
    enum KandidatBild: Equatable { case unbekannt, ohne, adresse(String) }

    func kandidatBild(_ n: Int64, _ kennung: String) throws -> KandidatBild {
        guard let k = try abgleichKandidaten(n)?.first(where: { Self.kandidatKennung($0) == kennung }) else { return .unbekannt }
        return Self.kandidatBildQuelle(k).map(KandidatBild.adresse) ?? .ohne
    }

    struct AbgleichErgebnis: Sendable, Equatable {
        var geprueft = 0, zugeordnet = 0, abrufe = 0
        var fehler: String?
    }

    /// Ein Lauf ueber alle Titel, deren Stand fehlt oder veraltet ist. Bricht beim ersten Netzfehler
    /// ab (naechster Lauf macht weiter). `hoechstens` begrenzt die Titel je Lauf.
    @discardableResult
    func abgleichen(_ a: Abgleich, hoechstens: Int = .max) async -> AbgleichErgebnis {
        var r = AbgleichErgebnis()
        let vorher = a.ablage.abrufe
        struct Offen { var n: Int64; var art: TitelArt; var i: Identitaet; var anfrage: Abgleich.Anfrage; var stand: String; var dauern: [Double]? }
        let offen: [Offen]
        do {
            offen = try db.mitSperre {
                var staende: [Int64: String] = [:]
                let s = try db.anweisung("SELECT titel, stand FROM abgleich")
                while try s.zeile() { staende[s.zahl(0)] = s.text(1) }
                var dauer: [Int64: Double] = [:], pal = Set<Int64>(), name: [Int64: String] = [:]
                // Alle Dauern je Titel; hat eine Originalfassung keine, bleiben alle Disc-Belege (`ohneDauer`)
                var dauern: [Int64: [Double]] = [:], ohneDauer = Set<Int64>()
                let f = try db.anweisung("SELECT f.titel, f.technik, d.pfad FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.rolle = 'original' ORDER BY f.id")
                while try f.zeile() {
                    let n = f.zahl(0)
                    let t = try? Self.ausJSON(Technik.self, f.text(1))
                    if let d = t?.dauer { dauern[n, default: []].append(d) } else { ohneDauer.insert(n) }
                    guard dauer[n] == nil, let t, let d = t.dauer else { continue }
                    dauer[n] = d
                    name[n] = String(f.text(2).split(separator: "/").last ?? "")
                    if t.video?.bildrate == 25 { pal.insert(n) }
                }
                let t = try db.anweisung("SELECT id, art, identitaet FROM titel ORDER BY id")
                var alle: [(n: Int64, art: TitelArt, i: Identitaet)] = []
                while try t.zeile() { alle.append((t.zahl(0), TitelArt(rawValue: t.text(1)), try Self.ausJSON(Identitaet.self, t.text(2)))) }
                let teile = Self.teilGruppen(alle.compactMap { x in
                    guard x.art != .folge, x.i.serie == nil, let d = dauer[x.n], let nm = name[x.n] else { return nil }
                    return (x.n, nm, d, x.i)
                })
                var o: [Offen] = []
                for (n, art, i) in alle {
                    let anfrage = Abgleich.anfrage(i, art: art, dauer: dauer[n], pal: pal.contains(n), teile: teile[n])
                    let stand = Self.abgleichStand(anfrage, tmdb: a.tmdbSchluessel != nil)
                    if staende[n] != stand { o.append(Offen(n: n, art: art, i: i, anfrage: anfrage, stand: stand,
                                                         dauern: ohneDauer.contains(n) ? nil : dauern[n])) }
                }
                return o
            }
        } catch {
            r.fehler = "\(error)"
            return r
        }
        var inFolge = 0
        for o in offen.prefix(hoechstens) {
            let kandidaten: [Abgleich.Kandidat]
            do { kandidaten = try await a.kandidaten(o.anfrage) } catch {
                // Einzelne Zeitlimits (schwere Suchen) ueberspringen; drei in Folge: Dienst weg, spaeter weiter.
                r.fehler = "\(error)"
                inFolge += 1
                logger.warning("Abgleich bei \(Self.titelKennung(o.n)) (\(o.anfrage.titel)): \(error)\(inFolge >= 3 ? ", Lauf unterbrochen" : "")")
                if inFolge >= 3 { break }
                continue
            }
            inFolge = 0
            r.geprueft += 1
            let darf = !o.i.gesperrt && o.i.status != .bestaetigt
            // Ueber eine bekannte ID ist der Treffer dieselbe Sache; sonst muss er eindeutig sein.
            let bester = o.anfrage.wikidataId != nil || o.anfrage.tmdbId != nil ? kandidaten.first : Abgleich.eindeutig(kandidaten, o.anfrage)
            let mitBildern = darf || o.anfrage.wikidataId != nil || o.anfrage.tmdbId != nil
            // vor der Sperre: ein Bild aus Commons wird dazu geholt (Querformat?)
            let hintergrund = mitBildern ? await a.hintergrund(bester) : nil
            // Am Kandidaten der Zuordnung: ein Bild aus P18 bewerten (Stand 13), dann der Nachweis des Bildes, das gilt
            // (Stand 12), fuer das Plakat und den Rueckfall auf sein Bild
            var mitNachweis = kandidaten
            var bewertet = bester
            if mitBildern, let b = bester, let i = kandidaten.firstIndex(where: { $0 == b }) {
                let (k, nachweis) = await a.bewertet(b)
                mitNachweis[i] = k
                mitNachweis[i].bildNachweis = nachweis
                bewertet = k
            }
            let poster = mitBildern ? await a.poster(bewertet?.poster) : nil
            do {
                let geaendert: Identitaet? = try db.mitSperre {
                    try db.transaktion {
                        guard let (aktuell, _, _) = try titelRoh(o.n), aktuell == o.i else { return nil }   // inzwischen geaendert
                        var neu: Identitaet?
                        if darf, let b = bester {
                            let i = Abgleich.anwenden(b, auf: o.i, art: o.art, dauer: o.anfrage.dauer, pal: o.anfrage.pal, dauern: o.dauern,
                                                      teile: o.anfrage.teile)
                            if i != o.i {
                                let s = try db.anweisung("UPDATE titel SET identitaet = ?, version = version + 1, geaendert = ? WHERE id = ?")
                                s.binde(1, try Self.json(i)); s.binde(2, Posix.jetzt); s.binde(3, o.n)
                                try s.fertig()
                                neu = i
                            }
                        }
                        // Stand zur (neuen) Identitaet, damit der naechste Lauf den Titel nicht erneut holt
                        let stand = neu.map { Self.abgleichStand(Abgleich.anfrage($0, art: o.art, dauer: o.anfrage.dauer, pal: o.anfrage.pal,
                                                                                  teile: o.anfrage.teile),
                                                                 tmdb: a.tmdbSchluessel != nil) } ?? o.stand
                        let mitBild = o.anfrage.wikidataId != nil || o.anfrage.tmdbId != nil || neu != nil
                        let s = try db.anweisung("INSERT OR REPLACE INTO abgleich (titel, stand, kandidaten, poster, geprueft, hintergrund) VALUES (?, ?, ?, ?, ?, ?)")
                        s.binde(1, o.n); s.binde(2, stand); s.binde(3, try Self.json(mitNachweis)); s.binde(4, mitBild ? poster : nil); s.binde(5, Posix.jetzt)
                        s.binde(6, mitBild ? hintergrund : nil)
                        try s.fertig()
                        return neu
                    }
                }
                if let i = geaendert {
                    r.zugeordnet += 1
                    vergessen(titel: [o.n])
                    sidecarsSchreiben(titel: o.n)
                    ereignisse?.senden(.zuordnungGeaendert, ["titel_id": .text(Self.titelKennung(o.n)), "status": .text(i.status.rawValue)])
                } else {
                    vergessen(titel: [o.n])
                }
            } catch {
                r.fehler = "\(error)"
                logger.error("Abgleich \(Self.titelKennung(o.n)): \(error)")
            }
        }
        // Die Serien selbst (Poster), nur wenn der Lauf nicht am Netz gescheitert ist
        if r.fehler == nil || r.geprueft > 0 { await serienAbgleichen(a) }
        r.abrufe = a.ablage.abrufe - vorher
        // Metadaten zu den (neuen) IDs; beim ersten Lauf mit der Tabelle fuer alle bestehenden Titel
        if r.fehler == nil || r.geprueft > 0 { await metadatenHolen(a) }
        if r.geprueft > 0 {
            logger.info("Abgleich: \(r.geprueft) Titel geprueft, \(r.zugeordnet) zugeordnet, \(a.ablage.abrufe - vorher) Abrufe\(r.fehler.map { ", Fehler: \($0)" } ?? "")")
        }
        return r
    }
}
