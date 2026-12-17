import FilmhortProtokoll
import Foundation

/// Stufe B (Steuerbar) und C (Pflege), protokoll/konformitaet.md 3.4.
///
/// Das Geraet ist das aus dem Pairing dieser Pruefung (S11), es haelt seinen Strom mit dem
/// Geraete-Token. Steuern, beobachten und pflegen geht mit `--token`; ohne `--token` ist das
/// Geraete-Token zugleich Steuer-Token, dann ist "nur an das Zielgeraet" nicht pruefbar.
extension Pruefung {
    /// Wartezeit auf ein Ereignis, das der Server sofort schicken soll.
    static let zustellung = 3.0

    func geraeteToken() throws -> PairingErgebnis {
        guard let e = k.pairingErgebnis else {
            throw Ueberspringen(grund: "kein Geraete-Token (Pairing in S11; --pairing-log oder --pairing-code)")
        }
        return e
    }

    /// Steuer-Token ist ein anderes als das des Geraets.
    var beobachterGetrennt: Bool { k.token != nil && k.token != k.pairingErgebnis?.token }

    func liesGeraet(_ id: String, _ t: String) async throws -> Geraet? {
        let a = try await klient.anfrage("GET", "/geraete/\(id)", token: t)
        guard a.status == 200 else { return nil }
        return try? Protokoll.decoder.decode(Geraet.self, from: a.daten)
    }

    /// `GET /geraete/{id}` wiederholen, bis `verbunden == soll`.
    func warteVerbunden(_ id: String, _ soll: Bool, _ t: String, sekunden: Double) async throws -> Bool {
        let schluss = Date().addingTimeInterval(sekunden)
        repeat {
            let a = try await klient.anfrage("GET", "/geraete/\(id)", token: t)
            if a.status == 404 { throw Abbruch(grund: "GET /geraete/\(id) gibt 404; ob das Geraet verbunden ist, laesst sich nicht lesen") }
            if a.status == 200, (try? Protokoll.decoder.decode(Geraet.self, from: a.daten))?.verbunden == soll { return true }
            try? await Task.sleep(for: .milliseconds(250))
        } while Date() < schluss
        return false
    }

    func ersterTitel() async throws -> String {
        guard let t = try await alleTitel().first?.id else { throw Ueberspringen(grund: "Katalog leer") }
        return t
    }

    static func befehl(_ e: SSEEreignis, _ befehlId: String) -> Bool {
        e.ereignis.map { $0.typ == .geraetBefehl && $0.daten["befehl_id"]?.text == befehlId } ?? false
    }

    // MARK: Stufe B

