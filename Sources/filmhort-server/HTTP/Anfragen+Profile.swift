import FilmhortProtokoll
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1

/// Fehlversuche beim Wechsel in ein Profil mit PIN: nach 5 falschen PINs je Profil 15 Minuten `429`.
/// Lebt nur im Speicher wie die Versuchsgrenze der Kopplung.
final class PinSperre: Sendable {
    static let versuche = 5
    static let sperreSekunden: Int64 = 900
    private let stand = NIOLockedValueBox<[Int64: (fehler: Int, bis: Int64)]>([:])

    init() {}

    /// Restsekunden der Sperre, sonst nil.
    func gesperrt(_ profil: Int64, jetzt: Int64) -> Int64? {
        stand.withLockedValue { s in
            guard let e = s[profil], e.bis > jetzt else { return nil }
            return e.bis - jetzt
        }
    }

    /// Fehlversuch zaehlen; true, wenn das Profil damit gesperrt ist.
    func fehlversuch(_ profil: Int64, jetzt: Int64) -> Bool {
        stand.withLockedValue { s in
            var e = s[profil] ?? (0, 0)
            if e.bis != 0, e.bis <= jetzt { e = (0, 0) }
            e.fehler += 1
            if e.fehler >= Self.versuche { e.bis = jetzt + Self.sperreSekunden }
            s[profil] = e
            return e.bis > jetzt
        }
    }

    func erfolg(_ profil: Int64) { stand.withLockedValue { _ = $0.removeValue(forKey: profil) } }
}

