import FilmhortKern
import FilmhortProtokoll

/// Auftrag `hintergrundbild` (Server-Sitzung 73, Auftrag 67 Punkt 1, docs/umwandler.md 12): hat ein Titel aus dem Abgleich
/// (TMDB, Wikidata) keinen Hintergrund, zieht der Umwandler ein Standbild aus der eigenen Fassung. Der Server dekodiert
/// nichts (ffmpeg bleibt Werkzeug des Umwandlers): er waehlt die Fassung mit dem besten Bild (4K vor Blu-ray vor DVD),
/// nennt beim Anlegen je Kandidat zwischen 15 und 75 % der Laufzeit einen Byte-Bereich, bei Matroska dazu den Kopf bis zum
/// ersten Cluster (die Bereiche beginnen an Clustern aus den Cues, Kopf und Bereich zusammen sind eine lesbare Datei), und
/// nimmt das JPEG an (`PUT /auftraege/{id}/ergebnis`, `image/jpeg`, quer, hoechstens 1920 breit). Der Umwandler verwirft
/// zu dunkle und unscharfe Kandidaten, bestimmt die Letterbox ueber alle gemeinsam und tonemappt HDR-Quellen.
///
/// Nachts legt der Server sie selbst an (`hintergrundPlanen`, im Fenster der Untertitel, hoechstens
/// `hintergrundJeNacht`), nie zweimal fuer denselben Titel (auch ein gescheiterter kommt nicht von selbst wieder).
extension Katalog {
    /// Stellen in der Laufzeit (Auftrag 67: zwischen 15 und 75 %).
    static let hintergrundAnteile = [0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75]
    /// Nach einem verworfenen Standbild (Auftrag 68): dichter, damit genug andere Stellen bleiben.
    static let hintergrundAnteileDicht = stride(from: 15, through: 75, by: 5).map { Double($0) / 100 }
    /// So nah (Sekunden) an einer verworfenen Stelle nimmt der neue Auftrag keine.
    static let hintergrundAbstand = 30.0
    /// Bytes je Stelle nach Bildhoehe: genug fuer mehr als eine GOP (4K-HEVC um 60 Mbit/s rund 2 s, Blu-ray-H.264 4 s).
    static func hintergrundBytes(hoehe: Int) -> Int { hoehe > 1100 ? 16 << 20 : hoehe > 600 ? 10 << 20 : 4 << 20 }
    /// Der Kopf einer Matroska-Datei bis zum ersten Cluster darf nicht groesser sein (Anhaenge vorn: Schriften, Cover).
    static let hintergrundKopfHoechstens = 32 << 20
    static let hintergrundBreite = 1920
    /// So viele legt der Server je Nacht selbst an (wie `untertitel_je_tag`, ohne Einstellung).
    static let hintergrundJeNacht = 30
    /// Hoechstens so viele selbst angelegte warten zugleich (Rueckstand begrenzen).
    static let hintergrundWartendHoechstens = 10

    /// Rang einer Fassung fuer das Standbild: 4K vor Blu-ray (HD) vor DVD; nil, wenn der Umwandler daraus kein Bild
    /// ziehen kann (MP4 ohne Kopf am Anfang, HLS, Dolby Vision 5 ohne HDR10-Basis, kein Video).
    static func hintergrundRang(_ t: Technik) -> Int? {
        guard let v = t.video, v.breite > 0, v.hoehe > 0 else { return nil }
        guard [.mkv, .m2ts, .mpegPs, .iso, .img].contains(t.container) else { return nil }
        if v.hdr.contains(.dv5), !v.hdr.contains(.hdr10), !v.hdr.contains(.hlg) { return nil }
        return v.hoehe > 1100 ? 3 : v.hoehe > 600 ? 2 : 1
    }

    /// Wie die Quelle kodiert ist, fuer den Umwandler: `pq` (HDR10, HDR10+, Dolby Vision 7/8 mit HDR10-Basis), `hlg`, nil fuer SDR.
    static func hintergrundHDR(_ t: Technik) -> String? {
        guard let h = t.video?.hdr else { return nil }
        if h.contains(.hlg) { return "hlg" }
        if h.contains(where: { [.hdr10, .hdr10plus, .dv7, .dv8].contains($0) }) { return "pq" }
        return nil
    }

