import FilmhortProtokoll
import Foundation

/// S38 Sprachcodes (openapi.yaml, Konventionen: Sprachcodes) und S39 Pruefberichte
/// (`GET`/`PUT /titel/{id}/pruefberichte`).
extension Pruefung {
    /// Fuer die Eingabeformen in S38: moeglichst viel abspielbar (auch Abbilder, MPEG-2, DTS), damit
    /// sich ein Titel mit deutscher Spur findet; um Eignung geht es hier nicht.
    static let profilSprachen = """
    {"container": ["mkv", "mp4", "m2ts", "mpeg_ps", "iso", "img", "hls"], "video": ["h264", "hevc", "mpeg2", "vc1", "av1"],
     "hdr": ["sdr", "hdr10", "hlg", "dv5", "dv7", "dv8", "hdr10plus"],
     "audio": ["aac", "ac3", "eac3", "dts", "dtshd", "truehd", "pcm", "flac", "mp2", "opus"], "untertitel": ["pgs", "srt", "webvtt", "vobsub"]}
    """

    /// Ein Sprachwert in der Ausgabe ist ISO 639-2/B: drei Kleinbuchstaben, bereits normalisiert.
    static func istBibliografisch(_ s: String) -> Bool {
        s.count == 3 && Sprachcode.normalisiere(s) == s
    }

    func titelVoll(_ id: String, _ t: String) async throws -> Titel? {
        let a = try await klient.anfrage("GET", "/titel/\(id)", token: t)
        guard a.status == 200 else { return nil }
        return try? Protokoll.decoder.decode(Titel.self, from: a.daten)
    }

