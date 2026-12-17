import FilmhortProtokoll

/// Kurzform eines Titels im Speicher, fuer Liste und Suche (Ziel < 50 ms).
struct TitelZeile: Sendable {
    var id: Int64
    var art: TitelArt
    var identitaet: Identitaet
    var sortierung: String
    /// Normalform fuer die Suche (Titelsuche, Server-Sitzung 30).
    var ziel: Titelsuche.Suchform
    /// Ordner der Quellen, in denen Fassungen liegen (fuer `verfuegbar`).
    var quellen: Set<String>
    /// Ein Poster ist bekannt (Abgleich, Vorschaubild oder Bild des Kandidaten der Zuordnung).
    var poster: Bool = false
    /// `poster_herkunft` der Titelliste (Server-Sitzung 60).
    var posterHerkunft: String? = nil
    /// Folge ohne eigenes Poster: Kennung der Serie, deren Poster sie erbt.
    var serienPoster: String? = nil
    /// `hintergrund_herkunft` der Titelliste (Server-Sitzung 73): `abgleich`, `serie`, `standbild`; nil ohne Hintergrund.
    var hintergrundHerkunft: String? = nil
    /// Ein Logo ist bekannt (Tabelle `logo`, Server-Sitzung 73).
    var logo = false
    /// Zeitpunkt des Anlegens (Sortierung `hinzugefuegt`).
    var angelegt: Int64 = 0
    /// Aus den Metadaten: Genres, Laufzeit (sonst `laufzeit_soll`), FSK, Jahr (sonst aus dem Datum).
    var genres: [Metadatensatz.Genre] = []
    /// Genre-Familien (mit `sonstiges`, wenn ein Genre keine hat) und die IDs der Genres ohne Familie.
    var familien: [String] = []
    var sonstige: [String] = []
    var laufzeit: Double?
    var fsk: Int?
    var jahr: Int?
    /// Original-Fassung in einem DVD-Abbild mit MPEG-2 (Umwandlung `video_umwandeln` moeglich).
    var dvd = false
    /// Fassung `umgewandelt` mit H.264 (Ergebnis von `video_umwandeln`).
    var umgewandelt = false
    /// Alle Fassungen liegen auf Dateien, die fehlen (nur die Sidecar ist noch da; Server-Sitzung 20).
    var abbildFehlt = false
    /// Eine Fassung liegt auf einer Datei, die beim letzten Einlesen noch wuchs (Kopie laeuft; Server-Sitzung 21).
    var wirdKopiert = false
    /// Formate, beste Aufloesung und HDR der erreichbaren Fassungen (Server-Sitzung 73, Auftrag 68).
    var format = FormatMerkmal()
}

/// Formate der Fassungen eines Titels fuer `TitelKurz.formate`, `aufloesung`, `hdr` (Server-Sitzung 73, Auftrag 68).
/// Nach der Aufloesung, nicht nach der Herkunft: eine 1080p-MKV ist `bluray`, eine umgewandelte DVD `dvd`. Die Breite
/// zaehlt mit, weil Fassungen ohne Balken flacher sind (1920x800 ist 1080p).
struct FormatMerkmal: Sendable, Equatable {
    /// 3 uhd, 2 bluray, 1 dvd
    var stufen = Set<Int>()
    var breite = 0, hoehe = 0
    var hdr = Set<String>()

    static func stufe(breite: Int, hoehe: Int) -> Int? {
        guard breite > 0, hoehe > 0 else { return nil }
        if breite >= 3000 || hoehe > 1100 { return 3 }
        if breite >= 1200 || hoehe > 600 { return 2 }
        return 1
    }

    mutating func nimm(breite b: Int?, hoehe h: Int?, hdrJSON: String?) {
        guard let b, let h, let st = Self.stufe(breite: b, hoehe: h) else { return }
        stufen.insert(st)
        if (Self.stufe(breite: breite, hoehe: hoehe) ?? 0, breite) < (st, b) { breite = b; hoehe = h }
        if let j = hdrJSON, let a = try? Katalog.ausJSON([String].self, j) {
            hdr.formUnion(a.filter { $0 != HDR.sdr.rawValue })
        }
    }

    var formate: [String]? {
        let r = [3, 2, 1].filter(stufen.contains).map { TitelKurz.formatWerte[3 - $0] }
        return r.isEmpty ? nil : r
    }

    var aufloesung: String? {
        switch Self.stufe(breite: breite, hoehe: hoehe) {
        case 3: return "2160p"
        case 2: return breite >= 1800 || hoehe > 800 ? "1080p" : "720p"
        case 1: return hoehe > 500 ? "576p" : "480p"
        default: return nil
        }
    }

    /// In der Reihenfolge der bekannten Arten, unbekannte danach.
    var hdrListe: [HDR]? {
        guard !hdr.isEmpty else { return nil }
        let bekannt = HDR.bekannt.map(\.rawValue)
        return hdr.sorted { (bekannt.firstIndex(of: $0) ?? 99, $0) < (bekannt.firstIndex(of: $1) ?? 99, $1) }.map(HDR.init(rawValue:))
    }
}

/// Aus einer Fassung: zaehlt sie als DVD-Original oder als umgewandelte Fassung? (Titelliste, `umwandlung`)
struct FassungsMerkmal: Sendable {
    var dvd = false, umgewandelt = false
    mutating func nimm(art: String, rolle: String, videoCodec: String?, bezeichnung: String?) {
        if rolle == DateiRolle.original.rawValue, art == DateiArt.iso.rawValue || art == DateiArt.img.rawValue, videoCodec == VideoCodec.mpeg2.rawValue { dvd = true }
        if rolle == DateiRolle.umwandlung.rawValue, videoCodec == VideoCodec.h264.rawValue, bezeichnung == "umgewandelt" { umgewandelt = true }
    }
}

