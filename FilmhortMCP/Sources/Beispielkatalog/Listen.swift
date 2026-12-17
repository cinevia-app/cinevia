import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Merkliste je Konto wie beim Server (openapi.yaml `/listen/{liste}`), nur im Speicher. Ohne
/// Ereignis `liste.geaendert` (der Beispielserver sendet auch `fortschritt.geaendert` nicht).
extension Katalog {
    public enum ListeSetzen: Sendable, Equatable { case gespeichert(ListenEintrag, neu: Bool), titelUnbekannt }

    public func listenTitel(_ liste: String, konto: String) -> Set<String> { Set((listen[liste + "|" + konto] ?? [:]).keys) }

    public func listenEintrag(_ liste: String, konto: String, titel: String) -> ListenEintrag? {
        listen[liste + "|" + konto]?[titel].map { ListenEintrag(titelId: titel, liste: liste, hinzugefuegtAm: $0) }
    }

    /// Zuletzt aufgenommen zuerst (ISO-Zeitpunkte sortieren als Text richtig), mit Kurzform.
    public func listenEintraege(_ liste: String, konto: String, sprache: String = "de") -> [ListenEintrag] {
        (listen[liste + "|" + konto] ?? [:]).sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map { id, zeit in
            var k = bestand[id].map { kurz($0, sprache: sprache) }
            k?.gemerkt = liste == Listen.merkliste ? true : nil
            return ListenEintrag(titelId: id, liste: liste, hinzugefuegtAm: zeit, titel: k)
        }
    }

    public func listeAufnehmen(_ liste: String, konto: String, titel: String) -> ListeSetzen {
        guard bestand[titel] != nil else { return .titelUnbekannt }
        let s = liste + "|" + konto
        if let z = listen[s]?[titel] { return .gespeichert(ListenEintrag(titelId: titel, liste: liste, hinzugefuegtAm: z), neu: false) }
        let z = jetzt()
        listen[s, default: [:]][titel] = z
        return .gespeichert(ListenEintrag(titelId: titel, liste: liste, hinzugefuegtAm: z), neu: true)
    }

    public func listeEntfernen(_ liste: String, konto: String, titel: String) { listen[liste + "|" + konto]?[titel] = nil }
}

extension Beispielrest {
    func liste(_ name: String, _ q: [String: [String]], _ a: HTTPAnfrage, _ z: Zugang) async -> HTTPAntwort {
        guard Listen.bekannt.contains(name) else { return Self.listeUnbekannt(name) }
        let limit = q["limit"]?.first.flatMap(Int.init) ?? 50
        guard (1...500).contains(limit) else { return Self.ungueltigesFeld("limit", Meldung("bereich", ["von": .ganz(1), "bis": .ganz(500)])) }
        guard let s = TitelFilter.textsprache(q["sprache"]?.first, acceptLanguage: a.kopf["accept-language"]) else {
            return Self.ungueltigesFeld("sprache", Meldung("textsprache"))
        }
        let alle = await katalog.listenEintraege(name, konto: konto(z), sprache: s)
        let start = q["nach"]?.first.flatMap { Int($0.dropFirst()) } ?? 0
        return Self.json(200, Liste(Array(alle.dropFirst(start).prefix(limit)), weiter: start + limit < alle.count ? "o\(start + limit)" : nil))
    }

    func listenEintrag(_ name: String, _ titel: String, _ a: HTTPAnfrage, _ z: Zugang) async -> HTTPAntwort {
        guard Listen.bekannt.contains(name) else { return Self.listeUnbekannt(name) }
        let konto = konto(z)
        switch a.methode {
        case "PUT":
            switch await katalog.listeAufnehmen(name, konto: konto, titel: titel) {
            case .titelUnbekannt: return Self.problem(404, .nichtGefunden, Meldung("titel_unbekannt", ["titel_id": .text(titel)]))
            case let .gespeichert(e, neu): return Self.json(neu ? 201 : 200, e)
            }
        case "DELETE":
            await katalog.listeEntfernen(name, konto: konto, titel: titel)
            return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
        default:
            guard let e = await katalog.listenEintrag(name, konto: konto, titel: titel) else {
                return Self.meldung(404, .nichtGefunden, Meldung("nicht_auf_liste", ["titel_id": .text(titel), "liste": .text(name)]))
            }
            return Self.json(200, e)
        }
    }

    static func listeUnbekannt(_ name: String) -> HTTPAntwort { meldung(404, .nichtGefunden, Meldung("liste_unbekannt", ["liste": .text(name)])) }

    /// Fehler mit `detail_code` und `detail_werte` aus einer Meldung.
    static func meldung(_ status: Int, _ code: Fehlercode, _ m: Meldung) -> HTTPAntwort {
        var f = Fehler(status: status, code: code, detail: m.text)
        f.detailCode = m.code
        f.detailWerte = m.werteOderNil
        let daten = (try? JSONWert.aus(f).daten()) ?? Data()
        return HTTPAntwort(status: status, kopf: [("Content-Type", "application/problem+json")], inhalt: .daten(daten))
    }
}
