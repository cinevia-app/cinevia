import FilmhortProtokoll

/// Arten, die der Server fuer den Umwandler annimmt (docs/server.md "Auftraege"). `glaetten` und
/// `ton_umwandeln` kommen aus FilmhortProtokoll (seit protokoll-3 in der Beschreibung).
extension AuftragArt {
    static let fuerUmwandler: [AuftragArt] = [.glaetten, .tonUmwandeln, .videoUmwandeln, .vorschaubild, .untertitelErkennen, .hintergrundbild]
}

enum AuftragsFehler: Error, Equatable {
    case nichtGefunden
    case ungueltig(feld: String, meldung: Meldung)
    /// Auftrag laeuft nicht (mehr) bei diesem Umwandler.
    case nichtZugeteilt(Meldung)
    case schonBeendet(Auftrag)
    /// Wiederholen nur nach `fehler` oder `abgebrochen`.
    case nichtWiederholbar(Auftrag)
}

/// Wohin ein hochgeladenes Ergebnis geht.
struct ErgebnisZiel: Sendable {
    var auftrag: Int64
    var titel: Int64
    var original: Int64
    /// Wurzel der Quelle, Pfad relativ dazu, voller Pfad und die halbe Datei waehrend des Hochladens.
    var quellpfad: String
    var pfad: String
    var voll: String { quellpfad + "/" + pfad }
    var teil: String { voll + ".teil" }
    var bezeichnung: String
    var anlage: AuftragAnlage
    /// Begleitton: Kurzfassung der Selbstpruefung des Umwandlers (aus dem Verweis).
    var pruefung: [String: JSONWert]? = nil
    var begleitton: Bool { anlage.art == .tonUmwandeln && anlage.parameter?["begleitton"]?.bool == true }
}

extension Katalog {
    static func auftragKennung(_ n: Int64) -> String { "auf-\(n)" }
    static let fristStandard = 300
    static let tonQuellen: [AudioCodec] = [.dts, .dtshd, .truehd]

    static let spalten = "id, art, status, anlage, fortschritt, meldung, angelegt, begonnen, beendet, bearbeiter, ergebnis, titel, fassung, bearbeiter_token, frist, restzeit, meldung_code, meldung_werte, ergebnis_info"

    func auftragAus(_ s: Anweisung) throws -> Auftrag {
        let a = try Self.ausJSON(AuftragAnlage.self, s.text(3))
        var r = Auftrag(id: Self.auftragKennung(s.zahl(0)), art: AuftragArt(rawValue: s.text(1)), status: AuftragStatus(rawValue: s.text(2)),
                       titelId: a.titelId, dateiId: a.dateiId, quelleId: a.quelleId, ziel: a.ziel, parameter: a.parameter,
                       fortschritt: s.kommazahlOderNil(4), meldung: s.textOderNil(5), angelegtAm: Zeitformat.iso(s.zahl(6)),
                       begonnenAm: s.zahlOderNil(7).map(Zeitformat.iso), beendetAm: s.zahlOderNil(8).map(Zeitformat.iso),
                       bearbeiter: s.textOderNil(9), ergebnisDateiId: s.zahlOderNil(10).map(Self.dateiKennung))
        if r.status == .laeuft { r.restzeit = s.zahlOderNil(15).map { Int($0) } }
        // Eigene Meldungen des Servers mit Code; die des Umwandlers sind freier Text, ausser er nennt einen
        // Code (Selbstpruefung: `ergebnis_unstimmig`)
        if r.meldung == Self.warteMeldung.text { r.meldungCode = Self.warteMeldung.code }
        if let c = s.textOderNil(16) {
            r.meldungCode = c
            r.meldungWerte = s.textOderNil(17).flatMap { try? Self.ausJSON([String: JSONWert].self, $0) }
        }
        r.ergebnis = s.textOderNil(18).flatMap { try? Self.ausJSON(Auftrag.Ergebnis.self, $0) }
        return r
    }

    static let warteMeldung = Meldung("wartet_auf_umwandler")