/// Filter und Reihenfolge fuer `GET /titel` (neben Status, Art, Serie, Suche).
struct TitelFilter: Sendable, Equatable {
    enum Sortierung: String, Sendable, CaseIterable { case name, jahr, hinzugefuegt, laufzeit }
    /// Familie (ID oder Name de/en), Q-ID oder Name eines Genres aus Wikidata (ohne Gross-/Kleinschreibung)
    var genre: String?
    var jahrVon: Int?
    var jahrBis: Int?
    /// Nur Titel mit bekannter FSK <= Wert
    var fsk: Int?
    var sortierung: Sortierung?
    var absteigend = false
    /// "de" oder "en" (Genre-Namen der Kurzfassung)
    var sprache = "de"
    /// Nur Titel mit diesem Stand der DVD-Umwandlung (mehrfach: einer davon).
    var umwandlung: [Umwandlungsstand] = []
    /// Nur verfuegbare (true) oder nicht verfuegbare (false) Titel (`?verfuegbar=`, Server-Sitzung 21).
    var verfuegbar: Bool?
    /// Nur Titel mit einer Fassung in einem dieser Formate (`?format=uhd`, mehrfach: eines davon; Server-Sitzung 73).
    var format: [String] = []
    /// Nur Titel mit (true) bzw. ohne (false) HDR-Fassung (`?hdr=`, Server-Sitzung 73).
    var hdr: Bool?

    var leer: Bool { genre == nil && jahrVon == nil && jahrBis == nil && fsk == nil }
}

/// Ergebnis von `PUT /titel/{id}/identitaet`.
enum IdentitaetsErgebnis {
    case nichtGefunden
    case veraltet(etag: String)
    case gesperrt(Identitaet)
    case ungueltig(feld: String, meldung: Meldung)
    case geaendert(Identitaet, etag: String)
}

extension Katalog {
    /// Je Ordner einer Quelle: ist er gerade da? Einmal je Anfrage.
    func erreichbarkeit() -> [String: Bool] {
        Dictionary(quellen.map { ($0.pfad, Posix.info($0.pfad)?.istVerzeichnis == true) }, uniquingKeysWith: { a, _ in a })
    }

    static func etag(_ titel: Int64, _ version: Int64) -> String { "\"\(titelKennung(titel))-v\(version)\"" }

    /// Ohne Sperre (Aufrufer haelt sie).
    func titelRoh(_ n: Int64) throws -> (Identitaet, TitelArt, version: Int64)? {
        let s = try db.anweisung("SELECT identitaet, art, version FROM titel WHERE id = ?")
        s.binde(1, n)
        guard try s.zeile() else { return nil }
        return (try Self.ausJSON(Identitaet.self, s.text(0)), TitelArt(rawValue: s.text(1)), s.zahl(2))
    }

    /// Ohne Sperre (Aufrufer haelt sie).
    func zeilen() throws -> [TitelZeile] {
        if let z = titelSpeicher { return z }
        var quellen: [Int64: Set<String>] = [:]
        var merkmale: [Int64: FassungsMerkmal] = [:]
        var formate: [Int64: FormatMerkmal] = [:]
        var fehlend = Set<Int64>(), kopiert = Set<Int64>()
        let q = try db.anweisung("SELECT f.titel, d.quelle, f.art, f.rolle, json_extract(f.technik, '$.video.codec'), f.bezeichnung, d.fehlt, d.id, d.pfad, json_extract(f.technik, '$.video.breite'), json_extract(f.technik, '$.video.hoehe'), json_extract(f.technik, '$.video.hdr') FROM fassung f JOIN datei d ON d.id = f.ort")
        while try q.zeile() {
            // Fassung auf einer fehlenden Datei: weder verfuegbar noch umwandelbar
            if q.zahlOderNil(6) != nil { fehlend.insert(q.zahl(0)); continue }
            // Datei wird noch kopiert: nicht verfuegbar, bis das Einlesen sie fertig sieht
            if wirdKopiert.contains(q.zahl(7)) { kopiert.insert(q.zahl(0)); continue }
            // Hinter einem Link, dessen Ziel fehlt (Platte nicht eingehaengt): `quelle_nicht_erreichbar`
            if hinterLinkOhneZiel(quelle: q.text(1), pfad: q.text(8)) { continue }
            quellen[q.zahl(0), default: []].insert(q.text(1))
            merkmale[q.zahl(0), default: FassungsMerkmal()].nimm(art: q.text(2), rolle: q.text(3), videoCodec: q.textOderNil(4), bezeichnung: q.textOderNil(5))
            formate[q.zahl(0), default: FormatMerkmal()].nimm(breite: q.zahlOderNil(9).map(Int.init), hoehe: q.zahlOderNil(10).map(Int.init), hdrJSON: q.textOderNil(11))
        }
        // Poster aus dem Abgleich, sonst ein Vorschaubild (Server-Sitzung 22), sonst das Bild des Kandidaten (Sitzung 60)
        var herkunft: [Int64: String] = [:]
        for k in try titelMitKandidatPoster() { herkunft[k] = "kandidat" }
        let v = try db.anweisung("SELECT titel FROM vorschaubild")
        while try v.zeile() { herkunft[v.zahl(0)] = "vorschaubild" }
        let p = try db.anweisung("SELECT titel FROM abgleich WHERE poster IS NOT NULL")
        while try p.zeile() { herkunft[p.zahl(0)] = "abgleich" }
        let plakate = try serienPoster()
        let meta = try alleMetadaten()
        // Hintergrund (Server-Sitzung 73): Abgleich des Titels, sonst der Serie, sonst Standbild; Logos je TMDB-Eintrag
        var hintergrund: [Int64: String] = [:]
        for t in try sichtbareStandbilder() { hintergrund[t] = "standbild" }
        for t in try db.anweisung("SELECT titel FROM abgleich WHERE hintergrund IS NOT NULL").alleZahlen() { hintergrund[t] = "abgleich" }
        let serienHg = try serienHintergruende(), logos = try logoBekannt()
        let s = try db.anweisung("SELECT id, art, identitaet, angelegt FROM titel")
        var r: [TitelZeile] = []
        var familienJeGenre: [String: [String]] = [:]
        while try s.zeile() {
            let id = s.zahl(0)
            let i = try Self.ausJSON(Identitaet.self, s.text(2))
            r.append(Self.zeile(id: id, art: TitelArt(rawValue: s.text(1)), identitaet: i, angelegt: s.zahl(3), quellen: quellen[id] ?? [],
                                posterHerkunft: herkunft[id], serienPlakat: i.serie.map(Self.serienKennung).flatMap { plakate[$0] } != nil,
                                metadaten: meta[id], familien: &familienJeGenre))
            if let m = merkmale[id] { r[r.count - 1].dvd = m.dvd; r[r.count - 1].umgewandelt = m.umgewandelt }
            if let f = formate[id] { r[r.count - 1].format = f }
            Self.bilderSetzen(&r[r.count - 1], eigen: hintergrund[id], serienHintergruende: serienHg, logos: logos)
            r[r.count - 1].abbildFehlt = fehlend.contains(id) && (quellen[id] ?? []).isEmpty
            r[r.count - 1].wirdKopiert = kopiert.contains(id)
        }
        r.sort(by: Self.vor)
        titelSpeicher = r
        return r
    }

