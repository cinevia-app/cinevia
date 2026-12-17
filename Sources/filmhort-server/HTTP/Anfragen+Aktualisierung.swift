import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Selbstaktualisierung (Aktualisierung/Aktualisierer.swift): `GET /aktualisierung`, `POST /aktualisierung/pruefen`,
/// `POST /aktualisierung/einspielen`, alle mit `verwalten`. Einspielen wartet auf das Ende laufender Streams
/// (hoechstens zehn Minuten, dann `grund: stream_laeuft`; danach sofort `409 stream_laeuft`), mit `trotz_stream` nicht.
extension AnfrageHandler {
    func aktualisierungLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        json(context, k, .ok, JSON.kodieren(dienste.aktualisierer?.stand ?? Self.ohneAktualisierer))
    }

    func aktualisierungPruefen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let a = dienste.aktualisierer else { return json(context, k, .ok, JSON.kodieren(Self.ohneAktualisierer)) }
        let p = context.eventLoop.makePromise(of: Aktualisierung.self)
        p.completeWithTask { await a.pruefen() }
        p.futureResult.assumeIsolated().whenSuccess { s in self.json(context, k, .ok, JSON.kodieren(s)) }
    }

    func aktualisierungEinspielen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        var version: String?
        var trotzStream = false
        if !inhalt.isEmpty {
            guard let e = lies(AktualisierungEinspielen.self, context, k, inhalt) else { return }
            version = e.version
            trotzStream = e.trotzStream ?? false
        }
        guard let a = dienste.aktualisierer else {
            return fehler(context, k, .conflict, "keine_aktualisierung", Meldung("aktualisierung_kanal_aus"))
        }
        do {
            let (s, _) = try a.einspielen(version: version, von: t.id, trotzStream: trotzStream)
            json(context, k, .accepted, JSON.kodieren(s))
        } catch .streamLaeuft {
            // schon einmal vergeblich gewartet: nicht noch einmal zehn Minuten, sondern gleich sagen, woran es liegt
            fehler(context, k, .conflict, "stream_laeuft", Meldung("stream_laeuft", ["minuten": .ganz(Int(max(1, a.umgebung.wartenHoechstens / 60)))]))
        } catch .laeuft {
            fehler(context, k, .conflict, "aktualisierung_laeuft", Meldung("aktualisierung_laeuft", ["schritt": .text(a.stand.schritt ?? "laeuft")]))
        } catch .kanalAus {
            fehler(context, k, .conflict, "keine_aktualisierung", Meldung("aktualisierung_kanal_aus"))
        } catch {
            fehler(context, k, .conflict, "keine_aktualisierung", Meldung("keine_aktualisierung", ["version": .text(version ?? "-")]))
        }
    }

    // MARK: Vertrauen in das Zertifikat des Kanals (Server-Sitzung 53, Kanalvertrauen)

    /// `GET /aktualisierung/kanal/zertifikat`: was der Kanal gerade vorzeigt (Fingerabdruck, Aussteller, ob System oder
    /// eingestelltes Vertrauen es annehmen). Der Web-Client zeigt es zum Vergleichen, bevor ein Mensch bestaetigt.
    func aktualisierungKanalZertifikat(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let a = dienste.aktualisierer, !a.umgebung.kanal.isEmpty else {
            return fehler(context, k, .conflict, "keine_aktualisierung", Meldung("aktualisierung_kanal_aus"))
        }
        guard Abruf.zerlegen(a.umgebung.kanal)?.tls == true else {
            return fehler(context, k, .conflict, "kanal_ohne_tls", Meldung("kanal_ohne_tls"))
        }
        let p = context.eventLoop.makePromise(of: Result<KanalZertifikat, Error>.self)
        p.completeWithTask { await Self.ergebnis { try await Kanalvertrauen.lesen(a.umgebung.kanal, vertrauen: a.kanalvertrauen) } }
        p.futureResult.assumeIsolated().whenSuccess { r in
            switch r {
            case let .success(z): self.json(context, k, .ok, JSON.kodieren(z))
            case let .failure(e):
                self.fehler(context, k, .badGateway, "kanal_nicht_erreichbar",
                            Meldung("kanal_nicht_erreichbar", ["grund": .text(Aktualisierer.ohnePfade("\(e)"))]))
            }
        }
    }

    /// `PUT /aktualisierung/kanal/vertrauen` mit dem Fingerabdruck, den der Mensch gesehen hat: nur wenn der Kanal genau
    /// diesen Schluessel jetzt vorzeigt (sonst `409 kanal_fingerabdruck_passt_nicht`), und nur, wenn die Konfiguration
    /// nichts vorgibt (`409 kanal_vertrauen_konfiguration`). Danach liest der Server die Liste sofort neu.
    func aktualisierungKanalVertrauenSetzen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let e = lies(KanalVertrauenSetzen.self, context, k, inhalt) else { return }
        let f = e.fingerabdruck.ohneRand(" ")
        guard Kanalvertrauen.gueltigerFingerabdruck(f) else {
            return ungueltig(context, k, "fingerabdruck", Meldung("fingerabdruck_format"))
        }
        guard let a = dienste.aktualisierer, !a.umgebung.kanal.isEmpty else {
            return fehler(context, k, .conflict, "keine_aktualisierung", Meldung("aktualisierung_kanal_aus"))
        }
        guard Abruf.zerlegen(a.umgebung.kanal)?.tls == true else {
            return fehler(context, k, .conflict, "kanal_ohne_tls", Meldung("kanal_ohne_tls"))
        }
        if let v = a.kanalvertrauen, v.quelle == .konfiguration {
            return fehler(context, k, .conflict, "kanal_vertrauen_konfiguration", Meldung("kanal_vertrauen_konfiguration"))
        }
        let audit = dienste.audit
        let p = context.eventLoop.makePromise(of: Result<Aktualisierung, Error>.self)
        p.completeWithTask {
            await Self.ergebnis {
                let z = try await Kanalvertrauen.lesen(a.umgebung.kanal, vertrauen: nil)
                guard z.fingerabdruck == f else { throw Abweichung(jetzt: z.fingerabdruck) }
                try Kanalvertrauen.speichern(.init(kanal: a.umgebung.kanal, fingerabdruck: f, gesetztAm: Zeitformat.iso(Posix.jetzt), von: t.id),
                                             ordner: a.umgebung.ordner)
                audit.schreiben("kanal_vertrauen", von: t.id, ziel: "\(z.rechner):\(z.port)", "Fingerabdruck \(f) bestaetigt")
                return await a.pruefen()
            }
        }
        p.futureResult.assumeIsolated().whenSuccess { r in
            switch r {
            case let .success(s): self.json(context, k, .ok, JSON.kodieren(s))
            case let .failure(x as Abweichung):
                self.fehler(context, k, .conflict, "kanal_fingerabdruck_passt_nicht",
                            Meldung("kanal_fingerabdruck_passt_nicht", ["fingerabdruck": .text(f), "jetzt": .text(x.jetzt)]))
            case let .failure(x):
                self.fehler(context, k, .badGateway, "kanal_nicht_erreichbar",
                            Meldung("kanal_nicht_erreichbar", ["grund": .text(Aktualisierer.ohnePfade("\(x)"))]))
            }
        }
    }

    /// `DELETE /aktualisierung/kanal/vertrauen`: das vom Web-Client gesetzte Vertrauen entfernen (die Konfiguration
    /// bleibt). Liefert den Stand; der naechste Abruf geht wieder gegen die Wurzeln des Systems.
    func aktualisierungKanalVertrauenEntfernen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        guard let a = dienste.aktualisierer else { return json(context, k, .ok, JSON.kodieren(Self.ohneAktualisierer)) }
        if a.kanalvertrauen?.quelle == .web {
            Kanalvertrauen.entfernen(ordner: a.umgebung.ordner)
            dienste.audit.schreiben("kanal_vertrauen", von: t.id, "Fingerabdruck entfernt")
        }
        json(context, k, .ok, JSON.kodieren(a.stand))
    }

    private struct Abweichung: Error { var jetzt: String }

    private static func ergebnis<T: Sendable>(_ f: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await f()) } catch { return .failure(error) }
    }

    /// Ohne Aktualisierer (Tests, `--daten` ohne Schreibrecht): Kanal aus.
    static var ohneAktualisierer: Aktualisierung { Aktualisierung(version: Produkt.version, weg: .vonHand) }
}
