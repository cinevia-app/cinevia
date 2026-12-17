import FilmhortProtokoll
import Foundation

extension Pruefung {
    /// S74 (Server-Sitzung 42, Auftrag 36 Punkt 2): Aktualisierung und Neustart mit Ruecksicht auf Zuschauer
    /// (Erweiterung `neustart_ankuendigung`).
    ///
    /// Immer, nur lesend (auch am Pi): `trotz_stream` mit falschem Typ gibt `400`, mit einer nicht angebotenen
    /// Fassung `409 keine_aktualisierung` ohne Lauf; `GET /aktualisierung` ist in sich stimmig (`warten` nur mit
    /// `wartet_bis` hoechstens zehn Minuten voraus, `stream_laeuft` nur als Grund eines gescheiterten Laufs mit
    /// weiter angebotener Fassung); der Ereignisstrom mit `typen=server.` oeffnet sich und liefert nur `server.*`.
    ///
    /// Mit `--neustart-probe` (nur gegen einen Wegwerf-Server mit angebotener Fassung, `scripts/freigabe-probe.sh`;
    /// spielt wirklich ein): waehrend ein Stream laeuft `202` und `schritt: warten` mit `wartet_bis`, ein zweiter
    /// Versuch `409 aktualisierung_laeuft`; nach der Frist `fehlgeschlagen` mit `grund: stream_laeuft`, die Fassung
    /// bleibt angeboten; noch ein Versuch `409 stream_laeuft`; mit `trotz_stream` kommt `server.neustart_angekuendigt`
    /// (`sekunden`, `um`, `grund`, `version`) bei einem Strom mit `typen=server.` an, `neustart_um` im Stand nennt
    /// dieselbe Zeit, der Server bleibt bis dahin erreichbar und meldet danach die neue Fassung mit `fertig`.
    func s74() async throws {
        let auskunft = try dekodiere(ServerAuskunft.self, try await klient.anfrage("GET", "/server"), "GET /server")
        guard auskunft.erweiterungen.contains(.neustartAnkuendigung) else {
            throw Ueberspringen(grund: "erweiterungen nennt neustart_ankuendigung nicht (Server aelter als Server-Sitzung 42)")
        }
        let t = try token()
        let ich = try dekodiere(Ich.self, try await klient.anfrage("GET", "/ich", token: t), "GET /ich")
        let einspielen = "/aktualisierung/einspielen"
        func stand() async throws -> Aktualisierung {
            try dekodiere(Aktualisierung.self, try await klient.anfrage("GET", "/aktualisierung", token: t), "GET /aktualisierung")
        }
        func post(_ json: String) async throws -> Antwort { try await klient.anfrage("POST", einspielen, json: Data(json.utf8), token: t) }

        // 1. Ereignisstrom mit dem Filter server.: oeffnet sich, liefert nur server.*
        let strom = try await klient.oeffne("/ereignisse?typen=server.", token: t)
        defer { strom.schliesse() }
        guard pruefe(strom.status == 200, "GET /ereignisse?typen=server.: Status \(strom.status) statt 200") else { return }
        pruefe(strom.inhaltstyp == "text/event-stream", "GET /ereignisse?typen=server.: Content-Type \(strom.inhaltstyp)")
        func pruefeStrom() {
            for e in strom.ereignisse {
                guard let typ = e.typ else { continue }
                pruefe(typ.hasPrefix("server.") || typ == "strom.luecke", "Ereignisstrom typen=server.: liefert \(typ)")
                guard typ == Ereignistyp.serverNeustartAngekuendigt.rawValue else { continue }
                if let d = e.ereignis?.daten, let a = try? Protokoll.decoder.decode(NeustartAnkuendigung.self, from: Self.kodiere(JSONWert.objekt(d))) {
                    pruefe(a.sekunden >= 0 && !a.grund.isEmpty && Self.zeit(a.um) != nil, "server.neustart_angekuendigt: sekunden \(a.sekunden), um \(a.um), grund \(a.grund)")
                } else {
                    pruefe(false, "server.neustart_angekuendigt: daten passen nicht zum Schema NeustartAnkuendigung (\(e.daten.prefix(160)))")
                }
            }
        }

        guard ich.rechte.contains(.verwalten) else {
            problem(try await post(#"{"version":"0.0.0-pruefung","trotz_stream":true}"#), 403, "recht_fehlt", "POST \(einspielen) ohne verwalten")
            await strom.warte(1) { _ in false }
            pruefeStrom()
            k.hinweise.append("S74: Token ohne verwalten, nur Ereignisstrom und 403 geprueft")
            return
        }

        // 2. trotz_stream: falscher Typ 400; nicht angebotene Fassung 409, ohne einen Lauf zu beginnen
        let vorher = try await stand()
        problem(try await post(#"{"version":"0.0.0-pruefung","trotz_stream":"ja"}"#), 400, "ungueltige_anfrage", "POST \(einspielen) mit trotz_stream als Text")
        let fremd = try await post(#"{"version":"0.0.0-pruefung","trotz_stream":true}"#)
        problem(fremd, 409, vorher.zustand == .laeuft ? "aktualisierung_laeuft" : "keine_aktualisierung", "POST \(einspielen) mit trotz_stream und nicht angebotener Fassung")
        pruefe(fremd.status != 202, "POST \(einspielen) mit 0.0.0-pruefung und trotz_stream hat einen Lauf begonnen")

        // 3. Stand in sich stimmig
        let a = try await stand()
        pruefeStand(a, "GET /aktualisierung")
        await strom.warte(1) { _ in false }
        pruefeStrom()

        guard einstellungen.neustartProbe else {
            k.hinweise.append("S74: nur lesend (ohne --neustart-probe): trotz_stream 400/409 ohne Lauf, Strom typen=server. offen"
                              + ", zustand \(a.zustand.rawValue)\(a.schritt.map { "/" + $0 } ?? "")\(a.grund.map { ", grund " + $0.rawValue } ?? ""), weg \(a.weg.rawValue)")
            return
        }

        // ---- ab hier wird wirklich eingespielt (nur Wegwerf-Server) ----
        guard let ziel = a.verfuegbar?.version, a.zustand == .verfuegbar || a.zustand == .fehlgeschlagen else {
            throw Abbruch(grund: "--neustart-probe braucht eine angebotene Fassung (zustand \(a.zustand.rawValue), verfuegbar \(a.verfuegbar?.version ?? "-"))")
        }
        guard a.weg == .automatisch || a.weg == .selbst else { throw Abbruch(grund: "--neustart-probe: Weg \(a.weg.rawValue) fuehrt zu keinem Neustart") }
        let alt = a.version
        // Datei fuer den Zuschauer: --datei, sonst die erste Fassung des ersten Titels (S74 laeuft hier meist allein)
        var gefunden = einstellungen.datei ?? k.dateiId
        if gefunden == nil {
            let liste = try dekodiere(Liste<TitelKurz>.self, try await klient.anfrage("GET", "/titel?limit=1", token: t), "GET /titel")
            if let erster = liste.eintraege.first {
                gefunden = try dekodiere(Titel.self, try await klient.anfrage("GET", "/titel/\(erster.id)", token: t), "GET /titel/{id}").fassungen.first?.id
            }
        }
        guard let datei = gefunden else { throw Abbruch(grund: "--neustart-probe braucht eine Datei zum Abspielen (kein Titel im Katalog, --datei fehlt)") }

        // Ein Zuschauer: alle zwei Sekunden ein Stueck des Streams, bis zum Ende des Punkts
        let zuschauerKlient = self.klient
        let zuschauer = Task {
            while !Task.isCancelled {
                _ = try? await zuschauerKlient.anfrage("GET", "/dateien/\(datei)/stream", kopf: ["Range": "bytes=0-1"], token: t)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        defer { zuschauer.cancel() }
        try await Task.sleep(for: .milliseconds(500))
        let last = try dekodiere(ServerAuskunft.self, try await klient.anfrage("GET", "/server"), "GET /server").last
        pruefe(last?.streamLaeuft == true, "GET /server: last.stream_laeuft \(last?.streamLaeuft.map(String.init) ?? "fehlt") waehrend eines Streams")

        // 4. ohne trotz_stream: angenommen, wartet
        let erste = try await post(#"{"version":"\#(ziel)"}"#)
        guard pruefe(erste.status == 202, "POST \(einspielen) waehrend eines Streams: Status \(erste.status) statt 202") else { return }
        func warte(_ sekunden: Double, _ bis: (Aktualisierung) -> Bool) async throws -> Aktualisierung {
            let schluss = Date().addingTimeInterval(sekunden)
            var s = try await stand()
            while !bis(s), Date() < schluss { try await Task.sleep(for: .milliseconds(250)); s = try await stand() }
            return s
        }
        let wartend = try await warte(60) { $0.schritt == "warten" || $0.zustand != .laeuft }
        guard pruefe(wartend.zustand == .laeuft && wartend.schritt == "warten", "waehrend eines Streams: zustand \(wartend.zustand.rawValue), schritt \(wartend.schritt ?? "-") statt laeuft/warten") else { return }
        pruefeStand(wartend, "GET /aktualisierung im Warten")
        problem(try await post(#"{"version":"\#(ziel)"}"#), 409, "aktualisierung_laeuft", "POST \(einspielen) waehrend des Wartens")
        let frist = max(5, (wartend.wartetBis.flatMap(Self.zeit)?.timeIntervalSinceNow ?? 600) + 30)
        guard frist <= 180 else {
            throw Abbruch(grund: "wartet_bis liegt \(Int(frist - 30)) s voraus: --neustart-probe nur gegen einen Probe-Bau mit kurzer Frist (FILMHORT_PROBE_WARTEN)")
        }

        // 5. nach der Frist: nicht eingespielt, Fassung bleibt angeboten; noch ein Versuch wartet nicht erneut
        let aus = try await warte(frist) { $0.zustand != .laeuft }
        guard pruefe(aus.zustand == .fehlgeschlagen && aus.grund == .streamLaeuft, "nach der Wartezeit: zustand \(aus.zustand.rawValue), grund \(aus.grund?.rawValue ?? "-") statt fehlgeschlagen/stream_laeuft") else { return }
        pruefe(aus.verfuegbar?.version == ziel && aus.wartetBis == nil && aus.version == alt, "nach der Wartezeit: verfuegbar \(aus.verfuegbar?.version ?? "-"), wartet_bis \(aus.wartetBis ?? "-"), version \(aus.version)")
        let abgelehnt = try await post(#"{"version":"\#(ziel)"}"#)
        problem(abgelehnt, 409, "stream_laeuft", "POST \(einspielen) nach vergeblichem Warten, Stream laeuft noch")
        if let f = try? Protokoll.decoder.decode(Fehler.self, from: abgelehnt.daten) {
            pruefe(f.detailCode == "stream_laeuft", "409 stream_laeuft: detail_code \(f.detailCode ?? "fehlt")")
        }
        pruefe(!strom.ereignisse.contains { $0.typ == Ereignistyp.serverNeustartAngekuendigt.rawValue }, "Neustart angekuendigt, obwohl nichts eingespielt wurde")

        // 6. trotz_stream: Ankuendigung an den Strom, Neustart nicht vor der genannten Zeit, danach die neue Fassung
        let trotz = try await post(#"{"version":"\#(ziel)","trotz_stream":true}"#)
        guard pruefe(trotz.status == 202, "POST \(einspielen) mit trotz_stream: Status \(trotz.status) statt 202") else { return }
        let gekommen = await strom.warte(90) { $0.contains { $0.typ == Ereignistyp.serverNeustartAngekuendigt.rawValue } }
        guard pruefe(gekommen, "kein server.neustart_angekuendigt im Strom typen=server. binnen 90 s nach trotz_stream") else { return }
        let empfangen = Date()
        pruefeStrom()
        guard let e = strom.ereignisse.first(where: { $0.typ == Ereignistyp.serverNeustartAngekuendigt.rawValue }), let d = e.ereignis?.daten,
              let an = try? Protokoll.decoder.decode(NeustartAnkuendigung.self, from: Self.kodiere(JSONWert.objekt(d))), let um = Self.zeit(an.um) else { return }
        pruefe(an.sekunden >= 1 && an.grund == "aktualisierung" && an.version == ziel, "Ankuendigung: sekunden \(an.sekunden), grund \(an.grund), version \(an.version ?? "-") (erwartet \(ziel))")
        pruefe(abs(um.timeIntervalSince(empfangen) - Double(an.sekunden)) <= 5, "Ankuendigung: um \(an.um) passt nicht zu sekunden \(an.sekunden) ab jetzt")
        if let s = try? await stand(), s.zustand == .laeuft {
            pruefe(s.neustartUm == an.um, "GET /aktualisierung nach der Ankuendigung: neustart_um \(s.neustartUm ?? "fehlt"), Ereignis nennt \(an.um)")
            pruefe(s.version == alt, "vor dem Neustart laeuft schon \(s.version)")
        }
        // bis kurz vor `um` antwortet noch die alte Fassung
        var frueh: String?
        while Date() < um.addingTimeInterval(-1.5) {
            if let r = try? await klient.anfrage("GET", "/server"), r.status == 200, let x = try? Protokoll.decoder.decode(ServerAuskunft.self, from: r.daten) {
                if x.software?.version != alt { frueh = "meldet \(x.software?.version ?? "-")"; break }
            } else { frueh = "antwortet nicht"; break }
            try await Task.sleep(for: .milliseconds(300))
        }
        pruefe(frueh == nil, "vor der angekuendigten Zeit (\(an.um)): Server \(frueh ?? "")")
        // danach: neue Fassung, fertig
        let schluss = um.addingTimeInterval(120)
        var neu: String?
        while Date() < schluss {
            if let r = try? await klient.anfrage("GET", "/server"), r.status == 200,
               let v = (try? Protokoll.decoder.decode(ServerAuskunft.self, from: r.daten))?.software?.version, v != alt { neu = v; break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard pruefe(neu == ziel, "nach dem Neustart: Server meldet \(neu ?? "nichts Neues (binnen 120 s)") statt \(ziel)") else { return }
        let ende = try await warte(30) { $0.zustand == .fertig }
        pruefe(ende.zustand == .fertig && ende.version == ziel && ende.neustartUm == nil && ende.wartetBis == nil,
               "nach dem Neustart: zustand \(ende.zustand.rawValue), version \(ende.version), neustart_um \(ende.neustartUm ?? "-")")
        k.hinweise.append("S74: \(alt) -> \(ziel) (\(a.weg.rawValue)); gewartet bis \(wartend.wartetBis ?? "-"), dann stream_laeuft und 409; trotz_stream: Ankuendigung \(an.sekunden) s, Neustart nicht vor \(an.um), danach \(ziel) fertig")
    }

    /// `warten` nur mit `wartet_bis` hoechstens zehn Minuten voraus; `stream_laeuft` nur nach einem gescheiterten Lauf.
    func pruefeStand(_ a: Aktualisierung, _ was: String) {
        if a.schritt == "warten" {
            pruefe(a.zustand == .laeuft, "\(was): schritt warten bei zustand \(a.zustand.rawValue)")
            if let bis = a.wartetBis.flatMap(Self.zeit) {
                pruefe(bis.timeIntervalSinceNow <= 605, "\(was): wartet_bis \(a.wartetBis ?? "") liegt mehr als zehn Minuten voraus")
            } else {
                pruefe(false, "\(was): schritt warten ohne lesbares wartet_bis (\(a.wartetBis ?? "fehlt"))")
            }
        } else {
            pruefe(a.wartetBis == nil, "\(was): wartet_bis \(a.wartetBis ?? "") ohne schritt warten (schritt \(a.schritt ?? "-"))")
        }
        if a.schritt == "ankuendigung" { pruefe(a.neustartUm.flatMap(Self.zeit) != nil, "\(was): schritt ankuendigung ohne lesbares neustart_um") }
        if a.zustand != .laeuft { pruefe(a.neustartUm == nil, "\(was): neustart_um \(a.neustartUm ?? "") bei zustand \(a.zustand.rawValue)") }
        if a.grund == .streamLaeuft {
            pruefe(a.zustand == .fehlgeschlagen && a.verfuegbar != nil, "\(was): grund stream_laeuft bei zustand \(a.zustand.rawValue), verfuegbar \(a.verfuegbar?.version ?? "fehlt")")
        }
    }

    static func zeit(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: iso) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: iso)
    }
}