    /// Katalogreihenfolge, nur dass Folgen derselben Serie nach Staffel und Folge stehen (Suche).
    static func folgenVor(_ a: TitelZeile, _ b: TitelZeile) -> Bool {
        (a.sortierung, a.identitaet.serie?.titel ?? "", a.identitaet.serie?.staffel ?? 0, a.identitaet.serie?.folge ?? 0, a.identitaet.jahr ?? 0, a.id)
            < (b.sortierung, b.identitaet.serie?.titel ?? "", b.identitaet.serie?.staffel ?? 0, b.identitaet.serie?.folge ?? 0, b.identitaet.jahr ?? 0, b.id)
    }

    /// Katalogreihenfolge der Titelliste: Sortiername, Jahr, Nummer.
    static func vor(_ a: TitelZeile, _ b: TitelZeile) -> Bool {
        (a.sortierung, a.identitaet.jahr ?? 0, a.id) < (b.sortierung, b.identitaet.jahr ?? 0, b.id)
    }

    /// Eine Zeile der Titelliste aus den Teilen, die `zeilen()` fuer alle und `zeilenErneuern` je Titel liest.
    /// `posterHerkunft`: eigenes Bild (`abgleich`, `vorschaubild`, `kandidat`); das Poster der Serie geht dem Kandidaten
    /// vor und ist das, was `GET /titel/{id}/bilder/poster` vor dem Vorschaubild liefert.
    static func zeile(id: Int64, art: TitelArt, identitaet i: Identitaet, angelegt: Int64, quellen: Set<String>, posterHerkunft: String?,
                      serienPlakat: Bool, metadaten m: Metadatensatz?, familien speicher: inout [String: [String]]) -> TitelZeile {
        let eigen = posterHerkunft == "kandidat" && serienPlakat ? nil : posterHerkunft
        let poster = eigen != nil
        let folgentitel = ([i.serie?.folgentitel] + (m.map { Array($0.folgentitel.values).sorted() } ?? [])).compactMap { $0 }
        let ziel = Titelsuche.Suchform(titel: i.titel, originaltitel: i.originaltitel, serie: i.serie?.titel,
                                       folgentitel: folgentitel.isEmpty ? nil : folgentitel.joined(separator: " "),
                                       staffel: i.serie?.staffel, folge: i.serie?.folge,
                                       jahr: i.jahr ?? m?.erscheinungsdatum.flatMap { Int($0.prefix(4)) },
                                       besetzung: m?.besetzung ?? [], regie: m?.regie ?? [],
                                       inhalt: m.map { Array($0.beschreibung.values) + Array($0.inhalt.values) } ?? [])
        var z = TitelZeile(id: id, art: art, identitaet: i, sortierung: Suche.sortierung(i.titel), ziel: ziel, quellen: quellen, poster: poster,
                           serienPoster: !poster && serienPlakat ? i.serie.map(serienKennung) : nil,
                           angelegt: angelegt, genres: m?.genres ?? [], laufzeit: m?.laufzeit ?? i.laufzeitSoll, fsk: m?.fsk,
                           jahr: i.jahr ?? m?.erscheinungsdatum.flatMap { Int($0.prefix(4)) })
        z.posterHerkunft = serienPlakat && (eigen == nil || eigen == "vorschaubild") ? "serie" : eigen
        if let m, !m.genres.isEmpty { (z.familien, z.sonstige) = Metadatensatz.familien(m.genres, speicher: &speicher) }
        return z
    }