/// `/profile` und die Profilwahl (`PATCH /ich`, `PATCH /geraete/{id}` mit `profil_id`).
extension AnfrageHandler {
    private func profilNummer(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) -> Int64? {
        guard let n = Zugang.nummer(id, praefix: "pro-") else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("profil_unbekannt", ["profil_id": .text(id)]))
            return nil
        }
        return n
    }

    private func profilAntwort(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ e: ProfilErgebnis, _ id: String, neu: Bool = false) {
        switch e {
        case let .ok(p): json(context, k, neu ? .created : .ok, JSON.kodieren(p.protokoll))
        case .fehlt: fehler(context, k, .notFound, "nicht_gefunden", Meldung("profil_unbekannt", ["profil_id": .text(id)]))
        case let .ungueltig(feld, m): ungueltig(context, k, feld, m)
        case .standard: fehler(context, k, .conflict, "profil_standard", Meldung("profil_standard"))
        }
    }

    func profileAuflisten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.profile() }) { p in
            self.json(context, k, .ok, JSON.kodieren(Liste(p.map(\.protokoll))))
        }
    }

    func profilLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = profilNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.profil(n) }) { p in
            self.profilAntwort(context, k, p.map(ProfilErgebnis.ok) ?? .fehlt, id)
        }
    }

    func profilAnlegen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let a = lies(ProfilAnlage.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog, jetzt = Posix.jetzt
        imPool(context, k, { try katalog.profilAnlegen(a, jetzt: jetzt) }) { e in
            if case let .ok(p) = e {
                self.dienste.logger.notice("Profil \(p.id) \"\(p.name)\" angelegt (von \(t.id))")
                self.dienste.audit.schreiben("profil_angelegt", von: t.id, ziel: p.id, p.name)
            }
            self.profilAntwort(context, k, e, "", neu: true)
        }
    }

    func profilAendern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let n = profilNummer(context, k, id), let a = lies(ProfilAenderung.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog, jetzt = Posix.jetzt
        imPool(context, k, { try katalog.profilAendern(n, a, jetzt: jetzt) }) { e in
            if case let .ok(p) = e {
                var was: [String] = []
                if a.pin != .bleibt { was.append(a.pin == .loeschen ? "PIN entfernt" : "PIN gesetzt") }
                if a.fsk != .bleibt { was.append("Altersfreigabe \(p.fsk.map(String.init) ?? "keine")") }
                if a.standard == true { was.append("Standardprofil") }
                if !was.isEmpty { self.dienste.audit.schreiben("profil_geaendert", von: t.id, ziel: p.id, was.joined(separator: ", ")) }
            }
            self.profilAntwort(context, k, e, id)
        }
    }

    func profilLoeschen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let n = profilNummer(context, k, id) else { return }
        let katalog = dienste.katalog, zugang = dienste.zugang
        imPool(context, k, { () throws -> ProfilErgebnis in
            let e = try katalog.profilLoeschen(n)
            if case .ok = e { try zugang.profilVergessen(n) }
            return e
        }) { e in
            guard case let .ok(p) = e else { return self.profilAntwort(context, k, e, id) }
            self.dienste.logger.notice("Profil \(p.id) \"\(p.name)\" geloescht (von \(t.id))")
            self.dienste.audit.schreiben("profil_geloescht", von: t.id, ziel: p.id, p.name)
            self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
        }
    }

    // MARK: Profilwahl

    func ichLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ t: Zugang.Token) {
        let d = dienste
        imPool(context, k, { try Self.profil(t, d).id }) { profil in
            self.json(context, k, .ok, JSON.kodieren(Ich(tokenId: t.id, name: t.name, rechte: t.rechte, geraetId: t.geraet.map { "ger-\($0)" },
                                                         gueltigBis: t.gueltigBis.map(Zeitformat.iso), profilId: profil)))
        }
    }

    /// `PATCH /ich` mit `ProfilWahl` (Recht steuern, prueft das Routing).
    func ichAendern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let w = lies(ProfilWahl.self, context, k, inhalt) else { return }
        profilWechseln(context, k, w.profilId, pin: w.pin, von: t, geraet: t.geraet) { self.ichLesen(context, k, t) }
    }

    /// Wechselt das aktive Profil des Geraets (oder, ohne Geraet, des Tokens). `ziel` nil oder leer:
    /// zurueck auf das Standardprofil. Ein Profil mit PIN braucht die PIN, ausser fuer das Standardprofil
    /// ohne PIN. Danach `weiter` (schreibt die Antwort).
    func profilWechseln(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ ziel: String?, pin: String?, von t: Zugang.Token,
                        geraet: Int64?, _ weiter: @escaping () -> Void) {
        var gewaehlt: Int64?
        if let z = ziel, !z.isEmpty {
            guard let n = Zugang.nummer(z, praefix: "pro-") else { return ungueltig(context, k, "profil_id", Meldung("profil_unbekannt", ["profil_id": .text(z)])) }
            gewaehlt = n
        }
        let nummer = gewaehlt
        let katalog = dienste.katalog, zugang = dienste.zugang, sperre = dienste.pinSperre, jetzt = Posix.jetzt
        enum Ausgang { case ok(ProfilZeile), unbekannt, gesperrt(Int64), falsch(gesperrt: Bool, ProfilZeile) }
        imPool(context, k, { () throws -> Ausgang in
            let p: ProfilZeile
            if let nummer {
                guard let x = try katalog.profil(nummer) else { return .unbekannt }
                p = x
            } else {
                p = try katalog.wirksamesProfil(nil)
            }
            if let hash = p.pin {
                if let rest = sperre.gesperrt(p.nummer, jetzt: jetzt) { return .gesperrt(rest) }
                guard let pin, Katalog.pinPasst(pin, hash) else { return .falsch(gesperrt: sperre.fehlversuch(p.nummer, jetzt: jetzt), p) }
                sperre.erfolg(p.nummer)
            }
            if let geraet { try zugang.profilWaehlen(geraet: geraet, nummer) } else { try zugang.profilWaehlen(t, nummer) }
            return .ok(p)
        }) { a in
            switch a {
            case .unbekannt:
                self.ungueltig(context, k, "profil_id", Meldung("profil_unbekannt", ["profil_id": .text(ziel ?? "")]))
            case let .gesperrt(rest):
                var h = HTTPHeaders()
                h.add(name: "retry-after", value: String(rest))
                self.fehler(context, k, .tooManyRequests, "zu_viele_anfragen", Meldung("pin_gesperrt", ["sekunden": .ganz(Int(rest))]), kopf: h)
            case let .falsch(gesperrt, p):
                self.dienste.logger.warning("Profilwechsel nach \(p.id) mit falscher PIN (\(t.id))\(gesperrt ? ", Profil 15 Minuten gesperrt" : "")")
                self.dienste.audit.schreiben("profil_pin_falsch", von: t.id, ziel: p.id, gesperrt ? "falsche PIN, gesperrt" : "falsche PIN")
                self.fehler(context, k, .forbidden, "pin_falsch", Meldung("pin_falsch", ["profil": .text(p.name)]))
            case let .ok(p):
                self.dienste.logger.info("\(geraet.map { "ger-\($0)" } ?? t.id) nutzt Profil \(p.id)")
                weiter()
            }
        }
    }
}
