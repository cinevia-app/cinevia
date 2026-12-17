import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S76 (Server-Sitzung 46, docs/umwandler.md 11): `untertitel_erkennen` am Server, ohne Umwandler. Sucht eine
    /// MKV-Datei mit einer Bildspur (`--datei` zuerst), legt den Auftrag an und prueft `format` und
    /// `tesseract_sprache`, die Ablehnungen (Textspur, unbekannte Spur, Abbild), das Bild mit `darstellung=ocr`
    /// (doppelte Groesse, deckend) und dass ein Ergebnis nur vom Bearbeiter angenommen wird; bricht den eigenen Auftrag
    /// wieder ab. Nur mit `--erkennen` und nur lokal. Nennt die Uebersicht einen Umwandler mit `untertitel_erkennen`
    /// (Server-Sitzung 50, "mit echtem Werkzeug"), bekommt er bis zu 90 s zum Abholen; dann wartet S76 hoechstens drei Minuten auf das Ende und prueft das Ergebnis: `fertig` mit
    /// `untertitel_erkannt`, die `.ocr.vtt` als Spur ab 10001 in `/untertitel` mit WebVTT und `spur_kein_bild` fuer sie.
    func s76() async throws {
        guard einstellungen.erkennen else { throw Ueberspringen(grund: "ohne --erkennen (legt einen Auftrag an; nur gegen einen lokalen Server)") }
        let t = try token()
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.pflegen) else { throw Ueberspringen(grund: "Token ohne pflegen") }

        var kandidaten: [String] = einstellungen.datei.map { [$0] } ?? []
        var abbild: String?
        if let quellen = try? dekodiere(Liste<Quelle>.self, try await klient.anfrage("GET", "/quellen", token: t), "GET /quellen").eintraege {
            for q in quellen where q.erreichbar {
                for medienart in ["video", "abbild"] {
                    let a = try await klient.anfrage("GET", "/quellen/\(q.id)/inhalt?medienart=\(medienart)&limit=500", token: t)
                    guard a.status == 200, let l = try? Protokoll.decoder.decode(Quelleninhalt.self, from: a.daten) else { continue }
                    let da = l.eintraege.filter { $0.verfuegbarGrund == nil }
                    if kandidaten.count < 60 { kandidaten += da.filter { $0.pfad.lowercased().hasSuffix(".mkv") }.compactMap { $0.dateiIds?.first }.prefix(60 - kandidaten.count) }
                    abbild = abbild ?? da.first { x in [".iso", ".img"].contains { x.pfad.lowercased().hasSuffix($0) } }?.dateiIds?.first
                }
            }
        }
        var gefunden: (datei: String, bild: UntertitelSpur, text: UntertitelSpur?)?
        for id in kandidaten {
            let a = try await klient.anfrage("GET", "/dateien/\(id)/untertitel", token: t)
            guard a.status == 200, let spuren = try? Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: a.daten).eintraege else { continue }
            if let s = spuren.first(where: { ($0.format == .pgs || $0.format == .vobsub) && $0.angeboten?.contains(.bilder) == true }) {
                gefunden = (id, s, spuren.first { $0.format == .srt || $0.format == .ass || $0.format == .webvtt })
                break
            }
        }
        guard let (id, spur, textspur) = gefunden else { throw Ueberspringen(grund: "keine MKV-Datei mit Bildspur unter \(kandidaten.count) Dateien (--datei nennt eine)") }

        func anlegen(_ datei: String, _ parameter: String) async throws -> Antwort {
            try await klient.anfrage("POST", "/auftraege", json: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(datei)", "parameter": \#(parameter)}"#.utf8), token: t)
        }
        let a = try await anlegen(id, #"{"spur": \#(spur.spur)}"#)
        if a.status == 400, a.text.contains("\"art\"") { throw Ueberspringen(grund: "Server kennt untertitel_erkennen nicht (\(a.text.prefix(160)))") }
        guard pruefe([200, 201].contains(a.status), "POST /auftraege untertitel_erkennen \(id) Spur \(spur.spur): Status \(a.status) (\(a.text.prefix(300)))") else { return }
        let auftrag = try dekodiere(Auftrag.self, a, "POST /auftraege untertitel_erkennen")
        let eigener = a.status == 201
        do { try await s76Pruefen(t, id: id, spur: spur, textspur: textspur, abbild: abbild, auftrag: auftrag, eigener: eigener, anlegen: anlegen) } catch {
            if eigener { _ = try? await klient.anfrage("DELETE", "/auftraege/\(auftrag.id)", token: t) }
            throw error
        }
        guard eigener else { return }
        var jetzt = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(auftrag.id)", token: t), "GET /auftraege/\(auftrag.id)")
        // ein Umwandler mit untertitel_erkennen, der sich in den letzten zwei Minuten gemeldet hat: ihm Zeit zum Abholen geben
        let ue = try? Protokoll.decoder.decode(Auftragsuebersicht.self, from: try await klient.anfrage("GET", "/auftraege/uebersicht", token: t).daten)
        let erkenner = (ue?.umwandler ?? []).contains { w in
            w.arten.contains(.untertitelErkennen) && (try? Date(w.zuletzt, strategy: .iso8601)).map { Date().timeIntervalSince($0) < 120 } == true
        }
        let warteBeginn = Date()
        while erkenner, jetzt.status == .wartet, Date().timeIntervalSince(warteBeginn) < 90 {
            try await Task.sleep(for: .seconds(2))
            jetzt = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(auftrag.id)", token: t), "GET /auftraege/\(auftrag.id)")
        }
        if jetzt.status != .wartet {
            try await s76Ergebnis(t, id: id, auftrag: jetzt)
            return
        }
        let d = try await klient.anfrage("DELETE", "/auftraege/\(auftrag.id)", token: t)
        if pruefe(d.status == 200, "DELETE /auftraege/\(auftrag.id): Status \(d.status) statt 200") {
            let g = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(auftrag.id)", token: t), "GET /auftraege/\(auftrag.id)")
            pruefe(g.status == .abgebrochen, "\(auftrag.id) nach DELETE: status \(g.status.rawValue) statt abgebrochen")
            k.hinweise.append("S76: \(auftrag.id) wieder abgebrochen" + (erkenner ? " (kein Umwandler hat ihn in 90 s abgeholt)" : ""))
        }
    }

    /// Ein Umwandler hat den Auftrag: auf das Ende warten, dann Ergebnis und neue Spur pruefen.
    private func s76Ergebnis(_ t: String, id: String, auftrag: Auftrag) async throws {
        var a = auftrag
        let beginn = Date()
        while [.wartet, .laeuft].contains(a.status), Date().timeIntervalSince(beginn) < 180 {
            try await Task.sleep(for: .seconds(2))
            a = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(auftrag.id)", token: t), "GET /auftraege/\(auftrag.id)")
        }
        guard pruefe(a.status == .fertig, "\(a.id) bei einem Umwandler: status \(a.status.rawValue) statt fertig (\(a.meldung ?? "-"))") else { return }
        let datei = a.meldungWerte?["datei"]?.text ?? ""
        pruefe(a.meldungCode == "untertitel_erkannt" && datei.contains(".ocr") && datei.hasSuffix(".vtt"), "\(a.id): meldung_code \(a.meldungCode ?? "-"), datei \(datei)")
        let l = try await klient.anfrage("GET", "/dateien/\(id)/untertitel", token: t)
        let spuren = (try? Protokoll.decoder.decode(Liste<UntertitelSpur>.self, from: l.daten).eintraege) ?? []
        guard let neu = spuren.first(where: { $0.datei == datei }),
              pruefe(neu.spur >= UntertitelSpur.ersteDateiSpur && neu.format == .webvtt, "\(datei): Spur \(neu.spur), \(neu.format.rawValue)") else {
            pruefe(false, "\(datei) fehlt in GET /dateien/\(id)/untertitel")
            return
        }
        let vtt = try await klient.anfrage("GET", "/dateien/\(id)/untertitel/\(neu.spur)?format=webvtt", token: t)
        let cues = vtt.text.components(separatedBy: " --> ").count - 1
        pruefe(vtt.status == 200 && vtt.text.hasPrefix("WEBVTT") && cues > 0, "\(datei) als WebVTT: Status \(vtt.status), \(cues) Cues")
        let b = try await klient.anfrage("POST", "/auftraege", json: Data(#"{"art": "untertitel_erkennen", "datei_id": "\#(id)", "parameter": {"spur": \#(neu.spur)}}"#.utf8), token: t)
        if pruefe(b.status == 400, "untertitel_erkennen fuer \(datei) (Spur \(neu.spur)): Status \(b.status) statt 400") {
            pruefe(b.text.contains("\"spur_kein_bild\""), "untertitel_erkennen fuer \(datei): spur_kein_bild fehlt in \(b.text.prefix(300))")
        }
        k.hinweise.append("S76: \(a.id) von einem Umwandler erkannt in \(Int(Date().timeIntervalSince(beginn))) s: \(datei) als Spur \(neu.spur), \(cues) Cues")
    }

    private func s76Pruefen(_ t: String, id: String, spur: UntertitelSpur, textspur: UntertitelSpur?, abbild: String?, auftrag: Auftrag,
                            eigener: Bool, anlegen: (String, String) async throws -> Antwort) async throws {
        func abgelehnt(_ a: Antwort, _ code: String, _ was: String) {
            if pruefe(a.status == 400, "\(was): Status \(a.status) statt 400 (\(a.text.prefix(200)))") {
                pruefe(a.text.contains("\"\(code)\""), "\(was): \(code) fehlt in \(a.text.prefix(300))")
            }
        }
        let p = auftrag.parameter ?? [:]
        pruefe(auftrag.art == .untertitelErkennen && auftrag.dateiId == id, "\(auftrag.id): art \(auftrag.art.rawValue), datei_id \(auftrag.dateiId ?? "-")")
        pruefe(p["format"]?.text == spur.format.rawValue, "\(auftrag.id): parameter.format \(p["format"]?.text ?? "-") statt \(spur.format.rawValue)")
        pruefe(p["spur"]?.ganz == spur.spur, "\(auftrag.id): parameter.spur \(p["spur"]?.ganz ?? -1) statt \(spur.spur)")
        pruefe(!(p["tesseract_sprache"]?.text ?? "").isEmpty, "\(auftrag.id): parameter.tesseract_sprache fehlt")
        if spur.sprache == "ger" { pruefe(p["tesseract_sprache"]?.text == "deu", "\(auftrag.id): tesseract_sprache \(p["tesseract_sprache"]?.text ?? "-") statt deu fuer ger") }
        // derselbe noch einmal: derselbe Auftrag
        let b = try await anlegen(id, #"{"spur": \#(spur.spur)}"#)
        if pruefe(b.status == 200, "zweites POST /auftraege fuer dieselbe Spur: Status \(b.status) statt 200") {
            pruefe((try? Protokoll.decoder.decode(Auftrag.self, from: b.daten))?.id == auftrag.id, "zweites POST /auftraege: anderer Auftrag als \(auftrag.id)")
        }

        abgelehnt(try await anlegen(id, #"{"spur": 9999}"#), "spur_unbekannt", "untertitel_erkennen mit Spur 9999")
        abgelehnt(try await anlegen(id, #"{}"#), "ganzzahl_ab", "untertitel_erkennen ohne spur")
        if let textspur { abgelehnt(try await anlegen(id, #"{"spur": \#(textspur.spur)}"#), "spur_kein_bild", "untertitel_erkennen mit Textspur \(textspur.spur)") }
        if let abbild { abgelehnt(try await anlegen(abbild, #"{"spur": 1}"#), "untertitel_erkennen_nur_datei", "untertitel_erkennen fuer Abbild \(abbild)") }

        // ein Ergebnis nimmt der Server nur vom Bearbeiter: der wartende Auftrag hat keinen
        if auftrag.status == .wartet {
            let e = try await klient.anfrage("PUT", "/auftraege/\(auftrag.id)/ergebnis", kopf: ["Content-Type": "text/vtt"],
                                             json: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nx\n".utf8), token: t)
            pruefe(e.status == 409 || e.status == 403, "PUT /auftraege/\(auftrag.id)/ergebnis text/vtt ohne Zuteilung: Status \(e.status) statt 409")
        }

        // Bilder: wie angezeigt und fuer die Texterkennung
        let basis = "/dateien/\(id)/untertitel/\(spur.spur)"
        let start = Date()
        var z = try await klient.anfrage("GET", basis + "?format=bilder", token: t)
        while z.status == 503, Date().timeIntervalSince(start) < 180 {
            try await Task.sleep(for: .seconds(min(10, max(1, Int(z.kopfzeile("retry-after") ?? "") ?? 5))))
            z = try await klient.anfrage("GET", basis + "?format=bilder", token: t)
        }
        guard pruefe(z.status == 200, "GET \(basis)?format=bilder: Status \(z.status)") else { return }
        let plan = try dekodiere(UntertitelBilder.self, z, "GET \(basis)?format=bilder")
        guard let e = plan.eintraege.first else { k.hinweise.append("S76: \(id) Spur \(spur.spur) ohne Bilder"); return }
        let pfad = e.bild.hasPrefix("/api/v1") ? String(e.bild.dropFirst(7)) : e.bild
        let normal = try await klient.anfrage("GET", pfad, token: t)
        let ocr = try await klient.anfrage("GET", pfad + (pfad.contains("?") ? "&" : "?") + "darstellung=ocr", token: t)
        func ihdr(_ d: Data) -> (Int, Int)? {
            let b = [UInt8](d.prefix(24))
            guard b.count == 24, b[0] == 0x89, b[1] == 0x50 else { return nil }
            return (b[16...19].reduce(0) { $0 << 8 | Int($1) }, b[20...23].reduce(0) { $0 << 8 | Int($1) })
        }
        if pruefe(normal.status == 200 && ocr.status == 200, "Bild \(e.nummer): Status \(normal.status), mit darstellung=ocr \(ocr.status)"),
           let n = ihdr(normal.daten), let o = ihdr(ocr.daten) {
            pruefe(o.0 == 2 * n.0 && o.1 == 2 * n.1, "Bild \(e.nummer) mit darstellung=ocr: \(o.0) x \(o.1) statt \(2 * n.0) x \(2 * n.1)")
            pruefe(ocr.inhaltstyp == "image/png", "Bild mit darstellung=ocr: Content-Type \(ocr.inhaltstyp)")
            // `rand` (Server-Sitzung 51): weisser Rand je Seite, nur mit darstellung=ocr
            let mitRand = try await klient.anfrage("GET", pfad + (pfad.contains("?") ? "&" : "?") + "darstellung=ocr&rand=16", token: t)
            if pruefe(mitRand.status == 200, "Bild mit darstellung=ocr&rand=16: Status \(mitRand.status)"), let r = ihdr(mitRand.daten) {
                pruefe(r.0 == o.0 + 32 && r.1 == o.1 + 32, "Bild mit rand=16: \(r.0) x \(r.1) statt \(o.0 + 32) x \(o.1 + 32)")
            }
            problem(try await klient.anfrage("GET", pfad + (pfad.contains("?") ? "&" : "?") + "rand=16", token: t), 400, "ungueltige_anfrage", "Bild mit rand ohne darstellung=ocr")
        } else {
            meldungen.append("Bild \(e.nummer): kein PNG-Kopf")
        }
        problem(try await klient.anfrage("GET", pfad + (pfad.contains("?") ? "&" : "?") + "darstellung=gross", token: t), 400, "ungueltige_anfrage", "Bild mit darstellung=gross")
        k.hinweise.append("S76: \(auftrag.id) fuer \(id) Spur \(spur.spur) (\(spur.format.rawValue), \(spur.sprache ?? "und") -> \(p["tesseract_sprache"]?.text ?? "-")), \(plan.eintraege.count) Bilder"
                          + (eigener ? "" : ", gab es schon (nicht abgebrochen)"))
    }
}
