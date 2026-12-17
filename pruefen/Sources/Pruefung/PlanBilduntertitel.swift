import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S62 (Server-Sitzung 26): Bilduntertitel (PGS, VobSub) als Zeitplan und PNG. Sucht eine Datei mit
    /// einer Spur, die `bilder` anbietet (`--datei` zuerst, sonst MKV-Dateien aus `/quellen/{id}/inhalt`,
    /// dann Abbilder und M2TS, zusammen hoechstens 60), liest `format=bilder` und bis zu drei PNGs. Nur
    /// lesend. Seit Server-Sitzung 27 auch Abbilder und Transportstroeme: dort darf der erste Abruf
    /// `503 untertitel_wird_gelesen` mit `Retry-After` sein; die Pruefung wartet bis 180 s und ueberspringt
    /// dann (der Durchlauf liest den ganzen Titel). Seit Server-Sitzung 30 gilt das auch fuer den ersten
    /// Abruf einer MKV-Bildspur; die 503 muss `prozent` in `detail_werte` nennen.
    func s62() async throws {
        guard k.auskunft?.erweiterungen.contains(.untertitelBilder) == true else { throw Ueberspringen(grund: "Server nennt untertitel_bilder nicht") }
        let t = try token()
        var kandidaten: [String] = einstellungen.datei.map { [$0] } ?? []
        if let quellen = try? dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege {
            var abbilder: [String] = []
            for q in quellen where q.erreichbar && kandidaten.count < 60 {
                for medienart in ["video", "abbild"] {
                    let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?medienart=\(medienart)&limit=500", token: t)
                    guard a.status == 200, let l = try? Protokoll.decoder.decode(Quelleninhalt.self, from: a.daten) else { continue }
                    let da = l.eintraege.filter { $0.verfuegbarGrund == nil }
                    kandidaten += da.filter { $0.pfad.lowercased().hasSuffix(".mkv") }.compactMap { $0.dateiIds?.first }.prefix(60 - kandidaten.count)
                    abbilder += da.filter { x in [".iso", ".img", ".m2ts", ".mts"].contains { x.pfad.lowercased().hasSuffix($0) } }
                        .compactMap { $0.dateiIds?.first }
                }
            }
            kandidaten += abbilder.prefix(max(0, 60 - kandidaten.count))
        }
        var gefunden: (datei: String, spur: UntertitelSpur, text: UntertitelSpur?)?
        var gesehen = 0
        for id in kandidaten {
            let a = try await klient.anfrage("GET", "/dateien/\(id)/untertitel", token: t)
            guard a.status == 200, let spuren = try? Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: a.daten).eintraege else { continue }
            gesehen += 1
            for s in spuren where s.angeboten?.contains(.bilder) == true {
                pruefe(s.format == .pgs || s.format == .vobsub, "\(id) Spur \(s.spur): bilder bei Format \(s.format.rawValue)")
            }
            if let s = spuren.first(where: { $0.angeboten?.contains(.bilder) == true }) {
                gefunden = (id, s, spuren.first { $0.angeboten == [.webvtt] })
                break
            }
        }
        guard let (id, spur, text) = gefunden else {
            throw Ueberspringen(grund: "keine Datei mit Bilduntertiteln unter \(gesehen) Dateien (--datei nennt eine)")
        }
        let basis = "/dateien/\(id)/untertitel/\(spur.spur)"
        let start = Date()
        var a = try await klient.anfrage("GET", basis + "?format=bilder", token: t)
        var gewartet = 0
        while a.status == 503 {
            // Abbild oder Transportstrom: der Durchlauf laeuft (Retry-After, Code untertitel_wird_gelesen)
            let nach = Int(a.kopfzeile("retry-after") ?? "") ?? 0
            problem(a, 503, "untertitel_wird_gelesen", "GET \(basis)?format=bilder waehrend des Durchlaufs")
            guard pruefe(nach > 0, "503 ohne Retry-After") else { return }
            pruefe(a.text.contains("\"prozent\""), "503 untertitel_wird_gelesen ohne prozent")
            guard Date().timeIntervalSince(start) < 180 else {
                throw Ueberspringen(grund: "\(id) Spur \(spur.spur): Durchlauf nach 180 s nicht fertig (\(a.text.prefix(160)))")
            }
            try await Task.sleep(for: .seconds(min(nach, 10)))
            gewartet += 1
            a = try await klient.anfrage("GET", basis + "?format=bilder", token: t)
        }
        let msPlan = Int(Date().timeIntervalSince(start) * 1000)
        guard pruefe(a.status == 200 && a.inhaltstyp == "application/json", "GET \(basis)?format=bilder: \(a.status) \(a.inhaltstyp)") else { return }
        json(a, "GET \(basis)?format=bilder")
        let plan = try dekodiere(UntertitelBilder.self, a, "UntertitelBilder")
        pruefe(plan.spur == spur.spur && plan.aufloesung.breite > 0 && plan.aufloesung.hoehe > 0, "spur \(plan.spur), aufloesung \(plan.aufloesung.breite)x\(plan.aufloesung.hoehe)")
        let e = plan.eintraege
        pruefe(zip(e, e.dropFirst()).allSatisfy { $0.nummer < $1.nummer }, "nummer nicht aufsteigend")
        pruefe(e.allSatisfy { $0.start >= 0 && $0.start <= $0.ende && $0.breite > 0 && $0.hoehe > 0 && $0.x >= 0 && $0.y >= 0 },
               "Eintrag mit negativer Zeit, ende vor start oder leerer Flaeche")
        pruefe(e.allSatisfy { $0.bild == "/api/v1" + basis + "/bilder/\($0.nummer)" }, "bild nicht /api/v1\(basis)/bilder/{nummer}")
        let lang = e.filter { $0.ende - $0.start > 30 }.count
        let ausserhalb = e.filter { $0.x + $0.breite > plan.aufloesung.breite || $0.y + $0.hoehe > plan.aufloesung.hoehe }.count
        // Accept: application/json ohne format waehlt bilder, wenn angeboten
        let j = try await klient.anfrage("GET", basis, kopf: ["Accept": "application/json"], token: t)
        pruefe(j.status == 200 && j.inhaltstyp == "application/json", "Accept application/json: \(j.status) \(j.inhaltstyp)")
        // Bis zu drei Bilder: erstes, mittleres, letztes
        var bilder: [String] = []
        for x in Set([e.first, e.dropFirst(e.count / 2).first, e.last].compactMap { $0 }.map(\.nummer)).sorted() {
            let eintrag = e.first { $0.nummer == x }!
            let s = Date()
            let p = try await klient.anfrage("GET", basis + "/bilder/\(x)", token: t)
            let ms = Int(Date().timeIntervalSince(s) * 1000)
            guard pruefe(p.status == 200 && p.inhaltstyp == "image/png", "bilder/\(x): \(p.status) \(p.inhaltstyp)") else { continue }
            let d = [UInt8](p.daten)
            pruefe(d.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) && d.count > 33, "bilder/\(x): keine PNG-Signatur")
            if d.count > 33 {
                let b = Int(d[16]) << 24 | Int(d[17]) << 16 | Int(d[18]) << 8 | Int(d[19])
                let h = Int(d[20]) << 24 | Int(d[21]) << 16 | Int(d[22]) << 8 | Int(d[23])
                pruefe(b == eintrag.breite && h == eintrag.hoehe, "bilder/\(x): PNG \(b)x\(h) statt \(eintrag.breite)x\(eintrag.hoehe)")
            }
            bilder.append("\(x) \(d.count) B in \(ms) ms")
        }
        problem(try await klient.anfrage("GET", basis + "/bilder/99999999", token: t), 404, "nicht_gefunden", "bilder/99999999")
        if let text {
            let f = try await klient.anfrage("GET", "/dateien/\(id)/untertitel/\(text.spur)/bilder/0", token: t)
            pruefe(f.status == 406, "Textspur \(text.spur) bilder/0: \(f.status) statt 406")
        }
        k.hinweise.append("S62: \(id) Spur \(spur.spur) (\(spur.format.rawValue)), \(e.count) Bilder, Zeitplan \(a.daten.count) B in \(msPlan) ms"
            + (gewartet > 0 ? " (\(gewartet)x 503 untertitel_wird_gelesen abgewartet)" : "")
            + (ausserhalb > 0 ? ", \(ausserhalb) ragen ueber aufloesung hinaus" : "") + (lang > 0 ? ", \(lang) laenger als 30 s" : "") + "; PNG " + bilder.joined(separator: ", ")
            + "; \(gesehen) Dateien angesehen")
    }
}
