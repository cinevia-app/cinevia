import FilmhortMCP
import FilmhortProtokoll
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Profile wie beim Server (openapi.yaml `/profile`, `PATCH /ich`), nur im Speicher. Zwei Demo-Profile:
/// `pro-1` Familie (Standard) und `pro-2` Kinder (bis FSK 12, ohne PIN). Die Wahl gilt je Geraet,
/// sonst je Token; Merkliste und Titelliste folgen dem aktiven Profil. Vereinfachung gegenueber dem
/// Server: Fortschritt und Versatz bleiben gemeinsam, die PIN liegt im Klartext im Speicher.
struct Profilbestand: Sendable {
    var profile: [Profil]
    var pins: [String: String] = [:]
    /// Konto (`ger-<n>` / `tok-<n>`) -> Profil-ID
    var wahl: [String: String] = [:]
    var zaehler: Int
    var fehlversuche: [String: Int] = [:]

    static let jetzt = "2026-11-09T10:00:00Z"
    static let demo = Profilbestand(profile: [
        Profil(id: "pro-1", name: "Familie", farbe: "#3366CC", symbol: "haus", pinGesetzt: false, standard: true, angelegtAm: jetzt),
        Profil(id: "pro-2", name: "Kinder", farbe: "#33AA55", symbol: "stern", fsk: 12, pinGesetzt: false, standard: false, angelegtAm: jetzt),
    ], zaehler: 2)

    var standard: Profil { profile.first(where: \.standard) ?? profile[0] }
    func aktiv(_ konto: String) -> Profil { wahl[konto].flatMap { id in profile.first { $0.id == id } } ?? standard }
}

extension Beispielrest {
    /// Konto fuer Wahl und Merkliste: das Geraet, sonst das Token.
    static func waehler(_ z: Zugang) -> String { Listen.konto(geraetId: z.geraetId, tokenId: z.tokenId) }

    /// Merkliste haengt am aktiven Profil.
    func konto(_ z: Zugang) -> String { profilbestand.aktiv(Self.waehler(z)).id }

    func aktivesProfil(_ z: Zugang?) -> Profil? { z.map { profilbestand.aktiv(Self.waehler($0)) } }

    /// 403, wenn das Profil den Titel nicht sieht (Altersfreigabe).
    func gesperrt(_ titel: Titel, _ z: Zugang?) -> HTTPAntwort? {
        guard let p = aktivesProfil(z), !p.sieht(fsk: titel.metadaten?.fsk) else { return nil }
        return Self.problem(403, .altersfreigabe, "Titel \(titel.id) ist fuer dieses Profil gesperrt (Altersfreigabe).",
                            detailCode: "altersfreigabe_titel", detailWerte: ["titel_id": .text(titel.id)])
    }

    /// Mediensperre wie beim Server: Datei, Stream, Inhalt, Kapitel und Bilder eines Titels, den das aktive
    /// Profil nicht sieht, geben `403 altersfreigabe`. Eine Datei ist gesperrt, wenn jeder Titel mit ihr
    /// gesperrt ist. Unbekannte IDs laufen weiter (404 beim Handler); `?zugang=` ohne Token hat kein Profil.
    func medienGesperrt(_ ziel: Ziel, _ z: Zugang?) async -> HTTPAntwort? {
        guard let p = aktivesProfil(z) else { return nil }
        let fsk: [Int?]
        switch ziel {
        case let .datei(id), let .stream(id), let .inhalt(id, _), let .kapitel(id):
            fsk = await katalog.fskZurDatei(id)
        case let .poster(id), let .hintergrund(id):
            guard let f = await katalog.fsk(titel: id) else { return nil }
            fsk = [f]
        default: return nil
        }
        guard !fsk.isEmpty, !fsk.contains(where: { p.sieht(fsk: $0) }) else { return nil }
        return Self.problem(403, .altersfreigabe, "Fuer das Profil \(p.name) gesperrt (Altersfreigabe).",
                            detailCode: "altersfreigabe", detailWerte: ["profil": .text(p.name)])
    }

    static func profilFehlt(_ id: String) -> HTTPAntwort {
        problem(404, .nichtGefunden, "Profil \(id) gibt es nicht.", detailCode: "profil_unbekannt", detailWerte: ["profil_id": .text(id)])
    }

    static func profilFeld(_ feld: String, _ text: String) -> HTTPAntwort {
        problem(400, .ungueltigeAnfrage, "\(feld): \(text)", detailCode: "feld_ungueltig", detailWerte: ["feld": .text(feld)])
    }

