#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
import FilmhortKern
import FilmhortProtokoll

/// Auftrag `video_umwandeln` (Server-Sitzung 15, docs/umwandler.md 9): ein DVD-Titel nach H.264.
/// Das Apple TV hat keinen MPEG-2-Decoder; die DVD-Abbilder spielen dort nur umgewandelt.
///
/// Der Server dekodiert nichts. Er liest beim Anlegen die IFO ueber den Kern und legt alles, was der
/// Umwandler braucht, in `parameter`: Titelnummer, Seitenverhaeltnis, Art der Bilder, Ton- und
/// Untertitelstroeme mit Sprache, Farbtabelle der Untertitel, Kapitel und Abschnitte des Titelstroms
/// (Byte-Bereiche an VOBU-Grenzen). Der Umwandler holt die Abschnitte ueber `GET /dateien/{id}/titelstrom`
/// mit Range und kann so nach einem Abbruch beim naechsten Abschnitt weitermachen.
extension Katalog {
    /// Laenge eines Abschnitts (Sekunden): klein genug, dass ein Abbruch wenig kostet, gross genug, dass
    /// die Naehte (je eine im fertigen Film) selten sind.
    static let abschnittSekunden = 300.0
    static let crfStandard = 18

    /// Vor `auftragAnlegen`: bei `video_umwandeln` den DVD-Titel der Fassung lesen und `parameter`
    /// ergaenzen (Abbild oeffnen kostet Zeit, deshalb ausserhalb der Sperre). Andere Arten unveraendert.
    func auftragVorbereiten(_ a: AuftragAnlage) async throws -> AuftragAnlage {
        if a.art == .hintergrundbild { return try await hintergrundVorbereiten(a) }
        if Self.begleittonGewuenscht(a) { return try await begleittonVorbereiten(a) }
        guard a.art == .videoUmwandeln || a.art == .vorschaubild else { return a }
        let (fassung, ort, technik) = try db.mitSperre { () throws -> (Int64, Ort, Technik) in
            let (f, _, t) = try fassungFuer(a)
            guard let o = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", f).first else {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("original_weg"))
            }
            let fehlt = try db.anweisung("SELECT 1 FROM datei WHERE id = ? AND fehlt IS NOT NULL")
            fehlt.binde(1, o.id)
            if try fehlt.zeile() { throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("datei_fehlt", ["datei_id": .text(Self.dateiKennung(f))])) }
            return (f, o, t)
        }
        guard [.iso, .img].contains(technik.container), let playlist = technik.playlist, !playlist.name.lowercased().hasSuffix(".mpls") else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung(a.art == .vorschaubild ? "vorschaubild_nur_dvd" : "video_umwandeln_nur_dvd"))
        }
        if a.art == .vorschaubild {
            let dvd: [String: JSONWert]
            do { dvd = try await Self.dvdParameter(pfad: ort.vollerPfad, titelName: playlist.name, technik: technik) } catch let f as AuftragsFehler {
                throw f
            } catch {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("dvd_unlesbar", ["grund": .text("\(error)")]))
            }
            guard let p = Self.vorschauParameter(dvd) else { throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("vorschaubild_nur_dvd")) }
            var r = a
            r.dateiId = Self.dateiKennung(fassung)
            r.parameter = p
            r.ziel = nil
            return r
        }
        if let v = technik.video?.codec, v != .mpeg2 {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("video_schon", ["codec": .text(v.rawValue)]))
        }
        var p = a.parameter ?? [:]
        let crf = p["crf"]?.ganz ?? Self.crfStandard
        guard (10...30).contains(crf) else { throw AuftragsFehler.ungueltig(feld: "parameter.crf", meldung: Meldung("bereich", ["von": .ganz(10), "bis": .ganz(30)])) }
        p["crf"] = .ganz(crf)
        if let n = p["nur_sekunden"] {
            guard let s = n.ganz, s >= 10 else { throw AuftragsFehler.ungueltig(feld: "parameter.nur_sekunden", meldung: Meldung("bereich", ["von": .ganz(10), "bis": .ganz(86400)])) }
            p["nur_sekunden"] = .ganz(s)
        }
        if let pr = p["preset"] {
            let erlaubt = ["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow"]
            guard let t = pr.text, erlaubt.contains(t) else {
                throw AuftragsFehler.ungueltig(feld: "parameter.preset", meldung: Meldung("eins_von", ["werte": .liste(erlaubt.map { .text($0) })]))
            }
        }
        let dvd: [String: JSONWert]
        do { dvd = try await Self.dvdParameter(pfad: ort.vollerPfad, titelName: playlist.name, technik: technik) } catch let f as AuftragsFehler {
            throw f
        } catch {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("dvd_unlesbar", ["grund": .text("\(error)")]))
        }
        for (k, w) in dvd { p[k] = w }
        var r = a
        r.dateiId = Self.dateiKennung(fassung)
        r.parameter = p
        r.ziel = Umwandlungsziel(container: .mkv, video: .h264)
        return r
    }

    /// Was der Umwandler zum DVD-Titel braucht (ohne crf, preset, nur_sekunden).
    static func dvdParameter(pfad: String, titelName: String, technik: Technik) async throws -> [String: JSONWert] {
        let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(try LokaleDatei(pfad: pfad)))
        let disc = try await DVDDisc.open(dateien)
        guard let titel = disc.titel.first(where: { $0.name == titelName }) else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("dvd_titel_fehlt", ["titel": .text(titelName)]))
        }
        let strom: Titelstrom
        do { strom = try await Titelstrom.dvd(dateien, disc, titel: titel) } catch let f as Titelstrom.Fehler {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("dvd_titelstrom", ["grund": .text(f.description)]))
        }
        let satz = disc.titelsaetze[titel.titelsatz]
        let kette = titel.ketten.first.flatMap { satz?.ketten[$0] }
        var p: [String: JSONWert] = [
            "dvd_titel": .ganz(titel.nummer),
            "seitenverhaeltnis": .text(titel.video.seitenverhaeltnis),
            "norm": .text(titel.video.norm.rawValue),
            "dauer": .zahl((titel.dauer * 1000).rounded() / 1000),
            "groesse": .ganz(Int(strom.groesse)),
        ]
        // Bilder: weicher Pulldown (gespeichert 23,976, als Halbbilder wiederholt) -> 24p; echter
        // Zeilensprung -> Deinterlacing; sonst unveraendert.
        let v = technik.video
        let bild = v?.filmBildrate != nil ? "weicher_pulldown" : v?.zeilensprung == true ? "zeilensprung" : "progressiv"
        p["bild"] = .text(bild)
        p["bildrate"] = .zahl(v?.filmBildrate ?? titel.video.bildrate)
        p["ton"] = .liste(titel.audio.map { a in
            var t: [String: JSONWert] = ["strom": .ganz(a.kennung), "codec": .text(Self.dvdTonCodec(a.format)), "kanaele": .ganz(a.kanaele)]
            if let s = a.sprache.flatMap(Sprachcode.normalisiere) { t["sprache"] = .text(s) }
            if a.zusatz >= 3 { t["kommentar"] = .bool(true) }
            return .objekt(t)
        })
        p["untertitel"] = .liste(titel.untertitel.map { u in
            var t: [String: JSONWert] = ["strom": .ganz(u.kennung)]
            if let s = u.sprache.flatMap(Sprachcode.normalisiere) { t["sprache"] = .text(s) }
            if u.zusatz == 9 { t["erzwungen"] = .bool(true) }
            return .objekt(t)
        })
        if let f = kette?.farbtabelle, f.count == 16 { p["farbtabelle"] = .liste(f.map { .text(Self.rgb($0)) }) }
        p["kapitel"] = .liste(titel.kapitelStarts.map { .zahl(($0 * 1000).rounded() / 1000) })
        p["abschnitte"] = .liste(Self.abschnitte(strom, kette: kette, zeitkarte: titel.ketten.first.flatMap { satz?.zeitkarten[$0] },
                                                 dauer: titel.dauer).map { a in
            .objekt(["von": .ganz(Int(a.von)), "bis": .ganz(Int(a.bis)), "start": .zahl(a.start)])
        })
        return p
    }

    static func dvdTonCodec(_ f: DVDAudio.Format) -> String {
        switch f {
        case .ac3: "ac3"
        case .dts: "dts"
        case .lpcm: "pcm"
        case .mpeg1, .mpeg2: "mp2"
        case .sdds, .unbekannt: "unbekannt"
        }
    }

    /// 0x00YYCrCb (BT.601, begrenzter Bereich) -> `rrggbb`.
    static func rgb(_ ycrcb: UInt32) -> String {
        let y = Double((ycrcb >> 16) & 0xFF), cr = Double((ycrcb >> 8) & 0xFF) - 128, cb = Double(ycrcb & 0xFF) - 128
        func k(_ x: Double) -> Int { Int(max(0, min(255, x.rounded()))) }
        let yy = 1.164 * (y - 16)
        let r = k(yy + 1.596 * cr), g = k(yy - 0.813 * cr - 0.391 * cb), b = k(yy + 2.018 * cb)
        return [r, g, b].map { let h = String($0, radix: 16); return h.count == 1 ? "0" + h : h }.joined()
    }

    struct Abschnitt: Equatable { var von: UInt64; var bis: UInt64; var start: Double }

    /// Byte-Bereiche im Titelstrom zu je etwa `abschnittSekunden`, an VOBU-Grenzen aus der Zeitkarte
    /// (Eintrag i zeigt auf die VOBU zur Zeit (i+1) * Einheit); ohne Zeitkarte an Zellgrenzen.
    static func abschnitte(_ t: Titelstrom, kette: DVDProgrammkette?, zeitkarte: DVDZeitkarte?, dauer: Double) -> [Abschnitt] {
        /// Sektor des Titelsatzes -> Byte im Titelstrom (nil, wenn er in keinem Teil liegt).
        func lage(_ sektor: UInt32) -> UInt64? {
            let b = UInt64(sektor) * 2048
            return t.teile.lazy.compactMap { $0.lage(b) }.first
        }
        var grenzen: [(UInt64, Double)] = [(0, 0)]
        if let z = zeitkarte, z.einheit > 0, !z.eintraege.isEmpty {
            var naechste = abschnittSekunden
            for (i, e) in z.eintraege.enumerated() {
                let zeit = Double((i + 1) * z.einheit)
                guard zeit >= naechste, zeit < dauer - 30, let b = lage(e.sektor), b > grenzen.last!.0 else { continue }
                grenzen.append((b, zeit))
                naechste = zeit + abschnittSekunden
            }
        } else if let k = kette {
            var zeit = 0.0, naechste = abschnittSekunden
            var zellen = k.zellen.filter { !$0.winkelblock || $0.block == .erste }
            if !zellen.isEmpty { zellen.removeLast() }
            for z in zellen {
                zeit += z.dauer
                guard zeit >= naechste, let b = lage(z.letzterSektor + 1), b > grenzen.last!.0 else { continue }
                grenzen.append((b, zeit))
                naechste = zeit + abschnittSekunden
            }
        }
        let ende = t.groesse
        return grenzen.enumerated().map { i, g in
            Abschnitt(von: g.0, bis: i + 1 < grenzen.count ? grenzen[i + 1].0 : ende, start: g.1)
        }
    }

    // MARK: Warteschlange

    /// Nummern der wartenden Auftraege in der Reihenfolge der Vergabe. Ohne Sperre.
    /// Andere Arten zuerst (klein, aelteste zuerst), dann `video_umwandeln` nach `umwandlungReihenfolge`:
    /// Titel mit Fortschritt (nicht gesehen, in irgendeinem Profil; zuletzt geschaut zuerst), dann nach Jahr
    /// (neuere zuerst, ohne Jahr zuletzt), dann aelteste zuerst.
    /// Hoechstens so viele Titel je `POST /auftraege/stapel` (eine Staffel hat selten mehr als 30 Folgen).
    static let stapelHoechstens = 500

    /// Ein Auftrag je Titel in dieser Reihenfolge (doppelte Titel einmal). Bei `video_umwandeln` fallen
    /// Titel mit einer Fassung `umgewandelt` heraus (`schon_umgewandelt`); sonst wie `POST /auftraege`.
    func stapelAnlegen(_ s: AuftragsStapel, titel: [String], jetzt: Int64) async throws -> StapelErgebnis {
        var gesehen = Set<String>(), r = StapelErgebnis(eintraege: [], neu: 0, abgelehnt: [])
        let umgewandelt = try db.mitSperre { Set(try zeilen().filter(\.umgewandelt).map(\.id)) }
        func ablehnen(_ id: String, _ m: Meldung) {
            r.abgelehnt.append(.init(titelId: id, grund: m.text, grundCode: m.code, grundWerte: m.werteOderNil))
        }
        for id in titel where gesehen.insert(id).inserted {
            if s.art == .videoUmwandeln, let n = Zugang.nummer(id, praefix: "tit-"), umgewandelt.contains(n) {
                ablehnen(id, Meldung("schon_umgewandelt", ["titel_id": .text(id)])); continue
            }
            do {
                let v = try await auftragVorbereiten(AuftragAnlage(art: s.art, titelId: id, ziel: s.ziel, parameter: s.parameter))
                let (a, neu) = try auftragAnlegen(v, jetzt: jetzt)
                r.eintraege.append(a)
                if neu { r.neu += 1 }
            } catch let AuftragsFehler.ungueltig(_, m) {
                ablehnen(id, m)
            }
        }
        // Plaetze nach dem letzten Anlegen (die ersten Eintraege kannten die spaeteren nicht)
        let schlange = try db.mitSperre { try warteschlange() }
        for i in r.eintraege.indices where r.eintraege[i].status == .wartet {
            if let n = Zugang.nummer(r.eintraege[i].id, praefix: "auf-"), let p = schlange.firstIndex(of: n) { r.eintraege[i].platz = p + 1 }
        }
        return r
    }

    func warteschlange() throws -> [Int64] {
        let s = try db.anweisung("SELECT id, art, titel FROM auftrag WHERE status = 'wartet' AND art <> 'scan' ORDER BY id")
        var andere: [Int64] = [], video: [(Int64, Int64)] = []
        while try s.zeile() {
            if s.text(1) == AuftragArt.videoUmwandeln.rawValue { video.append((s.zahl(0), s.zahl(2))) } else { andere.append(s.zahl(0)) }
        }
        guard umwandlungReihenfolge == "weiterschauen", video.count > 1 else { return andere + video.map(\.0) }
        let zeilen = Dictionary(try zeilen().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func serie(_ t: Int64) -> String? { zeilen[t]?.identitaet.serie.map(Self.serienKennung) }
        // Angefangen: Filme mit offenem Fortschritt; Folgen gelten als angefangen, wenn irgendeine Folge
        // der Serie einen Fortschritt hat (wer S01E02 zu Ende gesehen hat, will S01E03)
        var geschaut: [Int64: Int64] = [:], serieGeschaut: [String: Int64] = [:]
        // ohne die ausstehenden Staende (bis zu einer Minute alt): fuer die Reihenfolge reicht das, und jede Abfrage
        // des Umwandlers wuerde sonst das Buendeln der Wiedergabestaende aufheben
        let f = try db.anweisung("SELECT titel, max(geaendert), min(gesehen) FROM fortschritt GROUP BY titel", ohneVorarbeit: true)
        while try f.zeile() {
            if let k = serie(f.zahl(0)) { serieGeschaut[k] = max(serieGeschaut[k] ?? 0, f.zahl(1)) }
            else if f.zahl(2) == 0 { geschaut[f.zahl(0)] = f.zahl(1) }
        }
        // Eine Serie bleibt beisammen: Schluessel der Serie (Jahr der fruehesten wartenden Folge, erster
        // Auftrag), darin Staffel und Folge aufsteigend. So bleibt die Ordnung streng (kein Kreis).
        var serieJahr: [String: Int] = [:], serieAnker: [String: Int64] = [:]
        for (id, t) in video {
            guard let k = serie(t) else { continue }
            if let j = zeilen[t]?.jahr { serieJahr[k] = min(serieJahr[k] ?? j, j) }
            serieAnker[k] = min(serieAnker[k] ?? id, id)
        }
        // Ohne Fortschritt kommen Filme vor Serien (wie beim Einreihen aller DVDs, Server-Sitzung 18)
        typealias Schluessel = (g: Int64?, film: Bool, jahr: Int, anker: Int64, staffel: Int, folge: Int, id: Int64)
        let schluessel: [Int64: Schluessel] = Dictionary(uniqueKeysWithValues: video.map { id, t in
            if let k = serie(t) {
                let s = zeilen[t]?.identitaet.serie
                return (id, (serieGeschaut[k], false, serieJahr[k] ?? Int.min, serieAnker[k] ?? id, s?.staffel ?? 0, s?.folge ?? 0, id))
            }
            return (id, (geschaut[t], true, zeilen[t]?.jahr ?? Int.min, id, 0, 0, id))
        })
        let sortiert = video.map(\.0).sorted { x, y in
            let a = schluessel[x]!, b = schluessel[y]!
            if (a.g != nil) != (b.g != nil) { return a.g != nil }
            if let ga = a.g, let gb = b.g, ga != gb { return ga > gb }
            if a.film != b.film { return a.film }
            if a.jahr != b.jahr { return a.jahr > b.jahr }
            return (a.anker, a.staffel, a.folge, a.id) < (b.anker, b.staffel, b.folge, b.id)
        }
        return andere + sortiert
    }
}

