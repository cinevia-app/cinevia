import FilmhortProtokoll
import NIOCore
import NIOHTTP1

/// `/listen/{liste}` und `/listen/{liste}/{titel_id}`: Listen je Konto (Geraet, sonst Token).
extension AnfrageHandler {
    /// Aktives Profil des Tokens (Geraet, sonst Token, sonst Standardprofil). Im Pool aufrufen.
    static func profil(_ t: Zugang.Token, _ d: Dienste) throws -> ProfilZeile {
        try d.katalog.wirksamesProfil(try d.zugang.profilNummer(t))
    }

    func profil(_ t: Zugang.Token) throws -> ProfilZeile { try Self.profil(t, dienste) }

    /// Bekannte Liste, sonst 404 (die Antwort ist dann raus).
    private func bekannteListe(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String) -> Bool {
        guard Listen.bekannt.contains(name) else {
            fehler(context, k, .notFound, "nicht_gefunden", Meldung("liste_unbekannt", ["liste": .text(name)]))
            return false
        }
        return true
    }

    func listeLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ t: Zugang.Token) {
        guard bekannteListe(context, k, name) else { return }
        let q = Abfrage(k.uri)
        guard let (limit, ab) = seite(context, k, q), let sprache = textsprache(context, k, q) else { return }
        let katalog = dienste.katalog, d = dienste
        katalogImPool(context, k, {
            let p = try Self.profil(t, d)
            return try katalog.listenEintraege(name, konto: p.konto, ohne: try katalog.gesperrteTitel(p), limit: limit, ab: ab, erreichbar: katalog.erreichbarkeit(), sprache: sprache) }) { e, gesamt in
            self.json(context, k, .ok, JSON.kodieren(Liste(e, weiter: ab + limit < gesamt ? "s\(ab + limit)" : nil)))
        }
    }

    func listenEintragLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: Zugang.Token) {
        guard bekannteListe(context, k, name), let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { let konto = try Self.profil(t, d).konto; return try katalog.listenEintrag(name, konto: konto, titel: n) }) { e in
            guard let e else { return self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("nicht_auf_liste", ["titel_id": .text(id), "liste": .text(name)])) }
            self.json(context, k, .ok, JSON.kodieren(e))
        }
    }

    /// `PUT`: aufnehmen, ohne Koerper; 201 beim ersten Mal, sonst 200 mit dem alten Zeitpunkt.
    func listeAufnehmen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: Zugang.Token) {
        guard bekannteListe(context, k, name), let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, d = dienste, jetzt = Posix.jetzt
        imPool(context, k, { let konto = try Self.profil(t, d).konto; return try katalog.listeAufnehmen(name, konto: konto, titel: n, jetzt: jetzt) }) { e in
            switch e {
            case .titelFehlt: self.fehler(context, k, .notFound, "nicht_gefunden", Meldung("titel_unbekannt", ["titel_id": .text(id)]))
            case let .gespeichert(x, neu): self.json(context, k, neu ? .created : .ok, JSON.kodieren(x))
            }
        }
    }

    /// `DELETE`: 204, auch wenn der Titel nicht auf der Liste stand (wie `DELETE /fortschritt/{id}`).
    func listeEntfernen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ name: String, _ id: String, _ t: Zugang.Token) {
        guard bekannteListe(context, k, name), let n = titelNummer(context, k, id) else { return }
        let katalog = dienste.katalog, d = dienste
        imPool(context, k, { let konto = try Self.profil(t, d).konto; return try katalog.listeEntfernen(name, konto: konto, titel: n) }) { _ in
            self.antworte(context, k, .noContent, HTTPHeaders(), koerper: [])
        }
    }
}
