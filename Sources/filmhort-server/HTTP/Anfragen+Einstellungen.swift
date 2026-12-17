import NIOCore
import NIOHTTP1
import FilmhortProtokoll

extension AnfrageHandler {
    /// `GET /einstellungen` (Recht `verwalten`).
    func einstellungenLesen(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        guard let e = dienste.einstellungen else { return fehler(context, k, .notFound, "nicht_gefunden", Meldung("pfad_unbekannt", ["pfad": .text("/einstellungen")])) }
        json(context, k, .ok, JSON.kodieren(e.lesen()))
    }

    /// `PATCH /einstellungen` (Recht `verwalten`): fehlende Felder bleiben, `null` schaltet aus.
    /// Erstes Feld des PATCH-Koerpers, das weder aenderbar noch ein nur lesbares Feld von `GET /einstellungen` ist.
    static func einstellungenFremdesFeld(_ inhalt: [UInt8]) -> String? {
        guard let o = try? JSON.dekodieren([String: JSONWert].self, inhalt) else { return nil }
        let erlaubt = Set(EinstellungenAenderung.CodingKeys.allCases.map(\.rawValue))
            .union(Einstellungen.CodingKeys.allCases.map(\.rawValue))
        return o.keys.sorted().first { !erlaubt.contains($0) }
    }

    /// `Deprecation` (RFC 9745), wenn der Koerper einen alten Feldnamen statt des neuen benutzt (`Veraltet.felder`).
    static func veraltetKopf(_ inhalt: [UInt8]) -> HTTPHeaders {
        var h = HTTPHeaders()
        // nur, wenn der alte Name statt des neuen kommt (wer die GET-Antwort zuruecksendet, hat beide)
        guard let o = try? JSON.dekodieren([String: JSONWert].self, inhalt),
              Veraltet.alteFelder(in: o.keys).contains(where: { o[Veraltet.felder[$0] ?? ""] == nil }) else { return h }
        h.add(name: "deprecation", value: Veraltet.kopf)
        return h
    }

    func einstellungenAendern(_ context: ChannelHandlerContext, _ k: HTTPRequestHead, _ inhalt: [UInt8], _ von: Zugang.Token) {
        guard let e = dienste.einstellungen else { return fehler(context, k, .notFound, "nicht_gefunden", Meldung("pfad_unbekannt", ["pfad": .text("/einstellungen")])) }
        guard let a = lies(EinstellungenAenderung.self, context, k, inhalt) else { return }
        // Nur bekannte Felder (ein Tippfehler gaebe sonst 200 ohne Wirkung); die nur lesbaren Felder der
        // GET-Antwort duerfen mitkommen und bleiben ohne Wirkung (Sicherheitsdurchsicht Server-Sitzung 24)
        if let fremd = Self.einstellungenFremdesFeld(inhalt) {
            return ungueltig(context, k, fremd, Meldung("wert_unbekannt_bekannt", ["wert": .text(fremd),
                "bekannt": .text(EinstellungenAenderung.bekannt.joined(separator: ", "))]))
        }
        do {
            let geaendert = try e.aendern(a)
            let neu = e.lesen()
            if !geaendert.isEmpty {
                let text = Self.einstellungenText(neu, geaendert)
                dienste.logger.notice("Einstellungen: \(text)")
                dienste.audit.schreiben("einstellungen", von: von.id, text)
            }
            json(context, k, .ok, JSON.kodieren(neu), kopf: Self.veraltetKopf(inhalt))
        } catch let Einstellungsablage.Fehler.ungueltig(feld, m) {
            ungueltig(context, k, feld, m)
        } catch {
            dienste.logger.error("Einstellungen nicht gespeichert: \(error)")
            fehler(context, k, .internalServerError, "intern", Meldung("intern"))
        }
    }

    /// "umwandlung_nachtfenster=23:00-06:30, umwandlungen_je_tag=aus"
    static func einstellungenText(_ e: Einstellungen, _ felder: [String]) -> String {
        typealias K = Einstellungen.CodingKeys
        return felder.map { f -> String in
            let w: String? = switch f {
            case K.umwandlungNachtfenster.rawValue: e.umwandlungNachtfenster
            case K.umwandlungReihenfolge.rawValue: e.umwandlungReihenfolge
            case K.umwandlungGleichzeitig.rawValue: e.umwandlungGleichzeitig.map(String.init)
            case K.umwandlungenJeTag.rawValue: e.umwandlungenJeTag.map(String.init)
            case K.sicherungTaeglich.rawValue: e.sicherungTaeglich
            case K.standbildFreigabe.rawValue: e.standbildFreigabe.map { $0 ? "an" : "aus" }
            case K.untertitelAutomatisch.rawValue: e.untertitelAutomatisch.map { $0 ? "an" : "aus" }
            // Der Schluessel selbst nie in Log und Audit
            case EinstellungenAenderung.CodingKeys.tmdbSchluessel.rawValue: e.tmdbSchluesselGesetzt == true ? "gesetzt" : nil
            default: nil
            }
            return "\(f)=\(w ?? "aus")"
        }.joined(separator: ", ")
    }

    /// `GET /auftraege/uebersicht` (Recht `lesen`).
    func auftragsuebersicht(_ context: ChannelHandlerContext, _ k: HTTPRequestHead) {
        let katalog = dienste.katalog, jetzt = Posix.jetzt
        imPool(context, k, { try katalog.auftragsuebersicht(jetzt: jetzt) }) { u in
            self.json(context, k, .ok, JSON.kodieren(u))
        }
    }
}
