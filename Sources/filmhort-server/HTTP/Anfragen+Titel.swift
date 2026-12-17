import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Katalog: Titel, Identitaet, Fassungen, Datei (Tags `titel`, `zuordnung`, `dateien`).
extension AnfrageHandler {
    /// `limit` (1...500, Standard 50) und `nach` (Cursor `s<n>`); nil, wenn die Antwort (400) schon raus ist.
    func seite(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Abfrage) -> (limit: Int, ab: Int)? {
        var limit = 50
        if let l = q.erster("limit") {
            guard let n = Int(l), (1...500).contains(n) else { ungueltig(context, k, "limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])); return nil }
            limit = n
        }
        var ab = 0
        // `weiter` heisst das Feld der Antwort; wer es als Parameter schickt, bekaeme sonst still die
        // erste Seite (Befund am Pi, Server-Sitzung 16). Andere unbekannte Parameter bleiben ignoriert.
        if q.erster("nach") == nil, q.erster("weiter") != nil {
            ungueltig(context, k, "weiter", Meldung("cursor_heisst_nach")); return nil
        }
        if let c = q.erster("nach"), !c.isEmpty {
            guard c.first == "s", let n = Int(c.dropFirst()), n >= 0 else { ungueltig(context, k, "nach", Meldung("cursor")); return nil }
            ab = n
        }
        return (limit, ab)
    }

    func titelListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q) else { return }
        let status = q.alle("status").map(Zuordnungsstatus.init(rawValue:))
        let art = q.erster("art").map(TitelArt.init(rawValue:))
        // TMDB-ID der Serie oder `id` aus `GET /serien` (`ser-1408`, `ser-Q23558`, `ser-n-misfits`)
        var serie: Int?, kennung: String?
        if let s = q.erster("serie") {
            if let n = Int(s) { serie = n }
            else if s.hasPrefix("ser-"), s.count > 4 { kennung = s }
            else { return ungueltig(context, k, "serie", Meldung("serie_kennung")) }
        }
        let suche = q.erster("suche").flatMap { $0.ohneRand(" ").isEmpty ? nil : $0 }
        guard let filter = titelFilter(context, k, q) else { return }
        let katalog = dienste.katalog
        let nurSerie = serie, nurKennung = kennung
        let d = dienste
        katalogImPool(context, k, { () throws -> Suchergebnis in
            let p = try Self.profil(t, d)
            var e = try katalog.titelSuchen(suche: suche, status: status, art: art, serie: nurSerie, serienKennung: nurKennung, filter: filter,
                                            profil: p, limit: limit, ab: ab, erreichbar: katalog.erreichbarkeit())
            let gemerkt = try katalog.listenTitel(Listen.merkliste, konto: p.konto)
            for i in e.eintraege.indices {
                e.eintraege[i].gemerkt = Zugang.nummer(e.eintraege[i].id, praefix: "tit-").map(gemerkt.contains) ?? false
            }
            return e
        }) { e in self.json(context, k, .ok, JSON.kodieren(e)) }
    }

    /// `sprache=`, sonst Accept-Language, sonst de; nil, wenn die Antwort (400) schon raus ist.
    func textsprache(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Abfrage) -> String? {
        if let p = q.erster("sprache"), !["ger", "eng"].contains(Sprachcode.normalisiere(p) ?? "") {
            ungueltig(context, k, "sprache", Meldung("textsprache"))
            return nil
        }
        return Katalog.textsprache(parameter: q.erster("sprache"), acceptLanguage: k.headers.first(name: "accept-language"))
    }

