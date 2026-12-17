import FilmhortProtokoll
import NIOCore
import NIOHTTP1
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// Auftraege fuer den Umwandler und der Ereignisstrom (Tags `auftraege`, `ereignisse`).
extension AnfrageHandler {
    func auftragNummer(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = Zugang.nummer(id, praefix: "auf-") else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)]))
            return nil
        }
        return n
    }

    /// Fehler aus dem Katalog als Antwort.
    func auftragsfehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ f: Error, id: String? = nil) {
        switch f as? AuftragsFehler {
        case .nichtGefunden?: fehler(context, k, .notFound, "nicht_gefunden", Meldung("auftrag_unbekannt", ["auftrag_id": .text(id ?? "")]))
        case let .ungueltig(feld, meldung)?: ungueltig(context, k, feld, meldung)
        // `auftrag_neu_vergeben` (Server-Sitzung 52): mangels Empfangsbestaetigung entzogen, der Umwandler hoert auf
        case let .nichtZugeteilt(m)?: fehler(context, k, .conflict, m.code == "auftrag_neu_vergeben" ? m.code : "auftrag_nicht_zugeteilt", m)
        case let .schonBeendet(a)?: fehler(context, k, .conflict, "auftrag_beendet", Meldung("auftrag_schon_beendet", ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue)]))
        case let .nichtWiederholbar(a)?: fehler(context, k, .conflict, "auftrag_nicht_wiederholbar", Meldung("auftrag_nicht_wiederholbar", ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue)]))
        case nil:
            dienste.logger.error("\(k.method.rawValue) \(k.uri): \(f)")
            fehler(context, k, .internalServerError, "intern", Meldung("intern"))
        }
    }

    /// Wie `imPool`, aber Fehler des Katalogs werden zu 400/404/409.
    func auftragImPool<T: Sendable>(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, id: String? = nil,
                                    _ arbeit: @escaping @Sendable () throws -> T, _ weiter: @escaping (T) -> Void) {
        dienste.pool.runIfActive(eventLoop: context.eventLoop, arbeit).assumeIsolated().whenComplete { e in
            switch e {
            case let .success(w): weiter(w)
            case let .failure(f): self.auftragsfehler(context, k, f, id: id)
            }
        }
    }

    func auftragAnlegen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        guard var a = lies(AuftragAnlage.self, context, k, inhalt) else { return }
        // protokoll-3 nennt `ziel.bildrate` und `ziel.spuren`; der Server fuehrt sie als `parameter.*`.
        if let z = (try? JSON.dekodieren(ZielZusatz.self, inhalt))?.ziel {
            var p = a.parameter ?? [:]
            if let b = z.bildrate, p["bildrate"] == nil { p["bildrate"] = .zahl(b) }
            if let l = z.spuren, p["spuren"] == nil { p["spuren"] = .liste(l.map { .ganz($0) }) }
            a.parameter = p.isEmpty ? nil : p
        }
        let katalog = dienste.katalog
        let anlage = a
        let pool = dienste.pool
        // video_umwandeln liest vorher den DVD-Titel (Abbild oeffnen, ausserhalb der Sperre)
        let p = context.eventLoop.makePromise(of: (Auftrag, Bool).self)
        p.completeWithTask {
            let v = try await katalog.auftragVorbereiten(anlage)
            return try await pool.runIfActive { try katalog.auftragAnlegen(v, jetzt: Posix.jetzt) }
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            guard case let .success((a, neu)) = e else {
                if case let .failure(f) = e { self.auftragsfehler(context, k, f) }
                return
            }
            if neu { self.dienste.logger.notice("Auftrag \(a.id): \(a.art) fuer \(a.dateiId ?? "?") angelegt") }
            var h = HTTPHeaders()
            h.add(name: "location", value: "/api/\(Produkt.apiVersion)/auftraege/\(a.id)")
            self.json(context, k, neu ? .created : .ok, JSON.kodieren(a), kopf: h)
        }
    }

    /// `POST /auftraege/stapel`: je Titel aus `titel_ids` oder je Folge von `serie_id` (und `staffel`) ein
    /// Auftrag wie mit `POST /auftraege`; Titel ohne passende Fassung stehen in `abgelehnt`.
    func auftragsStapel(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        guard let s = lies(AuftragsStapel.self, context, k, inhalt) else { return }
        let liste = s.titelIds ?? []
        guard liste.isEmpty != (s.serieId == nil) else { return ungueltig(context, k, "titel_ids", Meldung("stapel_titel_oder_serie")) }
        if s.staffel != nil, s.serieId == nil { return ungueltig(context, k, "staffel", Meldung("staffel_ohne_serie")) }
        guard liste.count <= Katalog.stapelHoechstens else {
            return ungueltig(context, k, "titel_ids", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(Katalog.stapelHoechstens)]))
        }
        let katalog = dienste.katalog, pool = dienste.pool, logger = dienste.logger
        let p = context.eventLoop.makePromise(of: StapelErgebnis?.self)
        p.completeWithTask {
            var titel = liste
            if let serie = s.serieId {
                guard let f = try await pool.runIfActive({
                    try katalog.serienFolgen(serie, staffel: s.staffel, limit: Katalog.stapelHoechstens, ab: 0, erreichbar: katalog.erreichbarkeit())
                }) else { return nil }
                titel = f.eintraege.map(\.id)
            }
            return try await katalog.stapelAnlegen(s, titel: titel, jetzt: Posix.jetzt)
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(r?):
                logger.notice("Stapel \(s.art): \(r.neu) Auftraege angelegt, \(r.eintraege.count - r.neu) schon offen, \(r.abgelehnt.count) abgelehnt")
                self.json(context, k, r.neu > 0 ? .created : .ok, JSON.kodieren(r))
            case .success(nil):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("serie_unbekannt", ["serie_id": .text(s.serieId ?? "")]))
            case let .failure(f): self.auftragsfehler(context, k, f)
            }
        }
    }

    /// `POST /auftraege/einreihen`: `video_umwandeln` fuer alle DVD-Titel mit `umwandlung: moeglich`, Filme
    /// zuerst, dann Serien staffelweise, hoechstens `grenze`; `?probe=1` zaehlt nur. Koerper darf fehlen.
    func einreihen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        var e = Einreihen()
        if !inhalt.isEmpty { guard let x = lies(Einreihen.self, context, k, inhalt) else { return }; e = x }
        let q = Abfrage(k.uri)
        if let p = q.erster("probe") {
            guard ["1", "0", "true", "false"].contains(p) else { return ungueltig(context, k, "probe", Meldung("eins_von", ["werte": .liste([.text("1"), .text("0")])])) }
            e.probe = p == "1" || p == "true"
        }
        if let g = e.grenze, !(1...Einreihen.grenzeHoechstens).contains(g) {
            return ungueltig(context, k, "grenze", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(Einreihen.grenzeHoechstens)]))
        }
        let katalog = dienste.katalog, logger = dienste.logger, eingabe = e
        let p = context.eventLoop.makePromise(of: Einreihung.self)
        let beginn = ContinuousClock.now
        p.completeWithTask { try await katalog.einreihen(eingabe, jetzt: Posix.jetzt) }
        p.futureResult.assumeIsolated().whenComplete { r in
            switch r {
            case let .success(x):
                let ms = (ContinuousClock.now - beginn).components
                if !x.probe { logger.notice("Einreihen: \(x.meldung) (\(ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000) ms)") }
                self.json(context, k, !x.probe && x.neu > 0 ? .created : .ok, JSON.kodieren(x))
            case let .failure(f): self.auftragsfehler(context, k, f)
            }
        }
    }

    func auftraegeAuflisten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q) else { return }
        let status = q.alle("status").map(AuftragStatus.init(rawValue:))
        let art = q.erster("art").map(AuftragArt.init(rawValue:))
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.auftraege(status: status, art: art, limit: limit, ab: ab, jetzt: Posix.jetzt) }) { l in
            self.json(context, k, .ok, JSON.kodieren(l))
        }
    }

    func auftragLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = auftragNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.auftrag(n) }) { a in
            guard let a else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("auftrag_unbekannt", ["auftrag_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(a))
        }
    }

    func auftragAbbrechen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = auftragNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        auftragImPool(context, k, id: id, { try katalog.auftragAbbrechen(n, jetzt: Posix.jetzt) }) { a in
            self.dienste.logger.notice("Auftrag \(a.id) abgebrochen")
            self.json(context, k, .ok, JSON.kodieren(a))
        }
    }

    /// `POST /auftraege/{id}/wiederholen`: die Anlage eines Auftrags mit `fehler` oder `abgebrochen` neu
    /// anlegen, wie mit `POST /auftraege` (`video_umwandeln` liest den DVD-Titel neu). `201` mit dem neuen
    /// Auftrag, `200` wenn ein gleicher Auftrag schon offen ist, `409` bei `wartet`, `laeuft` oder `fertig`.
    func auftragWiederholen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = auftragNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        let pool = dienste.pool
        let p = context.eventLoop.makePromise(of: (Auftrag, Bool).self)
        p.completeWithTask {
            let alt = try await pool.runIfActive { try katalog.auftragZumWiederholen(n) }
            let v = try await katalog.auftragVorbereiten(alt.anlage)
            return try await pool.runIfActive { try katalog.auftragAnlegen(v, jetzt: Posix.jetzt) }
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            guard case let .success((a, neu)) = e else {
                if case let .failure(f) = e { self.auftragsfehler(context, k, f, id: id) }
                return
            }
            if neu { self.dienste.logger.notice("Auftrag \(id) wiederholt als \(a.id)") }
            self.dienste.audit.schreiben("auftrag_wiederholt", von: t.id, ziel: id, neu ? "neu als \(a.id)" : "schon offen als \(a.id)")
            var h = HTTPHeaders()
            h.add(name: "location", value: "/api/\(Produkt.apiVersion)/auftraege/\(a.id)")
            self.json(context, k, neu ? .created : .ok, JSON.kodieren(a), kopf: h)
        }
    }

    /// Long Polling: jede Sekunde nachsehen, hoechstens `abholenWarten` Sekunden, dann `204`.
    func auftragAbholen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let a = lies(AuftragAbholung.self, context, k, inhalt) else { return }
        // `kann.arten` (Erweiterung des Servers): nur diese Arten; ohne Angabe alle.
        let arten = (try? JSON.dekodieren(AbholungArten.self, inhalt))?.kann?.arten
        let frist = a.frist ?? Katalog.fristStandard
        guard (30...86_400).contains(frist) else { return ungueltig(context, k, "frist", Meldung("bereich_sekunden", ["von": .ganz(30), "bis": .ganz(86400)])) }
        let katalog = dienste.katalog
        // Merken, wer abholt und was ihm fehlt (Server-Sitzung 33); ohne Arten gibt es nichts zu vergeben
        let fehlt = (a.fehlt ?? []).filter { !$0.isEmpty }.prefix(8).map { String($0.prefix(40)) }
        let kannArten = arten ?? AuftragAbholung.Kann.standardArten
        if katalog.umwandlermeldungen.melden(token: token.nummer, name: token.name, umwandler: a.umwandler, arten: kannArten,
                                             fehlt: fehlt, jetzt: Posix.jetzt) {
            if fehlt.isEmpty {
                dienste.logger.notice("Umwandler \(token.name) (\(token.id)) hat wieder alle Werkzeuge")
            } else if kannArten.isEmpty {
                dienste.logger.warning("Umwandler \(token.name) (\(token.id)) meldet: \(fehlt.joined(separator: ", ")) fehlt, er wandelt nichts um")
            } else {
                dienste.logger.info("Umwandler \(token.name) (\(token.id)) meldet: \(fehlt.joined(separator: ", ")) fehlt, er nimmt nur \(kannArten.map(\.rawValue).joined(separator: ", "))")
            }
        }
        if arten?.isEmpty == true { return antworte(context, k, .noContent, HTTPHeaders(), koerper: []) }
        let bis = Posix.jetzt + Int64(dienste.abholenWarten)
        // Vor jeder Runde nachsehen, ob der Abholer noch verbunden ist, und einen Auftrag, der waehrend der Zuteilung an
        // eine inzwischen geschlossene Verbindung ging, sofort zurueckgeben (Server-Sitzung 51): sonst haengt er nach dem
        // Ende eines Umwandlers bis zum Ablauf der Frist als `laeuft`. Ist er weg, die Verbindung schliessen.
        let logger = dienste.logger
        func versuch() {
            Self.nochVerbunden(context.channel).assumeIsolated().whenSuccess { offen in
                guard offen else { return context.close(promise: nil) }
                self.auftragImPool(context, k, {
                    try katalog.auftragAbholen(kann: a.kann, arten: arten, frist: frist, bearbeiter: token.name, token: token.nummer, jetzt: Posix.jetzt)
                }) { auftrag in
                    guard let auftrag else {
                        guard Posix.jetzt < bis else { return self.antworte(context, k, .noContent, HTTPHeaders(), koerper: []) }
                        context.eventLoop.assumeIsolated().scheduleTask(in: .seconds(1)) { versuch() }
                        return
                    }
                    Self.nochVerbunden(context.channel).assumeIsolated().whenSuccess { offen in
                        let id = auftrag.id
                        if offen {
                            let bestaetigen = a.empfangBestaetigen == true
                            logger.notice("Auftrag \(id) an \(token.name) (\(token.id)) vergeben, Frist \(frist) s\(bestaetigen ? ", Empfangsbestaetigung binnen \(Self.sekunden(katalog.empfang.frist)) s" : "")")
                            if bestaetigen, let n = Zugang.nummer(id, praefix: "auf-") { self.empfangErwarten(context.eventLoop, n, id: id, token) }
                            return self.json(context, k, .ok, JSON.kodieren(auftrag))
                        }
                        context.close(promise: nil)
                        self.dienste.pool.runIfActive(eventLoop: context.eventLoop) {
                            guard let n = Zugang.nummer(id, praefix: "auf-"), try katalog.auftragZurueckgeben(n, token: token.nummer) != nil else { return }
                            katalog.empfang.neuVergeben(.verbindungZu)
                            logger.notice("Auftrag \(id) an \(token.name) (\(token.id)) nicht vergeben, Verbindung geschlossen, wartet wieder")
                        }.whenFailure { f in logger.warning("Auftrag \(id) zurueckgeben: \(f)") }
                    }
                }
            }
        }
        versuch()
    }

    /// Empfangsbestaetigung erwarten (Server-Sitzung 52): nach `empfang.frist` Sekunden nachsehen, ob die erste Meldung
    /// kam; sonst den Auftrag sofort wieder auf `wartet` stellen (neu vergeben) und dem Token entziehen. Der Zeitgeber
    /// laeuft auf der Event-Loop der Verbindung, die Datenbank im Pool; geht er verloren (Neustart), raeumt die Nachlese in
    /// `fristenPruefen` beim naechsten Abholen auf, nach einem Neustart gilt die Frist.
    func empfangErwarten(_ el: EventLoop, _ n: Int64, id: String, _ token: Zugang.Token) {
        let katalog = dienste.katalog, logger = dienste.logger, pool = dienste.pool
        let frist = katalog.empfang.frist
        katalog.empfang.erwarten(n, token: token.nummer, jetzt: Self.uhr())
        el.scheduleTask(in: .milliseconds(Int64(frist * 1000) + 20)) {
            guard katalog.empfang.faellig(n, token: token.nummer, jetzt: Self.uhr()) else { return }
            pool.runIfActive(eventLoop: el) {
                guard try katalog.empfangNichtBestaetigt(n, token: token.nummer) != nil else { return }
                logger.notice("Auftrag \(id): \(token.name) (\(token.id)) hat den Empfang nicht in \(Self.sekunden(frist)) s bestaetigt, wartet wieder und wird neu vergeben")
            }.whenFailure { f in logger.warning("Auftrag \(id) neu vergeben: \(f)") }
        }
    }

    /// Wanduhr in Sekunden seit 1970 mit Bruchteilen (wie `Posix.jetzt`, das die Nachlese in `fristenPruefen` nimmt).
    static func uhr() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_REALTIME, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
    /// Ganze Sekunden ohne Nachkomma, sonst eine Stelle (ohne `String(format:)`, das unter Linux fehlt).
    static func sekunden(_ s: Double) -> String {
        if s == s.rounded() { return String(Int(s)) }
        let z = Int((s * 10).rounded())
        return "\(z / 10).\(abs(z % 10))"
    }

    /// Ob der Abholer eines Long Polls noch verbunden ist. Waehrend des Wartens liest die Verbindung nicht (der
    /// Pipelining-Handler haelt `read()` zurueck, bis die Antwort raus ist), also faellt das Schliessen des Clients an
    /// `isActive` nicht auf. Der TCP-Zustand zeigt es ohne zu lesen: nach seinem FIN `CLOSE_WAIT`, nach RST geschlossen,
    /// nur `ESTABLISHED` zaehlt. Ohne Socket (Tests mit eingebettetem Kanal) oder ohne Auskunft gilt `isActive`.
    static func nochVerbunden(_ kanal: Channel) -> EventLoopFuture<Bool> {
        guard kanal.isActive else { return kanal.eventLoop.makeSucceededFuture(false) }
        guard let s = kanal as? SocketOptionProvider else { return kanal.eventLoop.makeSucceededFuture(true) }
        #if canImport(Darwin)
        return s.getTCPConnectionInfo().map { $0.tcpi_state == 4 }.recover { _ in kanal.isActive }   // TCPS_ESTABLISHED
        #elseif os(Linux)
        return s.getTCPInfo().map { $0.tcpi_state == 1 }.recover { _ in kanal.isActive }             // TCP_ESTABLISHED
        #else
        return kanal.eventLoop.makeSucceededFuture(kanal.isActive)
        #endif
    }

    func auftragMelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let n = auftragNummer(context, k, id) else { return }
        // Erste Meldung bestaetigt den Empfang (`empfang_bestaetigen`, Server-Sitzung 52); gleich beim Eintreffen, nicht
        // erst im Pool, damit eine Warteschlange dort nicht als ausgebliebene Bestaetigung zaehlt
        dienste.katalog.empfang.bestaetigen(n, token: token.nummer)
        guard let m = lies(AuftragMeldung.self, context, k, inhalt) else { return }
        if let f = m.fortschritt, !(0...1).contains(f) { return ungueltig(context, k, "fortschritt", Meldung("bereich", ["von": .ganz(0), "bis": .ganz(1)])) }
        // `ergebnis_pfad` (protokoll-3, Kann-Weg): fertig mit einer Datei, die der Umwandler selbst
        // als `<pfad>.teil` in die Quelle geschrieben hat.
        if let pfad = (try? JSON.dekodieren(MeldungMitPfad.self, inhalt))?.ergebnisPfad {
            guard m.status == .fertig else { return ungueltig(context, k, "ergebnis_pfad", Meldung("nur_mit_status", ["status": .text("fertig")])) }
            return fertigMitPfad(context, k, id, n, pfad, m, token)
        }
        let katalog = dienste.katalog
        auftragImPool(context, k, id: id, { try katalog.auftragMelden(n, m, token: token.nummer, jetzt: Posix.jetzt) }) { a in
            if a.status != .laeuft { self.dienste.logger.notice("Auftrag \(a.id): \(a.status)\(a.meldung.map { " (\($0))" } ?? "")") }
            self.json(context, k, .ok, JSON.kodieren(a))
        }
    }

    /// `PUT /auftraege/{id}/ergebnis` mit `Content-Type: application/json` und `{"pfad": "..."}`: Der
    /// Umwandler hat das Ergebnis selbst in die Quelle geschrieben (eingehaengt), als `<pfad>.teil`.
    /// Der Server prueft den Kopf wie beim Hochladen, benennt um und traegt die Fassung ein.
    func ergebnisVerweis(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let n = auftragNummer(context, k, id) else { return }
        dienste.katalog.empfang.bestaetigen(n, token: token.nummer)
        guard let v = lies(ErgebnisVerweis.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog
        let p = context.eventLoop.makePromise(of: (Datei, String).self)
        p.completeWithTask { try await Self.verweisAnnehmen(katalog, n, v.pfad, token, feld: "pfad", pruefung: v.pruefung) }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((d, pfad)):
                self.dienste.logger.notice("Ergebnis \(d.id) fuer \(id) von \(token.name) in der Quelle angenommen: \(pfad)")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Produkt.apiVersion)/dateien/\(d.id)")
                self.json(context, k, .created, JSON.kodieren(d), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Ergebnis fuer \(id) abgelehnt: \(f)")
                self.auftragsfehler(context, k, f, id: id)
            }
        }
    }

    /// `PUT /auftraege/{id}/ergebnis` mit `Content-Type: image/jpeg`: Vorschaubild eines `vorschaubild`.
    /// 201 mit dem abgeschlossenen Auftrag; `Location` auf das Poster des Titels.
    func vorschaubildAnnehmen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let n = auftragNummer(context, k, id) else { return }
        dienste.katalog.empfang.bestaetigen(n, token: token.nummer)
        // `?sekunde=`: die Stelle, die der Umwandler genommen hat (Sitzung 23)
        let sekunde: Double?
        if let t = Abfrage(k.uri).erster("sekunde") {
            guard let z = Double(t), z.isFinite else { return ungueltig(context, k, "sekunde", Meldung("positive_zahl")) }
            sekunde = z
        } else {
            sekunde = nil
        }
        let katalog = dienste.katalog
        dienste.pool.runIfActive(eventLoop: context.eventLoop) {
            try katalog.vorschaubildAnnehmen(n, bild: inhalt, token: token.nummer, jetzt: Posix.jetzt, sekunde: sekunde)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success(a):
                self.dienste.logger.notice("Vorschaubild fuer \(id) (\(a.titelId ?? "?")) von \(token.name): \(inhalt.count) Bytes\(sekunde.map { " bei \($0) s" } ?? "")")
                var h = HTTPHeaders()
                let art = a.art == .hintergrundbild ? "hintergrund" : "poster"
                if let t = a.titelId { h.add(name: "location", value: "/api/\(Produkt.apiVersion)/titel/\(t)/bilder/\(art)") }
                self.json(context, k, .created, JSON.kodieren(a), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Vorschaubild fuer \(id) abgelehnt: \(f)")
                self.auftragsfehler(context, k, f, id: id)
            }
        }
    }

    /// `PUT /auftraege/{id}/ergebnis` mit `Content-Type: text/vtt`: erkannte Untertitel eines `untertitel_erkennen`
    /// (Server-Sitzung 46). 201 mit dem abgeschlossenen Auftrag; die Datei liegt danach neben der Datei der Fassung.
    func untertitelAnnehmen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ token: Zugang.Token) {
        guard let n = auftragNummer(context, k, id) else { return }
        dienste.katalog.empfang.bestaetigen(n, token: token.nummer)
        let katalog = dienste.katalog
        dienste.pool.runIfActive(eventLoop: context.eventLoop) {
            try katalog.untertitelAnnehmen(n, text: inhalt, token: token.nummer, jetzt: Posix.jetzt)
        }.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((a, pfad, zusatz)):
                self.dienste.logger.notice("Untertitel erkannt fuer \(id) (\(a.dateiId ?? "?")) von \(token.name): \(inhalt.count) Bytes nach \(pfad)\(zusatz.isEmpty ? "" : " (\(zusatz))")")
                var h = HTTPHeaders()
                if let d = a.dateiId { h.add(name: "location", value: "/api/\(Produkt.apiVersion)/dateien/\(d)/untertitel") }
                self.json(context, k, .created, JSON.kodieren(a), kopf: h)
            case let .failure(f):
                self.dienste.logger.warning("Untertitel fuer \(id) abgelehnt: \(f)")
                self.auftragsfehler(context, k, f, id: id)
            }
        }
    }

    static func verweisAnnehmen(_ katalog: Katalog, _ n: Int64, _ pfad: String, _ token: Zugang.Token, feld: String,
                                pruefung: [String: JSONWert]? = nil) async throws -> (Datei, String) {
        var z: ErgebnisZiel
        do { z = try katalog.ergebnisZiel(n, token: token.nummer, pfad: pfad) } catch let AuftragsFehler.ungueltig(_, m) {
            throw AuftragsFehler.ungueltig(feld: feld, meldung: m)
        }
        z.pruefung = pruefung
        guard let info = Posix.info(z.teil) else {
            throw AuftragsFehler.ungueltig(feld: feld, meldung: Meldung("teil_nicht_in_quelle", ["pfad": .text(pfad)]))
        }
        return (try await Hochladen.annehmen(z, groesse: info.groesse, katalog: katalog), z.pfad)
    }

    /// `PUT /fortschritt` mit `status: fertig` und `ergebnis_pfad`: Ergebnis annehmen, dann abschliessen.
    func fertigMitPfad(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ n: Int64, _ pfad: String,
                       _ m: AuftragMeldung, _ token: Zugang.Token) {
        let katalog = dienste.katalog
        let p = context.eventLoop.makePromise(of: (Auftrag, String).self)
        p.completeWithTask {
            let (d, ort) = try await Self.verweisAnnehmen(katalog, n, pfad, token, feld: "ergebnis_pfad")
            var fertig = m
            fertig.ergebnisDateiId = d.id
            return (try katalog.auftragMelden(n, fertig, token: token.nummer, jetzt: Posix.jetzt), ort)
        }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case let .success((a, ort)):
                self.dienste.logger.notice("Auftrag \(id): fertig, Ergebnis \(a.ergebnisDateiId ?? "?") von \(token.name) in der Quelle: \(ort)")
                self.json(context, k, .ok, JSON.kodieren(a))
            case let .failure(f):
                self.dienste.logger.warning("Ergebnis fuer \(id) abgelehnt: \(f)")
                self.auftragsfehler(context, k, f, id: id)
            }
        }
    }

    // MARK: Ereignisse (SSE)

    func ereignisse(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ token: Zugang.Token) {
        let q = Abfrage(k.uri)
        let typen = q.alle("typen")
        var h = HTTPHeaders()
        h.add(name: "content-type", value: "text/event-stream; charset=utf-8")
        h.add(name: "cache-control", value: "no-store")
        h.add(name: "x-accel-buffering", value: "no")
        schreibeKopf(context, k, .ok, h)
        let kanal = context.channel
        let schleife = context.eventLoop
        let sende: @Sendable ([UInt8]) -> Void = { block in
            schleife.assumeIsolated().execute {
                guard kanal.isActive else { return }
                kanal.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(kanal.allocator.buffer(bytes: block))), promise: nil)
            }
        }
        // Widerrufen oder entkoppelt: Strom zu; die naechste Anmeldung bekommt 401.
        let schliessen: @Sendable () -> Void = { kanal.close(promise: nil) }
        let (abo, nachholen, erster) = dienste.ereignisse.abonnieren(typen: typen, letzte: k.headers.first(name: "last-event-id"),
                                                                     schleife: schleife, token: token.nummer, geraet: token.geraet,
                                                                     schliessen: schliessen, sende)
        self.abo = abo
        if erster, let g = token.geraet { geraetVerbindung(g, verbunden: true) }
        // Weiter lesen, damit das Schliessen des Clients sofort auffaellt (Geraet `verbunden`). Der
        // Pipelining-Handler haelt `read()` zurueck, solange eine Antwort laeuft, und ein Ereignisstrom
        // endet nie; unter kqueue (macOS) kaeme das Ende erst mit dem naechsten Herzschlag. Weitere
        // Anfragen auf dieser Verbindung verwirft `channelRead`.
        if let p = try? context.pipeline.syncOperations.handler(type: HTTPServerPipelineHandler.self) {
            context.pipeline.syncOperations.removeHandler(p, promise: nil)
        }
        context.read()
        var anfang = Array(": \(Produkt.name) Ereignisse\n\n".utf8)
        switch nachholen {
        case .nichts: break
        case .luecke: anfang += dienste.ereignisse.lueckenblock()
        case let .bloecke(b): for x in b { anfang += x }
        }
        // Steht ein Neustart an, erfaehrt es auch, wer seinen Strom erst jetzt oeffnet (mit der Restzeit)
        // (beim Nachholen mit `Last-Event-ID` liegt das Ereignis selbst in den Bloecken; `um` nennt dort die Zeit)
        if case .bloecke = nachholen {} else if let b = dienste.ereignisse.ankuendigungsblock(typen: typen) { anfang += b }
        context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: anfang)))), promise: nil)
        let leben = Array(": lebt\n\n".utf8)
        herzschlag = schleife.scheduleRepeatedTask(initialDelay: .seconds(dienste.herzschlagSekunden),
                                                   delay: .seconds(dienste.herzschlagSekunden)) { _ in sende(leben) }
        dienste.logger.debug("Ereignisstrom geoeffnet (\(typen.isEmpty ? "alle" : typen.joined(separator: ","))), \(dienste.ereignisse.abonnenten) offen")
    }
}

