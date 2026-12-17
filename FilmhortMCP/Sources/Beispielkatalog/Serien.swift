import FilmhortProtokoll

/// `GET /serien` und `/serien/{id}/folgen`: Serien aus `identitaet.serie` der Folgen, wie im Server
/// (TMDB-ID, sonst Wikidata-ID, sonst Name; docs/offen.md Nachtrag b).
extension Katalog {
    static func serienKennung(_ s: SerienBezug) -> String {
        if let t = s.tmdbId { return "ser-\(t)" }
        if let w = s.wikidataId { return "ser-\(w)" }
        return "ser-n-" + s.titel.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    /// Folgen je Serie, nach Staffel und Folge.
    func serienGruppen() -> [(id: String, folgen: [Eintrag])] {
        var g: [String: [Eintrag]] = [:]
        for t in alleTitel { if let s = t.identitaet.serie { g[Self.serienKennung(s), default: []].append(t) } }
        return g.map { k, f in
            (k, f.sorted { ($0.identitaet.serie!.staffel, $0.identitaet.serie!.folge, $0.id) < ($1.identitaet.serie!.staffel, $1.identitaet.serie!.folge, $1.id) })
        }.sorted { ($0.folgen[0].identitaet.serie!.titel, $0.id) < ($1.folgen[0].identitaet.serie!.titel, $1.id) }
    }

    public func serien() -> [Serie] {
        serienGruppen().map { id, f in
            var staffeln: [Int: Int] = [:]
            for t in f { staffeln[t.identitaet.serie!.staffel, default: 0] += 1 }
            let stand = f.map { fortschritte[$0.id] }
            let zuletzt = stand.indices.filter { stand[$0] != nil }.max { stand[$0]!.geaendertAm < stand[$1]!.geaendertAm }
            let naechste: Eintrag? = zuletzt.map { i in stand[i]!.gesehen ? f[(i + 1)...].first { fortschritte[$0.id]?.gesehen != true } : f[i] } ?? f.first
            let s = f[0].identitaet.serie!
            // wie beim Server: Poster der ersten Folge, die eines hat (Pruefpunkt S51 fand 404 ohne Demo-Ordner)
            return Serie(id: id, titel: s.titel, tmdbId: s.tmdbId, wikidataId: s.wikidataId,
                         staffeln: staffeln.sorted { $0.key < $1.key }.map { .init(nummer: $0.key, folgen: $0.value) },
                         folgen: f.count, gesehen: stand.filter { $0?.gesehen == true }.count, ersteFolge: kurz(f[0]),
                         naechsteFolge: naechste.map { kurz($0) }, poster: f.lazy.compactMap { self.bilder($0.id)?.poster }.first,
                         verfuegbar: f.contains { verfuegbar($0) })
        }
    }

    public func serienFolgen(_ id: String) -> [TitelKurz]? {
        serienGruppen().first { $0.id == id }.map { $0.folgen.map { kurz($0) } }
    }
}