    func s25() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/geraete", token: t)
        if a.status == 404 { throw Abbruch(grund: "GET /geraete fehlt (404)") }
        guard pruefe(a.status == 200, "GET /geraete: Status \(a.status) statt 200") else { return }
        json(a, "GET /geraete")
        let l = try dekodiere(Liste<Geraet>.self, a, "GET /geraete")
        if let e = k.pairingErgebnis {
            pruefe(l.eintraege.contains { $0.id == e.geraetId }, "gekoppeltes Geraet \(e.geraetId) fehlt in GET /geraete")
        }
        if let g = l.eintraege.first {
            let b = try await klient.anfrage("GET", "/geraete/\(g.id)", token: t)
            if pruefe(b.status == 200, "GET /geraete/\(g.id): Status \(b.status) statt 200") {
                let x = try dekodiere(Geraet.self, b, "GET /geraete/{id}")
                pruefe(x.id == g.id, "GET /geraete/\(g.id) liefert \(x.id)")
            }
        }
        let c = try await klient.anfrage("GET", "/geraete/ger-gibtesnicht", token: t)
        problem(c, 404, "nicht_gefunden", "unbekanntes Geraet")
    }

    func s26() async throws {
        let e = try geraeteToken()
        let koerper = Data("{\"faehigkeiten\": \(Self.profil)}".utf8)
        let a = try await klient.anfrage("PATCH", "/geraete/\(e.geraetId)", json: koerper, token: e.token)
        guard pruefe(a.status == 200, "PATCH /geraete/\(e.geraetId) mit dem eigenen Token: Status \(a.status) statt 200") else { return }
        let g = try dekodiere(Geraet.self, a, "PATCH /geraete/{id}")
        pruefe(g.faehigkeiten?.video.contains(.hevc) == true, "Faehigkeiten nach PATCH nicht uebernommen")
        let leer = try await klient.anfrage("PATCH", "/geraete/\(e.geraetId)", json: Data("{}".utf8), token: e.token)
        problem(leer, 400, "ungueltige_anfrage", "PATCH mit leerem Objekt (minProperties 1)")
    }

    func s27() async throws {
        let t = try token(), e = try geraeteToken(), titel = try await ersterTitel()
        // Das Geraet aus dem Pairing hat noch keinen Strom offen.
        if try await liesGeraet(e.geraetId, t)?.verbunden == true { throw Ueberspringen(grund: "\(e.geraetId) gilt schon als verbunden") }
        let a = try await klient.anfrage("POST", "/geraete/\(e.geraetId)/wiedergabe", json: Data("{\"titel_id\": \"\(titel)\"}".utf8), token: t)
        if a.status == 403 { throw Ueberspringen(grund: "Token ohne Recht steuern") }
        problem(a, 409, "geraet_nicht_erreichbar", "Start auf nicht verbundenem Geraet")
        if let ms = klient.aufgezeichnet.last?.ms { pruefe(ms < 2000, "409 erst nach \(ms) ms (sofort melden, nicht puffern)") }
    }

    func s28() async throws {
        let t = try token(), e = try geraeteToken()
        let beob = beobachterGetrennt ? try await klient.oeffne("/ereignisse", token: t) : nil
        defer { beob?.schliesse() }
        let s = try await klient.oeffne("/ereignisse", token: e.token)
        defer { s.schliesse() }
        guard pruefe(s.status == 200, "GET /ereignisse mit Geraete-Token: Status \(s.status)") else { return }
        pruefe(try await warteVerbunden(e.geraetId, true, t, sekunden: 5),
               "\(e.geraetId) nach 5 s nicht verbunden, obwohl sein Strom offen ist")
        if let beob, !(await beob.warte(Self.zustellung) { $0.contains { $0.ereignis?.typ == .geraetVerbunden } }) {
            k.hinweise.append("S28: kein Ereignis geraet.verbunden beim Beobachter.")
        }
        s.schliesse()
        pruefe(try await warteVerbunden(e.geraetId, false, t, sekunden: einstellungen.sseSekunden),
               "\(e.geraetId) \(Int(einstellungen.sseSekunden)) s nach dem Schliessen seines Stroms noch verbunden")
        if let beob { k.beobachtet += beob.ereignisse }
    }

    func s29() async throws {
        let t = try token(), e = try geraeteToken(), titel = try await ersterTitel()
        let beob = beobachterGetrennt ? try await klient.oeffne("/ereignisse", token: t) : nil
        let s = try await klient.oeffne("/ereignisse", token: e.token)
        defer { s.schliesse(); beob?.schliesse() }
        guard pruefe(s.status == 200, "GET /ereignisse mit Geraete-Token: Status \(s.status)") else { return }
        guard try await warteVerbunden(e.geraetId, true, t, sekunden: 5) else { throw Abbruch(grund: "\(e.geraetId) wird nicht verbunden (S28)") }

        let a = try await klient.anfrage("POST", "/geraete/\(e.geraetId)/wiedergabe",
                                         json: Data("{\"titel_id\": \"\(titel)\", \"position\": 0}".utf8), token: t)
        if a.status == 403 { throw Ueberspringen(grund: "Token ohne Recht steuern") }
        guard pruefe(a.status == 202, "POST /geraete/{id}/wiedergabe: Status \(a.status) statt 202") else { return }
        let q = try dekodiere(BefehlQuittung.self, a, "wiedergabe")
        pruefe(q.geraetId == e.geraetId, "Quittung fuer \(q.geraetId) statt \(e.geraetId)")
        if await s.warte(Self.zustellung, bis: { $0.contains { Self.befehl($0, q.befehlId) } }),
           let b = s.ereignisse.first(where: { Self.befehl($0, q.befehlId) }) {
            let x = b.ereignis?.daten["befehl"]
            pruefe(x?["befehl"]?.text == "starten", "geraet.befehl: befehl \(x?["befehl"]?.text ?? "-") statt starten")
            pruefe(x?["titel_id"]?.text == titel, "geraet.befehl: titel_id \(x?["titel_id"]?.text ?? "-") statt \(titel)")
            pruefe(b.id != nil, "geraet.befehl ohne id (noetig fuer Last-Event-ID)")
            pruefe(b.typ == "geraet.befehl", "SSE-Feld event \(b.typ ?? "-") statt geraet.befehl")
        } else {
            meldungen.append("geraet.befehl \(q.befehlId) kam nicht innerhalb von \(Int(Self.zustellung)) s beim Geraet an")
        }

        let p = try await klient.anfrage("POST", "/geraete/\(e.geraetId)/befehle", json: Data(#"{"befehl": "pause"}"#.utf8), token: t)
        var ids = [q.befehlId]
        if pruefe(p.status == 202, "POST /befehle pause: Status \(p.status) statt 202"), let qp = try? Protokoll.decoder.decode(BefehlQuittung.self, from: p.daten) {
            ids.append(qp.befehlId)
            pruefe(await s.warte(Self.zustellung) { $0.contains { Self.befehl($0, qp.befehlId) } }, "pause kam nicht beim Geraet an")
        }
        let falsch = try await klient.anfrage("POST", "/geraete/\(e.geraetId)/befehle", json: Data(#"{"befehl": "gibtesnicht"}"#.utf8), token: t)
        problem(falsch, 400, "ungueltige_anfrage", "unbekannter Befehl")

        if let beob {
            try? await Task.sleep(for: .milliseconds(500))
            let fremd = beob.ereignisse.filter { x in ids.contains { Self.befehl(x, $0) } }
            pruefe(fremd.isEmpty, "geraet.befehl ging auch an einen fremden Strom (\(fremd.count)x), nur an das Zielgeraet")
            k.beobachtet += beob.ereignisse
        } else {
            k.hinweise.append("S29: ohne --token ist das Geraete-Token zugleich Steuer-Token; \"nur an das Zielgeraet\" nicht geprueft.")
        }
    }

    func s30() async throws {
        let t = try token(), e = try geraeteToken(), titel = try await ersterTitel()
        let beob = try await klient.oeffne("/ereignisse", token: t)
        defer { beob.schliesse() }
        let zustand = Data(#"{"status": "pausiert", "titel_id": "\#(titel)", "position": 12.5, "zeit": "\#(Date().formatted(.iso8601))"}"#.utf8)
        let a = try await klient.anfrage("PUT", "/geraete/\(e.geraetId)/zustand", json: zustand, token: e.token)
        guard pruefe(a.status == 204, "PUT /geraete/{id}/zustand mit dem eigenen Token: Status \(a.status) statt 204") else { return }
        let gesehen = await beob.warte(Self.zustellung) {
            $0.contains { $0.ereignis?.typ == .wiedergabeZustand && $0.ereignis?.daten["geraet_id"]?.text == e.geraetId }
        }
        pruefe(gesehen, "kein wiedergabe.zustand fuer \(e.geraetId) innerhalb von \(Int(Self.zustellung)) s")
        let g = try await liesGeraet(e.geraetId, t)
        pruefe(g?.zustand?.status == .pausiert, "GET /geraete/{id}: zustand \(g?.zustand?.status.rawValue ?? "-") statt pausiert")
        if beobachterGetrennt {
            let fremd = try await klient.anfrage("PUT", "/geraete/\(e.geraetId)/zustand", json: zustand, token: t)
            problem(fremd, 403, "recht_fehlt", "Zustand mit fremdem Token")
        }
        k.beobachtet += beob.ereignisse
    }

    func s31() async throws {
        let t = try token()
        let mitId = k.beobachtet.filter { $0.id != nil }
        guard mitId.count >= 2, let erste = mitId.first?.id else {
            throw Ueberspringen(grund: "weniger als zwei Ereignisse mit id beobachtet (S28 bis S30)")
        }
        let erwartet = mitId.dropFirst().compactMap(\.id)
        let s = try await klient.oeffne("/ereignisse", token: t, kopf: ["Last-Event-ID": erste])
        defer { s.schliesse() }
        guard pruefe(s.status == 200, "GET /ereignisse mit Last-Event-ID: Status \(s.status)") else { return }
        await s.warte(Self.zustellung) { x in erwartet.allSatisfy { id in x.contains { $0.id == id } } }
        let ids = s.ereignisse.compactMap(\.id)
        pruefe(!s.ereignisse.contains { $0.typ == "strom.luecke" }, "strom.luecke, obwohl \(erste) erst Sekunden alt ist")
        let fehlt = erwartet.filter { !ids.contains($0) }
        pruefe(fehlt.isEmpty, "nach Last-Event-ID \(erste) fehlen \(fehlt.joined(separator: ", "))")
        pruefe(!ids.contains(erste), "Ereignis \(erste) kam noch einmal")
        let stellen = erwartet.compactMap { ids.firstIndex(of: $0) }
        pruefe(stellen == stellen.sorted(), "nachgelieferte Ereignisse nicht in der Reihenfolge des Stroms")
        let zahlen = ids.compactMap { Int($0) }
        if zahlen.count == ids.count { pruefe(zahlen == zahlen.sorted() && Set(zahlen).count == zahlen.count, "id nicht streng steigend: \(ids)") }
    }

    func s32() async throws {
        let t = try token()
        let s = try await klient.oeffne("/ereignisse", token: t, kopf: ["Last-Event-ID": "pruefen-unbekannt-\(Int.random(in: 1000...9999))"])
        defer { s.schliesse() }
        guard pruefe(s.status == 200, "GET /ereignisse mit unbekannter Last-Event-ID: Status \(s.status)") else { return }
        await s.warte(Self.zustellung) { !$0.isEmpty }
        let erstes = s.ereignisse.first
        pruefe(erstes?.typ == "strom.luecke", "erstes Ereignis \(erstes?.typ ?? "keins in \(Int(Self.zustellung)) s") statt strom.luecke")
        if let e = erstes, e.typ == "strom.luecke" {
            pruefe(e.ereignis?.typ == .stromLuecke, "strom.luecke: data ist kein Ereignis mit typ strom.luecke")
        }
    }

    func s33() async throws {
        let t = try token()
        guard let erste = k.beobachtet.first(where: { $0.id != nil })?.id,
              k.beobachtet.contains(where: { $0.typ == "wiedergabe.zustand" }) else {
            throw Ueberspringen(grund: "kein wiedergabe.zustand beobachtet (S30)")
        }
        let s = try await klient.oeffne("/ereignisse?typen=wiedergabe.", token: t, kopf: ["Last-Event-ID": erste])
        defer { s.schliesse() }
        guard pruefe(s.status == 200, "GET /ereignisse?typen=wiedergabe.: Status \(s.status)") else { return }
        await s.warte(Self.zustellung) { $0.contains { $0.typ == "wiedergabe.zustand" } }
        let typen = s.ereignisse.compactMap(\.typ)
        pruefe(typen.contains("wiedergabe.zustand"), "wiedergabe.zustand fehlt trotz typen=wiedergabe.")
        let fremd = Set(typen.filter { !$0.hasPrefix("wiedergabe.") && $0 != "strom.luecke" })
        pruefe(fremd.isEmpty, "trotz typen=wiedergabe. auch \(fremd.sorted().joined(separator: ", "))")
    }

    // MARK: Stufe C

    func s34() async throws {
        let t = try token()
        let a = try await klient.anfrage("GET", "/pruefen", token: t)
        if a.status == 404 { throw Abbruch(grund: "GET /pruefen fehlt (404)") }
        guard pruefe(a.status == 200, "GET /pruefen: Status \(a.status) statt 200") else { return }
        json(a, "GET /pruefen")
        let l = try dekodiere(Pruefliste.self, a, "GET /pruefen")
        k.pruefliste = l
        let status = l.eintraege.map(\.titel.status)
        pruefe(status.allSatisfy { $0 == .offen || $0 == .vorschlag }, "Pruefliste enthaelt \(Set(status.map(\.rawValue)).sorted())")
        if let v = status.firstIndex(of: .vorschlag) { pruefe(!status[v...].contains(.offen), "offen nach vorschlag einsortiert") }
        pruefe(l.eintraege.allSatisfy { !$0.grund.isEmpty }, "Eintrag ohne grund")
        if let j = l.jeStatus { pruefe(l.gesamt == (j.offen ?? 0) + (j.vorschlag ?? 0), "gesamt \(l.gesamt), je_status \(j.offen ?? 0) + \(j.vorschlag ?? 0)") }

        let v = try await klient.anfrage("GET", "/pruefen?status=vorschlag", token: t)
        if pruefe(v.status == 200, "GET /pruefen?status=vorschlag: Status \(v.status)") {
            let lv = try dekodiere(Pruefliste.self, v, "GET /pruefen?status=vorschlag")
            pruefe(lv.eintraege.allSatisfy { $0.titel.status == .vorschlag }, "status=vorschlag liefert auch anderes")
        }
        var ids: [String] = [], nach: String?, limit = 1
        for seite in 0..<Self.hoechstSeiten {
            let pfad = "/pruefen?limit=\(limit)" + (nach.map { "&nach=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0)" } ?? "")
            let s = try await klient.anfrage("GET", pfad, token: t)
            guard pruefe(s.status == 200, "\(pfad): Status \(s.status)") else { return }
            let x = try dekodiere(Pruefliste.self, s, "GET /pruefen?limit=\(limit)")
            pruefe(x.eintraege.count <= limit, "\(pfad): \(x.eintraege.count) Eintraege")
            ids += x.eintraege.map(\.titel.id)
            guard let w = x.weiter else { break }
            if seite == Self.hoechstSeiten - 1 { meldungen.append("nach \(Self.hoechstSeiten) Seiten noch weiter") }
            nach = w
            limit = Self.seitengroesse(l.gesamt)
        }
        pruefe(Set(ids).count == ids.count, "Eintraege doppelt ueber die Seiten")
        pruefe(ids.count == l.gesamt, "\(ids.count) Eintraege ueber alle Seiten, gesamt sagt \(l.gesamt)")
    }

    func identitaet(_ id: String, _ t: String) async throws -> (Identitaet, String?) {
        let a = try await klient.anfrage("GET", "/titel/\(id)/identitaet", token: t)
        guard a.status == 200 else { throw Abbruch(grund: "GET /titel/\(id)/identitaet: Status \(a.status)") }
        return (try dekodiere(Identitaet.self, a, "GET /titel/{id}/identitaet"), a.kopfzeile("etag"))
    }

    func s35() async throws {
        let t = try token(), titel = try await ersterTitel()
        let a = try await klient.anfrage("GET", "/titel/\(titel)/identitaet", token: t)
        if a.status == 404, Self.pfadFehlt(a) { throw Abbruch(grund: "GET /titel/{id}/identitaet fehlt (404)") }
        guard pruefe(a.status == 200, "GET /titel/\(titel)/identitaet: Status \(a.status) statt 200") else { return }
        json(a, "GET /titel/{id}/identitaet")
        _ = try dekodiere(Identitaet.self, a, "GET /titel/{id}/identitaet")
        let etag = a.kopfzeile("etag")
        pruefe(etag != nil, "ETag fehlt (noetig fuer If-Match)")
        if let etag { pruefe(!etag.hasPrefix("W/"), "ETag \(etag) ist schwach; If-Match braucht einen starken") }
        let b = try await klient.anfrage("GET", "/titel/tit-gibtesnicht/identitaet", token: t)
        problem(b, 404, "nicht_gefunden", "unbekannter Titel")
    }

    static func pfadFehlt(_ a: Antwort) -> Bool {
        (try? Protokoll.decoder.decode(Fehler.self, from: a.daten))?.detail?.contains("Pfad") ?? true
    }

    static func jahr(_ j: Int?) -> String { j.map(String.init) ?? "null" }

    func s36() async throws {
        let t = try token()
        // ein ungesperrter Titel, am liebsten aus der Pruefliste
        let kandidaten = (k.pruefliste?.eintraege.map(\.titel.id) ?? []) + (try await alleTitel()).filter { $0.status != .bestaetigt }.map(\.id)
        var gefunden: (String, Identitaet, String)?
        for id in kandidaten.prefix(10) {
            let (i, e) = try await identitaet(id, t)
            if !i.gesperrt, let e { gefunden = (id, i, e); break }
        }
        guard let (id, i0, etag0) = gefunden else { throw Ueberspringen(grund: "kein ungesperrter Titel mit ETag") }
        let neu = (i0.jahr ?? 1999) + 1
        let pfad = "/titel/\(id)/identitaet"
        let a = try await klient.anfrage("PUT", pfad, kopf: ["If-Match": etag0], json: Data("{\"jahr\": \(neu)}".utf8), token: t)
        if a.status == 403 { throw Ueberspringen(grund: "Token ohne Recht pflegen (Stufe C braucht --token mit pflegen)") }
        guard pruefe(a.status == 200, "PUT \(pfad) mit passendem If-Match: Status \(a.status) statt 200") else { return }
        let i1 = try dekodiere(Identitaet.self, a, "PUT identitaet")
        pruefe(i1.jahr == neu, "jahr nach PUT \(Self.jahr(i1.jahr)) statt \(neu)")
        let etag1 = a.kopfzeile("etag")
        pruefe(etag1 != nil && etag1 != etag0, "ETag nach der Aenderung \(etag1 ?? "fehlt") (vorher \(etag0))")
        let (_, gelesen) = try await identitaet(id, t)
        if let etag1 { pruefe(gelesen == etag1, "GET danach liefert ETag \(gelesen ?? "-") statt \(etag1)") }

        let alt = try await klient.anfrage("PUT", pfad, kopf: ["If-Match": etag0], json: Data("{\"jahr\": \(neu + 1)}".utf8), token: t)
        problem(alt, 412, "etag_veraltet", "PUT mit veraltetem ETag")
        if alt.status == 412, (try? Protokoll.decoder.decode(Fehler.self, from: alt.daten))?.aktuell == nil {
            k.hinweise.append("S36: 412 ohne aktuell (Client muss neu laden statt die Aenderung zu zeigen).")
        }

        // wiederherstellen
        let zurueck = Data("{\"jahr\": \(Self.jahr(i0.jahr)), \"status\": \"\(i0.status.rawValue)\"}".utf8)
        let w = try await klient.anfrage("PUT", pfad, kopf: etag1.map { ["If-Match": $0] } ?? [:], json: zurueck, token: t)
        let (i2, _) = try await identitaet(id, t)
        if w.status == 200, i2.jahr == i0.jahr, i2.status == i0.status {
            k.hinweise.append("S36 hat \(id) geaendert (jahr \(Self.jahr(i0.jahr)) -> \(neu)) und wiederhergestellt.")
        } else {
            meldungen.append("Wiederherstellen von \(id) gescheitert (Status \(w.status), jahr \(Self.jahr(i2.jahr)), status \(i2.status.rawValue)); bitte am Server pruefen")
        }
    }

    func s37() async throws {
        let t = try token()
        var gefunden: (String, Identitaet, String?)?
        // Bestaetigte Titel ueber den Filter der Liste: die erste Seite allein reicht nicht, wenn der gesperrte Titel
        // weiter hinten steht (am Pi nach 12 neuen Folgen, Lauf 63). Ohne Filter am Server bleibt die erste Seite.
        var bestaetigt = try await alleTitel().filter { $0.status == .bestaetigt }
        let f = try await klient.anfrage("GET", "/titel?status=bestaetigt&limit=100", token: t)
        if f.status == 200, let s = try? Protokoll.decoder.decode(Suchergebnis.self, from: f.daten) {
            bestaetigt += s.eintraege.filter { x in x.status == .bestaetigt && !bestaetigt.contains { $0.id == x.id } }
        }
        for x in bestaetigt {
            let (i, e) = try await identitaet(x.id, t)
            if i.gesperrt { gefunden = (x.id, i, e); break }
        }
        guard let (id, i0, etag0) = gefunden else { throw Ueberspringen(grund: "kein gesperrter Titel im Katalog") }
        let a = try await klient.anfrage("PUT", "/titel/\(id)/identitaet", kopf: etag0.map { ["If-Match": $0] } ?? [:],
                                         json: Data("{\"jahr\": \((i0.jahr ?? 2000) + 1)}".utf8), token: t)
        if a.status == 403 { throw Ueberspringen(grund: "Token ohne Recht pflegen (Stufe C braucht --token mit pflegen)") }
        problem(a, 409, "titel_gesperrt", "Aenderung am gesperrten Titel \(id) ohne gesperrt false")
        let (i1, etag1) = try await identitaet(id, t)
        pruefe(i1.jahr == i0.jahr && i1.gesperrt, "gesperrter Titel \(id) trotzdem geaendert")
        pruefe(etag1 == etag0, "ETag von \(id) hat sich trotz 409 geaendert")
    }
}

extension Pruefung {
    public static func zerlegeFuerTest(_ zeilen: [String]) -> [SSEEreignis] { Ereignisstrom.zerlege(zeilen) }
}