    /// Ohne Sperre. Ersetzt im Speicher der Titelliste nur die Zeilen dieser Titel (neu gelesen; ein
    /// geloeschter Titel faellt weg, ein neuer kommt an seine Stelle in der Reihenfolge), statt den
    /// ganzen Speicher zu leeren (offen.md 56: 0,5 s je Aenderung bei 10.000 Titeln). Bei vielen
    /// Titeln auf einmal (Einlesen eines ganzen Ordners) ist der Neuaufbau billiger.
    func zeilenErneuern<S: Sequence>(_ titel: S) throws where S.Element == Int64 {
        guard var z = titelSpeicher else { return }
        let ids = Set(titel)
        guard !ids.isEmpty else { return }
        guard ids.count <= Self.zeilenEinzelnHoechstens else { titelSpeicher = nil; return }
        titelSpeicher = nil
        z.removeAll { ids.contains($0.id) }
        var familienJeGenre: [String: [String]] = [:]
        let t = try db.anweisung("SELECT art, identitaet, angelegt FROM titel WHERE id = ?")
        let q = try db.anweisung("SELECT d.quelle, f.art, f.rolle, json_extract(f.technik, '$.video.codec'), f.bezeichnung, d.fehlt, d.id, d.pfad, json_extract(f.technik, '$.video.breite'), json_extract(f.technik, '$.video.hoehe'), json_extract(f.technik, '$.video.hdr') FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.titel = ?")
        let p = try db.anweisung("SELECT poster IS NOT NULL FROM abgleich WHERE titel = ?")
        let v = try db.anweisung("SELECT 1 FROM vorschaubild WHERE titel = ?")
        let m = try db.anweisung("SELECT daten FROM metadaten WHERE titel = ?")
        let sp = try db.anweisung("SELECT 1 FROM serienabgleich WHERE serie = ? AND poster IS NOT NULL")
        let hg = try db.anweisung("SELECT hintergrund IS NOT NULL FROM abgleich WHERE titel = ?")
        let sb = try db.anweisung("SELECT freigabe FROM hintergrundbild WHERE titel = ?")
        let serienHg = try serienHintergruende(), logos = try logoBekannt()
        for id in ids.sorted() {
            t.zuruecksetzen(); t.binde(1, id)
            guard try t.zeile() else { continue }
            let i = try Self.ausJSON(Identitaet.self, t.text(1))
            let art = TitelArt(rawValue: t.text(0)), angelegt = t.zahl(2)
            q.zuruecksetzen(); q.binde(1, id)
            var quellen = Set<String>()
            var merkmal = FassungsMerkmal()
            var format = FormatMerkmal()
            var fehlt = false, kopiert = false
            while try q.zeile() {
                if q.zahlOderNil(5) != nil { fehlt = true; continue }
                if wirdKopiert.contains(q.zahl(6)) { kopiert = true; continue }
                if hinterLinkOhneZiel(quelle: q.text(0), pfad: q.text(7)) { continue }
                quellen.insert(q.text(0))
                merkmal.nimm(art: q.text(1), rolle: q.text(2), videoCodec: q.textOderNil(3), bezeichnung: q.textOderNil(4))
                format.nimm(breite: q.zahlOderNil(8).map(Int.init), hoehe: q.zahlOderNil(9).map(Int.init), hdrJSON: q.textOderNil(10))
            }
            p.zuruecksetzen(); p.binde(1, id)
            v.zuruecksetzen(); v.binde(1, id)
            let herkunft: String? = try p.zeile() && p.zahl(0) == 1 ? "abgleich" : v.zeile() ? "vorschaubild"
                : kandidatPoster(id) != nil ? "kandidat" : nil
            m.zuruecksetzen(); m.binde(1, id)
            let meta = try m.zeile() ? (try? Self.ausJSON(Metadatensatz.self, m.text(0))).flatMap { $0.leer ? nil : $0 } : nil
            var plakat = false
            if let k = i.serie.map(Self.serienKennung) { sp.zuruecksetzen(); sp.binde(1, k); plakat = try sp.zeile() }
            var neu = Self.zeile(id: id, art: art, identitaet: i, angelegt: angelegt, quellen: quellen, posterHerkunft: herkunft,
                                 serienPlakat: plakat, metadaten: meta, familien: &familienJeGenre)
            neu.dvd = merkmal.dvd; neu.umgewandelt = merkmal.umgewandelt
            neu.format = format
            hg.zuruecksetzen(); hg.binde(1, id)
            sb.zuruecksetzen(); sb.binde(1, id)
            Self.bilderSetzen(&neu, eigen: try hg.zeile() && hg.zahl(0) == 1 ? "abgleich" : try sb.zeile() && standbildSichtbar(sb.text(0)) ? "standbild" : nil,
                              serienHintergruende: serienHg, logos: logos)
            neu.abbildFehlt = fehlt && quellen.isEmpty
            neu.wirdKopiert = kopiert
            z.insert(neu, at: Self.einfuegestelle(z, neu))
        }
        titelSpeicher = z
    }

    /// Hintergrund und Logo einer Zeile (Server-Sitzung 73): wie `bilder(_:)` der Detailansicht, der Hintergrund des Titels
    /// aus dem Abgleich vor dem der Serie vor dem Standbild; das Logo eines Films seins, einer Folge das ihrer Serie.
    static func bilderSetzen(_ z: inout TitelZeile, eigen: String?, serienHintergruende: Set<String>, logos: Set<String>) {
        let serie = z.identitaet.serie.map(serienKennung)
        if eigen == "abgleich" { z.hintergrundHerkunft = "abgleich" }
        else if let serie, serienHintergruende.contains(serie) { z.hintergrundHerkunft = "serie" }
        else { z.hintergrundHerkunft = eigen }
        if let s = z.identitaet.serie { z.logo = s.tmdbId.map { logos.contains("tv:\($0)") } ?? false }
        else { z.logo = z.identitaet.tmdbId.map { logos.contains("movie:\($0)") } ?? false }
    }

    /// Erste Stelle in der sortierten Liste, die nicht vor `neu` kommt (binaere Suche).
    static func einfuegestelle(_ z: [TitelZeile], _ neu: TitelZeile) -> Int {
        var u = 0, o = z.count
        while u < o {
            let m = (u + o) / 2
            if vor(z[m], neu) { u = m + 1 } else { o = m }
        }
        return u
    }

    /// Ohne Sperre. Die Zeilen aller Folgen einer Serie (Serienposter geaendert).
    func zeilenErneuern(serie kennung: String) throws {
        guard let z = titelSpeicher else { return }
        try zeilenErneuern(z.lazy.filter { $0.identitaet.serie.map(Self.serienKennung) == kennung }.map(\.id))
    }

    /// Ab so vielen Titeln je Aenderung baut der Server die Liste ganz neu (etwa die Dauer des Neuaufbaus).
    static let zeilenEinzelnHoechstens = 2000

    /// Stand der Umwandlung einer DVD-Fassung (`TitelKurz.umwandlung`); `auftrag` ist der offene `video_umwandeln` des Titels.
    static func umwandlung(_ z: TitelZeile, auftrag: AuftragStatus?) -> Umwandlungsstand? {
        if z.umgewandelt { return .fertig }
        if auftrag == .laeuft { return .laeuft }
        if auftrag == .wartet { return .wartet }
        return z.dvd ? .moeglich : nil
    }

    static func kurz(_ z: TitelZeile, relevanz: Double? = nil, erreichbar: [String: Bool], sprache: String = "de",
                     auftraege: [Int64: AuftragStatus] = [:]) -> TitelKurz {
        let genres = GenreFamilien.namen(familien: z.familien, sonstige: z.sonstige, sprache: sprache) { id in
            z.genres.first { $0.id == id }.flatMap { Metadatensatz.text($0.name, sprache) }
        }
        var k = TitelKurz(id: titelKennung(z.id), art: z.art, titel: z.identitaet.titel, originaltitel: z.identitaet.originaltitel,
                          jahr: z.jahr, status: z.identitaet.status, serie: z.identitaet.serie,
                          laufzeitSoll: z.identitaet.laufzeitSoll, poster: z.poster ? posterPfad(z.id) : z.serienPoster.map(serienPosterPfad), tmdbId: z.identitaet.tmdbId,
                          relevanz: relevanz, verfuegbar: z.quellen.contains { erreichbar[$0] == true },
                          genres: genres.isEmpty ? nil : genres, laufzeit: z.laufzeit)
        if !k.verfuegbar { k.verfuegbarGrund = z.abbildFehlt ? "abbild_fehlt" : z.wirdKopiert ? "wird_kopiert" : "quelle_nicht_erreichbar" }
        k.umwandlung = umwandlung(z, auftrag: auftraege[z.id])
        if k.poster != nil { k.posterHerkunft = z.posterHerkunft }
        if let h = z.hintergrundHerkunft { k.hintergrund = hintergrundPfad(z.id); k.hintergrundHerkunft = h }
        if z.logo { k.logo = logoPfad(z.id) }
        k.formate = z.format.formate
        k.aufloesung = z.format.aufloesung
        k.hdr = z.format.hdrListe
        return k
    }

