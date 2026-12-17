#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// Metadaten je Titel (Tabelle `metadaten`: Stand, Satz als JSON, Zeit des Abrufs). Ein Titel wird
/// geholt, wenn sein Stand fehlt oder sich die IDs geaendert haben; beim ersten Start mit dieser
/// Tabelle also alle bestehenden Titel (einmaliger Nachlauf). Abrufe laufen ueber die Ablage
/// (Zwischenspeicher 30 Tage, Wiederholung mit Backoff bei 429/5xx) und den Takt je Rechner.
extension Katalog {
    func metadatenTabelle() throws {
        try db.ausfuehren("""
            CREATE TABLE IF NOT EXISTS metadaten (
                titel INTEGER PRIMARY KEY,
                stand TEXT NOT NULL,
                daten TEXT NOT NULL,
                geholt INTEGER NOT NULL
            )
            """)
    }

    static func metadatenStand(_ a: Abgleich.MetadatenAnfrage, tmdb: Bool) -> String {
        func t<T>(_ x: T?) -> String { x.map { "\($0)" } ?? "" }
        return "2|\(t(a.wikidataId))|\(t(a.tmdbId))|\(t(a.serieWikidata))|\(t(a.serieTmdb))|\(t(a.staffel))|\(t(a.folge))|\(tmdb ? "t" : "")"
    }

    /// Ohne Sperre.
    func metadatenRoh(_ n: Int64) throws -> (Metadatensatz, geholt: Int64)? {
        let s = try db.anweisung("SELECT daten, geholt FROM metadaten WHERE titel = ?")
        s.binde(1, n)
        guard try s.zeile() else { return nil }
        return (try Self.ausJSON(Metadatensatz.self, s.text(0)), s.zahl(1))
    }

    /// Ohne Sperre. Alle nicht leeren Saetze (fuer Liste, Suche, Filter).
    func alleMetadaten() throws -> [Int64: Metadatensatz] {
        var r: [Int64: Metadatensatz] = [:]
        let s = try db.anweisung("SELECT titel, daten FROM metadaten WHERE daten <> '{}'")
        while try s.zeile() {
            if let m = try? Self.ausJSON(Metadatensatz.self, s.text(1)), !m.leer { r[s.zahl(0)] = m }
        }
        return r
    }

    /// ETag von `GET /titel/{id}`: Version der Identitaet und Zeit der Metadaten. `If-Match` beim
    /// Aendern der Identitaet nimmt beide Formen (der Zusatz `.m<zeit>[-<sprache>]` zaehlt dort nicht).
    static func etag(_ titel: Int64, _ version: Int64, metadaten: Int64?) -> String {
        guard let m = metadaten else { return etag(titel, version) }
        return "\"\(titelKennung(titel))-v\(version).m\(m)\""
    }

    static func ohneMetadatenZusatz(_ etag: String) -> String {
        // `.g` (gemerkt, je Konto) zuerst ab
        let etag = etag.hasSuffix(".g\"") ? String(etag.dropLast(3)) + "\"" : etag
        // ohne Foundation (Linux: FoundationEssentials hat kein range(of:options:))
        let z = Array(etag)
        guard z.count > 3, z.last == "\"" else { return etag }
        var i = z.count - 2
        while i > 0, z[i].isNumber || z[i].isLetter || z[i] == "-" { i -= 1 }
        // z[i] ist das erste Zeichen vor dem Zusatz: "." gefolgt von "m" und mindestens einer Ziffer
        guard i > 0, z[i] == ".", i + 2 < z.count - 1, z[i + 1] == "m", z[i + 2].isNumber else { return etag }
        return String(z[..<i]) + "\""
    }

    struct MetadatenErgebnis: Sendable, Equatable {
        var geholt = 0, mitDaten = 0
        var fehler: String?
    }