    /// `genre`, `jahr_von`, `jahr_bis`, `fsk`, `sortierung`, `umwandlung`, `verfuegbar`, `format`, `hdr`, `sprache`.
    func titelFilter(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Abfrage) -> TitelFilter? {
        var f = TitelFilter()
        f.genre = q.erster("genre").flatMap { $0.ohneRand(" ").isEmpty ? nil : String($0.ohneRand(" ")) }
        for (feld, pfad) in [("jahr_von", \TitelFilter.jahrVon), ("jahr_bis", \TitelFilter.jahrBis)] {
            guard let w = q.erster(feld) else { continue }
            guard w.count == 4, let j = Int(w) else { ungueltig(context, k, feld, Meldung("jahr_zahl")); return nil }
            f[keyPath: pfad] = j
        }
        if let v = f.jahrVon, let b = f.jahrBis, v > b { ungueltig(context, k, "jahr_von", Meldung("jahr_reihenfolge")); return nil }
        if let w = q.erster("fsk") {
            guard let n = Int(w), [0, 6, 12, 16, 18].contains(n) else {
                ungueltig(context, k, "fsk", Meldung("fsk_stufe", ["stufen": .text("0, 6, 12, 16, 18")])); return nil
            }
            f.fsk = n
        }
        if let w = q.erster("sortierung"), !w.isEmpty {
            let ab = w.hasPrefix("-")
            guard let s = TitelFilter.Sortierung(rawValue: String(ab ? w.dropFirst() : w[...])) else {
                ungueltig(context, k, "sortierung", Meldung("sortierung_wert", ["werte": .text(TitelFilter.Sortierung.allCases.map(\.rawValue).joined(separator: ", "))]))
                return nil
            }
            f.sortierung = s
            f.absteigend = ab
        }
        for w in q.alle("umwandlung") {
            let u = Umwandlungsstand(rawValue: w)
            guard Umwandlungsstand.bekannt.contains(u) else {
                ungueltig(context, k, "umwandlung", Meldung("eins_von", ["werte": .text(Umwandlungsstand.bekannt.map(\.rawValue).joined(separator: ", "))])); return nil
            }
            f.umwandlung.append(u)
        }
        if let w = q.erster("verfuegbar") {
            guard w == "true" || w == "false" else { ungueltig(context, k, "verfuegbar", Meldung("wahrheitswert")); return nil }
            f.verfuegbar = w == "true"
        }
        for w in q.alle("format") {
            guard TitelKurz.formatWerte.contains(w) else {
                ungueltig(context, k, "format", Meldung("eins_von", ["werte": .text(TitelKurz.formatWerte.joined(separator: ", "))])); return nil
            }
            f.format.append(w)
        }
        if let w = q.erster("hdr") {
            guard w == "true" || w == "false" else { ungueltig(context, k, "hdr", Meldung("wahrheitswert")); return nil }
            f.hdr = w == "true"
        }
        guard let s = textsprache(context, k, q) else { return nil }
        f.sprache = s
        return f
    }