    static func passt(_ z: TitelZeile, _ f: TitelFilter) -> Bool {
        if let g = f.genre {
            if let familie = GenreFamilien.finde(g) {
                guard z.familien.contains(familie.id) else { return false }
            } else {
                let k = g.lowercased()
                guard z.genres.contains(where: { $0.id.lowercased() == k || $0.name.values.contains { $0.lowercased() == k } }) else { return false }
            }
        }
        if f.jahrVon != nil || f.jahrBis != nil {
            guard let j = z.jahr, j >= (f.jahrVon ?? .min), j <= (f.jahrBis ?? .max) else { return false }
        }
        if let grenze = f.fsk {
            guard let x = z.fsk, x <= grenze else { return false }
        }
        return true
    }

    /// Reihenfolge nach `sortierung`; Titel ohne Wert stehen immer hinten, bei Gleichstand gilt die Katalogreihenfolge.
    static func sortiere(_ t: inout [(TitelZeile, Titelsuche.Treffer?)], _ f: TitelFilter) {
        guard let s = f.sortierung else { return }
        let ab = f.absteigend
        // Schluessel einmal berechnen und Indizes sortieren: TitelZeile ist gross, Vertauschen kostet
        // (Lasttest offen.md 56: 10.000 Titel nach Jahr von 107 ms auf wenige ms im Debug-Build).
        var folge = Array(t.indices)
        if s == .name {
            let namen = t.map(\.0.sortierung)
            folge.sort { a, b in namen[a] == namen[b] ? a < b : (ab ? namen[a] > namen[b] : namen[a] < namen[b]) }
        } else {
            let werte: [Double?] = t.map { z in
                switch s {
                case .jahr: z.0.jahr.map(Double.init)
                case .hinzugefuegt: Double(z.0.angelegt)
                case .laufzeit: z.0.laufzeit
                case .name: nil
                }
            }
            folge.sort { a, b in
                switch (werte[a], werte[b]) {
                case let (x?, y?): x == y ? a < b : (ab ? x > y : x < y)
                case (.some, nil): true
                case (nil, .some): false
                default: a < b
                }
            }
        }
        t = folge.map { t[$0] }
    }

    /// `GET /genres`: je Genre-Familie die Zahl der Titel, haeufigste zuerst (Gleichstand in der
    /// Reihenfolge von `GenreFamilien.alle`), `sonstiges` zuletzt; darin je Familie die Genres aus
    /// Wikidata mit ihrer Zahl. Ein Titel zaehlt je Familie einmal.
    func genres(sprache: String) throws -> GenreListe {
        let alle = try db.mitSperre { try zeilen() }
        let s = GenreFamilien.istEnglisch(sprache) ? "en" : "de"
        var jeFamilie: [String: Int] = [:]
        var jeGenre: [String: [String: (Metadatensatz.Genre, Int)]] = [:]
        var speicher: [String: [String]] = [:]
        for z in alle {
            for f in z.familien { jeFamilie[f, default: 0] += 1 }
            for g in z.genres {
                var familien = Metadatensatz.familien([g], speicher: &speicher).familien
                if familien.isEmpty { familien = [GenreFamilien.sonstiges] }
                for f in familien { jeGenre[f, default: [:]][g.id, default: (g, 0)].1 += 1 }
            }
        }
        func ordnen(_ a: Genre, _ b: Genre) -> Bool { (b.anzahl, a.name.lowercased()) < (a.anzahl, b.name.lowercased()) }
        let e = jeFamilie.compactMap { id, n -> Genre? in
            guard let f = GenreFamilien.familie(id) else { return nil }
            let teile = (jeGenre[id] ?? [:]).values.compactMap { g, n in
                Metadatensatz.text(g.name, s).map { Genre(id: g.id, name: $0, anzahl: n) }
            }.sorted(by: ordnen)
            return Genre(id: id, name: f.name(s), anzahl: n, genres: teile)
        }.sorted { a, b in
            let sa = a.id == GenreFamilien.sonstiges, sb = b.id == GenreFamilien.sonstiges
            if sa != sb { return sb }
            return a.anzahl != b.anzahl ? a.anzahl > b.anzahl : GenreFamilien.position(a.id) < GenreFamilien.position(b.id)
        }
        return GenreListe(eintraege: e, sprache: Sprachcode.normalisiere(s) ?? "ger")
    }