    func s38() async throws {
        let t = try token()
        let titel = try await alleTitel()
        guard !titel.isEmpty else { throw Ueberspringen(grund: "Katalog leer") }
        // 1. Ausgaben: Spuren der Fassungen in der B-Form.
        var falsch: [String: Int] = [:]
        var gesehen = 0
        var mitDeutsch: String?
        let profil = try Protokoll.decoder.decode(Faehigkeiten.self, from: Data(Self.profilSprachen.utf8))
        let profilTon = Set(profil.audio)
        /// Fassung, die das Profil abspielen kann, mit deutscher Spur in einem Codec des Profils
        /// (sonst waere der Grund sprache berechtigt).
        func deutschAbspielbar(_ d: Datei) -> Bool {
            guard profil.container.contains(d.technik.container), let v = d.technik.video, profil.video.contains(v.codec) else { return false }
            return d.technik.audio.contains { a in
                Sprachcode.gleich(a.sprache, "de") && (profilTon.contains(a.codec) || a.kern.map(profilTon.contains) == true)
            }
        }
        // Ausgaben an den ersten 20 Titeln und denen mit Angebot aus S15; den Titel fuer die
        // Eingabeformen sucht die Schleife weiter, hoechstens bis Titel 100.
        let ids = Array(k.angebotTitel.prefix(10)) + titel.prefix(Self.hoechstAushandeln).map(\.id).filter { !k.angebotTitel.contains($0) }
        for (n, id) in ids.enumerated() {
            if n >= 20 + min(k.angebotTitel.count, 10), mitDeutsch != nil { break }
            guard let v = try await titelVoll(id, t) else { continue }
            for d in v.fassungen {
                let werte = (d.technik.audio.compactMap(\.sprache)) + (d.technik.untertitel.compactMap(\.sprache))
                for s in werte {
                    gesehen += 1
                    if !Self.istBibliografisch(s) { falsch[s, default: 0] += 1 }
                }
                if mitDeutsch == nil, deutschAbspielbar(d) { mitDeutsch = v.id }
            }
        }
        guard gesehen > 0 else { throw Ueberspringen(grund: "keine Spur mit sprache in den ersten Titeln") }
        let liste = falsch.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value)x)" }.joined(separator: ", ")
        pruefe(falsch.isEmpty, "Sprachen nicht als ISO 639-2/B: \(liste); erwartet z. B. ger statt de oder deu")

        // 2. Eingaben: sprachen in jeder Form ergeben dieselbe Bewertung.
        guard let id = mitDeutsch else {
            k.hinweise.append("S38: kein Titel mit abspielbarer deutscher Tonspur; Eingabeformen nicht geprueft.")
            return
        }
        k.hinweise.append("S38: Eingabeformen de, ger, deu, de-DE an \(id) geprueft (abspielbare deutsche Tonspur).")
        var gruende: [String: [String]] = [:]
        var angebotFalsch: Set<String> = []
        for form in ["de", "ger", "deu", "de-DE"] {
            let koerper = Data("{\"titel_id\": \"\(id)\", \"faehigkeiten\": \(Self.profilSprachen), \"sprachen\": [\"\(form)\"]}".utf8)
            let a = try await klient.anfrage("POST", "/wiedergabe/aushandeln", json: koerper, token: t)
            guard pruefe(a.status == 200, "aushandeln mit sprachen [\(form)]: Status \(a.status) statt 200") else { continue }
            let r = try dekodiere(AushandelnAntwort.self, a, "aushandeln")
            gruende[form] = r.angebote.flatMap { ($0.einschraenkungen ?? []).map(\.code.rawValue) }.filter { $0 == "sprache" }
            for x in r.angebote {
                for s in (x.audio ?? []).compactMap(\.sprache) + (x.untertitel ?? []).compactMap(\.sprache) where !Self.istBibliografisch(s) {
                    angebotFalsch.insert(s)
                }
            }
        }
        let mitGrund = gruende.filter { !$0.value.isEmpty }.keys.sorted()
        pruefe(mitGrund.isEmpty, "\(id) hat deutschen Ton, aber aushandeln meldet Grund sprache fuer sprachen \(mitGrund.map { "[\($0)]" }.joined(separator: ", "))")
        pruefe(angebotFalsch.isEmpty, "Angebote nennen Sprachen nicht als ISO 639-2/B: \(angebotFalsch.sorted().joined(separator: ", "))")
    }

    func s39() async throws {
        let t = try token()
        let titel = try await ersterTitel()
        let a = try await klient.anfrage("GET", "/titel/\(titel)/pruefberichte", token: t)
        if a.status == 404, Self.pfadFehlt(a) { throw Abbruch(grund: "GET /titel/{id}/pruefberichte fehlt (404)") }
        guard pruefe(a.status == 200, "GET /titel/\(titel)/pruefberichte: Status \(a.status) statt 200") else { return }
        json(a, "GET /titel/{id}/pruefberichte")
        let liste = try dekodiere(Liste<Pruefbericht>.self, a, "GET /titel/{id}/pruefberichte")
        for b in liste.eintraege {
            let wo = "Bericht \(b.id ?? "?")"
            pruefe(b.menues == .nichtGeprueft, "\(wo): menues \(b.menues.rawValue) statt nicht_geprueft")
            if let w = b.widerspruch { meldungen.append("\(wo): \(w)") }
            pruefe(b.titelId == nil || b.titelId == titel, "\(wo): titel_id \(b.titelId ?? "") statt \(titel)")
        }
        let zeiten = liste.eintraege.map(\.geprueftAm)
        pruefe(zeiten == zeiten.sorted(by: >), "Berichte nicht neueste zuerst: \(zeiten)")
        let v = try await titelVoll(titel, t)
        if let neuester = liste.eintraege.first {
            pruefe(v?.letztePruefung?.berichtId == neuester.id, "letzte_pruefung im Titel \(v?.letztePruefung?.berichtId ?? "fehlt") statt \(neuester.id ?? "?")")
        } else {
            pruefe(v?.letztePruefung == nil, "letzte_pruefung gesetzt, aber keine Berichte")
        }
        let b = try await klient.anfrage("GET", "/titel/tit-gibtesnicht/pruefberichte", token: t)
        problem(b, 404, "nicht_gefunden", "Pruefberichte zu unbekanntem Titel")

        // Widerspruechlicher Bericht wird abgelehnt (schreibt nichts).
        guard let datei = v?.fassungen.first?.id else { return }
        let falsch = Pruefbericht(dateiId: datei, geprueftAm: "2026-11-08T00:00:00Z", geraet: .init(modell: "protokoll-pruefen"),
                                  software: .init(name: "protokoll-pruefen", version: "0"), ebenen: [.innen], ergebnis: .bestanden,
                                  abweichungen: [.init(merkmal: "dauer", soll: .ganz(1), ist: .ganz(2))])
        let c = try await klient.anfrage("PUT", "/titel/\(titel)/pruefberichte", json: Self.kodiere(falsch), token: t)
        if c.status == 403 {
            k.hinweise.append("S39: Token ohne pflegen, PUT nicht geprueft.")
            return
        }
        problem(c, 400, "ungueltige_anfrage", "PUT mit ergebnis bestanden und einer Abweichung")
    }
}
