import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension Pruefung {
    /// S53: Auftrag `video_umwandeln` fuer eine DVD-Fassung anlegen (Probe von 10 s), Parameter aus der
    /// IFO, Platz in der Warteschlange und Ablehnung pruefen, den eigenen Auftrag wieder abbrechen.
    /// Rechnet nichts: holt ein Umwandler ihn in der kurzen Zeit, bricht `DELETE` ihn ab.
    func s53() async throws {
        let t = try token()
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.pflegen) else { throw Ueberspringen(grund: "Token ohne pflegen") }
        var dvds = k.abbilder.filter { !Self.bluray($0.datei) && $0.datei.technik.video?.codec == .mpeg2 }
        if dvds.isEmpty {
            for x in try await alleTitel().prefix(Self.abbildSuche) {
                let a = try await klient.anfrage("GET", "/titel/\(x.id)", token: t)
                guard a.status == 200, let v = try? Protokoll.decoder.decode(Titel.self, from: a.daten) else { continue }
                dvds += v.fassungen.filter { [.iso, .img].contains($0.technik.container) && !Self.bluray($0) && $0.technik.video?.codec == .mpeg2 }
                    .map { (v.id, $0) }
                if !dvds.isEmpty { break }
            }
        }
        guard let (dvdTitel, dvd) = dvds.first else { throw Ueberspringen(grund: "keine DVD mit MPEG-2 unter den ersten \(Self.abbildSuche) Titeln") }

        let anlage = #"{"art": "video_umwandeln", "datei_id": "\#(dvd.id)", "parameter": {"nur_sekunden": 10}}"#
        let a = try await klient.anfrage("POST", "/auftraege", json: Data(anlage.utf8), token: t)
        if [404, 405].contains(a.status) { throw Ueberspringen(grund: "Server kennt POST /auftraege nicht (\(a.status))") }
        if a.status == 400, let f = try? Protokoll.decoder.decode(Fehler.self, from: a.daten), f.felder?.contains(where: { $0.feld == "art" }) == true {
            throw Ueberspringen(grund: "Server kennt video_umwandeln nicht (\(f.detail ?? f.code.rawValue))")
        }
        guard pruefe([200, 201].contains(a.status), "POST /auftraege video_umwandeln \(dvd.id): Status \(a.status) statt 201 (\(String(decoding: a.daten.prefix(300), as: UTF8.self)))") else { return }
        json(a, "POST /auftraege")
        let auftrag = try dekodiere(Auftrag.self, a, "POST /auftraege")
        let eigener = a.status == 201
        if !eigener { k.hinweise.append("S53: fuer \(dvd.id) gibt es schon \(auftrag.id) (\(auftrag.status.rawValue)); nicht abgebrochen") }

        pruefe(auftrag.art == .videoUmwandeln && auftrag.dateiId == dvd.id, "\(auftrag.id): art \(auftrag.art.rawValue), datei_id \(auftrag.dateiId ?? "-")")
        pruefe(auftrag.ziel?.video == .h264 && auftrag.ziel?.container == .mkv,
               "\(auftrag.id): ziel \(auftrag.ziel?.video?.rawValue ?? "-")/\(auftrag.ziel?.container?.rawValue ?? "-") statt h264/mkv")
        let p = auftrag.parameter ?? [:]
        let ab = p["abschnitte"]?.liste ?? []
        if pruefe(!ab.isEmpty, "\(auftrag.id): parameter.abschnitte fehlt") {
            let groesse = p["groesse"]?.ganz
            pruefe(ab.first?["von"]?.ganz == 0 && (groesse == nil || ab.last?["bis"]?.ganz == groesse), "\(auftrag.id): abschnitte decken den Titelstrom nicht ab")
            for (x, y) in zip(ab, ab.dropFirst()) where x["bis"]?.ganz != y["von"]?.ganz || (y["von"]?.ganz ?? 1) % 2048 != 0 {
                meldungen.append("\(auftrag.id): abschnitte mit Luecke oder nicht an 2048 Bytes (\(x["bis"]?.ganz ?? -1) / \(y["von"]?.ganz ?? -1))")
                break
            }
        }
        let ton = p["ton"]?.liste ?? []
        pruefe(ton.allSatisfy { $0["strom"]?.ganz.map { (0x80...0xCF).contains($0) } == true },
               "\(auftrag.id): parameter.ton mit Strom ausserhalb 0x80 bis 0xCF")
        pruefe((p["untertitel"]?.liste ?? []).allSatisfy { $0["strom"]?.ganz.map { (0x20...0x3F).contains($0) } == true },
               "\(auftrag.id): parameter.untertitel mit Strom ausserhalb 0x20 bis 0x3F")
        if let f = p["farbtabelle"]?.liste { pruefe(f.count == 16, "\(auftrag.id): farbtabelle mit \(f.count) statt 16 Farben") }
        pruefe(p["nur_sekunden"]?.ganz == 10, "\(auftrag.id): parameter.nur_sekunden \(p["nur_sekunden"].map { "\($0)" } ?? "-") statt 10")

        if auftrag.status == .wartet {
            pruefe((auftrag.platz ?? 0) >= 1, "\(auftrag.id) wartet ohne platz")
            let l = try await klient.anfrage("GET", "/auftraege?status=wartet", token: t)
            if pruefe(l.status == 200, "GET /auftraege?status=wartet: Status \(l.status)") {
                let liste = try dekodiere(Liste<Auftrag>.self, l, "GET /auftraege?status=wartet").eintraege
                let plaetze = liste.compactMap(\.platz).sorted()
                pruefe(liste.contains { $0.id == auftrag.id }, "\(auftrag.id) fehlt in GET /auftraege?status=wartet")
                pruefe(plaetze == Array(1...max(1, plaetze.count)) || plaetze.isEmpty, "GET /auftraege?status=wartet: platz \(plaetze.prefix(8)) nicht 1, 2, 3, ...")
            }
            k.hinweise.append("S53: \(auftrag.id) fuer \(dvd.id) auf Platz \(auftrag.platz ?? 0), \(ab.count) Abschnitte, \(ton.count) Tonspuren"
                              + (auftrag.meldungCode.map { ", Meldung \($0)" } ?? ""))
        }
        problem(try await klient.anfrage("POST", "/auftraege", json: Data(#"{"art": "video_umwandeln", "datei_id": "\#(dvd.id)", "parameter": {"crf": 40}}"#.utf8), token: t),
                400, "ungueltige_anfrage", "POST /auftraege video_umwandeln mit crf 40")

        // Stapel (Erweiterung, Server-Sitzung 16): derselbe Titel noch einmal und ein Titel ohne DVD; legt
        // nichts Neues an, wenn die erste Original-Fassung die gepruefte ist (sonst wird der neue abgebrochen)
        let ohneDVD = try await alleTitel().first { $0.id != dvdTitel && $0.umwandlung == nil }
        let liste = [dvdTitel] + (ohneDVD.map { [$0.id] } ?? [])
        let st = try await klient.anfrage("POST", "/auftraege/stapel", json: Data(#"{"art": "video_umwandeln", "titel_ids": [\#(liste.map { "\"\($0)\"" }.joined(separator: ", "))], "parameter": {"nur_sekunden": 10}}"#.utf8), token: t)
        if [404, 405].contains(st.status) {
            k.hinweise.append("S53: POST /auftraege/stapel gibt es nicht (\(st.status))")
        } else if pruefe([200, 201].contains(st.status), "POST /auftraege/stapel: Status \(st.status) (\(String(decoding: st.daten.prefix(300), as: UTF8.self)))") {
            let r = try dekodiere(StapelErgebnis.self, st, "POST /auftraege/stapel")
            for a in r.eintraege where a.id != auftrag.id && a.status == .wartet {
                _ = try await klient.anfrage("DELETE", "/auftraege/\(a.id)", token: t)
            }
            let fertig = try await alleTitel().first { $0.id == dvdTitel }?.umwandlung == .fertig
            if fertig {
                // schon umgewandelt: der Stapel legt dafuer nichts an
                pruefe(r.eintraege.isEmpty && r.abgelehnt.contains { $0.titelId == dvdTitel && $0.grundCode == "schon_umgewandelt" },
                       "POST /auftraege/stapel: \(dvdTitel) ist umgewandelt, aber nicht mit schon_umgewandelt abgelehnt")
            } else {
                pruefe(r.eintraege.count == 1, "POST /auftraege/stapel: \(r.eintraege.count) Auftraege fuer \(dvdTitel) statt 1")
                pruefe(r.neu == 0 || r.eintraege.first?.id != auftrag.id, "POST /auftraege/stapel: neu \(r.neu), aber \(auftrag.id) war schon offen")
            }
            if let o = ohneDVD {
                pruefe(r.abgelehnt.contains { $0.titelId == o.id }, "POST /auftraege/stapel: \(o.id) ohne DVD nicht abgelehnt (\(r.abgelehnt.map(\.titelId)))")
            }
            k.hinweise.append("S53: Stapel mit \(liste.joined(separator: ", ")): \(r.eintraege.map(\.id).joined(separator: ", ")), neu \(r.neu), abgelehnt \(r.abgelehnt.map { "\($0.titelId) \($0.grundCode ?? "-")" }.joined(separator: ", "))")
        }

        guard eigener else { return }
        let d = try await klient.anfrage("DELETE", "/auftraege/\(auftrag.id)", token: t)
        guard pruefe(d.status == 200, "DELETE /auftraege/\(auftrag.id): Status \(d.status) statt 200") else { return }
        let g = try dekodiere(Auftrag.self, try await klient.anfrage("GET", "/auftraege/\(auftrag.id)", token: t), "GET /auftraege/\(auftrag.id)")
        pruefe(g.status == .abgebrochen, "\(auftrag.id) nach DELETE: status \(g.status.rawValue) statt abgebrochen")
    }

    /// S56: `POST /auftraege/einreihen?probe=1` zaehlt die DVD-Titel mit `umwandlung: moeglich`, ohne
    /// etwas anzulegen (am Pi nur lesen); Filme vor Folgen, Grenze, 400 ueber 500.
    func s56() async throws {
        let t = try token()
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        guard ich.rechte.contains(.pflegen) else { throw Ueberspringen(grund: "Token ohne pflegen") }
        func wartend() async throws -> Int? {
            let w = try await klient.anfrage("GET", "/auftraege?status=wartet&limit=500", token: t)
            return w.status == 200 ? (try? Protokoll.decoder.decode(Liste<Auftrag>.self, from: w.daten))?.eintraege.count : nil
        }
        let vorher = try await wartend()
        let a = try await klient.anfrage("POST", "/auftraege/einreihen?probe=1", json: Data(#"{"grenze": 500}"#.utf8), token: t)
        if [404, 405].contains(a.status) { throw Ueberspringen(grund: "Server kennt POST /auftraege/einreihen nicht (\(a.status))") }
        guard pruefe(a.status == 200, "POST /auftraege/einreihen?probe=1: Status \(a.status) statt 200 (\(String(decoding: a.daten.prefix(300), as: UTF8.self)))") else { return }
        json(a, "POST /auftraege/einreihen")
        let e = try dekodiere(Einreihung.self, a, "POST /auftraege/einreihen?probe=1")
        pruefe(e.probe, "einreihen?probe=1: probe false")
        pruefe(e.titel.allSatisfy { $0.auftragId == nil }, "einreihen?probe=1: auftrag_id in der Vorschau")
        pruefe(e.neu == e.titel.count && e.neu <= 500 && e.uebrig == e.moeglich - e.neu, "einreihen?probe=1: neu \(e.neu), titel \(e.titel.count), moeglich \(e.moeglich), uebrig \(e.uebrig)")
        pruefe(e.filme + e.folgen == e.neu, "einreihen?probe=1: filme \(e.filme) + folgen \(e.folgen) != neu \(e.neu)")
        if let ersteFolge = e.titel.firstIndex(where: { $0.serieId != nil }) {
            pruefe(e.titel[ersteFolge...].allSatisfy { $0.serieId != nil }, "einreihen?probe=1: Film nach einer Folge")
        }
        let u = try await klient.anfrage("GET", "/titel?umwandlung=moeglich&limit=1", token: t)
        if u.status == 200, let l = try? Protokoll.decoder.decode(Suchergebnis.self, from: u.daten), let g = l.gesamt {
            pruefe(g == e.moeglich, "einreihen?probe=1: moeglich \(e.moeglich), GET /titel?umwandlung=moeglich zaehlt \(g)")
        }
        if let vorher, let nachher = try await wartend() {
            pruefe(nachher == vorher, "einreihen?probe=1: wartende Auftraege \(vorher) -> \(nachher) (Vorschau hat angelegt)")
        }
        problem(try await klient.anfrage("POST", "/auftraege/einreihen?probe=1", json: Data(#"{"grenze": 501}"#.utf8), token: t), 400, "ungueltige_anfrage", "POST /auftraege/einreihen grenze 501")
        let stunden = (e.dauer / 360).rounded() / 10
        // uebersprungen (Server-Sitzung 19): jeder Eintrag nennt Titel oder Datei und einen Grund
        let ue = e.uebersprungen ?? []
        pruefe(ue.allSatisfy { ($0.titelId != nil || $0.pfad != nil) && !$0.grund.isEmpty }, "einreihen?probe=1: uebersprungen ohne titel_id/pfad oder ohne grund")
        pruefe(ue.compactMap(\.titelId).allSatisfy { id in !e.titel.contains { $0.titelId == id } }, "einreihen?probe=1: Titel zugleich in titel und uebersprungen")
        var je: [String: Int] = [:]
        for x in ue { je[x.grundCode ?? "?", default: 0] += max(1, x.folgen ?? 1) }
        k.hinweise.append("S56: \(e.moeglich) moeglich, Vorschau \(e.filme) Filme und \(e.folgen) Folgen (\(stunden) h), \(e.uebrig) uebrig"
                          + (e.nachtfenster.map { ", Nachtfenster \($0)\(e.nachtfensterOffen == true ? " offen" : "")" } ?? "")
                          + (je.isEmpty ? "" : "; nicht dabei: " + je.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")))
    }
}

extension Pruefung {
    /// S57: `GET /auftraege/uebersicht` (Zahlen stimmen mit `GET /auftraege` ueberein) und, mit
    /// `verwalten`, `GET /einstellungen` und `PATCH /einstellungen` mit leerem Koerper (aendert nichts)
    /// und einem ungueltigen Wert (`400`, aendert nichts). Am Pi nur lesend.
    func s57() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/auftraege/uebersicht", token: t)
        if [404, 405].contains(a.status) { throw Ueberspringen(grund: "Server kennt GET /auftraege/uebersicht nicht (\(a.status))") }
        guard pruefe(a.status == 200, "GET /auftraege/uebersicht: Status \(a.status) statt 200") else { return }
        json(a, "GET /auftraege/uebersicht")
        let u = try dekodiere(Auftragsuebersicht.self, a, "GET /auftraege/uebersicht")
        for (s, n) in u.video { pruefe(n <= u.anzahl[s] ?? 0, "uebersicht: video[\(s)] \(n) groesser als anzahl[\(s)] \(u.anzahl[s] ?? 0)") }
        pruefe(u.filmSekunden >= 0 && u.belegtVideo <= u.belegt, "uebersicht: film_sekunden \(u.filmSekunden), belegt_video \(u.belegtVideo) > belegt \(u.belegt)")
        pruefe((u.geschwindigkeit == nil) == (u.gemessen == 0), "uebersicht: geschwindigkeit \(String(describing: u.geschwindigkeit)) bei gemessen \(u.gemessen)")
        if let w = u.wartetAuf { pruefe(Auftragsuebersicht.wartegruende.contains(w), "uebersicht: wartet_auf \(w) unbekannt") }
        pruefe((u.video["wartet"] ?? 0) == 0 || u.naechsterStart != nil || u.anzahl["laeuft"] ?? 0 > 0,
               "uebersicht: wartende video_umwandeln ohne naechster_start")
        let w = try await klient.anfrage("GET", "/auftraege?status=wartet&art=video_umwandeln&limit=500", token: t)
        if w.status == 200, let l = try? Protokoll.decoder.decode(Liste<Auftrag>.self, from: w.daten), l.weiter == nil {
            pruefe(l.eintraege.count == u.video["wartet"] ?? 0, "uebersicht: video wartet \(u.video["wartet"] ?? 0), GET /auftraege zaehlt \(l.eintraege.count)")
        }
        var hinweis = "S57: \(u.meldung)" + (u.naechsterStart.map { ", naechster Start \($0)" } ?? "") + (u.wartetAuf.map { " (\($0))" } ?? "")
            + (u.fertigEtwa.map { ", fertig etwa \($0)" } ?? "")

        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        let e = try await klient.anfrage("GET", "/einstellungen", token: t)
        guard ich.rechte.contains(.verwalten) else {
            pruefe(e.status == 403 || e.status == 404, "GET /einstellungen ohne verwalten: Status \(e.status) statt 403")
            k.hinweise.append(hinweis + "; Einstellungen nicht geprueft (Token ohne verwalten)")
            return
        }
        if e.status == 404 { k.hinweise.append(hinweis + "; Server kennt GET /einstellungen nicht"); return }
        guard pruefe(e.status == 200, "GET /einstellungen: Status \(e.status) statt 200") else { return }
        json(e, "GET /einstellungen")
        let vorher = try dekodiere(FilmhortProtokoll.Einstellungen.self, e, "GET /einstellungen")
        // sicherung_taeglich (Server-Sitzung 22) ist freiwillig: ein Server ohne Sicherung bleibt konform
        let freiwillig: Set<String> = [FilmhortProtokoll.Einstellungen.CodingKeys.sicherungTaeglich.rawValue]
        let fehlen = FilmhortProtokoll.Einstellungen.aenderbar.filter { vorher.herkunft[$0] == nil }
        pruefe(fehlen.allSatisfy(freiwillig.contains), "einstellungen: herkunft ohne \(fehlen.filter { !freiwillig.contains($0) })")
        if !fehlen.isEmpty { k.hinweise.append("S57: herkunft ohne \(fehlen.joined(separator: ", ")) (freiwillig)") }
        pruefe(FilmhortProtokoll.Einstellungen.reihenfolgen.contains(vorher.umwandlungReihenfolge), "einstellungen: umwandlung_reihenfolge \(vorher.umwandlungReihenfolge)")
        pruefe(vorher.umwandlungNachtfenster == u.nachtfenster && vorher.umwandlungGleichzeitig == u.gleichzeitig && vorher.umwandlungenJeTag == u.jeTag,
               "einstellungen und uebersicht nennen verschiedene Werte")
        let leer = try await klient.anfrage("PATCH", "/einstellungen", json: Data("{}".utf8), token: t)
        if pruefe(leer.status == 200, "PATCH /einstellungen {}: Status \(leer.status) statt 200") {
            var x = try dekodiere(FilmhortProtokoll.Einstellungen.self, leer, "PATCH /einstellungen {}")
            x.nachtfensterOffen = vorher.nachtfensterOffen
            pruefe(x == vorher, "PATCH /einstellungen {} hat etwas geaendert")
        }
        problem(try await klient.anfrage("PATCH", "/einstellungen", json: Data(#"{"umwandlung_je_tag": 0}"#.utf8), token: t), 400, "ungueltige_anfrage",
                "PATCH /einstellungen umwandlung_je_tag 0")
        let nachher = try dekodiere(FilmhortProtokoll.Einstellungen.self, try await klient.anfrage("GET", "/einstellungen", token: t), "GET /einstellungen")
        pruefe(nachher.umwandlungenJeTag == vorher.umwandlungenJeTag, "PATCH mit 0 hat umwandlung_je_tag geaendert")
        hinweis += "; Einstellungen: Nachtfenster \(vorher.umwandlungNachtfenster ?? "keins"), \(vorher.umwandlungReihenfolge), gleichzeitig "
            + "\(vorher.umwandlungGleichzeitig.map(String.init) ?? "-"), je Tag \(vorher.umwandlungenJeTag.map(String.init) ?? "-")"
        k.hinweise.append(hinweis)
    }
}