    /// `GET /titel`. `ab` ist die Position aus dem Cursor.
    func titelSuchen(suche: String?, status: [Zuordnungsstatus], art: TitelArt?, serie: Int?, serienKennung: String? = nil,
                     filter: TitelFilter = TitelFilter(), profil: ProfilZeile? = nil, limit: Int, ab: Int, erreichbar: [String: Bool]) throws -> Suchergebnis {
        let (alle, auftraege) = try db.mitSperre { (try zeilen(), try offeneVideoauftraege()) }
        let anfrage = Titelsuche.Anfrage(suche ?? "")
        var treffer: [(TitelZeile, Titelsuche.Treffer?)] = []
        for z in alle {
            if !status.isEmpty, !status.contains(z.identitaet.status) { continue }
            if let art, z.art != art { continue }
            if let serie, z.identitaet.serie?.tmdbId != serie { continue }
            if let serienKennung, z.identitaet.serie.map(Self.serienKennung) != serienKennung { continue }
            if !filter.leer, !Self.passt(z, filter) { continue }
            if let v = filter.verfuegbar, z.quellen.contains(where: { erreichbar[$0] == true }) != v { continue }
            if !filter.format.isEmpty, !(z.format.formate ?? []).contains(where: filter.format.contains) { continue }
            if let h = filter.hdr, z.format.hdr.isEmpty == h { continue }
            if !filter.umwandlung.isEmpty {
                guard let u = Self.umwandlung(z, auftrag: auftraege[z.id]), filter.umwandlung.contains(u) else { continue }
            }
            // Altersfreigabe des Profils (Server-Sitzung 14): wie ein Filter, vor dem Blaettern
            if let p = profil, !p.siehtAlles, !p.sieht(fsk: z.fsk) { continue }
            if anfrage.leer { treffer.append((z, nil)); continue }
            if let r = Titelsuche.treffer(anfrage, z.ziel) { treffer.append((z, r)) }
        }
        if filter.sortierung != nil { Self.sortiere(&treffer, filter) } else if !anfrage.leer {
            // Guete, dann Katalogreihenfolge; Folgen einer Serie nach Staffel und Folge
            // Ganzzahlige Schluessel (Rang, Abdeckung, Katalogreihenfolge) statt Vergleich der Zeilen: 10.000
            // Treffer sortieren sonst laenger als die Suche selbst (Lasttest)
            let schluessel = treffer.map { $0.1!.rang * 10_000 + Int(((1 - $0.1!.abdeckung) * 9999).rounded()) }
            var folge = Array(treffer.indices)
            folge.sort { a, b in schluessel[a] != schluessel[b] ? schluessel[a] < schluessel[b] : a < b }
            // Folgen derselben Serie stehen im Katalog beieinander: dort nach Staffel und Folge
            var i = 0
            while i < folge.count {
                var j = i + 1
                if let serie = treffer[folge[i]].0.identitaet.serie?.titel {
                    while j < folge.count, schluessel[folge[j]] == schluessel[folge[i]], treffer[folge[j]].0.identitaet.serie?.titel == serie { j += 1 }
                    if j - i > 1 { folge[i..<j].sort { Self.folgenVor(treffer[$0].0, treffer[$1].0) } }
                }
                i = j
            }
            treffer = folge.map { treffer[$0] }
        }
        let seite = treffer.dropFirst(ab).prefix(limit)
        let eintraege = seite.map { z, r in
            var k = Self.kurz(z, relevanz: r?.relevanz, erreichbar: erreichbar, sprache: filter.sprache, auftraege: auftraege)
            k.trefferGrund = r?.grund
            return k
        }
        let naechste = ab + eintraege.count
        return Suchergebnis(eintraege: eintraege, weiter: naechste < treffer.count ? "s\(naechste)" : nil, gesamt: treffer.count)
    }

    /// Fassungen als `Datei`; `titel` oder `fassung` waehlt aus.
    private func dateien(titel: Int64? = nil, fassung: Int64? = nil, erreichbar: [String: Bool]) throws -> [Datei] {
        let s = try db.anweisung("""
            SELECT f.id, f.titel, f.art, f.rolle, f.abgeleitet_von, f.bezeichnung, f.technik,
                   d.id, d.quelle, d.pfad, d.groesse, d.gesehen, d.fehlt, d.sha256
            FROM fassung f JOIN datei d ON d.id = f.ort
            WHERE \(titel != nil ? "f.titel" : "f.id") = ? ORDER BY f.rolle <> 'original', f.id
            """)
        s.binde(1, titel ?? fassung ?? 0)
        let namen = Dictionary(quellen.map { ($0.pfad, $0.id) }, uniquingKeysWith: { a, _ in a })
        let doppel = try db.anweisung("SELECT id, quelle, pfad, groesse, gesehen FROM datei WHERE doppel_von = ? ORDER BY id")
        var r: [Datei] = []
        while try s.zeile() {
            let quellpfad = s.text(8)
            let groesse = s.zahl(10)
            // Fehlt die Datei (nur die Sidecar ist da), nennt `zuletzt_gesehen` das Einlesen, das sie vermisste
            let fehlt = s.zahlOderNil(12)
            let sha256 = s.textOderNil(13)
            let ort = Speicherort(id: Self.ortKennung(s.zahl(7)), quelleId: namen[quellpfad] ?? "qu-?", pfad: s.text(9),
                                  groesse: groesse, sha256: sha256, zuletztGesehen: Zeitformat.iso(fehlt ?? max(s.zahl(11), letzterBlick[quellpfad] ?? 0)),
                                  erreichbar: fehlt == nil && erreichbar[quellpfad] == true && !hinterLinkOhneZiel(quelle: quellpfad, pfad: s.text(9)))
            // Hardlinks und Links auf dieselbe Datei (Katalog+Doppel)
            var orte = [ort]
            doppel.zuruecksetzen(); doppel.binde(1, s.zahl(7))
            while try doppel.zeile() {
                orte.append(Speicherort(id: Self.ortKennung(doppel.zahl(0)), quelleId: namen[doppel.text(1)] ?? "qu-?", pfad: doppel.text(2),
                                        groesse: doppel.zahl(3), sha256: sha256, zuletztGesehen: Zeitformat.iso(max(doppel.zahl(4), letzterBlick[doppel.text(1)] ?? 0)),
                                        erreichbar: erreichbar[doppel.text(1)] == true))
            }
            r.append(Datei(id: Self.dateiKennung(s.zahl(0)), titelId: Self.titelKennung(s.zahl(1)), art: DateiArt(rawValue: s.text(2)),
                           rolle: DateiRolle(rawValue: s.text(3)), abgeleitetVon: s.zahlOderNil(4).map(Self.dateiKennung),
                           herkunft: s.text(3) == DateiRolle.umwandlung.rawValue ? .umwandler : .original, bezeichnung: s.textOderNil(5), groesse: groesse, sha256: sha256, speicherorte: orte,
                           technik: try Self.ausJSON(Technik.self, s.text(6))))
        }
        // Begleitton: Spuren der gueltigen Tondatei hinter den eigenen (Auftrag Server 70)
        for k in r.indices {
            guard let n = Zugang.nummer(r[k].id, praefix: "dat-") else { continue }
            r[k].technik.audio += try begleittonSpuren(n)
        }
        return r
    }