extension AnfrageHandler {
    /// Erster Strom eines Geraets offen bzw. letzter zu: Ereignis und `zuletzt_verbunden`.
    func geraetVerbindung(_ g: Int64, verbunden: Bool) {
        dienste.ereignisse.senden(verbunden ? .geraetVerbunden : .geraetGetrennt, ["geraet_id": .text("ger-\(g)")])
        dienste.logger.info("Geraet ger-\(g) \(verbunden ? "verbunden" : "getrennt")")
        let zugang = dienste.zugang
        dienste.pool.submit { _ in try? zugang.geraetVerbunden(nummer: g, jetzt: Posix.jetzt) }
    }
}

/// Erweiterungen des Servers am Protokoll (docs/server.md, Abschnitt Umwandler).
struct AbholungArten: Decodable {
    struct Kann: Decodable { var arten: [AuftragArt]? }
    var kann: Kann?
}

/// `Umwandlungsziel.bildrate` und `.spuren` aus protokoll-3 (noch nicht im Paket auf main).
struct ZielZusatz: Decodable {
    struct Ziel: Decodable { var bildrate: Double?; var spuren: [Int]? }
    var ziel: Ziel?
}

/// `AuftragMeldung.ergebnis_pfad` aus protokoll-3 (noch nicht im Paket FilmhortProtokoll auf main).
struct MeldungMitPfad: Decodable {
    var ergebnisPfad: String?
    enum CodingKeys: String, CodingKey { case ergebnisPfad = "ergebnis_pfad" }
}

struct ErgebnisVerweis: Decodable, Sendable {
    /// Relativ zur Quelle des Originals; die Datei liegt als `<pfad>.teil` dort.
    var pfad: String
    /// Begleitton: Kurzfassung der Selbstpruefung (Auftrag Server 70).
    var pruefung: [String: JSONWert]?
}