    /// Ohne Sperre. Die Fassung des Titels mit dem besten Bild (Rang, dann Breite, dann Kennung), die da ist.
    func hintergrundFassung(_ titel: Int64) throws -> (fassung: Int64, ort: Ort, technik: Technik)? {
        let s = try db.anweisung("""
            SELECT f.id, f.technik FROM fassung f JOIN datei d ON d.id = f.ort
            WHERE f.titel = ? AND d.fehlt IS NULL AND d.doppel_von IS NULL ORDER BY f.id
            """)
        s.binde(1, titel)
        var beste: (Int64, Technik, Int)?
        while try s.zeile() {
            guard let t = try? Self.ausJSON(Technik.self, s.text(1)), let r = Self.hintergrundRang(t) else { continue }
            if let b = beste, (b.2, b.1.video?.breite ?? 0) >= (r, t.video?.breite ?? 0) { continue }
            beste = (s.zahl(0), t, r)
        }
        guard let (f, t, _) = beste,
              let o = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", f).first
        else { return nil }
        return (f, o, t)
    }

    /// Vor `auftragAnlegen`: Fassung waehlen (ohne `datei_id` die beste des Titels) und die Stellen bestimmen.
    func hintergrundVorbereiten(_ a: AuftragAnlage) async throws -> AuftragAnlage {
        let (fassung, ort, technik, meiden) = try db.mitSperre { () throws -> (Int64, Ort, Technik, [Double]) in
            if a.dateiId == nil, let t = a.titelId, let n = Zugang.nummer(t, praefix: "tit-"), let b = try hintergrundFassung(n) {
                return (b.fassung, b.ort, b.technik, try verworfeneSekunden(n))
            }
            let (f, titel, t) = try fassungFuer(a)
            guard let o = try orte("SELECT d.id, d.quelle, d.pfad, d.groesse, d.geaendert FROM datei d JOIN fassung f ON f.ort = d.id WHERE f.id = ?", f).first else {
                throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("original_weg"))
            }
            return (f, o, t, try verworfeneSekunden(titel))
        }
        let p: [String: JSONWert]
        do {
            p = try await Self.hintergrundParameter(pfad: ort.vollerPfad, datei: Self.dateiKennung(fassung), technik: technik, meiden: meiden)
        } catch let f as AuftragsFehler {
            throw f
        } catch {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("hintergrundbild_nicht_moeglich", ["grund": .text("\(error)")]))
        }
        var r = a
        r.dateiId = Self.dateiKennung(fassung)
        r.parameter = p.merging(a.parameter?.filter { $0.key == "automatisch" } ?? [:]) { x, _ in x }
        r.ziel = nil
        return r
    }

    struct HintergrundFehler: Error, CustomStringConvertible {
        var description: String
    }

    /// Parameter des Auftrags: `quelle` (Pfad fuer Range-Abrufe), `format`, bei Matroska `kopf`, je Stelle `anteil`,
    /// `sekunde`, `von`, `bis`, dazu `breite`, `dauer`, `hdr` (`pq`, `hlg`) und die Bildgroesse der Quelle.
    /// `meiden`: Sekunden verworfener Standbilder (Auftrag 68); dann dichtere Stellen ohne die in deren Naehe.
    static func hintergrundParameter(pfad: String, datei: String, technik: Technik, meiden: [Double] = []) async throws -> [String: JSONWert] {
        var p = try await hintergrundParameter(pfad: pfad, datei: datei, technik: technik,
                                               anteile: meiden.isEmpty ? hintergrundAnteile : hintergrundAnteileDicht)
        guard !meiden.isEmpty else { return p }
        let dauer = p["dauer"]?.zahl
        let bleiben = (p["stellen"]?.liste ?? []).filter { s in
            guard let sek = s["sekunde"]?.zahl ?? s["anteil"]?.zahl.flatMap({ a in dauer.map { a * $0 } }) else { return true }
            return !meiden.contains { abs($0 - sek) < hintergrundAbstand }
        }
        guard !bleiben.isEmpty else { throw HintergrundFehler(description: "keine Stelle mehr ausser den verworfenen") }
        p["stellen"] = .liste(bleiben)
        return p
    }

    static func hintergrundParameter(pfad: String, datei: String, technik: Technik, anteile: [Double]) async throws -> [String: JSONWert] {
        guard hintergrundRang(technik) != nil, let v = technik.video else {
            throw AuftragsFehler.ungueltig(feld: "datei_id", meldung: Meldung("hintergrundbild_nicht_moeglich",
                                                                              ["grund": .text("Container \(technik.container.rawValue) oder Video ungeeignet")]))
        }
        let bytes = hintergrundBytes(hoehe: v.hoehe)
        var p: [String: JSONWert] = ["breite": .ganz(hintergrundBreite), "quelle_breite": .ganz(v.breite), "quelle_hoehe": .ganz(v.hoehe)]
        if let h = hintergrundHDR(technik) { p["hdr"] = .text(h) }
        if let s = v.seitenverhaeltnis { p["seitenverhaeltnis"] = .text(s) }
        switch technik.container {
        case .mkv:
            let l = try LokaleDatei(pfad: pfad)
            let kopf = try await Matroska.kopf(l)
            guard let spur = kopf.spuren.first(where: { $0.art == .video }) else { throw HintergrundFehler(description: "keine Videospur") }
            let marken = try await Matroska.marken(l, spur: spur.nummer)
            let seg = try await Matroska.segment(l)
            guard let erste = marken.first, erste.cluster > 0, erste.cluster <= UInt64(hintergrundKopfHoechstens) else {
                throw HintergrundFehler(description: marken.isEmpty ? "keine Cues" : "Kopf zu gross")
            }
            let tick = Double(kopf.timestampScale) / 1e9
            let dauer = kopf.dauer.map { Double($0) / 1e9 } ?? technik.dauer ?? Double(marken.last!.zeit) * tick
            guard dauer > 0 else { throw HintergrundFehler(description: "Laufzeit unbekannt") }
            var stellen: [JSONWert] = [], gesehen = Set<UInt64>()
            for a in anteile {
                let ziel = dauer * a
                guard let m = marken.last(where: { Double($0.zeit) * tick <= ziel }) ?? marken.first, gesehen.insert(m.cluster).inserted else { continue }
                let bis = min(seg.ende, m.cluster + UInt64(bytes))
                guard bis > m.cluster else { continue }
                stellen.append(.objekt(["anteil": .zahl(a), "sekunde": .zahl((Double(m.zeit) * tick * 1000).rounded() / 1000),
                                        "von": .ganz(Int(m.cluster)), "bis": .ganz(Int(bis))]))
            }
            p["format"] = .text("mkv")
            p["quelle"] = .text("/dateien/\(datei)/stream")
            p["kopf"] = .objekt(["von": .ganz(0), "bis": .ganz(Int(erste.cluster))])
            p["dauer"] = .zahl((dauer * 1000).rounded() / 1000)
            p["stellen"] = .liste(stellen)
        case .m2ts, .mpegPs:
            let groesse = (try LokaleDatei(pfad: pfad)).groesse
            p["format"] = .text(technik.container == .m2ts ? "m2ts" : "mpeg_ps")
            p["quelle"] = .text("/dateien/\(datei)/stream")
            p["stellen"] = .liste(anteilig(groesse: groesse, dauer: technik.dauer, bytes: bytes, anteile: anteile))
            if let d = technik.dauer { p["dauer"] = .zahl(d) }
        case .iso, .img:
            guard let playlist = technik.playlist else { throw HintergrundFehler(description: "Abbild ohne Playlist") }
            p["quelle"] = .text("/dateien/\(datei)/titelstrom")
            if playlist.name.lowercased().hasSuffix(".mpls") {
                let dateien = try await AbbildDateien.oeffnen(try await Abbild.oeffnen(try LokaleDatei(pfad: pfad)))
                let disc = try await BlurayDisc.open(dateien)
                guard let pl = disc.playlists.first(where: { $0.name.lowercased() == playlist.name.lowercased() }) else {
                    throw HintergrundFehler(description: "Playlist \(playlist.name) fehlt")
                }
                let strom = try await Titelstrom.bluray(dateien, disc, playlist: pl, winkel: 1)
                p["format"] = .text("m2ts")
                p["stellen"] = .liste(anteilig(groesse: strom.groesse, dauer: technik.dauer, bytes: bytes, anteile: anteile))
                if let d = technik.dauer { p["dauer"] = .zahl(d) }
            } else {
                let dvd = try await dvdParameter(pfad: pfad, titelName: playlist.name, technik: technik)
                guard let s = vorschauParameter(dvd, anteile: anteile, bytes: bytes, breite: hintergrundBreite)?["stellen"] else {
                    throw HintergrundFehler(description: "DVD-Titel ohne Abschnitte")
                }
                p["format"] = .text("mpeg_ps")
                p["stellen"] = s
                for k in ["dauer", "dvd_titel", "norm"] { if let w = dvd[k] { p[k] = w } }
                if let s = dvd["seitenverhaeltnis"] { p["seitenverhaeltnis"] = s }
            }
        default:
            throw HintergrundFehler(description: "Container \(technik.container.rawValue)")
        }
        guard p["stellen"]?.liste?.isEmpty == false else { throw HintergrundFehler(description: "keine Stelle") }
        return p
    }

    /// Byte-Bereiche anteilig zur Groesse (Transportstrom: der Umwandler synchronisiert sich auf die Pakete), auf
    /// 6144 Bytes (32 M2TS-Pakete) abgerundet; die Sekunde nur geschaetzt.
    static func anteilig(groesse: UInt64, dauer: Double?, bytes: Int, anteile: [Double] = hintergrundAnteile) -> [JSONWert] {
        guard groesse > UInt64(bytes) else { return groesse > 0 ? [.objekt(["anteil": .zahl(0.5), "von": .ganz(0), "bis": .ganz(Int(groesse))])] : [] }
        return anteile.map { a in
            var von = Int(Double(groesse) * a)
            von -= von % 6144
            von = min(von, Int(groesse) - bytes)
            var s: [String: JSONWert] = ["anteil": .zahl(a), "von": .ganz(von), "bis": .ganz(von + bytes)]
            if let d = dauer { s["sekunde"] = .zahl((d * a * 1000).rounded() / 1000) }
            return .objekt(s)
        }
    }

    /// `PUT /auftraege/{id}/ergebnis` mit einem JPEG fuer ein laufendes `hintergrundbild` (Aufruf aus `vorschaubildAnnehmen`
    /// innerhalb der Transaktion): quer, hoechstens 1920 breit; ersetzt ein frueheres Standbild des Titels.
    func hintergrundbildAblegen(_ n: Int64, titel: Int64, fassung: Int64?, bild: [UInt8], sekunde: Double?, jetzt: Int64) throws -> String {
        guard bild.count <= Self.hintergrundHoechstens, let m = Self.jpegMasse(bild), m.breite <= Self.hintergrundBreite else {
            throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("bild_ungueltig", ["bytes": .ganz(Self.hintergrundHoechstens),
                                                                                                 "breite": .ganz(Self.hintergrundBreite)]))
        }
        guard m.breite > m.hoehe else {
            throw AuftragsFehler.ungueltig(feld: "ergebnis", meldung: Meldung("bild_nicht_quer", ["breite": .ganz(m.breite), "hoehe": .ganz(m.hoehe)]))
        }
        let e = try db.anweisung("INSERT OR REPLACE INTO hintergrundbild (titel, bild, breite, hoehe, sekunde, auftrag, fassung, angelegt) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        e.binde(1, titel); e.binde(2, bytes: bild); e.binde(3, Int64(m.breite)); e.binde(4, Int64(m.hoehe))
        e.binde(5, sekunde); e.binde(6, n); e.binde(7, fassung); e.binde(8, jetzt)
        try e.fertig()
        return "Standbild \(m.breite)x\(m.hoehe)"
    }

    /// Groesstes angenommenes Standbild (1920 breit, JPEG-Qualitaet um 90: selten ueber 1 MiB).
    static let hintergrundHoechstens = 4 << 20

    /// Ohne Sperre. Gibt es ein Standbild zum Titel, das der Server zeigen darf (freigegeben oder Freigabe aus)?
    func hatHintergrundbild(_ titel: Int64) throws -> Bool {
        let s = try db.anweisung("SELECT freigabe FROM hintergrundbild WHERE titel = ?")
        s.binde(1, titel)
        return try s.zeile() && standbildSichtbar(s.text(0))
    }

    /// Das Standbild und ein ETag (wechselt mit einem neuen Bild); nil, solange es nicht freigegeben ist (Auftrag 68).
    func hintergrundbild(_ titel: Int64, auchUngeprueft: Bool = false) throws -> (bild: [UInt8], etag: String)? {
        try db.mitSperre {
            let s = try db.anweisung("SELECT bild, auftrag, angelegt, freigabe FROM hintergrundbild WHERE titel = ?")
            s.binde(1, titel)
            guard try s.zeile(), auchUngeprueft || standbildSichtbar(s.text(3)) else { return nil }
            return (s.bytes(0), "\"standbild-\(titel)-\(s.zahlOderNil(1) ?? 0)-\(s.zahl(2))\"")
        }
    }

    /// Ohne Sperre. Titel ohne Hintergrund aus dem Abgleich (auch nicht dem der Serie), ohne Standbild und ohne je einen
    /// Auftrag `hintergrundbild`, mit einer Fassung, aus der der Umwandler ein Bild ziehen kann; in der Reihenfolge der
    /// Untertitel (Sehverlauf, Merkliste, Rest).
    func hintergrundKandidaten(hoechstens: Int, ohne: Set<Int64> = []) throws -> [Int64] {
        guard hoechstens > 0 else { return [] }
        var schon = ohne.union(try db.anweisung("SELECT titel FROM auftrag WHERE art = 'hintergrundbild' AND titel IS NOT NULL").alleZahlen())
        schon.formUnion(try db.anweisung("SELECT titel FROM hintergrundbild").alleZahlen())
        schon.formUnion(try db.anweisung("SELECT titel FROM abgleich WHERE hintergrund IS NOT NULL").alleZahlen())
        let serien = try serienHintergruende()
        var geeignet = Set<Int64>()
        let f = try db.anweisung("SELECT f.titel, f.technik FROM fassung f JOIN datei d ON d.id = f.ort WHERE d.fehlt IS NULL AND d.doppel_von IS NULL")
        while try f.zeile() {
            guard !schon.contains(f.zahl(0)), !geeignet.contains(f.zahl(0)) else { continue }
            if let t = try? Self.ausJSON(Technik.self, f.text(1)), Self.hintergrundRang(t) != nil { geeignet.insert(f.zahl(0)) }
        }
        guard !geeignet.isEmpty else { return [] }
        let nachId = Dictionary((try zeilen()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var r: [Int64] = []
        for t in try untertitelReihenfolge() where geeignet.contains(t) {
            if let s = nachId[t]?.identitaet.serie, serien.contains(Self.serienKennung(s)) { continue }
            r.append(t)
            if r.count >= hoechstens { break }
        }
        return r
    }

    /// Selbst angelegte `hintergrundbild` seit `seit` und davon noch wartende. Ohne Sperre.
    func hintergrundAutomatisch(seit: Int64) throws -> (angelegt: Int, wartend: Int) {
        let s = try db.anweisung("""
            SELECT count(*), coalesce(sum(status = 'wartet'), 0) FROM auftrag WHERE art = 'hintergrundbild' AND angelegt >= ?
            AND json_extract(anlage, '$.parameter.automatisch') = 1
            """)
        s.binde(1, seit)
        _ = try s.zeile()
        let w = try db.anweisung("SELECT count(*) FROM auftrag WHERE art = 'hintergrundbild' AND status = 'wartet' AND json_extract(anlage, '$.parameter.automatisch') = 1")
        _ = try w.zeile()
        return (Int(s.zahl(0)), Int(w.zahl(0)))
    }

    /// Ein Schritt des Planers (mit den Untertiteln, alle paar Minuten): im Fenster, mit einem Umwandler, der
    /// `hintergrundbild` kann, bis zur Grenze der Nacht und hoechstens `hintergrundWartendHoechstens` wartende. `ohne`:
    /// Titel, deren Fassung schon einmal nicht ging (der Aufrufer merkt sie sich bis zum Neustart, sonst kaemen sie in jedem
    /// Schritt wieder); in `fehler` je Titel der Grund.
    func hintergrundPlanen(jetzt: Int64, ohne: Set<Int64> = []) async throws -> (neu: [Auftrag], fehler: [(titel: Int64, grund: String)]) {
        let fenster = db.mitSperre { untertitelFenster }
        guard fenster.enthaelt(Nachtfenster.minute(jetzt)) else { return ([], []) }
        guard umwandlermeldungen.aktuelle(jetzt: jetzt).contains(where: { $0.arten.contains(.hintergrundbild) }) else { return ([], []) }
        let kandidaten = try db.mitSperre { () throws -> [Int64] in
            let (angelegt, wartend) = try hintergrundAutomatisch(seit: Nachtfenster.tagesbeginn(jetzt, fenster))
            let rest = min(Self.hintergrundJeNacht - angelegt, Self.hintergrundWartendHoechstens - wartend)
            return try hintergrundKandidaten(hoechstens: rest, ohne: ohne)
        }
        var neu: [Auftrag] = [], fehler: [(titel: Int64, grund: String)] = []
        for t in kandidaten {
            do {
                let a = try await hintergrundVorbereiten(AuftragAnlage(art: .hintergrundbild, titelId: Self.titelKennung(t), parameter: ["automatisch": .bool(true)]))
                let (x, istNeu) = try auftragAnlegen(a, jetzt: jetzt, automatisch: true)
                if istNeu { neu.append(x) }
            } catch {
                // Ein Titel, dessen Fassung nicht geht, haelt die anderen nicht auf; er kommt im naechsten Schritt wieder
                fehler.append((t, "\(error)"))
            }
        }
        return (neu, fehler)
    }
}