    /// Ein Lauf ueber Titel ohne aktuellen Stand, hoechstens `hoechstens` je Lauf (der Rest im
    /// naechsten). Wikidata gebuendelt (25 Objekte je Abfrage), Folgen und TMDB je Titel.
    @discardableResult
    func metadatenHolen(_ a: Abgleich, hoechstens: Int = 200) async -> MetadatenErgebnis {
        var r = MetadatenErgebnis()
        struct Offen { var n: Int64; var anfrage: Abgleich.MetadatenAnfrage; var stand: String }
        let offen: [Offen]
        do {
            offen = try db.mitSperre {
                var staende: [Int64: String] = [:]
                let s = try db.anweisung("SELECT titel, stand FROM metadaten")
                while try s.zeile() { staende[s.zahl(0)] = s.text(1) }
                var o: [Offen] = [], ohne: [Int64] = []
                let t = try db.anweisung("SELECT id, art, identitaet FROM titel ORDER BY id")
                while try t.zeile() {
                    let n = t.zahl(0)
                    guard let i = try? Self.ausJSON(Identitaet.self, t.text(2)),
                          let anfrage = Abgleich.metadatenAnfrage(i, art: TitelArt(rawValue: t.text(1))) else {
                        if staende[n] != nil { ohne.append(n) }
                        continue
                    }
                    let stand = Self.metadatenStand(anfrage, tmdb: a.tmdbSchluessel != nil)
                    if staende[n] != stand { o.append(Offen(n: n, anfrage: anfrage, stand: stand)) }
                }
                // Titel ohne IDs (Zuordnung entfernt): alte Metadaten weg
                for n in ohne {
                    let d = try db.anweisung("DELETE FROM metadaten WHERE titel = ?")
                    d.binde(1, n); try d.fertig()
                }
                vergessenOhneSperre(titel: ohne)
                return Array(o.prefix(hoechstens))
            }
        } catch {
            r.fehler = "\(error)"
            return r
        }
        guard !offen.isEmpty else { return r }

        // Wikidata: Filme, Folgen (eigene ID) und ihre Serien in einem Zug
        var objekte: [String] = []
        for o in offen {
            if let q = o.anfrage.wikidataId { objekte.append(q) }
            if let q = o.anfrage.serieWikidata { objekte.append(q) }
        }
        let wd: [String: Metadatensatz]
        do { wd = try await a.wikidataMetadaten(objekte) } catch {
            r.fehler = "\(error)"
            logger.warning("Metadaten: Wikidata nicht erreichbar (\(error)), naechster Lauf macht weiter")
            return r
        }

        var inFolge = 0
        var fertig: [(Int64, String, Metadatensatz)] = []
        for o in offen {
            var w: Metadatensatz?
            if o.anfrage.serie {
                w = Self.folgeAusSerie(eigen: o.anfrage.wikidataId.flatMap { wd[$0] }, serie: o.anfrage.serieWikidata.flatMap { wd[$0] })
                if let s = Abgleich.gueltigeQ(o.anfrage.serieWikidata), let st = o.anfrage.staffel, let f = o.anfrage.folge {
                    do {
                        if let text = try await a.wikidataText(Abgleich.folgeSparql(serie: s, staffel: st, folge: f)) {
                            let (titel, beschreibung) = try Abgleich.folge(sparql: text)
                            if !titel.isEmpty || !beschreibung.isEmpty {
                                var m = w ?? Metadatensatz(quellen: ["wikidata"])
                                m.folgentitel.merge(titel) { a, _ in a }
                                m.folgenbeschreibung.merge(beschreibung) { a, _ in a }
                                w = m
                            }
                        }
                        inFolge = 0
                    } catch {
                        inFolge += 1
                        r.fehler = "\(error)"
                    }
                }
            } else {
                w = o.anfrage.wikidataId.flatMap { wd[$0] }
            }
            var t: Metadatensatz?
            do { t = try await a.tmdbMetadaten(o.anfrage); inFolge = 0 } catch {
                inFolge += 1
                r.fehler = "\(error)"
            }
            if inFolge >= 3 {
                logger.warning("Metadaten: drei Fehler in Folge (\(r.fehler ?? "")), Lauf unterbrochen")
                break
            }
            fertig.append((o.n, o.stand, Abgleich.vereinen(w, t) ?? Metadatensatz()))
        }

        do {
            try db.mitSperre {
                try db.transaktion {
                    let s = try db.anweisung("INSERT OR REPLACE INTO metadaten (titel, stand, daten, geholt) VALUES (?, ?, ?, ?)")
                    let jetzt = Posix.jetzt
                    for (n, stand, m) in fertig {
                        guard try titelRoh(n) != nil else { continue }
                        s.zuruecksetzen()
                        s.binde(1, n); s.binde(2, stand); s.binde(3, m.leer ? "{}" : try Self.json(m)); s.binde(4, jetzt)
                        try s.fertig()
                        r.geholt += 1
                        if !m.leer { r.mitDaten += 1 }
                    }
                }
            }
            if r.geholt > 0 { vergessen(titel: fertig.map(\.0)) }
        } catch {
            r.fehler = "\(error)"
            logger.error("Metadaten speichern: \(error)")
        }
        if r.geholt > 0 {
            logger.info("Metadaten: \(r.geholt) Titel geholt, \(r.mitDaten) mit Daten\(r.fehler.map { ", Fehler: \($0)" } ?? "")")
        }
        return r
    }

    /// Folge: eigene Angaben, wo es sie gibt; Genres, Besetzung, Regie, FSK, Sprache und
    /// Beschreibung sonst von der Serie. Datum, IMDb-ID, Laufzeit und Originaltitel der Serie
    /// gelten nicht fuer die Folge.
    static func folgeAusSerie(eigen: Metadatensatz?, serie: Metadatensatz?) -> Metadatensatz? {
        guard let s = serie else { return eigen }
        var m = eigen ?? Metadatensatz(quellen: ["wikidata"])
        if m.genres.isEmpty { m.genres = s.genres }
        if m.besetzung.isEmpty { m.besetzung = s.besetzung }
        if m.regie.isEmpty { m.regie = s.regie }
        if m.fsk == nil { m.fsk = s.fsk }
        if m.sprache == nil { m.sprache = s.sprache }
        if eigen == nil {
            // Beschreibung der Serie, Folgentitel kommen getrennt
            m.beschreibung = s.beschreibung
        } else if m.beschreibung.isEmpty {
            m.beschreibung = s.beschreibung
        }
        return m.leer ? nil : m
    }

    /// Sprache der Antwort: `sprache=` (de, en, ger, eng, deu, de-DE ...), sonst die erste
    /// passende aus Accept-Language, sonst de.
    static func textsprache(parameter: String?, acceptLanguage: String?) -> String {
        func kurz(_ s: String) -> String? {
            switch Sprachcode.normalisiere(s.ohneRand(" ")) {
            case "ger": return "de"
            case "eng": return "en"
            default: return nil
            }
        }
        if let p = parameter, let k = kurz(p) { return k }
        if let a = acceptLanguage {
            let teile = a.split(separator: ",").map { t -> (String, Double) in
                let x = t.split(separator: ";")
                let q = x.dropFirst().first { $0.ohneRand(" ").hasPrefix("q=") }.flatMap { Double($0.ohneRand(" ").dropFirst(2)) } ?? 1
                return (String(x.first ?? ""), q)
            }
            for (s, _) in teile.sorted(by: { $0.1 > $1.1 }) { if let k = kurz(s) { return k } }
        }
        return "de"
    }
}
