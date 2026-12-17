import FilmhortProtokoll
import Foundation

/// S47: Metadaten je Titel in `GET /titel/{id}` (Sprache ueber `sprache` und `Accept-Language`).
/// S48: Filter und Sortierung in `GET /titel` und `GET /genres` mit Zaehlern.
/// Beide SOLL; ohne Metadaten im Katalog (kein Abgleich, keine IDs) uebersprungen.
extension Pruefung {
    /// Erster Titel der Stichprobe mit Metadaten (Kurzfassung mit `genres`), sonst nil. Die Stichprobe nimmt den ersten
    /// Titel mit Genres im ganzen Katalog vorweg (bis Lauf 64: nur unter den ersten 100).
    func titelMitMetadaten() async throws -> TitelKurz? {
        try await stichprobe().first { ($0.genres ?? []).isEmpty == false }
    }

    func s47() async throws {
        let t = try token()
        guard let kurz = try await titelMitMetadaten() else { throw Ueberspringen(grund: "kein Titel mit Metadaten (genres) im Katalog") }
        let pfad = "/titel/\(kurz.id)"
        let a = try await klient.anfrage("GET", pfad + "?sprache=de", token: t)
        guard pruefe(a.status == 200, "GET \(pfad)?sprache=de: Status \(a.status)") else { return }
        let de = try dekodiere(Titel.self, a, "GET /titel/{id}?sprache=de")
        guard let m = de.metadaten else { pruefe(false, "\(kurz.id): genres in der Kurzfassung, aber keine metadaten im Titel"); return }
        pruefe(m.textsprache == "ger", "sprache=de: textsprache \(m.textsprache ?? "-") statt ger")
        if let f = m.familien {
            // Kurzfassung: Familien in der Textsprache, danach Genres ohne Familie
            let namen = f.filter { $0.id != GenreFamilien.sonstiges }.map(\.name)
            pruefe(Array((kurz.genres ?? []).prefix(namen.count)) == namen, "genres der Kurzfassung \(kurz.genres ?? []) beginnen nicht mit den Familien \(namen)")
            for x in f { if let soll = GenreFamilien.familie(x.id)?.de { pruefe(x.name == soll, "Familie \(x.id): name \(x.name) statt \(soll)") } }
        } else {
            pruefe(m.genres == kurz.genres, "genres im Titel \(m.genres ?? []) und in der Kurzfassung \(kurz.genres ?? []) verschieden")
        }
        if let ids = m.genreIds { pruefe(ids.count == (m.genres ?? []).count, "genre_ids (\(ids.count)) und genres (\(m.genres?.count ?? 0)) verschieden lang") }
        if let b = m.besetzung { pruefe(b.count <= 10, "besetzung mit \(b.count) statt hoechstens 10") }
        if let f = m.fsk { pruefe([0, 6, 12, 16, 18].contains(f), "fsk \(f) ist keine FSK-Stufe") }
        if let d = m.erscheinungsdatum {
            pruefe(d.range(of: #"^\d{4}(-\d{2}-\d{2})?$"#, options: .regularExpression) != nil, "erscheinungsdatum \(d) nicht JJJJ oder JJJJ-MM-TT")
        }
        if let i = m.imdbId { pruefe(i.hasPrefix("tt") && i.dropFirst(2).allSatisfy(\.isNumber), "imdb_id \(i) nicht tt<Ziffern>") }
        if let l = m.laufzeit { pruefe(l > 0, "laufzeit \(l) nicht positiv") }
        if let s = m.sprache { pruefe(Sprachcode.normalisiere(s) == s && s.count == 3, "sprache \(s) nicht ISO 639-2/B") }
        // Englisch ueber den Parameter und ueber Accept-Language
        let b = try await klient.anfrage("GET", pfad + "?sprache=eng", token: t)
        let en = try? Protokoll.decoder.decode(Titel.self, from: b.daten)
        pruefe(b.status == 200 && en?.metadaten?.textsprache == "eng", "sprache=eng: Status \(b.status), textsprache \(en?.metadaten?.textsprache ?? "-") statt eng")
        for x in en?.metadaten?.familien ?? [] {
            if let soll = GenreFamilien.familie(x.id)?.en { pruefe(x.name == soll, "sprache=eng: Familie \(x.id) heisst \(x.name) statt \(soll)") }
        }
        let c = try await klient.anfrage("GET", pfad, kopf: ["Accept-Language": "en-US,en;q=0.9,de;q=0.5"], token: t)
        let al = try? Protokoll.decoder.decode(Titel.self, from: c.daten)
        pruefe(al?.metadaten?.textsprache == "eng", "Accept-Language en-US: textsprache \(al?.metadaten?.textsprache ?? "-") statt eng")
        let d = try await klient.anfrage("GET", pfad + "?sprache=xx", token: t)
        problem(d, 400, "ungueltige_anfrage", "sprache=xx")
        k.hinweise.append("S47: \(kurz.id) mit \(m.genres?.count ?? 0) Genres, Quellen \((m.quellen ?? []).joined(separator: ", "))")
    }

    func s48() async throws {
        let t = try token()
        let g = try await klient.anfrage("GET", "/genres", token: t)
        if g.status == 404, (try? Protokoll.decoder.decode(Fehler.self, from: g.daten))?.detailCode == "pfad_unbekannt" {
            throw Ueberspringen(grund: "Server kennt /genres nicht")
        }
        guard pruefe(g.status == 200, "GET /genres: Status \(g.status)") else { return }
        json(g, "GET /genres")
        let liste = try dekodiere(GenreListe.self, g, "GET /genres")
        pruefe(liste.eintraege.allSatisfy { $0.anzahl >= 1 }, "Genre mit anzahl < 1")
        // `sonstiges` steht mit Familien immer zuletzt (Pi 09.11.2026: 81 nach dokumentation 1)
        let sortiert = liste.eintraege.filter { $0.id != GenreFamilien.sonstiges }
        pruefe(zip(sortiert, sortiert.dropFirst()).allSatisfy { $0.anzahl >= $1.anzahl }, "Genres nicht nach anzahl absteigend")
        guard let erstes = liste.eintraege.first else { throw Ueberspringen(grund: "keine Genres im Katalog") }
        // genre=<id>: genau anzahl Titel, alle mit dem Namen in genres
        let a = try await klient.anfrage("GET", "/titel?limit=500&sprache=de&genre=" + erstes.id, token: t)
        let e = try dekodiere(Suchergebnis.self, a, "GET /titel?genre=")
        pruefe(e.gesamt == erstes.anzahl, "genre=\(erstes.id): \(e.gesamt ?? -1) Titel statt anzahl \(erstes.anzahl)")
        pruefe(e.eintraege.allSatisfy { ($0.genres ?? []).contains(erstes.name) }, "genre=\(erstes.id): Titel ohne \(erstes.name) in genres")
        if liste.eintraege.contains(where: { $0.genres != nil }) { try await familien(liste, t) }
        // jahr_von/jahr_bis und Sortierung
        let j = try await klient.anfrage("GET", "/titel?limit=500&jahr_von=1900&jahr_bis=2100&sortierung=-jahr", token: t)
        let jahre = (try dekodiere(Suchergebnis.self, j, "GET /titel?jahr_von&sortierung=-jahr")).eintraege.map { $0.jahr ?? -1 }
        pruefe(!jahre.contains(-1), "jahr_von/jahr_bis: Titel ohne jahr in der Antwort")
        pruefe(zip(jahre, jahre.dropFirst()).allSatisfy { $0 >= $1 }, "sortierung=-jahr nicht absteigend: \(jahre.prefix(8))")
        let l = try await klient.anfrage("GET", "/titel?limit=500&sortierung=laufzeit", token: t)
        let laufzeiten = (try dekodiere(Suchergebnis.self, l, "GET /titel?sortierung=laufzeit")).eintraege.compactMap(\.laufzeit)
        pruefe(zip(laufzeiten, laufzeiten.dropFirst()).allSatisfy { $0 <= $1 }, "sortierung=laufzeit nicht aufsteigend")
        // fsk=18 schliesst Titel ohne FSK aus, ungueltige Werte geben 400
        for (q, was) in [("fsk=7", "fsk=7"), ("sortierung=bewertung", "sortierung=bewertung"), ("jahr_von=2010&jahr_bis=2000", "jahr_von nach jahr_bis"), ("jahr_von=99", "jahr_von=99")] {
            problem(try await klient.anfrage("GET", "/titel?" + q, token: t), 400, "ungueltige_anfrage", was)
        }
        k.hinweise.append("S48: \(liste.eintraege.count) Genres, haeufigstes \(erstes.name) (\(erstes.anzahl))")
    }

    /// Genre-Familien (`genres` je Eintrag): sonstiges zuletzt, Namen je Sprache, Filter mit Name und Q-ID.
    func familien(_ liste: GenreListe, _ t: String) async throws {
        let e = liste.eintraege
        if let i = e.firstIndex(where: { $0.id == GenreFamilien.sonstiges }) { pruefe(i == e.count - 1, "sonstiges steht nicht zuletzt") }
        for f in e {
            if let soll = GenreFamilien.familie(f.id)?.de { pruefe(f.name == soll, "Familie \(f.id): name \(f.name) statt \(soll)") }
            for g in f.genres ?? [] { pruefe(g.anzahl >= 1 && g.anzahl <= f.anzahl, "\(f.id)/\(g.id): anzahl \(g.anzahl) ausserhalb 1...\(f.anzahl)") }
        }
        let en = try dekodiere(GenreListe.self, try await klient.anfrage("GET", "/genres?sprache=en", token: t), "GET /genres?sprache=en")
        pruefe(en.sprache == "eng" && en.eintraege.map(\.id) == e.map(\.id), "sprache=en: andere Familien oder sprache \(en.sprache)")
        for f in en.eintraege { if let soll = GenreFamilien.familie(f.id)?.en { pruefe(f.name == soll, "sprache=en: \(f.id) heisst \(f.name) statt \(soll)") } }
        guard let erste = e.first(where: { $0.id != GenreFamilien.sonstiges }), let familie = GenreFamilien.familie(erste.id) else { return }
        // Filter mit dem englischen Namen der Familie und mit der Q-ID eines Genres darin
        let nachName = try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=1&genre=" + (familie.en.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? familie.en), token: t), "GET /titel?genre=<Name en>")
        pruefe(nachName.gesamt == erste.anzahl, "genre=\(familie.en): \(nachName.gesamt ?? -1) Titel statt \(erste.anzahl)")
        if let g = erste.genres?.first {
            let nachId = try dekodiere(Suchergebnis.self, try await klient.anfrage("GET", "/titel?limit=1&genre=" + g.id, token: t), "GET /titel?genre=<Q-ID>")
            pruefe(nachId.gesamt == g.anzahl, "genre=\(g.id): \(nachId.gesamt ?? -1) Titel statt \(g.anzahl)")
        }
    }
}
