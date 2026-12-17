import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Stufe B und C der REST-Schicht: Geraete, Befehle, Zustand, Ereignisstrom mit Nachlieferung,
/// Identitaet mit ETag, Pruefliste, Token widerrufen.
extension Beispielrest {
    /// Lebenszeichen im Ereignisstrom (openapi.yaml /ereignisse: alle 20 s).
    static let lebenszeichen = 20
    static let ereignisKopf: [(String, String)] = [("Content-Type", "text/event-stream"), ("Cache-Control", "no-store")]

    /// WerkzeugFehler aus dem Katalog als Problem Details; ohne Code 400.
    static func antwort(_ f: Error) -> HTTPAntwort {
        guard let w = f as? WerkzeugFehler else { return problem(500, .intern, "\(f)") }
        let status = w.daten?["status"]?.ganz ?? 400
        let code = w.daten?["code"]?.text.map { Fehlercode(rawValue: $0) } ?? .ungueltigeAnfrage
        var werte: [String: JSONWert]?
        if case let .objekt(o)? = w.daten?["detail_werte"] { werte = o }
        return problem(status, code, w.meldung, aktuell: w.daten?["aktuell"], detailCode: w.daten?["detail_code"]?.text, detailWerte: werte)
    }

    // MARK: Tokens

    func widerrufe(_ tokenId: String, _ z: Zugang) async -> HTTPAntwort {
        guard let (wert, ziel) = tokens.first(where: { $0.value.tokenId == tokenId }) else {
            return Self.problem(404, .nichtGefunden, Meldung("token_unbekannt", ["token_id": .text(tokenId)]))
        }
        guard ziel.tokenId == z.tokenId || z.rechte.contains(.verwalten) else {
            return Self.problem(403, .rechtFehlt, "Fremde Tokens widerrufen braucht das Recht 'verwalten'.")
        }
        tokens[wert] = nil
        protokoll("Token \(tokenId) (\(ziel.name)) widerrufen")
        if let g = ziel.geraetId, !tokens.values.contains(where: { $0.geraetId == g }) {
            await katalog.entkoppelt(geraet: g)
            protokoll("Geraet \(g) ohne Token: entkoppelt")
        }
        return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
    }

    // MARK: Geraete

    func geraet(_ id: String, _ a: HTTPAnfrage, _ z: Zugang) async -> HTTPAntwort {
        if a.methode == "GET" {
            guard var g = await katalog.geraet(id) else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            g.profilId = profilbestand.aktiv(id).id
            return Self.json(200, g)
        }
        guard z.geraetId == id || z.rechte.contains(.verwalten) else {
            return Self.problem(403, .rechtFehlt, Meldung("nur_geraet_oder_verwalten"))
        }
        if a.methode == "DELETE" {
            guard await katalog.entferne(geraet: id) else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            let weg = tokens.filter { $0.value.geraetId == id }
            for (wert, _) in weg { tokens[wert] = nil }
            protokoll("Geraet \(id) entkoppelt, \(weg.count) Token widerrufen")
            return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
        }
        guard var aenderung = Self.lies(GeraetAenderung.self, a), aenderung.name != nil || aenderung.faehigkeiten != nil || aenderung.profilId != nil else {
            return Self.problem(400, .ungueltigeAnfrage, "Koerper ist keine GeraetAenderung (name, faehigkeiten oder profil_id)")
        }
        if let ziel = aenderung.profilId {
            guard z.rechte.contains(.steuern) else { return Self.problem(403, .rechtFehlt, "Fuer die Profilwahl ist das Recht 'steuern' noetig.") }
            guard await katalog.geraet(id) != nil else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
            if let f = profilWaehlen(ziel, pin: aenderung.pin, fuer: id) { return f }
            aenderung.profilId = nil
            aenderung.pin = nil
        }
        do {
            var g: Geraet
            if aenderung.name != nil || aenderung.faehigkeiten != nil { g = try await katalog.aendere(geraet: id, aenderung) } else {
                guard let x = await katalog.geraet(id) else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
                g = x
            }
            g.profilId = profilbestand.aktiv(id).id
            return Self.json(200, g)
        } catch { return Self.antwort(error) }
    }

