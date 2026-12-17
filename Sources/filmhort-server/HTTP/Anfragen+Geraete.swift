import FilmhortMCP
import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Geraete und Steuerung (`/geraete…`, Tag `wiedergabe` der Beschreibung).
///
/// Ein Geraet entsteht beim Koppeln. Es gilt als `verbunden`, solange es `/ereignisse` mit seinem
/// Geraete-Token offen haelt; Befehle gehen als `geraet.befehl` nur an diese Stroeme. Ist keiner
/// offen, antworten `wiedergabe` und `befehle` sofort mit `409 geraet_nicht_erreichbar`.
extension AnfrageHandler {
    func geraetNummer(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = Zugang.nummer(id, praefix: "ger-") else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)]))
            return nil
        }
        return n
    }

    /// Protokollform mit Verbindung und letztem Zustand.
    func geraet(_ g: Zugang.Geraet) -> Geraet {
        let f = g.faehigkeiten.flatMap { try? JSON.dekodieren(Faehigkeiten.self, Array($0.utf8)) }
        return Geraet(id: g.id, name: g.name, art: GeraetArt(rawValue: g.art), plattform: g.plattform,
                      status: g.gekoppelt ? .gekoppelt : .entkoppelt, verbunden: dienste.ereignisse.verbunden(g.nummer), zuletztVerbunden: g.zuletztVerbunden.map(Zeitformat.iso),
                      steuerbar: g.gekoppelt, faehigkeiten: f, zustand: dienste.steuerung.zustand(g.nummer),
                      profilId: (try? dienste.katalog.wirksamesProfil(g.profil))?.id)
    }

    func geraeteAuflisten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.geraete() }) { liste in
            self.json(context, k, .ok, JSON.kodieren(Liste(liste.map(self.geraet))))
        }
    }

    func geraetLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = geraetNummer(context, k, id) else { return }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.geraet(nummer: n) }) { g in
            guard let g else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(self.geraet(g)))
        }
    }

    /// Eigenes Geraet oder Recht `verwalten`; sonst ist die Antwort (403) geschrieben.
    private func eigenesOderVerwalten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ n: Int64, _ t: Zugang.Token) -> Bool {
        guard t.geraet == n || t.darf(.verwalten) else {
            fehler(context, k, .forbidden, "recht_fehlt", Meldung("nur_geraet_oder_verwalten"))
            return false
        }
        return true
    }

    func geraetAendern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let n = geraetNummer(context, k, id), eigenesOderVerwalten(context, k, n, t) else { return }
        guard let a = lies(GeraetAenderung.self, context, k, inhalt) else { return }
        guard a.name != nil || a.faehigkeiten != nil || a.profilId != nil else { return ungueltig(context, k, "name", Meldung("name_oder_faehigkeiten")) }
        // Profilwahl: Recht steuern (wie PATCH /ich), PIN nach dem Profil
        if let wahl = a.profilId {
            guard t.darf(.steuern) else { return fehler(context, k, .forbidden, "recht_fehlt", Meldung("recht_noetig", ["recht": .text("steuern")])) }
            return profilWechseln(context, k, wahl, pin: a.pin, von: t, geraet: n) {
                guard a.name != nil || a.faehigkeiten != nil else {
                    let zugang = self.dienste.zugang
                    return self.imPool(context, k, { try zugang.geraet(nummer: n) }) { g in
                        guard let g else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
                        self.json(context, k, .ok, JSON.kodieren(self.geraet(g)))
                    }
                }
                self.geraetAendernOhneProfil(context, k, id, n, a)
            }
        }
        geraetAendernOhneProfil(context, k, id, n, a)
    }

    private func geraetAendernOhneProfil(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ a: GeraetAenderung) {
        let name = a.name?.ohneRand(" ")
        if let name, name.isEmpty || name.count > 64 { return ungueltig(context, k, "name", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(64)])) }
        let f = a.faehigkeiten.map { String(decoding: JSON.kodieren($0), as: UTF8.self) }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.geraetAendern(nummer: n, name: name, faehigkeiten: f) }) { g in
            guard let g else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(self.geraet(g)))
        }
    }

    func geraetEntkoppeln(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = geraetNummer(context, k, id), eigenesOderVerwalten(context, k, n, t) else { return }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.geraetEntfernen(nummer: n) }) { tokens in
            guard let tokens else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            self.dienste.logger.notice("Geraet \(id) entkoppelt (von \(t.id)), Tokens widerrufen: \(tokens.map { "tok-\($0)" }.joined(separator: ", "))")
            self.dienste.audit.schreiben("geraet_entfernt", von: t.id, ziel: id, "entkoppelt, widerrufen: \(tokens.map { "tok-\($0)" }.joined(separator: ", "))")
            self.dienste.steuerung.vergessen(n)
            // Antwort zuerst: entkoppelt sich das Geraet selbst, soll es die 204 noch sehen.
            self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
            self.dienste.ereignisse.schliessen(geraet: n)
        }
    }

    func wiedergabeStarten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8]) {
        guard let n = geraetNummer(context, k, id) else { return }
        guard let start = lies(WiedergabeStart.self, context, k, inhalt) else { return }
        if let p = start.position, p < 0 { return ungueltig(context, k, "position", Meldung("nicht_negativ")) }
        guard let titel = Zugang.nummer(start.titelId, praefix: "tit-") else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(start.titelId)]))
        }
        let datei = start.dateiId.map { Zugang.nummer($0, praefix: "dat-") ?? -1 }
        let katalog = dienste.katalog, zugang = dienste.zugang
        imPool(context, k, { () throws -> (Meldung?, Double?) in
            guard try zugang.geraet(nummer: n) != nil else { return (Meldung("geraet_unbekannt", ["geraet_id": .text(id)]), nil) }
            guard try katalog.titelRoh(titel) != nil else { return (Meldung("titel_unbekannt", ["titel_id": .text(start.titelId)]), nil) }
            if let datei {
                guard datei > 0, let d = try katalog.datei(datei, erreichbar: [:]), d.titelId == start.titelId else {
                    return (Meldung("datei_nicht_vom_titel", ["datei_id": .text(start.dateiId ?? ""), "titel_id": .text(start.titelId)]), nil)
                }
            }
            // Profil des Zielgeraets: Altersfreigabe und gespeicherter Fortschritt (ohne position)
            let profil = try katalog.wirksamesProfil(try zugang.profilNummer(geraet: n))
            guard try katalog.sieht(profil, titel: titel) else { return (Meldung("altersfreigabe", ["profil": .text(profil.name)]), nil) }
            return (nil, start.position == nil ? try katalog.fortschritt(titel: titel, profil: profil.nummer)?.position : nil)
        }) { (fehlt, gespeichert) in
            if let fehlt {
                if fehlt.code == "altersfreigabe" { return self.fehler(context, k, .forbidden, "altersfreigabe", fehlt) }
                return self.fehler(context, k, .notFound, "nicht_gefunden", fehlt)
            }
            var s = start
            if s.position == nil { s.position = gespeichert ?? 0 }
            guard case var .objekt(befehl)? = try? JSONWert.aus(s) else {
                return self.fehler(context, k, .internalServerError, "intern", Meldung("intern_kodieren", ["was": .text("WiedergabeStart")]))
            }
            befehl["befehl"] = .text("starten")
            self.zustellen(context, k, n, .objekt(befehl))
        }
    }

    func befehlSenden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8]) {
        guard let n = geraetNummer(context, k, id) else { return }
        guard let b = lies(Steuerbefehl.self, context, k, inhalt) else { return }
        guard b.befehl.istBekannt else {
            return ungueltig(context, k, "befehl", Meldung("wert_unbekannt_bekannt", ["wert": .text(b.befehl.rawValue), "bekannt": .liste(Befehl.bekannt.map { .text($0.rawValue) })]))
        }
        switch b.befehl {
        case .springen where (b.position ?? -1) < 0: return ungueltig(context, k, "position", Meldung("braucht", ["befehl": .text("springen"), "feld": .text("position")]))
        case .relativ where b.sekunden == nil: return ungueltig(context, k, "sekunden", Meldung("braucht", ["befehl": .text("relativ"), "feld": .text("sekunden")]))
        case .kapitel where (b.kapitel ?? 0) < 1: return ungueltig(context, k, "kapitel", Meldung("braucht", ["befehl": .text("kapitel"), "feld": .text("kapitel")]))
        case .audioSpur where b.spur == nil: return ungueltig(context, k, "spur", Meldung("braucht", ["befehl": .text("audio_spur"), "feld": .text("spur")]))
        case .lautstaerke where !(0...1).contains(b.wert ?? -1): return ungueltig(context, k, "wert", Meldung("braucht", ["befehl": .text("lautstaerke"), "feld": .text("wert")]))
        default: break
        }
        guard let befehl = try? JSONWert.aus(b) else { return fehler(context, k, .internalServerError, "intern", Meldung("intern_kodieren", ["was": .text("Befehl")])) }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.geraet(nummer: n) != nil }) { da in
            guard da else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            self.zustellen(context, k, n, befehl)
        }
    }

    /// `geraet.befehl` an die Stroeme des Geraets; ohne offenen Strom sofort 409.
    private func zustellen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ n: Int64, _ befehl: JSONWert) {
        let gid = "ger-\(n)"
        guard dienste.ereignisse.verbunden(n) else {
            return fehler(context, k, .conflict, "geraet_nicht_erreichbar",
                          "Geraet \(gid) ist nicht verbunden (kein offener Ereignisstrom mit seinem Token).")
        }
        let bid = dienste.steuerung.neueBefehlsId()
        let zeit = dienste.ereignisse.senden(.geraetBefehl, ["befehl_id": .text(bid), "geraet_id": .text(gid), "befehl": befehl], nurFuer: n)
        dienste.logger.info("Befehl \(bid) an \(gid): \(befehl["befehl"]?.text ?? "?")")
        json(context, k, .accepted, JSON.kodieren(BefehlQuittung(befehlId: bid, geraetId: gid, zugestelltAm: zeit)))
    }

    func zustandMelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let n = geraetNummer(context, k, id) else { return }
        guard t.geraet == n else {
            return fehler(context, k, .forbidden, "recht_fehlt", Meldung("nur_geraet_selbst"))
        }
        guard let z = lies(Wiedergabezustand.self, context, k, inhalt) else { return }
        guard z.status.istBekannt else { return ungueltig(context, k, "status", Meldung("wert_unbekannt", ["wert": .text(z.status.rawValue)])) }
        if let l = z.lautstaerke, !(0...1).contains(l) { return ungueltig(context, k, "lautstaerke", Meldung("bereich", ["von": .ganz(0), "bis": .ganz(1)])) }
        dienste.steuerung.melden(n, z)
        dienste.ereignisse.senden(.wiedergabeZustand, ["geraet_id": .text(id), "zustand": (try? JSONWert.aus(z)) ?? .null])
        antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
    }
}