    func titel(_ n: Int64, erreichbar: [String: Bool], sprache: String = "de") throws -> (Titel, etag: String)? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT art, identitaet, version, angelegt, geaendert FROM titel WHERE id = ?")
            s.binde(1, n)
            guard try s.zeile() else { return nil }
            let meta = try metadatenRoh(n)
            let t = Titel(id: Self.titelKennung(n), art: TitelArt(rawValue: s.text(0)),
                          identitaet: try Self.ausJSON(Identitaet.self, s.text(1)),
                          fassungen: try dateien(titel: n, erreichbar: erreichbar),
                          bilder: try bilder(n),
                          metadaten: meta.flatMap { $0.0.leer ? nil : $0.0.fuer(sprache: sprache, geholt: $0.geholt) },
                          angelegtAm: Zeitformat.iso(s.zahl(3)), geaendertAm: Zeitformat.iso(s.zahl(4)),
                          letztePruefung: try pruefberichteRoh(n).first?.kurz)
            // Sprache gehoert in den ETag: dieselbe Version in en ist eine andere Darstellung
            var etag = Self.etag(n, s.zahl(2), metadaten: meta?.geholt)
            if meta != nil, sprache != "de" { etag = String(etag.dropLast()) + "-\(sprache)\"" }
            return (t, etag)
        }
    }

    func identitaet(_ n: Int64) throws -> (Identitaet, etag: String)? {
        try db.mitSperre { try titelRoh(n).map { ($0.0, Self.etag(n, $0.version)) } }
    }

    /// nil, wenn es den Titel nicht gibt.
    func fassungen(titel n: Int64, erreichbar: [String: Bool]) throws -> [Datei]? {
        try db.mitSperre {
            guard try titelRoh(n) != nil else { return nil }
            return try dateien(titel: n, erreichbar: erreichbar)
        }
    }

    func datei(_ fassung: Int64, erreichbar: [String: Bool]) throws -> Datei? {
        if Self.istBegleitton(fassung) { return try db.mitSperre { try begleittonDatei(fassung, erreichbar: erreichbar) } }
        return try db.mitSperre { try dateien(fassung: fassung, erreichbar: erreichbar).first }
    }

    // MARK: Identitaet aendern

    /// Regeln aus der Beschreibung (`PUT /titel/{id}/identitaet`): `bestaetigt` sperrt, ein gesperrter
    /// Titel aendert sich nur mit `gesperrt: false` im selben Aufruf, `If-Match` gegen gleichzeitige
    /// Aenderung. Eine neue `tmdb_id` oder `wikidata_id` wird `vorschlag` (Daten holen kommt mit der
    /// Anreicherung). Die Sidecar-Dateien zieht der Aufrufer danach nach (`sidecarsSchreiben`).
    func identitaetAendern(_ n: Int64, _ a: IdentitaetAenderung, wennGleich: String?, von: String,
                           jetzt: Int64) throws -> IdentitaetsErgebnis {
        let r = try db.mitSperre { () throws -> IdentitaetsErgebnis in
            try db.transaktion {
                guard let (alt, altArt, version) = try titelRoh(n) else { return .nichtGefunden }
                let etag = Self.etag(n, version)
                if let w = wennGleich, w != "*", !w.split(separator: ",").contains(where: { Self.ohneMetadatenZusatz($0.ohneRand(" ")) == etag }) {
                    return .veraltet(etag: etag)
                }
                if alt.gesperrt, a.gesperrt != false { return .gesperrt(alt) }

                var i = alt
                var art = altArt
                if let t = a.titel {
                    let t = t.ohneRand(" ")
                    guard !t.isEmpty, t.count <= 300 else { return .ungueltig(feld: "titel", meldung: Meldung("laenge", ["von": .ganz(1), "bis": .ganz(300)])) }
                    i.titel = t
                }
                switch a.originaltitel { case .unveraendert: break; case .loeschen: i.originaltitel = nil; case let .setzen(o): i.originaltitel = o }
                switch a.jahr {
                case .unveraendert: break
                case .loeschen: i.jahr = nil
                case let .setzen(j):
                    guard (1870...2100).contains(j) else { return .ungueltig(feld: "jahr", meldung: Meldung("bereich", ["von": .ganz(1870), "bis": .ganz(2100)])) }
                    i.jahr = j
                }
                var neueKennung = false
                switch a.tmdbId {
                case .unveraendert: break
                case .loeschen: i.tmdbId = nil
                case let .setzen(t):
                    guard t > 0 else { return .ungueltig(feld: "tmdb_id", meldung: Meldung("positive_zahl")) }
                    neueKennung = neueKennung || t != alt.tmdbId
                    i.tmdbId = t
                }
                switch a.wikidataId {
                case .unveraendert: break
                case .loeschen: i.wikidataId = nil
                case let .setzen(w):
                    guard w.count >= 2, w.first == "Q", w.dropFirst().allSatisfy(\.isNumber) else {
                        return .ungueltig(feld: "wikidata_id", meldung: Meldung("wikidata_kennung"))
                    }
                    neueKennung = neueKennung || w != alt.wikidataId
                    i.wikidataId = w
                }
                switch a.serie { case .unveraendert: break; case .loeschen: i.serie = nil; case let .setzen(s): i.serie = s }
                if let neu = a.art {
                    guard neu.istBekannt else { return .ungueltig(feld: "art", meldung: Meldung("eins_von", ["werte": .liste([.text("film"), .text("folge"), .text("extra")])])) }
                    art = neu
                }
                if let s = a.status, !s.istBekannt { return .ungueltig(feld: "status", meldung: Meldung("eins_von", ["werte": .liste([.text("bestaetigt"), .text("vorschlag"), .text("offen")])])) }
                if let notiz = a.notiz?.ohneRand(" "), !notiz.isEmpty {
                    i.belege.append(Beleg(feld: "notiz", quelle: .nutzer, wert: .text(String(notiz.prefix(2000))), passt: nil))
                }

                if let s = a.status { i.status = s } else if neueKennung { i.status = .vorschlag }
                if a.gesperrt == false {
                    i.gesperrt = false; i.gesperrtAm = nil; i.gesperrtVon = nil
                }
                if i.status == .bestaetigt, a.status == .bestaetigt, a.gesperrt != false {
                    i.gesperrt = true; i.gesperrtAm = Zeitformat.iso(jetzt); i.gesperrtVon = von
                } else if a.gesperrt == true {
                    i.gesperrt = true; i.gesperrtAm = Zeitformat.iso(jetzt); i.gesperrtVon = von
                }
                i.herkunft = .nutzer

                let s = try db.anweisung("UPDATE titel SET identitaet = ?, art = ?, version = version + 1, geaendert = ? WHERE id = ?")
                s.binde(1, try Self.json(i)); s.binde(2, art.rawValue); s.binde(3, jetzt); s.binde(4, n)
                try s.fertig()
                return .geaendert(i, etag: Self.etag(n, version + 1))
            }
        }
        if case let .geaendert(i, _) = r {
            vergessen(titel: [n])
            ereignisse?.senden(.zuordnungGeaendert, ["titel_id": .text(Self.titelKennung(n)), "status": .text(i.status.rawValue)])
        }
        return r
    }

    // MARK: Sidecar

    /// Schreibt `<Datei>.mediathek.json` neben jede Datei mit einer Fassung dieses Titels, jeweils mit
    /// allen Titeln dieser Datei, auch neben jeden weiteren Speicherort (Hardlink, Link): sonst liegt
    /// dort eine alte Sidecar, die ein neu aufgebauter Katalog uebernaehme (Akte X, docs/offen.md 38).
    /// Fehler (Quelle nur lesbar) landen im Log und brechen nichts ab.
    @discardableResult
    func sidecarsSchreiben(titel n: Int64, jetzt: Int64 = Posix.jetzt, leise: Bool = false) -> Int {
        guard sidecarsAn else { return 0 }
        let ziele: [(Ort, [Ort], [SidecarJeDatei.TitelTeil], DateiArt, SidecarJeDatei.Umwandlung?, Technik?, String?)]
        do {
            ziele = try db.mitSperre {
                let o = try db.anweisung("SELECT DISTINCT ort FROM fassung WHERE titel = ?")
                o.binde(1, n)
                var orteIds: [Int64] = []
                while try o.zeile() { orteIds.append(o.zahl(0)) }
                var r: [(Ort, [Ort], [SidecarJeDatei.TitelTeil], DateiArt, SidecarJeDatei.Umwandlung?, Technik?, String?)] = []
                for id in orteIds {
                    guard let ort = try orte("SELECT id, quelle, pfad, groesse, geaendert FROM datei WHERE id = ?", id).first else { continue }
                    let f = try db.anweisung("SELECT f.titel, f.playlist, f.technik, t.art, t.identitaet, f.art, f.id, f.rolle FROM fassung f JOIN titel t ON t.id = f.titel WHERE f.ort = ? ORDER BY f.id")
                    f.binde(1, id)
                    var teile: [SidecarJeDatei.TitelTeil] = []
                    var art = Technikleser.dateiArt(ort.pfad)
                    var umwandlung: SidecarJeDatei.Umwandlung?
                    var techniken: [Technik] = []
                    while try f.zeile() {
                        if f.text(7) == DateiRolle.umwandlung.rawValue, umwandlung == nil { umwandlung = try umwandlungFuerSidecar(fassung: f.zahl(6), jetzt: jetzt) }
                        let technik = try Self.ausJSON(Technik.self, f.text(2))
                        techniken.append(technik)
                        teile.append(.init(titelId: Self.titelKennung(f.zahl(0)), art: TitelArt(rawValue: f.text(3)),
                                           playlist: f.text(1).isEmpty ? nil : f.text(1), dauer: technik.dauer,
                                           identitaet: try Self.ausJSON(Identitaet.self, f.text(4))))
                        art = DateiArt(rawValue: f.text(5))
                    }
                    let weitere = try orte("SELECT id, quelle, pfad, groesse, geaendert FROM datei WHERE doppel_von = ? ORDER BY id", id)
                    // Technik nur bei genau einer Fassung und gelesenem Video oder Ton (sonst fehlt sie)
                    let einzig = techniken.count == 1 && (techniken[0].video != nil || !techniken[0].audio.isEmpty) ? techniken[0] : nil
                    let h = try db.anweisung("SELECT sha256 FROM datei WHERE id = ?")
                    h.binde(1, id)
                    let sha256 = try h.zeile() ? h.textOderNil(0) : nil
                    r.append((ort, weitere, teile, art, umwandlung, einzig, sha256))
                }
                return r
            }
        } catch {
            logger.error("Sidecar fuer \(Self.titelKennung(n)): \(error)")
            return 0
        }
        var geschrieben = 0
        var gescheitert = 0
        defer { sidecarErgebnis(titel: n, gescheitert: gescheitert > 0) }
        for (ort, weitere, teile, art, umwandlung, technik, sha256) in ziele {
            let sc = SidecarJeDatei(datei: .init(art: art, groesse: Int64(ort.groesse), sha256: sha256, pfade: ([ort] + weitere).map(\.pfad),
                                                 herkunft: umwandlung == nil ? nil : .umwandler, umwandlung: umwandlung, technik: technik), titel: teile,
                                    geschriebenAm: Zeitformat.iso(jetzt))
            for o in [ort] + weitere {
                do {
                    try sc.schreiben(zu: o.vollerPfad)
                    geschrieben += 1
                } catch {
                    gescheitert += 1
                    if !leise { logger.warning("Sidecar neben \(o.vollerPfad) nicht geschrieben: \(error)") }
                }
            }
        }
        return geschrieben
    }

    /// Was der Umwandler fuer diese Fassung getan hat (Sidecar `datei.umwandlung`, protokoll-3):
    /// aus dem fertigen Auftrag mit diesem Ergebnis, `quelle` = Pfad des Originals in der Quelle.
    /// `umwandler` ist der Name des Tokens (die Version kennt der Server nicht), `erzeugt_am` das Ende
    /// des Auftrags bzw. die Annahme des Ergebnisses. Ohne Auftrag (z. B. von Hand eingetragen) nil.
    private func umwandlungFuerSidecar(fassung: Int64, jetzt: Int64) throws -> SidecarJeDatei.Umwandlung? {
        let a = try db.anweisung("""
            SELECT a.art, a.anlage, a.bearbeiter, a.beendet, d.pfad FROM auftrag a
            JOIN fassung f ON f.id = ? JOIN fassung o ON o.id = f.abgeleitet_von JOIN datei d ON d.id = o.ort
            WHERE a.ergebnis = ? ORDER BY a.id DESC LIMIT 1
            """)
        a.binde(1, fassung); a.binde(2, fassung)
        guard try a.zeile() else { return nil }
        let anlage = try? Self.ausJSON(AuftragAnlage.self, a.text(1))
        return SidecarJeDatei.Umwandlung(art: AuftragArt(rawValue: a.text(0)), quelle: a.text(4),
                                         ziel: anlage?.ziel.flatMap { try? JSONWert.aus($0) }, parameter: anlage?.parameter,
                                         umwandler: a.textOderNil(2), erzeugtAm: Zeitformat.iso(a.zahlOderNil(3) ?? jetzt))
    }
}