    func starte(_ id: String, _ a: HTTPAnfrage) async -> HTTPAntwort {
        guard let start = Self.lies(WiedergabeStart.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "titel_id fehlt") }
        guard await katalog.geraet(id) != nil else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
        guard await katalog.titel(start.titelId) != nil else { return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(start.titelId)])) }
        if let d = start.dateiId, await katalog.datei(d) == nil { return Self.problem(404, .nichtGefunden, Meldung("datei_unbekannt", ["datei_id": .text(d)])) }
        guard case .objekt(var befehl)? = try? JSONWert.aus(start) else { return Self.problem(500, .intern, "WiedergabeStart nicht kodierbar") }
        befehl["befehl"] = .text("starten")
        do { return Self.json(202, try await katalog.sendeBefehl(an: id, .objekt(befehl))) } catch { return Self.antwort(error) }
    }

    func befehl(_ id: String, _ a: HTTPAnfrage) async -> HTTPAntwort {
        guard let b = Self.lies(Steuerbefehl.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Feld befehl fehlt") }
        guard b.befehl.istBekannt else {
            return Self.problem(400, .ungueltigeAnfrage, "Befehl \(b.befehl.rawValue) unbekannt (\(Befehl.bekannt.map(\.rawValue).joined(separator: ", ")))")
        }
        if b.befehl == .springen, b.position == nil { return Self.problem(400, .ungueltigeAnfrage, "springen braucht position") }
        if b.befehl == .relativ, b.sekunden == nil { return Self.problem(400, .ungueltigeAnfrage, "relativ braucht sekunden") }
        if b.befehl == .lautstaerke, !(0...1).contains(b.wert ?? -1) { return Self.problem(400, .ungueltigeAnfrage, "lautstaerke braucht wert 0 bis 1") }
        guard await katalog.geraet(id) != nil else { return Self.problem(404, .nichtGefunden, Meldung("geraet_unbekannt", ["geraet_id": .text(id)])) }
        do { return Self.json(202, try await katalog.sendeBefehl(an: id, try JSONWert.aus(b))) } catch { return Self.antwort(error) }
    }

    func zustand(_ id: String, _ a: HTTPAnfrage, _ z: Zugang) async -> HTTPAntwort {
        guard z.geraetId == id else {
            return Self.problem(403, .rechtFehlt, Meldung("nur_geraet_selbst"))
        }
        guard let zustand = Self.lies(Wiedergabezustand.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Koerper ist kein Wiedergabezustand") }
        do {
            try await katalog.meldeZustand(id, zustand)
            return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
        } catch { return Self.antwort(error) }
    }

    // MARK: Pflege

    /// `GET`/`PUT /titel/{id}/pruefberichte`.
    func pruefberichte(_ id: String, _ a: HTTPAnfrage, _ abfrage: [String: [String]]) async -> HTTPAntwort {
        do {
            if a.methode == "GET" {
                let liste = try await katalog.pruefberichte(id, modell: abfrage["modell"]?.first, dateiId: abfrage["datei_id"]?.first)
                return Self.json(200, Liste(liste))
            }
            guard await katalog.titel(id) != nil else { return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            guard let b = Self.lies(Pruefbericht.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Rumpf ist kein Pruefbericht (datei_id, geprueft_am, geraet, software, ebenen, ergebnis, abweichungen, menues).")
            }
            let (bericht, neu) = try await katalog.meldePruefbericht(id, b)
            return Self.json(neu ? 201 : 200, bericht, kopf: neu ? [("Location", "/api/v1/titel/\(id)/pruefberichte")] : [])
        } catch { return Self.antwort(error) }
    }

    func identitaet(_ id: String, _ a: HTTPAnfrage, _ z: Zugang) async -> HTTPAntwort {
        do {
            if a.methode == "GET" {
                let (i, etag) = try await katalog.identitaet(id)
                return Self.json(200, i, kopf: [("ETag", etag)])
            }
            guard await katalog.titel(id) != nil else { return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            guard let aenderung = Self.lies(IdentitaetAenderung.self, a) else {
                return Self.problem(400, .ungueltigeAnfrage, "Koerper ist keine IdentitaetAenderung")
            }
            let (i, etag) = try await katalog.aendereIdentitaet(id, aenderung, wennGleich: (a.kopf["if-match"]?.getrimmtLeer).map(Self.ohneGemerkt), von: z.name)
            return Self.json(200, i, kopf: [("ETag", etag)])
        } catch { return Self.antwort(error) }
    }

    func pruefliste(_ q: [String: [String]]) async -> HTTPAntwort {
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 50
        guard (1...500).contains(limit) else { return Self.ungueltigesFeld("limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])) }
        let nur = (q["titel"] ?? []).flatMap { $0.split(separator: ",").map(String.init) }
        var start = 0
        if let nach = q["nach"]?.first {
            guard nach.hasPrefix("o"), let n = Int(nach.dropFirst()), n >= 0 else { return Self.ungueltigesFeld("nach", Meldung("cursor")) }
            start = n
        }
        let status = q["status"].map { $0.flatMap { $0.split(separator: ",") }.map { Zuordnungsstatus(rawValue: String($0)) } }
        let alle = await katalog.offene(.init(status: status, limit: 10_000))
        let eintraege = nur.isEmpty ? alle.eintraege : alle.eintraege.filter { nur.contains($0.titel.id) }
        let weiter = start + limit < eintraege.count ? "o\(start + limit)" : nil
        let gleiche = await katalog.gleicheFilme(titel: nur)
        return Self.json(200, Pruefliste(eintraege: Array(eintraege.dropFirst(start).prefix(limit)), weiter: weiter,
                                         gesamt: nur.isEmpty ? alle.gesamt : eintraege.count, jeStatus: alle.jeStatus,
                                         gleicheFilme: start == 0 ? gleiche : nil))
    }

    // MARK: Ereignisse

    /// Passt ein Ereignis zum Filter `typen` (genau oder als Praefix wie `scan.`)?
    static func passt(_ typ: Ereignistyp, _ typen: [String]) -> Bool {
        if typ == .stromLuecke || typen.isEmpty { return true }
        return typen.contains { t in typ.rawValue == t || typ.rawValue.hasPrefix(t.hasSuffix(".") ? t : t + ".") }
    }

    static func sse(_ e: Ereignis) -> Data {
        let json = (try? JSONWert.aus(e).daten()) ?? Data("{}".utf8)
        return Data("id: \(e.id)\nevent: \(e.typ.rawValue)\ndata: ".utf8) + json + Data("\n\n".utf8)
    }

    /// `GET /ereignisse`: Nachlieferung ab `Last-Event-ID` oder `strom.luecke`, Filter `typen`,
    /// `geraet.befehl` nur an das Zielgeraet; ein Geraete-Token gilt als verbunden, solange der Strom steht.
    func ereignisse(_ a: HTTPAnfrage, _ z: Zugang?, _ q: [String: [String]]) -> HTTPAntwort {
        let typen = (q["typen"] ?? []).flatMap { $0.split(separator: ",").map { String($0).getrimmtLeer } }.filter { !$0.isEmpty }
        let letzte = a.kopf["last-event-id"]?.getrimmtLeer
        let geraet = z?.geraetId
        let katalog = self.katalog
        return HTTPAntwort(status: 200, kopf: Self.ereignisKopf, inhalt: .strom { schreiber in
            // nil: Takt (jede Sekunde) fuer Lebenszeichen und zum Bemerken einer geschlossenen Verbindung
            // Stand vor dem Abonnieren: was danach kommt, liefert der Strom, nichts geht verloren
            var hoechste = Int(await katalog.letzteEreignisID) ?? 0
            let (strom, fort) = AsyncStream<Ereignis?>.makeStream()
            let nummer = await katalog.abonniere { fort.yield($0) }
            let takt = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    fort.yield(nil)
                }
            }
            func zeige(_ e: Ereignis) -> Bool {
                if e.typ == .geraetBefehl, e.daten["geraet_id"]?.text != geraet { return true }
                guard Self.passt(e.typ, typen) else { return true }
                return schreiber.schreibe(Self.sse(e))
            }
            var offen = schreiber.schreibe(Data("retry: 3000\n: lebt\n\n".utf8))
            if offen, let letzte, !letzte.isEmpty {
                if let verpasst = await katalog.ereignisse(nach: letzte) {
                    for e in verpasst where offen { offen = zeige(e) }
                    hoechste = max(hoechste, verpasst.last.flatMap { Int($0.id) } ?? 0)
                } else {
                    let l = Ereignis(id: String(hoechste), typ: .stromLuecke, zeit: jetzt(),
                                     daten: ["letzte_id": .text(letzte), "grund": .text("zu alt oder unbekannt, bitte neu laden")])
                    offen = schreiber.schreibe(Self.sse(l))
                }
            }
            if offen, let geraet { await katalog.verbinde(geraet) }
            var still = 0
            if offen {
                for await x in strom {
                    if let e = x {
                        // schon nachgeliefert
                        if let n = Int(e.id), n <= hoechste { continue }
                        guard zeige(e) else { break }
                    } else {
                        if schreiber.gegenstelleWeg { break }
                        still += 1
                        if still >= Self.lebenszeichen {
                            still = 0
                            guard schreiber.schreibe(Data(": lebt\n\n".utf8)) else { break }
                        }
                    }
                }
            }
            takt.cancel()
            fort.finish()
            await katalog.abbestelle(nummer)
            if offen, let geraet { await katalog.trenne(geraet) }
        })
    }
}