/// Zeitfenster in Ortszeit, "HH:MM-HH:MM"; ueber Mitternacht, wenn das Ende vor dem Anfang liegt.
struct Nachtfenster: Equatable, Sendable {
    var von: Int
    var bis: Int

    init?(_ text: String) {
        guard let (a, b) = Einstellungen.nachtfensterMinuten(text) else { return nil }
        von = a; bis = b
    }

    /// Minute des Tages (0 ... 1439).
    func enthaelt(_ minute: Int) -> Bool { von < bis ? (minute >= von && minute < bis) : (minute >= von || minute < bis) }

    /// Beginn des "Tages" fuer `umwandlungenJeTag`: der letzte Beginn des Fensters (je Nacht), ohne
    /// Fenster die letzte Mitternacht (Ortszeit), jeweils <= `zeit`.
    static func tagesbeginn(_ zeit: Int64, _ f: Nachtfenster?) -> Int64 {
        let ab = Int64((minute(zeit) - (f?.von ?? 0) + 1440) % 1440)
        return zeit - zeit % 60 - ab * 60
    }

    /// Fruehester Zeitpunkt >= `zeit`, an dem das Fenster offen ist.
    func naechsteOffen(_ zeit: Int64) -> Int64 {
        let m = Self.minute(zeit)
        if enthaelt(m) { return zeit }
        return zeit - zeit % 60 + Int64((von - m + 1440) % 1440) * 60
    }

    var text: String { Katalog.uhrzeit(von) + "-" + Katalog.uhrzeit(bis) }

    /// Minute des Tages in Ortszeit.
    static func minute(_ zeit: Int64) -> Int {
        var t = time_t(zeit)
        var z = tm()
        localtime_r(&t, &z)
        return Int(z.tm_hour) * 60 + Int(z.tm_min)
    }
}