    /// Feldpruefung wie beim Server; nil, wenn alles passt.
    static func profilPruefen(name: String?, farbe: String?, symbol: String?, fsk: Int?, pin: String?) -> HTTPAntwort? {
        if let n = name, n.isEmpty || n.count > 40 { return profilFeld("name", "1 bis 40 Zeichen") }
        if let f = farbe, f.count != 7 || !f.hasPrefix("#") || !f.dropFirst().allSatisfy(\.isHexDigit) { return profilFeld("farbe", "#RRGGBB") }
        if let s = symbol, s.isEmpty || s.count > 32 || !s.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_" || $0 == "-") }) {
            return profilFeld("symbol", "a-z, 0-9, _ und -")
        }
        if let f = fsk, !Profil.fskStufen.contains(f) { return profilFeld("fsk", "0, 6, 12, 16 oder 18") }
        if let p = pin, !Profil.pinLaengen.contains(p.count) || !p.allSatisfy(\.isNumber) { return profilFeld("pin", "4 bis 8 Ziffern") }
        return nil
    }

    func profileAnfrage(_ a: HTTPAnfrage) -> HTTPAntwort {
        if a.methode == "GET" { return Self.json(200, Liste(profilbestand.profile.sorted { ($0.standard ? 0 : 1, $0.id.count, $0.id) < ($1.standard ? 0 : 1, $1.id.count, $1.id) })) }
        guard let n = Self.lies(ProfilAnlage.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Koerper ist keine ProfilAnlage (name)") }
        if let f = Self.profilPruefen(name: n.name, farbe: n.farbe, symbol: n.symbol, fsk: n.fsk, pin: n.pin) { return f }
        profilbestand.zaehler += 1
        let id = "pro-\(profilbestand.zaehler)"
        let p = Profil(id: id, name: n.name, farbe: n.farbe, symbol: n.symbol, fsk: n.fsk, ohneFskZeigen: n.ohneFskZeigen, pinGesetzt: n.pin != nil,
                       standard: n.standard == true, angelegtAm: Profilbestand.jetzt)
        if p.standard { for i in profilbestand.profile.indices { profilbestand.profile[i].standard = false } }
        profilbestand.profile.append(p)
        profilbestand.pins[id] = n.pin
        protokoll("Profil \(id) \"\(p.name)\" angelegt")
        return Self.json(201, p)
    }

    func profilAnfrage(_ id: String, _ a: HTTPAnfrage) -> HTTPAntwort {
        guard let i = profilbestand.profile.firstIndex(where: { $0.id == id }) else { return Self.profilFehlt(id) }
        switch a.methode {
        case "GET": return Self.json(200, profilbestand.profile[i])
        case "DELETE":
            guard !profilbestand.profile[i].standard else {
                return Self.problem(409, .profilStandard, "Das Standardprofil laesst sich nicht loeschen; erst ein anderes zum Standard machen.",
                                    detailCode: "profil_standard")
            }
            profilbestand.profile.remove(at: i)
            profilbestand.pins[id] = nil
            profilbestand.wahl = profilbestand.wahl.filter { $0.value != id }
            return HTTPAntwort(status: 204, kopf: [], inhalt: .daten(Data()))
        default:
            guard let x = Self.lies(ProfilAenderung.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Koerper ist keine ProfilAenderung") }
            if let f = Self.profilPruefen(name: x.name, farbe: x.farbe.wert, symbol: x.symbol.wert, fsk: x.fsk.wert, pin: x.pin.wert) { return f }
            if x.standard == false { return Self.profilFeld("standard", "ein anderes Profil zum Standard machen") }
            var p = profilbestand.profile[i]
            if let n = x.name { p.name = n }
            func anwenden<T>(_ f: Feldaenderung<T>, _ ziel: inout T?) {
                switch f { case .bleibt: break; case .loeschen: ziel = nil; case let .setzen(w): ziel = w }
            }
            anwenden(x.farbe, &p.farbe)
            anwenden(x.symbol, &p.symbol)
            anwenden(x.fsk, &p.fsk)
            if let o = x.ohneFskZeigen { p.ohneFskZeigen = o }
            var pin = profilbestand.pins[id]
            anwenden(x.pin, &pin)
            profilbestand.pins[id] = pin
            p.pinGesetzt = pin != nil
            if x.standard == true { for j in profilbestand.profile.indices { profilbestand.profile[j].standard = false }; p.standard = true }
            p.geaendertAm = Profilbestand.jetzt
            profilbestand.profile[i] = p
            return Self.json(200, p)
        }
    }

    func ich(_ z: Zugang) -> Ich {
        Ich(tokenId: z.tokenId, name: z.name, rechte: z.rechte, geraetId: z.geraetId, profilId: konto(z))
    }

    /// `PATCH /ich` (und `profil_id` in `PATCH /geraete/{id}`): Wahl mit PIN, 5 Fehlversuche, dann 429.
    func profilWaehlen(_ ziel: String?, pin: String?, fuer waehler: String) -> HTTPAntwort? {
        guard let ziel, !ziel.isEmpty else { profilbestand.wahl[waehler] = nil; return nil }
        guard let p = profilbestand.profile.first(where: { $0.id == ziel }) else {
            return Self.problem(400, .ungueltigeAnfrage, "Profil \(ziel) gibt es nicht.", detailCode: "profil_unbekannt", detailWerte: ["profil_id": .text(ziel)])
        }
        if let soll = profilbestand.pins[p.id] {
            if profilbestand.fehlversuche[p.id, default: 0] >= 5 {
                return Self.problem(429, .zuVieleAnfragen, "Zu viele falsche PINs; in 900 Sekunden wieder versuchen.", kopf: [("Retry-After", "900")],
                                    detailCode: "pin_gesperrt", detailWerte: ["sekunden": .ganz(900)])
            }
            guard pin == soll else {
                profilbestand.fehlversuche[p.id, default: 0] += 1
                return Self.problem(403, .pinFalsch, "PIN fuer das Profil \(p.name) ist falsch.", detailCode: "pin_falsch", detailWerte: ["profil": .text(p.name)])
            }
            profilbestand.fehlversuche[p.id] = nil
        }
        profilbestand.wahl[waehler] = p.id
        return nil
    }

    func ichAendern(_ a: HTTPAnfrage, _ z: Zugang) -> HTTPAntwort {
        guard z.rechte.contains(.steuern) else { return Self.problem(403, .rechtFehlt, Meldung("recht_noetig", ["recht": .text("steuern")])) }
        guard let w = Self.lies(ProfilWahl.self, a) else { return Self.problem(400, .ungueltigeAnfrage, "Koerper ist keine ProfilWahl (profil_id, pin)") }
        if let f = profilWaehlen(w.profilId, pin: w.pin, fuer: Self.waehler(z)) { return f }
        return Self.json(200, ich(z))
    }
}
