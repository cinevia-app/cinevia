import FilmhortProtokoll
import NIOCore
import NIOHTTP1

extension AnfrageHandler {
    struct Pruefberichtliste: Codable { var eintraege: [Pruefbericht] }

    /// `GET /titel/{id}/pruefberichte?modell=&datei_id=`
    func pruefberichteLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String) {
        guard let n = titelNummer(context, k, id) else { return }
        let q = Abfrage(k.uri)
        let modell = q.erster("modell"), datei = q.erster("datei_id")
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.pruefberichte(n, modell: modell, dateiId: datei) }) { b in
            guard let b else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)])) }
            self.json(context, k, .ok, JSON.kodieren(Pruefberichtliste(eintraege: b)))
        }
    }

    /// `PUT /titel/{id}/pruefberichte`: 201 neu, 200 ersetzt.
    func pruefberichtMelden(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ id: String, _ inhalt: [UInt8]) {
        guard let n = titelNummer(context, k, id), let b = lies(Pruefbericht.self, context, k, inhalt) else { return }
        let katalog = dienste.katalog
        imPool(context, k, { try katalog.pruefberichtMelden(n, b) }) { r in
            switch r {
            case let .neu(b):
                var h = HTTPHeaders()
                h.add(name: "location", value: "/api/\(Produkt.apiVersion)/titel/\(id)/pruefberichte")
                self.json(context, k, .created, JSON.kodieren(b), kopf: h)
            case let .ersetzt(b):
                self.json(context, k, .ok, JSON.kodieren(b))
            case let .ungueltig(m):
                self.fehler(context, k, .badRequest, "ungueltige_anfrage", m)
            case .nichtGefunden:
                self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            }
        }
    }
}
