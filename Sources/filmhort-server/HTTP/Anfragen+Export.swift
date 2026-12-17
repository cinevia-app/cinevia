import NIOCore
import NIOHTTP1
import FilmhortProtokoll

extension AnfrageHandler {
    /// `GET /export[?tokens=true]` (Recht `verwalten`): dasselbe JSON wie `filmhort-server
    /// exportieren`, als Download. Einspielen geht nur ueber die CLI (Server gestoppt).
    func exportLiefern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ von: Zugang.Token) {
        let q = Abfrage(k.uri)
        var mitTokens = false
        if let t = q.erster("tokens") {
            guard t == "true" || t == "false" else { return ungueltig(context, k, "tokens", Meldung("wahrheitswert")) }
            mitTokens = t == "true"
        }
        var nur: Katalog.Quelle?
        if let id = q.erster("quelle") {
            guard let quelle = dienste.katalog.quelle(id) else {
                return fehler(context, k, .notFound, "nicht_gefunden", Meldung("quelle_unbekannt", ["quelle_id": .text(id)]))
            }
            nur = quelle
        }
        let katalog = dienste.katalog, zugang = dienste.zugang, jetzt = Posix.jetzt, tokens = mitTokens, teil = nur
        imPool(context, k, { () throws -> (String, String) in
            let e = try katalog.exportieren(zugang: tokens ? try zugang.exportieren() : nil, quelle: teil, jetzt: jetzt)
            return (try e.text(), e.zusammenfassung)
        }) { text, zusammen in
            // Die Fassungen aus dem Umwandler stehen je Titel (`titel[].ableitungen`); die Zahl im Audit
            // und Log zeigt, dass sie drin sind (Befund des Owners am Pi, 10.11.2026)
            let was = (teil.map { "Teilexport \($0.id)" } ?? "Export") + (tokens ? " mit Tokens" : "")
            self.dienste.audit.schreiben("export", von: von.id, ziel: teil?.id, was + ": " + zusammen, jetzt: jetzt)
            self.dienste.logger.info("\(was): \(zusammen)")
            var h = HTTPHeaders()
            h.add(name: "content-disposition", value: "attachment; filename=\"\(Katalogexport.dateiname(jetzt))\"")
            self.json(context, k, .ok, Array(text.utf8), kopf: h)
        }
    }
}
