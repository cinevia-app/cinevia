import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Einrichtung ohne Kommandozeile (Server-Sitzung 31): erster Verwaltungszugang, Laufwerke und Quellen,
/// wartende Kopplungen mit Code. Beschreibung: openapi.yaml (`/einrichtung`, `/quellen`, `/pairing`),
/// docs/betrieb.md ("In zehn Minuten am Pi").
extension AnfrageHandler {
    /// `einrichtung` fuer `/server` und `/gesundheit`; bei einem Fehler der Datenbank `nil` (Feld fehlt).
    func einrichtungsstand() -> Einrichtung? {
        (try? dienste.zugang.eingerichtet(jetzt: Posix.jetzt)).map { $0 ? .fertig : .offen }
    }

    /// Anfrage aus dem eigenen Netz? Mit `Forwarded` oder `X-Forwarded-For` (ein Proxy davor) zaehlt
    /// die Adresse darin, nicht die des Proxys, sonst waere hinter einem Proxy auf dem Pi jede Anfrage lokal.
    static func ausLokalemNetz(_ adresse: String, _ k: HTTPRequestHead) -> Bool {
        guard LokalesNetz.enthaelt(adresse) else { return false }
        var weitergeleitet: [String] = k.headers["x-forwarded-for"].flatMap { $0.split(separator: ",").map { $0.ohneRand(" ") } }
        for f in k.headers["forwarded"] {
            for teil in f.split(whereSeparator: { $0 == ";" || $0 == "," }) {
                let kv = teil.ohneRand(" ")
                guard kv.lowercased().hasPrefix("for=") else { continue }
                var a = String(kv.dropFirst(4)).ohneRand("\"")
                if a.hasPrefix("["), let e = a.firstIndex(of: "]") { a = String(a[a.index(after: a.startIndex)..<e]) }
                weitergeleitet.append(a)
            }
        }
        return weitergeleitet.allSatisfy(LokalesNetz.enthaelt)
    }