    /// `GET /quellen` (alle) und `GET /quellen/{id}` (`nur`); `wurzel` nur mit `pflegen` oder `verwalten`.
    func quellenListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token, nur: String?) {
        let katalog = dienste.katalog, verwaltung = dienste.quellenverwaltung
        let wurzel = t.darf(.pflegen) || t.darf(.verwalten)
        imPool(context, k, { () throws -> ([FilmhortProtokoll.Quelle], FilmhortProtokoll.Quelle?) in
            // `entfernbar`: mit POST /quellen aufgenommen (Server-Sitzung 31)
            let alle = try katalog.quellenAuskunft(mitWurzel: wurzel).map { q in
                var q = q
                q.entfernbar = katalog.quelle(q.id).map { verwaltung?.entfernbar($0.pfad) ?? false } ?? false
                return q
            }
            // Einzeln mit den verwaisten Sidecars (liest sie, daher nicht in der Liste)
            guard let nur, var q = alle.first(where: { $0.id == nur }) else { return (alle, nil) }
            if let k = katalog.quelle(nur) { q.verwaisteSidecars = try katalog.verwaisteAuskunft(k) }
            return (alle, q)
        }) { alle, q in
            guard let nur else { return self.json(context, k, .ok, JSON.kodieren(Liste(alle))) }
            guard let q else {
                return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(nur)]))
            }
            self.json(context, k, .ok, JSON.kodieren(q))
        }
    }

    /// `POST /quellen/{id}/aufraeumen` (Recht `pflegen`, Server-Sitzung 20): verwaiste Sidecars nach
    /// `.verwaist/`, Titel ohne Fortschritt und Merkliste aus dem Katalog; `?probe=1` zaehlt nur.
    func quelleAufraeumen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        var probe = false
        if let p = Abfrage(k.uri).erster("probe") {
            guard ["1", "0", "true", "false"].contains(p) else { return ungueltig(context, k, "probe", Meldung("eins_von", ["werte": .liste([.text("1"), .text("0")])])) }
            probe = p == "1" || p == "true"
        }
        let katalog = dienste.katalog
        guard let q = katalog.quelle(id) else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(id)]))
        }
        let nurZaehlen = probe
        imPool(context, k, { try katalog.aufraeumen(q, probe: nurZaehlen) }) { a in
            if !a.probe {
                self.dienste.logger.notice("Aufraeumen \(q.name): \(a.meldung)")
                self.dienste.audit.schreiben("aufraeumen", von: t.id, ziel: q.id,
                                             "\(a.verschoben.count) Sidecars nach \(a.ziel), Titel entfernt: \(a.titelEntfernt.joined(separator: ", ")), bleiben: \(a.bleibt.count)")
            }
            self.json(context, k, .ok, JSON.kodieren(a))
        }
    }

    /// `pfad` einer Quelle pruefen; bei einem Fehler ist die Antwort (400/404) schon geschrieben.
    private func unterordner(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ q: Katalog.Quelle, _ pfad: String?) -> String?? {
        do { return .some(try Katalog.unterordner(q, pfad, gefolgt: dienste.katalog.gefolgteOrdner)) } catch ScanFehler.ordnerFehlt(let p) {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("ordner_unbekannt", ["pfad": .text(p), "quelle_id": .text(q.id)]))
        } catch {
            ungueltig(context, k, "pfad", Meldung("unterordner"))
        }
        return nil
    }

    /// Quelle zur Kennung, die erreichbar ist; sonst 404 oder 503 (schon geschrieben).
    private func erreichbareQuelle(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Katalog.Quelle? {
        guard let q = dienste.katalog.quelle(id) else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(id)]))
            return nil
        }
        guard Posix.info(q.pfad)?.istVerzeichnis == true else {
            var h = HTTPHeaders()
            h.add(name: "retry-after", value: "60")
            fehler(context, k, .serviceUnavailable, "quelle_nicht_erreichbar", Meldung("quelle_nicht_erreichbar", ["quelle_id": .text(q.id)]), kopf: h)
            return nil
        }
        return q
    }

    /// `POST /quellen/{id}/scannen` (Recht `pflegen`, Server-Sitzung 26): legt einen Scan an (`202` mit
    /// dem Auftrag und `Location`) und liest die Quelle im Hintergrund ein, sobald kein anderes Einlesen
    /// laeuft; `409 scan_laeuft` mit `auftrag_id`, wenn fuer die Quelle schon einer offen ist.
    func quelleScannen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        var anfrage = ScanAnfrage()
        if !inhalt.isEmpty {
            guard let a = lies(ScanAnfrage.self, context, k, inhalt) else { return }
            anfrage = a
        }
        guard let q = erreichbareQuelle(context, k, id), let u = unterordner(context, k, q, anfrage.pfad) else { return }
        let katalog = dienste.katalog
        let pruefsummen = anfrage.pruefsummen == true
        let p = context.eventLoop.makePromise(of: Auftrag.self)
        p.completeWithTask { try await self.dienste.pool.runIfActive { try katalog.scanAnlegen(q, unterordner: u, pruefsummen: pruefsummen, jetzt: Posix.jetzt) } }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(a):
                self.dienste.logger.notice("Scan \(a.id): \(q.name)\(u.map { "/" + $0 } ?? "") angelegt (\(t.id))")
                self.dienste.audit.schreiben("scannen", von: t.id, ziel: q.id, "\(a.id)\(u.map { ", pfad " + $0 } ?? "")")
                Task.detached { await katalog.scanAusfuehren(a, q) }
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Produkt.apiVersion)/auftraege/\(a.id)")
                self.json(context, k, .accepted, JSON.kodieren(a), kopf: h)
            case let .failure(ScanFehler.laeuftSchon(a)):
                self.fehler(context, k, .conflict, "scan_laeuft", Meldung("scan_laeuft_schon", ["quelle_id": .text(q.id), "auftrag_id": .text(a.id)]), auftragId: a.id)
            case let .failure(f):
                self.dienste.logger.error("Scan \(q.name): \(f)")
                self.fehler(context, k, .internalServerError, "intern", Meldung("intern"))
            }
        }
    }

    /// `GET /quellen/{id}/inhalt` (Recht `verwalten`, Server-Sitzung 26): Dateien der Quelle wie auf dem
    /// Datentraeger, mit Fassungen, Sidecar-Zustand und `verfuegbar_grund`; Filter `pfad`, `medienart`
    /// (mehrfach oder kommagetrennt), `sidecar`; Seiten mit `limit` und `nach`.
    func quelleInhalt(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        let a = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, a) else { return }
        let arten = Set(a.alle("medienart"))
        if arten.contains(where: { !FilmhortProtokoll.Medienart.bekannt.map(\.rawValue).contains($0) }) {
            return ungueltig(context, k, "medienart", Meldung("eins_von", ["werte": .liste(FilmhortProtokoll.Medienart.bekannt.map { .text($0.rawValue) })]))
        }
        let sidecar = a.erster("sidecar")
        if let sidecar, !Quelleneintrag.sidecarWerte.contains(sidecar) {
            return ungueltig(context, k, "sidecar", Meldung("eins_von", ["werte": .liste(Quelleneintrag.sidecarWerte.map { .text($0) })]))
        }
        guard let q = erreichbareQuelle(context, k, id), let u = unterordner(context, k, q, a.erster("pfad")) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.quelleInhalt(q, unterordner: u, medienarten: arten, sidecar: sidecar, limit: limit, ab: ab) }) { l in
            self.json(context, k, .ok, JSON.kodieren(l))
        }
    }

    /// `GET /quellen/{id}/befunde` (Recht `verwalten`, Server-Sitzung 34): verwaiste Sidecars mit Grund,
    /// Kandidat und Vorschlag; nur lesend.
    func quelleBefunde(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let q = erreichbareQuelle(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.befunde(q) }) { b in self.json(context, k, .ok, JSON.kodieren(b)) }
    }

    func genreListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let sprache = textsprache(context, k, Abfrage(k.uri)) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.genres(sprache: sprache) }) { e in self.json(context, k, .ok, JSON.kodieren(e)) }
    }

    func serienListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        guard let (limit, ab) = seite(context, k, Abfrage(k.uri)) else { return }
        let katalog = dienste.katalog, d = dienste
        katalogImPool(context, k, { try katalog.serien(limit: limit, ab: ab, erreichbar: katalog.erreichbarkeit(), profil: try Self.profil(t, d)) }) { e in
            self.json(context, k, .ok, JSON.kodieren(e))
        }
    }

    func serienFolgen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q) else { return }
        var staffel: Int?
        if let s = q.erster("staffel") {
            guard let n = Int(s), n >= 0 else { return ungueltig(context, k, "staffel", Meldung("staffel_nummer")) }
            staffel = n
        }
        let katalog = dienste.katalog, d = dienste
        let nurStaffel = staffel
        katalogImPool(context, k, {
            try katalog.serienFolgen(id, staffel: nurStaffel, limit: limit, ab: ab, erreichbar: katalog.erreichbarkeit(), profil: try Self.profil(t, d))
        }) { e in
            guard let e else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("serie_unbekannt", ["serie_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(e))
        }
    }

    func titelNummer(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = Zugang.nummer(id, praefix: "tit-") else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            return nil
        }
        return n
    }

    /// `GET /titel/{id}`. Mit Token traegt die Antwort `gemerkt` fuer das Konto; der ETag bekommt dann
    /// `.g`, wenn der Titel gemerkt ist, damit ein Konto nicht die Fassung eines anderen aus dem Cache nimmt.
    func titelLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ token: Zugang.Token?) {
        guard let n = titelNummer(context, k, id), let sprache = textsprache(context, k, Abfrage(k.uri)) else { return }
        let katalog = dienste.katalog
        let d = dienste
        imPool(context, k, { () throws -> (Titel, String)?? in
            let p = try token.map { try Self.profil($0, d) }
            if let p, try !katalog.sieht(p, titel: n) { return .some(nil) }
            guard var (t, etag) = try katalog.titel(n, erreichbar: katalog.erreichbarkeit(), sprache: sprache) else { return nil }
            if let p {
                let g = try katalog.listenEintrag(Listen.merkliste, konto: p.konto, titel: n) != nil
                t.gemerkt = g
                if g { etag = String(etag.dropLast()) + ".g\"" }
            }
            return (t, etag)
        }) { t in
            guard let t else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            guard let (t, etag) = t else { return self.fehler(context, k, .forbidden, "altersfreigabe", Meldung("altersfreigabe_titel", ["titel_id": .text(id)])) }
            if self.nichtGeaendert(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "etag", value: etag)
            h.add(name: "vary", value: "Accept-Language")
            self.json(context, k, .ok, JSON.kodieren(t), kopf: h)
        }
    }

    /// `If-None-Match` mit gleichem ETag: `304` ohne Koerper. true, wenn die Antwort raus ist.
    func nichtGeaendert(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ etag: String) -> Bool {
        guard let w = k.headers.first(name: "if-none-match"),
              w.ohneRand(" ") == "*" || w.split(separator: ",").contains(where: { $0.ohneRand(" ") == etag }) else { return false }
        var h = HTTPHeaders()
        h.add(name: "etag", value: etag)
        schreibeKopf(context, k, .notModified, h)
        beende(context, k, status: .notModified, bytes: 0)
        return true
    }

    func identitaetLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.identitaet(n) }) { i in
            guard let (i, etag) = i else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            if self.nichtGeaendert(context, k, etag) { return }
            var h = HTTPHeaders()
            h.add(name: "etag", value: etag)
            self.json(context, k, .ok, JSON.kodieren(i), kopf: h)
        }
    }

    func identitaetSetzen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        guard let a = lies(IdentitaetAenderung.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog
        let wennGleich = k.headers.first(name: "if-match")
        imPool(context, k, { () throws -> IdentitaetsErgebnis in
            let r = try katalog.identitaetAendern(n, a, wennGleich: wennGleich, von: token.name, jetzt: Posix.jetzt)
            if case .geaendert = r { katalog.sidecarsSchreiben(titel: n) }
            return r
        }) { r in
            switch r {
            case .nichtGefunden:
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            case let .veraltet(etag):
                var h = HTTPHeaders()
                h.add(name: "etag", value: etag)
                self.fehler(context, k, .preconditionFailed, "etag_veraltet",
                            Meldung("etag_veraltet", ["titel_id": .text(id), "etag": .text(etag)]), kopf: h)
            case let .gesperrt(i):
                var w: [String: JSONWert] = [:]
                if let a = i.gesperrtAm { w["am"] = .text(String(a.prefix(10))) }
                if let v = i.gesperrtVon { w["von"] = .text(v) }
                self.fehler(context, k, .conflict, "titel_gesperrt", Meldung(w.isEmpty ? "titel_gesperrt" : w["von"] == nil ? "titel_gesperrt_am" : w["am"] == nil ? "titel_gesperrt_von" : "titel_gesperrt_am_von", w))
            case let .ungueltig(feld, meldung):
                self.ungueltig(context, k, feld, meldung)
            case let .geaendert(i, etag):
                self.dienste.logger.info("Titel \(id): Identitaet geaendert von \(token.name) (\(i.status), gesperrt \(i.gesperrt))")
                self.dienste.audit.schreiben("identitaet", von: token.id, ziel: id, "\(i.titel) (\(i.status.rawValue)\(i.wikidataId.map { ", " + $0 } ?? ""))")
                var h = HTTPHeaders()
                h.add(name: "etag", value: etag)
                self.json(context, k, .ok, JSON.kodieren(i), kopf: h)
            }
        }
    }

    func fassungenLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.fassungen(titel: n, erreichbar: katalog.erreichbarkeit()) }) { f in
            guard let f else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(Liste(f)))
        }
    }

    func dateiLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.datei(n, erreichbar: katalog.erreichbarkeit()) }) { d in
            guard let d else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(d))
        }
    }
}