    /// `untertitel_erkennen` (Server-Sitzung 46, docs/untertitel-ocr.md): eine Bildspur (PGS, VobSub) einer Datei, die
    /// selbst die Fassung ist (nicht in einem Abbild: die Untertiteldatei liegt neben ihr und gilt fuer sie allein).
    /// `parameter`: `spur`, `sprache` (aus der Spur, wenn nicht genannt; ISO 639-2/B), `format` und `tesseract_sprache`.
    /// `dateispuren`: die Untertiteldateien neben der Datei (Spuren ab 10001, Text): `spur_kein_bild` wie eine
    /// eingebettete Textspur, nicht `spur_unbekannt` (Server-Sitzung 50, S76 nach einer Erkennung).
    static func erkennenParameter(_ a: AuftragAnlage, _ technik: Technik, dateispuren: [UntertitelSpur] = []) throws -> [String: JSONWert] {
        guard ![.iso, .img].contains(technik.container) else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("untertitel_erkennen_nur_datei"))
        }
        guard let n = a.parameter?["spur"]?.ganz else {
            throw AuftragsFehler.ungueltig(feld: "parameter.spur", meldung: Meldung("ganzzahl_ab", ["von": .ganz(0)]))
        }
        guard let spur = (technik.untertitel + dateispuren).first(where: { $0.spur == n }) else {
            throw AuftragsFehler.ungueltig(feld: "parameter.spur", meldung: Meldung("spur_unbekannt", ["spur": .ganz(n)]))
        }
        guard [.pgs, .vobsub].contains(spur.format) else {
            throw AuftragsFehler.ungueltig(feld: "parameter.spur", meldung: Meldung("spur_kein_bild", ["spur": .ganz(n), "format": .text(spur.format.rawValue)]))
        }
        var sprache = spur.sprache ?? "und"
        if let s = a.parameter?["sprache"] {
            guard let t = s.text, let norm = Untertiteldateien.sprachcode(t.lowercased()) else {
                throw AuftragsFehler.ungueltig(feld: "parameter.sprache", meldung: Meldung("sprachcode"))
            }
            sprache = norm
        }
        return ["spur": .ganz(n), "sprache": .text(sprache), "format": .text(spur.format.rawValue),
                "tesseract_sprache": .text(tesseractSprache(sprache))]
    }

    /// ISO 639-2/B (wie ueberall im Protokoll) nach dem Namen der Sprachdaten von tesseract (meist 639-2/T); ohne
    /// Sprache Englisch (tesseract braucht eine).
    static func tesseractSprache(_ b: String) -> String {
        let t: [String: String] = ["ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "per": "fas",
                                   "rum": "ron", "slo": "slk", "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat",
                                   "ice": "isl", "mac": "mkd", "may": "msa", "tib": "bod", "wel": "cym", "und": "eng", "mul": "eng", "zxx": "eng"]
        return t[b] ?? b
    }

    /// `meldung_code` des Umwandlers: Kleinbuchstaben, Ziffern und `_`, hoechstens 64 Zeichen.
    static func meldungCodeGueltig(_ c: String) -> String? {
        c.count <= 64 && !c.isEmpty && c.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 } ? c : nil
    }

    func auftragRoh(_ n: Int64) throws -> (Auftrag, titel: Int64, fassung: Int64, token: Int64?, frist: Int)? {
        let s = try db.anweisung("SELECT \(Self.spalten) FROM auftrag WHERE id = ?")
        s.binde(1, n)
        guard try s.zeile() else { return nil }
        return (try auftragAus(s), s.zahl(11), s.zahl(12), s.zahlOderNil(13), Int(s.zahlOderNil(14) ?? Int64(Self.fristStandard)))
    }

    func melde(_ a: Auftrag) {
        var d: [String: JSONWert] = ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue)]
        if let f = a.fortschritt { d["fortschritt"] = .zahl(f) }
        if let r = a.restzeit { d["restzeit"] = .ganz(r) }
        ereignisse?.senden(.auftragGeaendert, d)
    }

    // MARK: Anlegen

    /// `POST /auftraege`. Liefert den Auftrag und ob er neu ist (ein gleicher offener Auftrag wird
    /// nicht doppelt angelegt).
    /// `automatisch`: vom Server selbst angelegt (Untertitel nachts, Katalog+Untertitelplan.swift), traegt
    /// `parameter.automatisch: true` und wird nur im Fenster vergeben.
    func auftragAnlegen(_ a: AuftragAnlage, jetzt: Int64, automatisch: Bool = false) throws -> (Auftrag, neu: Bool) {
        guard AuftragArt.fuerUmwandler.contains(a.art) else {
            throw AuftragsFehler.ungueltig(feld: "art", meldung: Meldung("auftrag_art_server", ["arten": .liste(AuftragArt.fuerUmwandler.map { .text($0.rawValue) })]))
        }
        // Untertiteldateien neben der Datei (Dateisystem, ausserhalb der Sperre): nur fuer eine Spur ab 10001
        var dateispuren: [UntertitelSpur] = []
        if a.art == .untertitelErkennen, let n = a.parameter?["spur"]?.ganz, n >= UntertitelSpur.ersteDateiSpur,
           let d = a.dateiId, let f = Zugang.nummer(d, praefix: "dat-"), let o = try? ort(fassung: f) {
            dateispuren = Untertiteldateien.spuren(Untertiteldateien.finden(video: o.vollerPfad))
        }
        // Ergebnis kommt in die Quelle: Schreibrecht vorher pruefen, nicht erst nach dem Rechnen (Server-Sitzung 85: am Pi
        // 500 beim Abliefern nach 20 min, `.umwandlungen` in einer Archivwurzel 755 eines anderen Nutzers)
        if [.glaetten, .tonUmwandeln, .videoUmwandeln].contains(a.art), let d = a.dateiId, let f = Zugang.nummer(d, praefix: "dat-"),
           !Self.istBegleitton(f), let o = try? ort(fassung: f) {
            let begleitton = a.art == .tonUmwandeln && a.parameter?["begleitton"]?.bool == true
            if let p = Self.zielNichtBeschreibbar(quellpfad: o.quellpfad, original: o.pfad, begleitton: begleitton) {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("ziel_nicht_beschreibbar", ["pfad": .text(p)]))
            }
        }
        let r = try db.mitSperre { () throws -> (Auftrag, Bool) in
            try db.transaktion {
                let (fassung, titel, technik) = try fassungFuer(a)
                var anlage = AuftragAnlage(art: a.art, titelId: Self.titelKennung(titel), dateiId: Self.dateiKennung(fassung))
                switch a.art {
                case .glaetten:
                    guard let v = technik.video else { throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("kein_video")) }
                    let ziel = a.parameter?["bildrate"]?.zahl ?? 60
                    guard (24...120).contains(ziel) else { throw AuftragsFehler.ungueltig(feld: "parameter.bildrate", meldung: Meldung("bereich", ["von": .ganz(24), "bis": .ganz(120)])) }
                    if let ist = v.bildrate, ist >= ziel - 0.01 {
                        throw AuftragsFehler.ungueltig(feld: "parameter.bildrate", meldung: Meldung("bildrate_schon", ["bildrate": .zahl(ist)]))
                    }
                    // Der Umwandler kodiert HEVC (Main10 bzw. Main), unabhaengig vom Codec der Quelle.
                    let codec = a.ziel?.video ?? .hevc
                    // MP4: so schreibt der Umwandler (AVAssetWriter), und der Server liest daraus die Bildrate.
                    anlage.ziel = Umwandlungsziel(container: a.ziel?.container ?? .mp4, video: codec)
                    anlage.parameter = ["bildrate": ziel.rounded() == ziel ? .ganz(Int(ziel)) : .zahl(ziel)]
                case .tonUmwandeln where a.parameter?["begleitton"]?.bool == true:
                    // `begleittonVorbereiten` hat Spuren, Teile und Stand gelesen (Auftrag Server 70)
                    guard let p = a.parameter, p["spurinfo"]?.liste?.isEmpty == false, p["dauer"]?.zahl != nil, p["quelle"] != nil else {
                        throw AuftragsFehler.ungueltig(feld: "parameter", meldung: Meldung("begleitton_nicht_moeglich", ["grund": .text("nicht vorbereitet")]))
                    }
                    if let b = try begleittonGueltig(fassung), Katalog.Begleittonquelle(p["quelle"]).map(b.stand.passt) == true {
                        throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("begleitton_schon_da", ["datei_id": .text(b.kennung)]))
                    }
                    anlage.ziel = Umwandlungsziel(container: .mka, audio: .eac3)
                    anlage.parameter = p.filter { ["begleitton", "spuren", "spurinfo", "dauer", "quelle", "teile", "automatisch"].contains($0.key) }
                    if automatisch { anlage.parameter?["automatisch"] = .bool(true) } else { anlage.parameter?["automatisch"] = nil }
                case .tonUmwandeln:
                    guard let codec = a.ziel?.audio else { throw AuftragsFehler.ungueltig(feld: "ziel.audio", meldung: Meldung("ziel_codec_fehlt")) }
                    guard codec.istBekannt, !Self.tonQuellen.contains(codec) else {
                        throw AuftragsFehler.ungueltig(feld: "ziel.audio", meldung: Meldung("kein_ziel", ["codec": .text(codec.rawValue)]))
                    }
                    var spuren: [Int]
                    if let gewuenscht = a.parameter?["spuren"] {
                        guard let l = gewuenscht.liste?.compactMap(\.ganz), l.count == gewuenscht.liste?.count, !l.isEmpty else {
                            throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("spurliste"))
                        }
                        for n in l where !technik.audio.contains(where: { $0.spur == n }) {
                            throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("spur_unbekannt", ["spur": .ganz(n)]))
                        }
                        spuren = l
                    } else {
                        spuren = technik.audio.filter { Self.tonQuellen.contains($0.codec) }.map(\.spur)
                    }
                    spuren = spuren.filter { n in technik.audio.first { $0.spur == n }?.codec != codec }
                    guard !spuren.isEmpty else {
                        throw AuftragsFehler.ungueltig(feld: "parameter.spuren", meldung: Meldung("keine_spur_umwandeln"))
                    }
                    anlage.ziel = Umwandlungsziel(container: a.ziel?.container ?? .mkv, audio: codec)
                    var p: [String: JSONWert] = ["spuren": .liste(spuren.map { .ganz($0) })]
                    if let k = a.parameter?["kanaele"]?.ganz {
                        guard (1...8).contains(k) else { throw AuftragsFehler.ungueltig(feld: "parameter.kanaele", meldung: Meldung("bereich", ["von": .ganz(1), "bis": .ganz(8)])) }
                        p["kanaele"] = .ganz(k)
                    }
                    anlage.parameter = p
                case .videoUmwandeln:
                    // `auftragVorbereiten` hat den DVD-Titel gelesen
                    guard a.parameter?["dvd_titel"]?.ganz != nil, a.parameter?["abschnitte"]?.liste?.isEmpty == false else {
                        throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("video_umwandeln_nur_dvd"))
                    }
                    anlage.ziel = Umwandlungsziel(container: .mkv, video: .h264)
                    anlage.parameter = a.parameter
                case .vorschaubild:
                    // `auftragVorbereiten` hat den Byte-Bereich um 10 % der Laufzeit bestimmt
                    guard a.parameter?["von"]?.ganz != nil, a.parameter?["bis"]?.ganz != nil else {
                        throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("vorschaubild_nur_dvd"))
                    }
                    anlage.parameter = a.parameter
                case .untertitelErkennen:
                    anlage.parameter = try Self.erkennenParameter(a, technik, dateispuren: dateispuren)
                    if automatisch { anlage.parameter?["automatisch"] = .bool(true) }
                case .hintergrundbild:
                    // `auftragVorbereiten` hat Fassung und Stellen bestimmt (Server-Sitzung 73)
                    guard a.parameter?["stellen"]?.liste?.isEmpty == false, a.parameter?["quelle"]?.text != nil else {
                        throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("hintergrundbild_nicht_moeglich", ["grund": .text("keine Stellen")]))
                    }
                    anlage.parameter = a.parameter
                    if automatisch { anlage.parameter?["automatisch"] = .bool(true) } else { anlage.parameter?["automatisch"] = nil }
                default: break
                }
                let json = try Self.json(anlage)
                // Gleicher offener Auftrag: den zurueckgeben
                let gleich = try db.anweisung("SELECT \(Self.spalten) FROM auftrag WHERE anlage = ? AND status IN ('wartet', 'laeuft') LIMIT 1")
                gleich.binde(1, json)
                if try gleich.zeile() { return (try auftragAus(gleich), false) }
                let s = try db.anweisung("INSERT INTO auftrag (art, status, titel, fassung, anlage, fortschritt, meldung, angelegt) VALUES (?, 'wartet', ?, ?, ?, 0, ?, ?)")
                s.binde(1, a.art.rawValue); s.binde(2, titel); s.binde(3, fassung); s.binde(4, json)
                s.binde(5, Self.warteMeldung.text); s.binde(6, jetzt)
                try s.fertig()
                return (try auftragRoh(db.letzteZeile)!.0, true)
            }
        }
        var a = r.0
        try db.mitSperre { ergaenzen(&a, try warteschlange(), grund: try videoWartegrund(jetzt: jetzt), jetzt: jetzt) }
        if r.1 { melde(a) }
        return (a, r.1)
    }

    /// Fassung aus `datei_id` oder, bei nur `titel_id`, die erste Original-Fassung des Titels.
    func fassungFuer(_ a: AuftragAnlage) throws -> (Int64, Int64, Technik) {
        let s: Anweisung
        if let d = a.dateiId {
            guard let n = Zugang.nummer(d, praefix: "dat-") else { throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("gibt_es_nicht", ["id": .text(d)])) }
            s = try db.anweisung("SELECT id, titel, technik FROM fassung WHERE id = ?")
            s.binde(1, n)
        } else if let t = a.titelId {
            guard let n = Zugang.nummer(t, praefix: "tit-") else { throw AuftragsFehler.ungueltig(feld: "titel_id", meldung: Meldung("gibt_es_nicht", ["id": .text(t)])) }
            s = try db.anweisung("SELECT id, titel, technik FROM fassung WHERE titel = ? ORDER BY rolle <> 'original', id LIMIT 1")
            s.binde(1, n)
        } else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("datei_oder_titel"))
        }
        guard try s.zeile() else {
            throw AuftragsFehler.ungueltig(feld: a.dateiId != nil ? "datei_id" : "titel_id", meldung: Meldung("gibt_es_nicht", ["id": .text(a.dateiId ?? a.titelId ?? "")]))
        }
        if let t = a.titelId, a.dateiId != nil, Self.titelKennung(s.zahl(1)) != t {
            throw AuftragsFehler.ungueltig(feld: "titel_id", meldung: Meldung("datei_nicht_vom_titel", ["datei_id": .text(a.dateiId!), "titel_id": .text(t)]))
        }
        return (s.zahl(0), s.zahl(1), try Self.ausJSON(Technik.self, s.text(2)))
    }

    /// Ohne Sperre. Titel mit offenem `video_umwandeln` und dessen Stand (`laeuft` vor `wartet`), fuer
    /// `TitelKurz.umwandlung`. Die Tabelle ist klein; der Server fragt sie je Liste neu.
    func offeneVideoauftraege() throws -> [Int64: AuftragStatus] {
        let s = try db.anweisung("SELECT titel, status FROM auftrag WHERE art = 'video_umwandeln' AND status IN ('wartet', 'laeuft')")
        var r: [Int64: AuftragStatus] = [:]
        while try s.zeile() {
            let st = AuftragStatus(rawValue: s.text(1))
            if r[s.zahl(0)] != .laeuft { r[s.zahl(0)] = st }
        }
        return r
    }

    // MARK: Lesen, abbrechen

    /// Neueste zuerst. `ab` ist die Position aus dem Cursor.
    func auftraege(status: [AuftragStatus], art: AuftragArt?, limit: Int, ab: Int, jetzt: Int64) throws -> Liste<Auftrag> {
        try fristenPruefen(jetzt: jetzt)
        return try db.mitSperre {
            var bedingungen: [String] = []
            if !status.isEmpty { bedingungen.append("status IN (\(status.map { "'\($0.rawValue.filter(\.isLetter))'" }.joined(separator: ",")))") }
            if art != nil { bedingungen.append("art = ?") }
            let wo = bedingungen.isEmpty ? "" : "WHERE " + bedingungen.joined(separator: " AND ")
            let s = try db.anweisung("SELECT \(Self.spalten) FROM auftrag \(wo) ORDER BY id DESC LIMIT ? OFFSET ?")
            var i: Int32 = 1
            if let art { s.binde(i, art.rawValue); i += 1 }
            s.binde(i, Int64(limit + 1)); s.binde(i + 1, Int64(ab))
            var r: [Auftrag] = []
            while try s.zeile() { r.append(try auftragAus(s)) }
            let schlange = try warteschlange(), grund = try videoWartegrund(jetzt: jetzt)
            for i in r.indices { ergaenzen(&r[i], schlange, grund: grund, jetzt: jetzt) }
            let mehr = r.count > limit
            return Liste(Array(r.prefix(limit)), weiter: mehr ? "s\(ab + limit)" : nil)
        }
    }

    func auftrag(_ n: Int64, jetzt: Int64 = Posix.jetzt) throws -> Auftrag? {
        try db.mitSperre {
            guard var a = try auftragRoh(n)?.0 else { return nil }
            ergaenzen(&a, try warteschlange(), grund: try videoWartegrund(jetzt: jetzt), jetzt: jetzt)
            return a
        }
    }

    /// Platz in der Warteschlange und warum ein `video_umwandeln` wartet (Nachtfenster, Grenzen); ein selbst angelegtes
    /// `untertitel_erkennen` ausserhalb seines Fensters ebenso.
    private func ergaenzen(_ a: inout Auftrag, _ schlange: [Int64], grund: Meldung?, jetzt: Int64) {
        guard a.status == .wartet, let n = Zugang.nummer(a.id, praefix: "auf-"), let i = schlange.firstIndex(of: n) else { return }
        a.platz = i + 1
        if a.art == .videoUmwandeln, let m = grund, !(m.code == "wartet_auf_tagesgrenze" && a.begonnenAm != nil) {
            a.meldung = m.text; a.meldungCode = m.code; a.meldungWerte = m.werte
        }
        if a.art == .untertitelErkennen || a.art == .hintergrundbild, Self.automatisch(a.parameter), a.meldungCode == Self.warteMeldung.code {
            let f = untertitelFenster
            if !f.enthaelt(Nachtfenster.minute(jetzt)) {
                let m = Meldung("wartet_auf_nachtfenster", ["von": .text(Self.uhrzeit(f.von)), "bis": .text(Self.uhrzeit(f.bis))])
                a.meldung = m.text; a.meldungCode = m.code; a.meldungWerte = m.werte
            }
        }
    }

    /// Warum jetzt kein `video_umwandeln` vergeben wird: Nachtfenster zu, schon `umwandlungGleichzeitig`
    /// laufend, oder heute schon `umwandlungenJeTag` begonnen; nil = es darf einer beginnen. Ohne Sperre.
    func videoWartegrund(jetzt: Int64) throws -> Meldung? {
        if let f = umwandlungNachtfenster, !f.enthaelt(Nachtfenster.minute(jetzt)) {
            return Meldung("wartet_auf_nachtfenster", ["von": .text(Self.uhrzeit(f.von)), "bis": .text(Self.uhrzeit(f.bis))])
        }
        if let g = umwandlungGleichzeitig, try videoLaufend() >= g {
            return Meldung("wartet_auf_gleichzeitig", ["gleichzeitig": .ganz(g)])
        }
        if let t = umwandlungenJeTag, try videoBegonnen(seit: Nachtfenster.tagesbeginn(jetzt, umwandlungNachtfenster)) >= t {
            return Meldung("wartet_auf_tagesgrenze", ["je_tag": .ganz(t)])
        }
        return nil
    }

    func videoLaufend() throws -> Int {
        let s = try db.anweisung("SELECT count(*) FROM auftrag WHERE art = 'video_umwandeln' AND status = 'laeuft'")
        _ = try s.zeile()
        return Int(s.zahl(0))
    }

    /// `video_umwandeln`, die seit `seit` zum ersten Mal vergeben wurden (gleich mit welchem Ausgang).
    func videoBegonnen(seit: Int64) throws -> Int {
        let s = try db.anweisung("SELECT count(*) FROM auftrag WHERE art = 'video_umwandeln' AND begonnen >= ?")
        s.binde(1, seit)
        _ = try s.zeile()
        return Int(s.zahl(0))
    }

    /// `GET/PATCH /einstellungen` (Einstellungsablage) setzt die Werte zur Laufzeit.
    func umwandlungEinstellen(nachtfenster: Nachtfenster?, reihenfolge: String, gleichzeitig: Int?, jeTag: Int?) {
        db.mitSperre {
            umwandlungNachtfenster = nachtfenster
            umwandlungReihenfolge = reihenfolge
            umwandlungGleichzeitig = gleichzeitig
            umwandlungenJeTag = jeTag
        }
    }

    static func uhrzeit(_ minute: Int) -> String {
        let h = minute / 60 % 24, m = minute % 60
        return (h < 10 ? "0" : "") + "\(h):" + (m < 10 ? "0" : "") + "\(m)"
    }

    func auftragAbbrechen(_ n: Int64, jetzt: Int64) throws -> Auftrag {
        let a = try db.mitSperre { () throws -> Auftrag in
            guard let (a, _, _, _, _) = try auftragRoh(n) else { throw AuftragsFehler.nichtGefunden }
            guard [.wartet, .laeuft].contains(a.status) else { throw AuftragsFehler.schonBeendet(a) }
            let s = try db.anweisung("UPDATE auftrag SET status = 'abgebrochen', beendet = ?, meldung = 'Abgebrochen', meldung_code = NULL, meldung_werte = NULL, frist_bis = NULL WHERE id = ?")
            s.binde(1, jetzt); s.binde(2, n)
            try s.fertig()
            return try auftragRoh(n)!.0
        }
        melde(a)
        return a
    }

    /// `POST /auftraege/{id}/wiederholen`: der Auftrag, dessen Anlage neu angelegt wird; nur nach
    /// `fehler` oder `abgebrochen` (ein fertiger Auftrag hat sein Ergebnis, ein offener laeuft noch).
    func auftragZumWiederholen(_ n: Int64) throws -> Auftrag {
        try db.mitSperre { () throws -> Auftrag in
            guard let (a, _, _, _, _) = try auftragRoh(n) else { throw AuftragsFehler.nichtGefunden }
            guard [.fehler, .abgebrochen].contains(a.status) else { throw AuftragsFehler.nichtWiederholbar(a) }
            return a
        }
    }

    /// Laufende Auftraege, deren Umwandler sich nicht mehr gemeldet hat, wieder freigeben.
    func fristenPruefen(jetzt: Int64) throws {
        // Nachlese: Bestaetigungen, deren Zeit um ist, ohne dass der Zeitgeber sie schon geprueft hat
        for (n, token) in empfang.alleFaelligen(jetzt: Double(jetzt) - 1) {
            try empfangNichtBestaetigt(n, token: token)
        }
        let frei = try db.mitSperre { () throws -> [Auftrag] in
            let s = try db.anweisung("SELECT id FROM auftrag WHERE status = 'laeuft' AND frist_bis < ?")
            s.binde(1, jetzt)
            var ids: [Int64] = []
            while try s.zeile() { ids.append(s.zahl(0)) }
            guard !ids.isEmpty else { return [] }
            // Ergebnis schon angenommen, nur `fertig` kam nicht mehr (Umwandler oder Server fiel danach aus): fertig,
            // nicht noch einmal rechnen (Server-Sitzung 41)
            let mitErgebnis = try db.anweisung("""
                UPDATE auftrag SET status = 'fertig', fortschritt = 1, beendet = ?, frist_bis = NULL, restzeit = NULL,
                    meldung = 'Ergebnis angenommen, Umwandler hat sich danach nicht mehr gemeldet', meldung_code = NULL, meldung_werte = NULL
                WHERE id = ? AND ergebnis IS NOT NULL
                """)
            let u = try db.anweisung("UPDATE auftrag SET status = 'wartet', bearbeiter = NULL, bearbeiter_token = NULL, frist_bis = NULL, fortschritt = 0, restzeit = NULL, meldung = 'Umwandler hat sich nicht gemeldet, wartet wieder', meldung_code = NULL, meldung_werte = NULL WHERE id = ?")
            var r: [Auftrag] = []
            for id in ids {
                mitErgebnis.zuruecksetzen(); mitErgebnis.binde(1, jetzt); mitErgebnis.binde(2, id)
                try mitErgebnis.fertig()
                if db.geaenderteZeilen == 0 {
                    u.zuruecksetzen(); u.binde(1, id)
                    try u.fertig()
                }
                r.append(try auftragRoh(id)!.0)
            }
            return r
        }
        for a in frei { melde(a) }
    }

    /// Ein eben vergebener Auftrag, dessen Abholer nicht mehr verbunden ist (Long Polling, der Umwandler hat die
    /// Verbindung inzwischen geschlossen): sofort wieder `wartet`, statt bis zum Ende der Frist als `laeuft` zu
    /// haengen (Server-Sitzung 51). Nur, wenn er noch genau diesem Token zugeteilt ist; sonst nil.
    @discardableResult
    func auftragZurueckgeben(_ n: Int64, token: Int64, meldung: String = "Umwandler war nicht mehr verbunden, wartet wieder") throws -> Auftrag? {
        let a = try db.mitSperre { () throws -> Auftrag? in
            let u = try db.anweisung("""
                UPDATE auftrag SET status = 'wartet', bearbeiter = NULL, bearbeiter_token = NULL, frist_bis = NULL, fortschritt = 0, restzeit = NULL,
                    meldung = ?, meldung_code = NULL, meldung_werte = NULL
                WHERE id = ? AND status = 'laeuft' AND bearbeiter_token = ? AND ergebnis IS NULL
                """)
            u.binde(1, meldung); u.binde(2, n); u.binde(3, token)
            try u.fertig()
            guard db.geaenderteZeilen > 0 else { return nil }
            return try auftragRoh(n)?.0
        }
        if let a { melde(a) }
        return a
    }

    /// Die Bestaetigung des Empfangs blieb aus (Server-Sitzung 52): sofort wieder `wartet` und dem Token entzogen, damit
    /// es danach `409 auftrag_neu_vergeben` bekommt. Nur, wenn der Auftrag noch genau diesem Token zugeteilt ist und kein
    /// Ergebnis hat; sonst nil.
    @discardableResult
    func empfangNichtBestaetigt(_ n: Int64, token: Int64) throws -> Auftrag? {
        guard let a = try auftragZurueckgeben(n, token: token, meldung: "Umwandler hat den Empfang nicht bestaetigt, wartet wieder") else { return nil }
        empfang.entzogen(n, token: token)
        empfang.neuVergeben(.nichtBestaetigt)
        return a
    }

    /// `409` fuer einen Umwandler, dem der Auftrag nicht (mehr) gehoert: `auftrag_neu_vergeben`, wenn er ihn mangels
    /// Bestaetigung verlor, sonst `auftrag_nicht_zugeteilt`.
    func nichtZugeteilt(_ n: Int64, id: String, status: String, token: Int64) -> AuftragsFehler {
        if empfang.warEntzogen(n, token: token) {
            return .nichtZugeteilt(Meldung("auftrag_neu_vergeben", ["auftrag_id": .text(id), "status": .text(status)]))
        }
        return .nichtZugeteilt(Meldung("auftrag_nicht_zugeteilt", ["auftrag_id": .text(id), "status": .text(status)]))
    }

    // MARK: Umwandler

    /// `POST /auftraege/abholen`: aeltester wartender Auftrag, den der Umwandler kann.
    func auftragAbholen(kann: AuftragAbholung.Kann, arten: [AuftragArt]? = nil, frist: Int, bearbeiter: String, token: Int64, jetzt: Int64) throws -> Auftrag? {
        try fristenPruefen(jetzt: jetzt)
        let a = try db.mitSperre { () throws -> Auftrag? in
            try db.transaktion {
                let videoFrei = try videoWartegrund(jetzt: jetzt)
                var gewaehlt: Int64?
                for n in try warteschlange() {
                    guard let (a, _, _, _, _) = try auftragRoh(n) else { continue }
                    if let arten, !arten.contains(a.art) { continue }
                    let passt = switch a.art {
                    case .glaetten: a.ziel?.video.map { kann.video?.contains($0) == true } ?? false
                    // Begleitton aus der Schlange (Auftrag Server 70): beginnt nicht, solange ein Stream laeuft
                    case .tonUmwandeln: (a.ziel?.audio.map { kann.audio?.contains($0) == true } ?? false)
                        && !(Self.automatisch(a.parameter) && wiedergabeLaeuft?() == true)
                    // Ein schon begonnener (unterbrochener) Auftrag zaehlt nicht noch einmal gegen die Tagesgrenze
                    case .videoUmwandeln: (videoFrei == nil || (videoFrei?.code == "wartet_auf_tagesgrenze" && a.begonnenAm != nil))
                        && (a.ziel?.video.map { kann.video?.contains($0) == true } ?? false)
                    // Wenige Sekunden Arbeit: ohne Nachtfenster und Grenzen, vor den Videoauftraegen in der Schlange
                    case .vorschaubild: kann.arten?.contains(.vorschaubild) == true
                    // Minuten je Spur, braucht tesseract am Umwandler: nur wer es ausdruecklich kann; von Hand angelegte ohne
                    // Nachtfenster, selbst angelegte (Server-Sitzung 59) nur in ihrem Fenster
                    case .untertitelErkennen: kann.arten?.contains(.untertitelErkennen) == true
                        && (!Self.automatisch(a.parameter) || untertitelFenster.enthaelt(Nachtfenster.minute(jetzt)))
                    // Standbild (Server-Sitzung 73): Sekunden bis eine Minute; selbst angelegte nur im Fenster der Untertitel
                    case .hintergrundbild: kann.arten?.contains(.hintergrundbild) == true
                        && (!Self.automatisch(a.parameter) || untertitelFenster.enthaelt(Nachtfenster.minute(jetzt)))
                    default: false
                    }
                    guard passt else { continue }
                    // Quelle fehlt, ist verschoben oder nicht erreichbar (Server-Sitzung 41): nicht vergeben, sonst
                    // rechnet der Umwandler an, scheitert beim Laden und der Auftrag endet als `fehler`. Er wartet,
                    // bis das Einlesen die Datei wieder findet (Umzug: gleiche Kennung), und beginnt dann.
                    if let m = try auftragsquelleFehlt(n) {
                        if a.meldungCode != m.code {
                            let w = try db.anweisung("UPDATE auftrag SET meldung = ?, meldung_code = ?, meldung_werte = ? WHERE id = ? AND status = 'wartet'")
                            w.binde(1, m.text); w.binde(2, m.code); w.binde(3, m.werteOderNil.flatMap { try? Self.json($0) }); w.binde(4, n)
                            try w.fertig()
                        }
                        continue
                    }
                    gewaehlt = n
                    break
                }
                guard let n = gewaehlt else { return nil }
                let u = try db.anweisung("""
                    UPDATE auftrag SET status = 'laeuft', begonnen = coalesce(begonnen, ?), bearbeiter = ?, bearbeiter_token = ?,
                        frist = ?, frist_bis = ?, fortschritt = 0, restzeit = NULL, meldung = 'Beim Umwandler', meldung_code = NULL, meldung_werte = NULL WHERE id = ?
                    """)
                u.binde(1, jetzt); u.binde(2, bearbeiter); u.binde(3, token); u.binde(4, Int64(frist))
                u.binde(5, jetzt + Int64(frist)); u.binde(6, n)
                try u.fertig()
                empfang.wiederVergeben(n, token: token)
                return try auftragRoh(n)!.0
            }
        }
        if let a { melde(a) }
        return a
    }

    /// Unter der Sperre: Meldung `wartet_auf_datei`, wenn die Datei des Auftrags fehlt (Zeile `fehlt`), nicht an
    /// ihrem Pfad liegt (verschoben, das Einlesen steht aus) oder ihre Quelle nicht erreichbar ist; sonst nil.
    func auftragsquelleFehlt(_ auftrag: Int64) throws -> Meldung? {
        let s = try db.anweisung("""
            SELECT d.quelle, d.pfad, d.fehlt, f.id FROM auftrag a JOIN fassung f ON f.id = a.fassung JOIN datei d ON d.id = f.ort
            WHERE a.id = ?
            """)
        s.binde(1, auftrag)
        guard try s.zeile() else { return nil }
        guard s.zahlOderNil(2) != nil || Posix.info(s.text(0) + "/" + s.text(1)) == nil else { return nil }
        return Meldung("wartet_auf_datei", ["datei_id": .text(Self.dateiKennung(s.zahl(3)))])
    }

    /// `PUT /auftraege/{id}/fortschritt`.
    func auftragMelden(_ n: Int64, _ m: AuftragMeldung, token: Int64, jetzt: Int64) throws -> Auftrag {
        let a = try db.mitSperre { () throws -> Auftrag in
            guard let (a, _, _, besitzer, frist) = try auftragRoh(n) else { throw AuftragsFehler.nichtGefunden }
            guard a.status == .laeuft, besitzer == token else { throw nichtZugeteilt(n, id: a.id, status: a.status.rawValue, token: token) }
            let meldung = m.meldung.map { String($0.prefix(500)) }
            // Code nur mit Text; ein neuer Text ohne Code loescht den alten Code
            let code = meldung == nil ? nil : m.meldungCode.flatMap(Self.meldungCodeGueltig)
            let werte = code == nil ? nil : m.meldungWerte.flatMap { w -> String? in
                guard let t = try? Self.json(w), t.utf8.count <= 16_384 else { return nil }
                return t
            }
            func codeSetzen() throws {
                guard meldung != nil else { return }
                let s = try db.anweisung("UPDATE auftrag SET meldung_code = ?, meldung_werte = ? WHERE id = ?")
                s.binde(1, code); s.binde(2, werte); s.binde(3, n)
                try s.fertig()
            }
            switch m.status {
            case .laeuft:
                let f = m.fortschritt.map { min(1, max(0, $0)) }
                let s = try db.anweisung("UPDATE auftrag SET fortschritt = coalesce(?, fortschritt), meldung = coalesce(?, meldung), frist_bis = ?, restzeit = ? WHERE id = ?")
                s.binde(1, f); s.binde(2, meldung); s.binde(3, jetzt + Int64(frist)); s.binde(4, m.restzeit.map { Int64(max(0, $0)) }); s.binde(5, n)
                try s.fertig()
            case .fertig:
                guard let e = a.ergebnisDateiId else {
                    throw AuftragsFehler.ungueltig(feld: "status", meldung: Meldung("ergebnis_fehlt", ["auftrag_id": .text(a.id)]))
                }
                if let gemeldet = m.ergebnisDateiId, gemeldet != e {
                    throw AuftragsFehler.ungueltig(feld: "ergebnis_datei_id", meldung: Meldung("ergebnis_ist", ["ergebnis": .text("\(e)")]))
                }
                let s = try db.anweisung("UPDATE auftrag SET status = 'fertig', fortschritt = 1, meldung = coalesce(?, 'Fertig'), beendet = ?, frist_bis = NULL WHERE id = ?")
                s.binde(1, meldung); s.binde(2, jetzt); s.binde(3, n)
                try s.fertig()
            case .fehler:
                let s = try db.anweisung("UPDATE auftrag SET status = 'fehler', meldung = coalesce(?, 'Fehler beim Umwandler'), beendet = ?, frist_bis = NULL WHERE id = ?")
                s.binde(1, meldung); s.binde(2, jetzt); s.binde(3, n)
                try s.fertig()
            case .wartet where a.ergebnisDateiId != nil:
                // Ergebnis schon angenommen: nicht wieder vergeben (sonst rechnet ein Umwandler alles noch einmal)
                let s = try db.anweisung("UPDATE auftrag SET status = 'fertig', fortschritt = 1, meldung = 'Ergebnis angenommen', beendet = ?, frist_bis = NULL WHERE id = ?")
                s.binde(1, jetzt); s.binde(2, n)
                try s.fertig()
            case .wartet:
                // Umwandler wird beendet (SIGINT/SIGTERM): sofort wieder vergebbar statt nach der Frist;
                // der Arbeitsordner beim Umwandler bleibt fuer die Fortsetzung
                let s = try db.anweisung("UPDATE auftrag SET status = 'wartet', bearbeiter = NULL, bearbeiter_token = NULL, frist_bis = NULL, restzeit = NULL, meldung = coalesce(?, 'Umwandler getrennt, wartet auf Wiederaufnahme') WHERE id = ?")
                s.binde(1, meldung); s.binde(2, n)
                try s.fertig()
            default:
                throw AuftragsFehler.ungueltig(feld: "status", meldung: Meldung("eins_von", ["werte": .liste([.text("laeuft"), .text("wartet"), .text("fertig"), .text("fehler")])]))
            }
            try codeSetzen()
            return try auftragRoh(n)!.0
        }
        melde(a)
        return a
    }

    // MARK: Ergebnis

    /// Vor dem Hochladen: darf dieser Umwandler, und wohin kommt die Datei.
    /// `pfad`: Der Umwandler hat die Datei selbst als `<pfad>.teil` in die Quelle geschrieben
    /// (relativ zur Quelle, im Ordner des Originals oder in `.umwandlungen/`).
    func ergebnisZiel(_ n: Int64, token: Int64, pfad vorgegeben: String? = nil) throws -> ErgebnisZiel {
        try db.mitSperre {
            guard let (a, titel, fassung, besitzer, _) = try auftragRoh(n) else { throw AuftragsFehler.nichtGefunden }
            guard a.status == .laeuft, besitzer == token else { throw nichtZugeteilt(n, id: a.id, status: a.status.rawValue, token: token) }
            guard a.ergebnisDateiId == nil else { throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("ergebnis_schon_da", ["datei_id": .text(a.ergebnisDateiId!)])) }
            guard let ort = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", fassung).first else {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("original_weg"))
            }
            // Teil des Dateinamens: kein `/` (die Art des Tons kommt aus der Anlage, beim Import ungeprueft)
            let bezeichnung = Self.dateinamenteil(Self.bezeichnung(a))
            var stamm = ort.name
            if let p = stamm.lastIndex(of: "."), p != stamm.startIndex { stamm = String(stamm[..<p]) }
            let begleitton = a.art == .tonUmwandeln && a.parameter?["begleitton"]?.bool == true
            let endung = begleitton ? "mka" : a.ziel?.container == .mp4 ? "mp4" : "mkv"
            if let v = vorgegeben {
                try Self.verweisPruefen(v, original: ort.pfad, endung: endung, quellpfad: ort.quellpfad)
                return ErgebnisZiel(auftrag: n, titel: titel, original: fassung, quellpfad: ort.quellpfad, pfad: v,
                                    bezeichnung: bezeichnung, anlage: a.anlage)
            }
            if begleitton {
                // Tondatei neben dem Original, nicht in `.umwandlungen/`
                let playlist = try db.texte("SELECT playlist FROM fassung WHERE id = ?", String(fassung)).first ?? ""
                var pfad = Self.begleittonPfad(original: ort.pfad, playlist: playlist)
                if Posix.info(ort.quellpfad + "/" + pfad) != nil { pfad = String(pfad.dropLast(4)) + ".\(a.id).mka" }
                return ErgebnisZiel(auftrag: n, titel: titel, original: fassung, quellpfad: ort.quellpfad, pfad: pfad,
                                    bezeichnung: "Begleitton", anlage: a.anlage)
            }
            if a.art == .videoUmwandeln, let t = a.parameter?["dvd_titel"]?.ganz { stamm += " titel-\(t)" }
            var pfad = "\(Posix.umwandlungsordner)/\(stamm) [\(bezeichnung)].\(endung)"
            if Posix.info(ort.quellpfad + "/" + pfad) != nil { pfad = "\(Posix.umwandlungsordner)/\(stamm) [\(bezeichnung)] \(a.id).\(endung)" }
            return ErgebnisZiel(auftrag: n, titel: titel, original: fassung, quellpfad: ort.quellpfad, pfad: pfad,
                                bezeichnung: bezeichnung, anlage: a.anlage)
        }
    }

    /// Ordner, in den das Ergebnis kommt, wenn der Server dort nicht schreiben darf; nil, wenn er darf. Begleitton: der
    /// Ordner des Originals; sonst `.umwandlungen/` der Quelle (gibt es ihn noch nicht, die Wurzel, in der er entsteht).
    static func zielNichtBeschreibbar(quellpfad: String, original: String, begleitton: Bool) -> String? {
        let ordner: String
        if begleitton {
            let o = original.split(separator: "/").dropLast().joined(separator: "/")
            ordner = o.isEmpty ? quellpfad : quellpfad + "/" + o
        } else {
            let u = quellpfad + "/" + Posix.umwandlungsordner
            ordner = Posix.info(u)?.istVerzeichnis == true ? u : quellpfad
        }
        return Posix.schreibprobe(ordner) == nil ? nil : ordner
    }

    static func ordnerVon(_ pfad: String) -> String {
        guard let i = pfad.lastIndex(of: "/") else { return "." }
        return i == pfad.startIndex ? "/" : String(pfad[..<i])
    }

    /// Der Verweis darf nur auf eine neue Datei neben dem Original oder in `.umwandlungen/` zeigen.
    static func verweisPruefen(_ v: String, original: String, endung: String, quellpfad: String) throws {
        func nein(_ m: Meldung) -> AuftragsFehler { .ungueltig(feld: "pfad", meldung: m) }
        let teile = v.split(separator: "/", omittingEmptySubsequences: false)
        guard !v.hasPrefix("/"), !teile.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !v.contains("\0") else {
            throw nein(Meldung("pfad_relativ"))
        }
        let ordner = original.split(separator: "/").dropLast().joined(separator: "/")
        let ziel = teile.dropLast().joined(separator: "/")
        guard ziel == ordner || ziel == Posix.umwandlungsordner else {
            throw nein(Meldung("pfad_ordner", ["ordner": .text(ordner.isEmpty ? "/" : ordner), "umwandlungen": .text(Posix.umwandlungsordner)]))
        }
        guard v.lowercased().hasSuffix("." + endung) else { throw nein(Meldung("pfad_endung", ["endung": .text(endung)])) }
        guard v != original, Posix.info(quellpfad + "/" + v) == nil else { throw nein(Meldung("pfad_vorhanden", ["pfad": .text(v)])) }
    }

    /// Teil eines Dateinamens: `/` und NUL werden `_`.
    static func dateinamenteil(_ s: String) -> String { String(s.map { $0 == "/" || $0 == "\0" ? "_" : $0 }) }

    static func bezeichnung(_ a: Auftrag) -> String {
        switch a.art {
        case .glaetten:
            let b = a.parameter?["bildrate"]?.zahl ?? 60
            return "\(b.rounded() == b ? String(Int(b)) : String(b)) fps"
        case .tonUmwandeln:
            let namen: [AudioCodec: String] = [.eac3: "E-AC-3", .ac3: "AC-3", .flac: "FLAC", .pcm: "PCM", .aac: "AAC", .opus: "Opus", .alac: "ALAC"]
            return "Ton " + (a.ziel?.audio.map { namen[$0] ?? $0.rawValue } ?? "?")
        case .videoUmwandeln: return "umgewandelt"
        default: return a.art.rawValue
        }
    }

    /// Prueft die hochgeladene Datei gegen den Auftrag. nil = passt, sonst der Grund.
    static func ergebnisPruefen(_ t: Technik, _ anlage: AuftragAnlage) -> Meldung? {
        switch anlage.art {
        case .glaetten:
            let soll = anlage.parameter?["bildrate"]?.zahl ?? 60
            guard let ist = t.video?.bildrate else { return Meldung("ergebnis_ohne_bildrate") }
            return abs(ist - soll) < 0.1 ? nil : Meldung("ergebnis_bildrate", ["ist": .zahl(ist), "soll": .zahl(soll)])
        case .tonUmwandeln where anlage.parameter?["begleitton"]?.bool == true:
            return begleittonPruefen(t, anlage)
        case .tonUmwandeln:
            guard let soll = anlage.ziel?.audio else { return nil }
            return t.audio.contains { $0.codec == soll } ? nil : Meldung("ergebnis_ohne_codec", ["codec": .text(soll.rawValue)])
        case .videoUmwandeln:
            return t.video?.codec == .h264 ? nil : Meldung("ergebnis_ohne_codec", ["codec": .text("h264")])
        default: return nil
        }
    }

    /// Die fertig hochgeladene Datei (schon an ihrem Platz) als neue Fassung des Titels eintragen.
    func ergebnisAnnehmen(_ z: ErgebnisZiel, _ e: Technikleser.Ergebnis, info: Posix.Dateiinfo, jetzt: Int64) throws -> Datei {
        if z.begleitton { return try begleittonAnnehmen(z, e, info: info, jetzt: jetzt) }
        let fassung = try db.mitSperre { () throws -> Int64 in
            try db.transaktion {
                let d = try db.anweisung("""
                    INSERT INTO datei (quelle, pfad, groesse, geaendert, gesehen, technik_stand, erstmals) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?5)
                    ON CONFLICT (quelle, pfad) DO UPDATE SET groesse = excluded.groesse, geaendert = excluded.geaendert,
                        technik_stand = excluded.technik_stand
                    """)
                d.binde(1, z.quellpfad); d.binde(2, z.pfad); d.binde(3, Int64(info.groesse)); d.binde(4, info.geaendert)
                d.binde(5, max(jetzt, letzterLauf)); d.binde(6, "\(info.groesse)-\(info.geaendert)")
                try d.fertig()
                let o = try db.anweisung("SELECT id FROM datei WHERE quelle = ? AND pfad = ?")
                o.binde(1, z.quellpfad); o.binde(2, z.pfad)
                _ = try o.zeile()
                let ort = o.zahl(0)
                try db.ausfuehren("DELETE FROM fassung WHERE ort = \(ort)")
                let f = try fassungAnlegen(titel: z.titel, ort: ort, playlist: "", rolle: .umwandlung, abgeleitetVon: z.original,
                                           bezeichnung: z.bezeichnung, art: e.art, technik: e.technik)
                let u = try db.anweisung("UPDATE auftrag SET ergebnis = ?, ergebnis_ziel = NULL, meldung = 'Ergebnis angenommen', meldung_code = NULL, meldung_werte = NULL WHERE id = ?")
                u.binde(1, f); u.binde(2, z.auftrag)
                try u.fertig()
                return f
            }
        }
        vergessen(titel: [z.titel])
        sidecarsSchreiben(titel: z.titel, jetzt: jetzt)
        ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(z.titel))])
        if let a = try auftrag(z.auftrag) { melde(a) }
        return try datei(fassung, erreichbar: erreichbarkeit())!
    }
}