    /// `POST /einrichtung`: erstes Token mit `verwalten`, solange es keines gibt, nur aus dem eigenen Netz.
    func einrichten(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8]) {
        let quelle = Self.quelle(context)
        if gesperrt(context, k, quelle) { return }
        guard Self.ausLokalemNetz(quelle, k) else {
            dienste.audit.schreiben("einrichtung_abgelehnt", von: "adresse:" + quelle, "nicht aus dem eigenen Netz")
            return fehler(context, k, .forbidden, "nur_lokales_netz", Meldung("nur_lokales_netz", ["adresse": .text(quelle)]))
        }
        guard let a = lies(EinrichtungAnfrage.self, context, k, inhalt) else { return }
        if dienste.versuchsgrenze.anfrage(quelle, jetzt: Posix.jetzt) { return sperren(context, k, quelle, "zu viele Einrichtungsversuche") }
        let name = a.name.ohneRand(" ")
        guard !name.isEmpty, name.count <= 64 else { return ungueltig(context, k, "name", Meldung("laenge", ["von": .ganz(1), "bis": .ganz(64)])) }
        let zugang = dienste.zugang
        imPool(context, k, { try zugang.einrichten(name: name, jetzt: Posix.jetzt) }) { neu in
            guard let (t, geheimnis) = neu else {
                return self.fehler(context, k, .conflict, "schon_eingerichtet", Meldung("schon_eingerichtet"))
            }
            let rechte = t.rechte.map(\.rawValue).joined(separator: ",")
            self.dienste.logger.notice("Einrichtung: erster Verwaltungszugang \(t.id) \"\(t.name)\" von \(quelle) mit \(rechte)")
            self.dienste.audit.schreiben("einrichtung", von: "adresse:" + quelle, ziel: t.id, "\"\(t.name)\" mit \(rechte)")
            let e = EinrichtungErgebnis(token: geheimnis, tokenId: t.id, name: t.name, rechte: t.rechte,
                                        fingerabdruck: self.dienste.fingerabdruck, schluesselFingerabdruck: self.dienste.schluesselFingerabdruck)
            self.json(context, k, .created, JSON.kodieren(e))
        }
    }

    /// `GET /einrichtung/laufwerke` (Recht `verwalten`): liest Verzeichnisse, daher im Pool.
    func laufwerkeVorschlagen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let suchorte = dienste.einrichtungSuchorte
        let verwaltung = dienste.quellenverwaltung, katalog = dienste.katalog
        imPool(context, k, { () -> Laufwerke in
            let pfade = verwaltung?.pfade ?? katalog.quellenPfade()
            let istQuelle: (String) -> Bool = { p in pfade.contains { Quellenverwaltung.liegtIn(p, $0) } }
            return Laufwerke(eintraege: Laufwerkssuche.laufwerke(suchorte: suchorte, istQuelle: istQuelle))
        }) { l in self.json(context, k, .ok, JSON.kodieren(l)) }
    }

    /// `GET /pairing` (Recht `verwalten`): wartende Kopplungen mit Code, neueste zuerst.
    func pairingWartend(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let v = dienste.kopplungen.wartend(jetzt: Posix.jetzt).map { v in
            PairingWartend(id: v.id, gueltigBis: Zeitformat.iso(v.gueltigBis), geraetName: v.geraetName,
                           geraetArt: GeraetArt(rawValue: v.geraetArt), plattform: v.plattform, code: v.code,
                           fingerabdruck: dienste.fingerabdruck, schluesselFingerabdruck: dienste.schluesselFingerabdruck,
                           kennung: v.kennung, freigegeben: v.freigegeben ? true : nil)
        }
        json(context, k, .ok, JSON.kodieren(Liste(v)))
    }

    /// `POST /pairing/{id}/freigeben` (Recht `verwalten`, auch `cinevia-server kopplung bestaetigen`): das Geraet holt
    /// sich den Code mit `GET /pairing/{id}` und bestaetigt selbst (Server-Sitzung 86). Antwort wie ein Eintrag von
    /// `GET /pairing`.
    func pairingFreigeben(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        switch dienste.kopplungen.freigeben(id, jetzt: Posix.jetzt) {
        case .unbekannt:
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("kopplung_unbekannt", ["kopplung_id": .text(id)]))
        case let .beendet(status):
            let code = switch status {
            case .gekoppelt: "kopplung_abgeschlossen"
            case .verworfen: "kopplung_verworfen"
            default: "kopplung_abgelaufen"
            }
            fehler(context, k, .gone, "pairing_abgelaufen", Meldung(code, ["kopplung_id": .text(id)]))
        case let .freigegeben(v):
            dienste.logger.notice("Kopplung \(v.id): Geraet \"\(v.geraetName)\" (Kennung \(v.kennung)) freigegeben von \(t.name) (\(t.id))")
            dienste.audit.schreiben("kopplung_freigegeben", von: t.id, ziel: v.id, "\"\(v.geraetName)\", Kennung \(v.kennung)")
            let w = PairingWartend(id: v.id, gueltigBis: Zeitformat.iso(v.gueltigBis), geraetName: v.geraetName,
                                   geraetArt: GeraetArt(rawValue: v.geraetArt), plattform: v.plattform, code: v.code,
                                   fingerabdruck: dienste.fingerabdruck, schluesselFingerabdruck: dienste.schluesselFingerabdruck,
                                   kennung: v.kennung, freigegeben: true)
            json(context, k, .ok, JSON.kodieren(w))
        }
    }

    /// `POST /quellen` (Recht `verwalten`): Ordner aufnehmen, ohne Neustart.
    func quelleAnlegen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ t: Zugang.Token) {
        guard let verwaltung = dienste.quellenverwaltung else {
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("pfad_unbekannt", ["pfad": .text("/quellen")]))
        }
        guard let a = lies(QuelleAnlage.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { () -> Result<FilmhortProtokoll.Quelle, Quellenverwaltung.Fehler> in
            do {
                let q = try verwaltung.hinzufuegen(a.pfad)
                var auskunft = try katalog.quellenAuskunft(mitWurzel: true).first { $0.id == q.id }
                    ?? FilmhortProtokoll.Quelle(id: q.id, name: q.name, art: .lokal, wurzel: q.pfad, erreichbar: true)
                auskunft.entfernbar = true
                return .success(auskunft)
            } catch let f as Quellenverwaltung.Fehler { return .failure(f) }
        }) { e in
            switch e {
            case let .success(q):
                self.dienste.logger.notice("Quelle \(q.id) aufgenommen: \(q.wurzel ?? "") (\(t.name), \(t.id)); lese ein")
                self.dienste.audit.schreiben("quelle_angelegt", von: t.id, ziel: q.id, q.wurzel ?? "")
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Produkt.apiVersion)/quellen/\(q.id)")
                self.json(context, k, .created, JSON.kodieren(q), kopf: h)
            case let .failure(f): self.quellenFehler(context, k, f)
            }
        }
    }

    /// `DELETE /quellen/{id}` (Recht `verwalten`): nur mit `POST /quellen` aufgenommene.
    func quelleEntfernen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ t: Zugang.Token) {
        guard let verwaltung = dienste.quellenverwaltung else {
            if dienste.katalog.quelle(id) != nil { return fehler(context, k, .conflict, "quelle_fest", Meldung("quelle_fest", ["quelle_id": .text(id)])) }
            return fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(id)]))
        }
        imPool(context, k, { () -> Result<Katalog.Quelle, Quellenverwaltung.Fehler> in
            do { return .success(try verwaltung.entfernen(id: id)) } catch let f as Quellenverwaltung.Fehler { return .failure(f) }
        }) { e in
            switch e {
            case let .success(q):
                self.dienste.logger.notice("Quelle \(q.id) entfernt: \(q.pfad) (\(t.name), \(t.id)); lese ein")
                self.dienste.audit.schreiben("quelle_entfernt", von: t.id, ziel: q.id, q.pfad)
                self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
            case let .failure(f): self.quellenFehler(context, k, f)
            }
        }
    }

    private func quellenFehler(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ f: Quellenverwaltung.Fehler) {
        switch f {
        case let .feld(m): ungueltig(context, k, "pfad", m)
        case let .ueberschneidung(pfad, quelle):
            fehler(context, k, .conflict, "quelle_ueberschneidung", Meldung("quelle_ueberschneidung", ["pfad": .text(pfad), "quelle_id": .text(quelle)]))
        case let .fest(id): fehler(context, k, .conflict, "quelle_fest", Meldung("quelle_fest", ["quelle_id": .text(id)]))
        case let .unbekannt(id): fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(id)]))
        }
    }
}
