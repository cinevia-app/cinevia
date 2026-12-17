import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// Freigabe der Standbilder (Server-Sitzung 73, Auftrag 68 Punkt 2), alle mit `verwalten`.
extension AnfrageHandler {
    /// `GET /standbilder` (`?freigabe=alle` auch freigegebene).
    func standbilderListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let w = Abfrage(k.uri).erster("freigabe")
        guard w == nil || w == "ungeprueft" || w == "alle" else {
            return ungueltig(context, k, "freigabe", Meldung("eins_von", ["werte": .text("ungeprueft, alle")]))
        }
        let katalog = dienste.katalog, alle = w == "alle"
        imPool(context, k, { try katalog.standbilder(alle: alle) }) { l in
            self.json(context, k, .ok, JSON.kodieren(l))
        }
    }

    /// `GET /standbilder/{id}/bild`: das Standbild auch vor der Freigabe.
    func standbildBild(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.hintergrundbild(n, auchUngeprueft: true) }) { b in
            guard let b else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("standbild_unbekannt", ["titel_id": .text(id)])) }
            if self.nichtGeaendert(context, k, b.etag) { return }
            var h = HTTPHeaders()
            h.add(name: "content-type", value: "image/jpeg")
            h.add(name: "etag", value: b.etag)
            h.add(name: "cache-control", value: "private, no-cache")
            self.antworte(context, k, .ok, h, koerper: k.method == .HEAD ? [] : b.bild)
        }
    }

    /// `POST /standbilder/{id}/freigeben`
    func standbildFreigeben(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ von: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, jetzt = Posix.jetzt
        imPool(context, k, { try katalog.standbildFreigeben(n, jetzt: jetzt) }) { r in
            guard let (s, geaendert) = r else {
                return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("standbild_unbekannt", ["titel_id": .text(id)]))
            }
            if geaendert {
                self.dienste.logger.notice("Standbild \(id) freigegeben")
                self.dienste.audit.schreiben("standbild_freigegeben", von: von.id, "\(id) (\(s.titel))")
            }
            self.json(context, k, .ok, JSON.kodieren(s))
        }
    }

    /// `POST /standbilder/{id}/verwerfen`: loescht das Bild, merkt die Stelle, legt einen neuen Auftrag an.
    func standbildVerwerfen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ von: Zugang.Token) {
        guard let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, jetzt = Posix.jetzt
        let p = context.eventLoop.makePromise(of: StandbildVerworfen?.self)
        p.completeWithTask { try await katalog.standbildVerwerfen(n, jetzt: jetzt) }
        p.futureResult.assumeIsolated().whenComplete { e in
            switch e {
            case .success(nil):
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("standbild_unbekannt", ["titel_id": .text(id)]))
            case let .success(r?):
                let weiter = r.auftrag.map { "neuer Auftrag \($0.id)" } ?? "kein neuer Auftrag: \(r.grund ?? "?")"
                self.dienste.logger.notice("Standbild \(id) verworfen, \(weiter)")
                self.dienste.audit.schreiben("standbild_verworfen", von: von.id, "\(id): \(weiter)")
                self.json(context, k, .ok, JSON.kodieren(r))
            case let .failure(f):
                self.dienste.logger.error("Standbild \(id) verwerfen: \(f)")
                self.fehler(context, k, .internalServerError, "intern", Meldung("intern"))
            }
        }
    }
}
