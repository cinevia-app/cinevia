import FilmhortMCP
import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// `/fortschritt` (Weiterschauen) und `/pruefen` (Pruefliste).
extension AnfrageHandler {
    func fortschrittListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q) else { return }
        var gesehen: Bool?
        if let g = q.erster("gesehen") {
            guard g == "true" || g == "false" else { return ungueltig(context, k, "gesehen", Meldung("wahrheitswert")) }
            gesehen = g == "true"
        }
        let katalog = dienste.katalog, d = dienste
        let nur = gesehen
        katalogImPool(context, k, { () throws -> ([Fortschritt], Int) in
            let p = try Self.profil(t, d)
            return try katalog.fortschritte(gesehen: nur, profil: p.nummer, ohne: try katalog.gesperrteTitel(p), limit: limit, ab: ab)
        }) { (e, gesamt) in
            self.json(context, k, .ok, JSON.kodieren(Liste(e, weiter: ab + limit < gesamt ? "s\(ab + limit)" : nil)))
        }
    }

    func fortschrittLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { try katalog.fortschritt(titel: n, profil: try Self.profil(t, d).nummer) }) { f in
            guard let f else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("nie_abgespielt", ["titel_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(f))
        }
    }

    func fortschrittSetzen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        guard let m = lies(FortschrittMeldung.self, context, k, inhalt) else { return }
        guard m.position >= 0, m.position.isFinite else { return ungueltig(context, k, "position", Meldung("sekunden_ab_null")) }
        if let d = m.dauer, !(d >= 0 && d.isFinite) { return ungueltig(context, k, "dauer", Meldung("sekunden_ab_null")) }
        guard let zeit = Zeitformat.ausISO(m.geaendertAm) else { return ungueltig(context, k, "geaendert_am", Meldung("zeitpunkt")) }
        var fassung: Int64?
        if let d = m.dateiId {
            guard let x = Zugang.nummer(d, praefix: "dat-") else { return ungueltig(context, k, "datei_id", Meldung("gibt_es_nicht", ["id": .text(d)])) }
            fassung = x
        }
        let katalog = dienste.katalog, d = dienste
        let f = fassung
        imPool(context, k, { () throws -> Katalog.FortschrittSetzen? in
            if let f { guard try katalog.datei(f, erreichbar: [:])?.titelId == id else { return nil } }
            return try katalog.fortschrittSetzen(titel: n, profil: try Self.profil(t, d).nummer, m, geaendert: zeit, fassung: f, geraet: t.geraet)
        }) { e in
            switch e {
            case nil: self.ungueltig(context, k, "datei_id", Meldung("datei_nicht_vom_titel", ["datei_id": .text(m.dateiId ?? ""), "titel_id": .text(id)]))
            case .titelFehlt?: self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            case let .gespeichert(x)?: self.json(context, k, .ok, JSON.kodieren(x))
            case let .veraltet(x)?:
                var p = Fehler(status: 409, code: .fortschrittVeraltet, detail: "Der gespeicherte Stand ist juenger (\(x.geaendertAm)).",
                               titel: HTTPResponseStatus.conflict.reasonPhrase)
                p.aktuell = try? JSONWert.aus(x)
                var h = HTTPHeaders()
                h.add(name: "content-type", value: "application/problem+json")
                h.add(name: "cache-control", value: "no-store")
                self.antworte(context, k, .conflict, h, koerper: JSON.kodieren(p))
            }
        }
    }

    func fortschrittLoeschen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { try katalog.fortschrittLoeschen(titel: n, profil: try Self.profil(t, d).nummer) }) { _ in
            self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
        }
    }

    func versatzLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { try katalog.versatz(fassung: n, profil: try Self.profil(t, d).nummer) }) { v in
            guard let v else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(v))
        }
    }

    /// `PUT /dateien/{id}/versatz`: ganze Millisekunden, plus/minus `Versatz.grenzeMs`.
    func versatzSetzen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let n = Zugang.nummer(id, praefix: "dat-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)]))
        }
        guard let m = lies(VersatzMeldung.self, context, k, inhalt) else { return }
        let g = Versatz.grenzeMs
        for (feld, wert) in [("ton_ms", m.tonMs), ("untertitel_ms", m.untertitelMs)] {
            if let w = wert, !(-g...g).contains(w) {
                return ungueltig(context, k, feld, Meldung("bereich", ["von": .ganz(-g), "bis": .ganz(g)]))
            }
        }
        let katalog = dienste.katalog, d = dienste
        let jetzt = Posix.jetzt
        imPool(context, k, { try katalog.versatzSetzen(fassung: n, profil: try Self.profil(t, d).nummer, m, jetzt: jetzt, geraet: t.geraet) }) { v in
            guard let v else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("datei_unbekannt", ["datei_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(v))
        }
    }

    func aushandeln(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let a = lies(AushandelnAnfrage.self, context, k, inhalt) else { return }
        guard let n = titelNummer(context, k, a.titelId) else { return }
        let katalog = dienste.katalog, medien = dienste.zugang.medien, d = dienste
        let jetzt = Posix.jetzt
        imPool(context, k, { () throws -> (f: [Datei]?, gesperrt: ProfilZeile?, ut: [String: [UntertitelSpur]]) in
            let p = try Self.profil(t, d)
            guard try katalog.sieht(p, titel: n) else { return (nil, p, [:]) }
            let f = try katalog.fassungen(titel: n, erreichbar: katalog.erreichbarkeit())
            // Untertiteldateien neben den Fassungen (ein Blick in den Ordner je erreichbarer Fassung)
            var ut: [String: [UntertitelSpur]] = [:]
            for d in f ?? [] where d.speicherorte.contains(where: \.erreichbar) {
                guard let nr = Zugang.nummer(d.id, praefix: "dat-"), let ort = try katalog.ort(fassung: nr) else { continue }
                let s = Untertiteldateien.spuren(Untertiteldateien.finden(video: ort.vollerPfad))
                if !s.isEmpty { ut[d.id] = s }
            }
            return (f, nil, ut)
        }) { r in
            if let p = r.gesperrt {
                return self.fehler(context, k, .forbidden, "altersfreigabe", Meldung("altersfreigabe_titel", ["titel_id": .text(a.titelId)]))
            }
            guard let f = r.f else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(a.titelId)])) }
            let antworten = { (innen: [String: AbbildClip.Innen]) in
                let e = Aushandeln.antwort(titelId: a.titelId, fassungen: f, a.faehigkeiten, sprachen: a.sprachen ?? [], bildrate: a.bildrate,
                                           hls: HLS.moeglich, hlsOhneTon: HLS.moeglichOhneTon, innen: { innen[$0.id] }, zugang: { id in
                                                Zugang.nummer(id, praefix: "dat-").map { medien.ausstellen(datei: $0, token: t.nummer, jetzt: jetzt) }
                                            }, untertitelDateien: { r.ut[$0.id] ?? [] })
                self.json(context, k, .ok, JSON.kodieren(e))
            }
            // abbild_inhalt: innere M2TS nur suchen, wenn der Client sie braucht (liest die Playlists des Abbilds)
            let gefragt = f.filter { AbbildClip.gefragt($0, a.faehigkeiten) }
            guard !gefragt.isEmpty else { return antworten([:]) }
            let p = context.eventLoop.makePromise(of: [String: AbbildClip.Innen].self)
            p.completeWithTask {
                var r: [String: AbbildClip.Innen] = [:]
                for d in gefragt {
                    guard let nr = Zugang.nummer(d.id, praefix: "dat-"), let ort = try katalog.ort(fassung: nr),
                          let innen = await AbbildClip.innen(ort.vollerPfad, d) else { continue }
                    r[d.id] = innen
                }
                return r
            }
            p.futureResult.assumeIsolated().whenComplete { antworten((try? $0.get()) ?? [:]) }
        }
    }

    /// `GET /pruefen`: `offen` vor `vorschlag`, sonst in der Reihenfolge der Titelliste (stabil ueber Seiten).
    func pruefliste(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q) else { return }
        let gewuenscht = q.alle("status").map(Zuordnungsstatus.init(rawValue:))
        if let x = gewuenscht.first(where: { $0 != .offen && $0 != .vorschlag }) {
            return ungueltig(context, k, "status", Meldung("eins_von_nicht", ["werte": .liste([.text("offen"), .text("vorschlag")]), "wert": .text(x.rawValue)]))
        }
        let status = gewuenscht.isEmpty ? [Zuordnungsstatus.offen, .vorschlag] : gewuenscht
        let nurTitel = Set(q.alle("titel"))
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { () throws -> Pruefliste in
            let alle = try katalog.titelSuchen(suche: nil, status: [.offen, .vorschlag], art: nil, serie: nil, profil: try Self.profil(t, d),
                                              limit: Int.max, ab: 0, erreichbar: katalog.erreichbarkeit()).eintraege
            let liste = (alle.filter { $0.status == .offen && status.contains(.offen) }
                + alle.filter { $0.status == .vorschlag && status.contains(.vorschlag) })
                .filter { nurTitel.isEmpty || nurTitel.contains($0.id) }
            var eintraege: [PruefEintrag] = []
            for t in liste.dropFirst(ab).prefix(limit) {
                let n = Zugang.nummer(t.id, praefix: "tit-")
                let i = try n.flatMap { try katalog.identitaet($0)?.0 }
                eintraege.append(MCPWerkzeuge.pruefEintrag(t, i, unpassend: i.map { MCPWerkzeuge.unpassend($0).count } ?? 0,
                                                           kandidaten: try n.flatMap { try katalog.pruefKandidaten($0) }))
            }
            let gleiche = try katalog.gleicheFilmeListe(nurTitel: Set(nurTitel))
            return Pruefliste(eintraege: eintraege, weiter: ab + limit < liste.count ? "s\(ab + limit)" : nil, gesamt: liste.count,
                              jeStatus: .init(offen: alle.filter { $0.status == .offen }.count,
                                              vorschlag: alle.filter { $0.status == .vorschlag }.count),
                              gleicheFilme: gleiche)
        }) { p in self.json(context, k, .ok, JSON.kodieren(p)) }
    }

    /// `POST /pruefen/gleiche-filme`: zusammenlegen oder getrennt halten.
    func gleicheFilmeEntscheiden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let e = lies(GleicheFilmeEntscheidung.self, context, k, inhalt) else { return }
        guard e.entscheidung == .zusammenlegen || e.entscheidung == .getrennt else {
            return ungueltig(context, k, "entscheidung", Meldung("eins_von_nicht", ["werte": .liste([.text("zusammenlegen"), .text("getrennt")]), "wert": .text(e.entscheidung.rawValue)]))
        }
        var nummern: [Int64] = []
        for id in e.titel {
            guard let n = Zugang.nummer(id, praefix: "tit-") else {
                return fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            }
            if !nummern.contains(n) { nummern.append(n) }
        }
        guard nummern.count >= 2 else { return ungueltig(context, k, "titel", Meldung("mindestens_zwei_titel")) }
        let katalog = dienste.katalog
        let wahl = e.entscheidung, titel = nummern
        imPool(context, k, { try katalog.gleicheFilmeEntscheiden(titel, zusammenlegen: wahl == .zusammenlegen) }) { r in
            switch r {
            case let .nichtGefunden(n):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(Katalog.titelKennung(n))]))
            case let .nichtVertraeglich(m):
                self.fehler(context, k, .conflict, "nicht_vertraeglich", m)
            case .getrennt:
                self.dienste.logger.info("Gleiche Filme \(e.titel.joined(separator: ", ")): getrennt von \(token.name)")
                self.dienste.audit.schreiben("gleiche_filme", von: token.id, ziel: e.titel.joined(separator: ","), "getrennt")
                self.json(context, k, .ok, JSON.kodieren(GleicheFilmeErgebnis(entscheidung: .getrennt)))
            case let .zusammengelegt(bleibt, weg):
                self.dienste.logger.info("Gleiche Filme \(e.titel.joined(separator: ", ")): zusammengelegt von \(token.name)")
                self.dienste.audit.schreiben("gleiche_filme", von: token.id, ziel: e.titel.joined(separator: ","), "zusammengelegt")
                self.json(context, k, .ok, JSON.kodieren(GleicheFilmeErgebnis(entscheidung: .zusammenlegen, bleibt: Katalog.titelKennung(bleibt),
                                                                               entfernt: weg.map(Katalog.titelKennung))))
            }
        }
    }
}
