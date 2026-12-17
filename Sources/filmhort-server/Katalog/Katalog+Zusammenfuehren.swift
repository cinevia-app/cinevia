import FilmhortProtokoll

/// Zwei Dateien desselben Films (MKV in der Mediathek, Abbild im Archiv) als **ein** Titel mit zwei
/// Fassungen (docs/offen.md, Server-Sitzung 3 Block 4). Zusammen gehoeren zwei Filme (`art: film`,
/// ohne `serie`), wenn
/// - ihr Dateinamen-Stamm gleich ist (Name ohne Endung, ohne Jahr in Klammern, nur Buchstaben und
///   Ziffern: `Blade Runner 2049 (2017).mkv` und `blade-runner-2049/blade-runner-2049.img`), oder
/// - einer bestaetigt ist und der andere dieselbe TMDB- oder Wikidata-ID traegt.
/// In beiden Faellen duerfen sich Jahr, TMDB- und Wikidata-ID nicht widersprechen. Gleiche IDs allein
/// reichen nicht: die Vorschlaege aus der Bestandsliste geben Kinofassung und Langfassung (Deadpool 2,
/// Super Duper Cut) dieselbe ID, und ein falscher Vorschlag wuerde zwei Filme verschmelzen.
///
/// Solche Gruppen (gleiche ID, anderer Stamm, keiner bestaetigt) nennt `GET /pruefen` als
/// `gleiche_filme`; `POST /pruefen/gleiche-filme` legt sie zusammen oder merkt sich je Paar in der
/// Tabelle `getrennt`, dass es verschiedene Filme sind (Server-Sitzung 4, docs/offen.md 36).
extension Katalog {
    /// Zwei Titel, kleinere Nummer zuerst.
    struct Paar: Hashable {
        var a: Int64, b: Int64
        init(_ x: Int64, _ y: Int64) { a = min(x, y); b = max(x, y) }
    }

    /// Stamm fuer den Vergleich; leer, wenn nichts bleibt.
    static func dateistamm(_ pfad: String) -> String {
        var name = String(pfad.split(separator: "/").last ?? "")
        if let p = name.lastIndex(of: "."), p > name.startIndex { name = String(name[..<p]) }
        // "(2017)" und "[2017]"
        var ohneJahr = ""
        var rest = Substring(name)
        while let a = rest.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            let zu: Character = rest[a] == "(" ? ")" : "]"
            guard let b = rest[a...].firstIndex(of: zu) else { break }
            let innen = rest[rest.index(after: a)..<b]
            ohneJahr += rest[..<a]
            if !(innen.count == 4 && innen.allSatisfy(\.isNumber)) { ohneJahr += rest[a...b] }
            rest = rest[rest.index(after: b)...]
        }
        ohneJahr += rest
        return Suche.woerter(ohneJahr).joined()
    }

    struct Filmzeile {
        var id: Int64
        var identitaet: Identitaet
        var staemme: Set<String>
        var fortschritt: Int64?
    }

    /// Passen die Angaben zusammen (kein Widerspruch bei Jahr, TMDB, Wikidata)?
    static func vertraeglich(_ a: Identitaet, _ b: Identitaet) -> Bool {
        func gleich<T: Equatable>(_ x: T?, _ y: T?) -> Bool { x == nil || y == nil || x == y }
        return gleich(a.jahr, b.jahr) && gleich(a.tmdbId, b.tmdbId) && gleich(a.wikidataId, b.wikidataId)
    }

    static func gleicheID(_ a: Identitaet, _ b: Identitaet) -> Bool {
        (a.tmdbId != nil && b.tmdbId == a.tmdbId) || (a.wikidataId != nil && b.wikidataId == a.wikidataId)
    }

    /// Union-Find ueber Titelnummern; eine Vereinigung nur, wenn die ganze Gruppe vertraeglich bleibt
    /// und kein Paar darin als `getrennt` vermerkt ist.
    struct Gruppierung {
        let filme: [Filmzeile]
        let getrennt: Set<Paar>
        var eltern: [Int64: Int64]

        init(_ filme: [Filmzeile], getrennt: Set<Paar>) {
            self.filme = filme
            self.getrennt = getrennt
            eltern = Dictionary(uniqueKeysWithValues: filme.map { ($0.id, $0.id) })
        }

        func wurzel(_ x: Int64) -> Int64 { var x = x; while let p = eltern[x], p != x { x = p }; return x }

        mutating func vereine(_ a: Filmzeile, _ b: Filmzeile) {
            guard a.id != b.id, vertraeglich(a.identitaet, b.identitaet) else { return }
            let x = wurzel(a.id), y = wurzel(b.id)
            guard x != y else { return }
            let gx = filme.filter { wurzel($0.id) == x }, gy = filme.filter { wurzel($0.id) == y }
            guard gx.allSatisfy({ p in gy.allSatisfy { vertraeglich(p.identitaet, $0.identitaet) && !getrennt.contains(Paar(p.id, $0.id)) } })
            else { return }
            eltern[max(x, y)] = min(x, y)
        }

        /// Gruppen mit mehr als einem Titel, je Gruppe zuerst der, der bleibt.
        func gruppen() -> [[Filmzeile]] {
            var g: [Int64: [Filmzeile]] = [:]
            for f in filme { g[wurzel(f.id), default: []].append(f) }
            return g.values.filter { $0.count > 1 }.map { $0.sorted { Katalog.rang($0) > Katalog.rang($1) } }
                .sorted { $0[0].id < $1[0].id }
        }
    }

    static func rang(_ f: Filmzeile) -> (Int, Int, Int, Int64) {
        let s = f.identitaet.status
        return (f.identitaet.gesperrt ? 1 : 0, s == .bestaetigt ? 3 : s == .vorschlag ? 2 : 1, f.fortschritt == nil ? 0 : 1, -f.id)
    }

    /// Gruppen von Titeln, die ein Film sind; je Gruppe zuerst der, der bleibt.
    static func gleicheFilme(_ filme: [Filmzeile], getrennt: Set<Paar> = []) -> [[Filmzeile]] {
        var u = Gruppierung(filme, getrennt: getrennt)
        var jeStamm: [String: [Filmzeile]] = [:]
        for f in filme { for s in f.staemme where !s.isEmpty { jeStamm[s, default: []].append(f) } }
        for g in jeStamm.values { for b in g.dropFirst() { u.vereine(g[0], b) } }
        for a in filme where a.identitaet.status == .bestaetigt {
            for b in filme where gleicheID(a.identitaet, b.identitaet) { u.vereine(a, b) }
        }
        return u.gruppen()
    }

    /// Moeglicherweise derselbe Film: gleiche TMDB- oder Wikidata-ID, vertraeglich, nicht als
    /// `getrennt` vermerkt. Nach `gleicheFilme` (das Einlesen hat die sicheren schon zusammengelegt).
    static func moeglichGleicheFilme(_ filme: [Filmzeile], getrennt: Set<Paar>) -> [[Filmzeile]] {
        var u = Gruppierung(filme, getrennt: getrennt)
        var jeID: [String: [Filmzeile]] = [:]
        for f in filme {
            if let t = f.identitaet.tmdbId { jeID["t\(t)", default: []].append(f) }
            if let w = f.identitaet.wikidataId { jeID["w\(w)", default: []].append(f) }
        }
        for g in jeID.values.sorted(by: { $0[0].id < $1[0].id }) { for b in g.dropFirst() { u.vereine(g[0], b) } }
        return u.gruppen()
    }

    /// Ohne Sperre (Aufrufer haelt sie): alle Filme ohne Serie mit Dateistaemmen und Fortschritt.
    /// `ausSpeicher`: Identitaeten aus der geltenden Titelliste (nur lesende Wege wie /pruefen;
    /// Einlesen und Entscheiden lesen die Tabelle, mitten in einer Transaktion gilt die Liste nicht).
    func filmzeilen(ausSpeicher: Bool = false) throws -> [Filmzeile] {
        var stand: [Int64: Int64] = [:]
        let p = try db.anweisung("SELECT titel, max(geaendert) FROM fortschritt GROUP BY titel")
        while try p.zeile() { stand[p.zahl(0)] = p.zahl(1) }
        var staemme: [Int64: Set<String>] = [:]
        let d = try db.anweisung("SELECT f.titel, d.pfad FROM fassung f JOIN datei d ON d.id = f.ort")
        while try d.zeile() { staemme[d.zahl(0), default: []].insert(Self.dateistamm(d.text(1))) }
        var filme: [Filmzeile] = []
        // Identitaeten aus der Titelliste, wenn sie gerade gilt (jede Aenderung verwirft sie); sonst
        // aus der Tabelle. Spart bei /pruefen das zweite Lesen aller Identitaeten (offen.md 56).
        if ausSpeicher, let z = titelSpeicher {
            for x in z where x.art == .film && x.identitaet.serie == nil {
                filme.append(Filmzeile(id: x.id, identitaet: x.identitaet, staemme: staemme[x.id] ?? [], fortschritt: stand[x.id]))
            }
            return filme.sorted { $0.id < $1.id }
        }
        let t = try db.anweisung("SELECT id, identitaet FROM titel WHERE art = 'film' ORDER BY id")
        while try t.zeile() {
            let i = try Self.ausJSON(Identitaet.self, t.text(1))
            guard i.serie == nil else { continue }
            filme.append(Filmzeile(id: t.zahl(0), identitaet: i, staemme: staemme[t.zahl(0)] ?? [], fortschritt: stand[t.zahl(0)]))
        }
        return filme
    }

    /// Ohne Sperre (Aufrufer haelt sie).
    func getrenntePaare() throws -> Set<Paar> {
        var r = Set<Paar>()
        let s = try db.anweisung("SELECT a, b FROM getrennt")
        while try s.zeile() { r.insert(Paar(s.zahl(0), s.zahl(1))) }
        return r
    }

    /// `gleiche_filme` der Pruefliste (`GET /pruefen`, MCP `offene_zuordnungen`); mit `nurTitel`
    /// nur Gruppen, in denen einer davon steht.
    func gleicheFilmeListe(nurTitel: Set<String> = []) throws -> [GleicheFilme] {
        let zeilen = Dictionary(try db.mitSperre { try self.zeilen() }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let erreichbar = erreichbarkeit()
        return try gleicheFilmeVorschlaege().compactMap { g -> GleicheFilme? in
            let kurz = g.titel.compactMap { zeilen[$0].map { Self.kurz($0, erreichbar: erreichbar) } }
            guard kurz.count > 1, nurTitel.isEmpty || kurz.contains(where: { nurTitel.contains($0.id) }) else { return nil }
            let ids = [g.tmdbId.map { "TMDB-ID \($0)" }, g.wikidataId.map { "Wikidata \($0)" }].compactMap { $0 }
            let m = Meldung("gleiche_id_anderer_name", ["ids": .liste(ids.map { .text($0) })])
            return GleicheFilme(titel: kurz, tmdbId: g.tmdbId, wikidataId: g.wikidataId, grund: m.text, grundCode: m.code, grundWerte: m.werteOderNil)
        }
    }

    /// Fuer `GET /pruefen`: Gruppen mit gemeinsamer ID, zuerst der Titel, der bleiben wuerde.
    func gleicheFilmeVorschlaege() throws -> [(titel: [Int64], tmdbId: Int?, wikidataId: String?)] {
        try db.mitSperre {
            _ = try zeilen()
            let gruppen = Self.moeglichGleicheFilme(try filmzeilen(ausSpeicher: true), getrennt: try getrenntePaare())
            return gruppen.map { g in
                func gemeinsam<T: Hashable>(_ f: (Identitaet) -> T?) -> T? {
                    let w = Set(g.compactMap { f($0.identitaet) })
                    return w.count == 1 && g.allSatisfy({ f($0.identitaet) != nil }) ? w.first : nil
                }
                return (g.map(\.id), gemeinsam(\.tmdbId) ?? g.compactMap(\.identitaet.tmdbId).first,
                        gemeinsam(\.wikidataId) ?? g.compactMap(\.identitaet.wikidataId).first)
            }
        }
    }

    enum GleicheFilmeAntwort {
        case nichtGefunden(Int64)
        case nichtVertraeglich(Meldung)
        case zusammengelegt(bleibt: Int64, weg: [Int64])
        case getrennt
    }

    /// `POST /pruefen/gleiche-filme`.
    func gleicheFilmeEntscheiden(_ titel: [Int64], zusammenlegen: Bool) throws -> GleicheFilmeAntwort {
        let r = try db.mitSperre {
            let r = try db.transaktion { () throws -> GleicheFilmeAntwort in
                let filme = try filmzeilen()
                var g: [Filmzeile] = []
                for n in titel {
                    guard let f = filme.first(where: { $0.id == n }) else {
                        if try titelRoh(n) == nil { return .nichtGefunden(n) }
                        return .nichtVertraeglich(Meldung("kein_film_ohne_serie", ["titel_id": .text(Self.titelKennung(n))]))
                    }
                    g.append(f)
                }
                if !zusammenlegen {
                    let s = try db.anweisung("INSERT OR IGNORE INTO getrennt (a, b) VALUES (?, ?)")
                    for (i, x) in g.enumerated() { for y in g[(i + 1)...] {
                        let p = Paar(x.id, y.id)
                        s.zuruecksetzen(); s.binde(1, p.a); s.binde(2, p.b); try s.fertig()
                    } }
                    logger.notice("Titel \(g.map { Self.titelKennung($0.id) }.joined(separator: ", ")) als verschiedene Filme vermerkt")
                    return .getrennt
                }
                for (i, x) in g.enumerated() { for y in g[(i + 1)...] where !Self.vertraeglich(x.identitaet, y.identitaet) {
                    let a = x.identitaet, b = y.identitaet
                    let (code, wa, wb) = a.tmdbId != b.tmdbId ? ("verschiedene_tmdb", a.tmdbId.map(String.init) ?? "-", b.tmdbId.map(String.init) ?? "-")
                        : a.wikidataId != b.wikidataId ? ("verschiedene_wikidata", a.wikidataId ?? "-", b.wikidataId ?? "-")
                        : ("verschiedene_jahre", a.jahr.map(String.init) ?? "-", b.jahr.map(String.init) ?? "-")
                    return .nichtVertraeglich(Meldung(code, ["titel_a": .text(Self.titelKennung(x.id)), "titel_b": .text(Self.titelKennung(y.id)),
                                                             "wert_a": .text(wa), "wert_b": .text(wb)]))
                } }
                let sortiert = g.sorted { Self.rang($0) > Self.rang($1) }
                let weg = try legeZusammen(sortiert)
                // Ein frueheres "getrennt" zwischen ihnen gilt nicht mehr
                try db.ausfuehren("DELETE FROM getrennt WHERE a NOT IN (SELECT id FROM titel) OR b NOT IN (SELECT id FROM titel)")
                return .zusammengelegt(bleibt: sortiert[0].id, weg: weg)
            }
            // nach dem COMMIT, noch unter der Sperre: nur die betroffenen Zeilen der Titelliste
            if case let .zusammengelegt(bleibt, weg) = r { vergessenOhneSperre(titel: [bleibt] + weg) }
            return r
        }
        if case let .zusammengelegt(bleibt, weg) = r {
            for t in weg { ereignisse?.senden(.titelEntfernt, ["titel_id": .text(Self.titelKennung(t))]) }
            ereignisse?.senden(.titelGeaendert, ["titel_id": .text(Self.titelKennung(bleibt))])
            sidecarsSchreiben(titel: bleibt)
        }
        return r
    }

    /// Ohne Sperre, in einer Transaktion: die Fassungen der uebrigen an den ersten. Liefert die weggefallenen.
    private func legeZusammen(_ g: [Filmzeile]) throws -> [Int64] {
        let fassung = try db.anweisung("UPDATE fassung SET titel = ? WHERE titel = ?")
        let bericht = try db.anweisung("UPDATE pruefbericht SET titel = ? WHERE titel = ?")
        // Fortschritt je Profil: der juengere Stand gilt (Profile, Server-Sitzung 14)
        let fortschritt = try db.anweisung("""
            INSERT OR REPLACE INTO fortschritt (profil, titel, fassung, position, dauer, gesehen, geaendert, geraet)
            SELECT f.profil, ?1, f.fassung, f.position, f.dauer, f.gesehen, f.geaendert, f.geraet FROM fortschritt f
            WHERE f.titel = ?2 AND f.geaendert > coalesce((SELECT g.geaendert FROM fortschritt g WHERE g.profil = f.profil AND g.titel = ?1), -1)
            """)
        let loeschen = try db.anweisung("DELETE FROM titel WHERE id = ?")
        // Listen: der Eintrag zieht zum bleibenden Titel (steht er dort schon, bleibt der aeltere Zeitpunkt)
        let liste = try db.anweisung("""
            INSERT INTO liste_eintrag (liste, konto, titel, hinzugefuegt)
            SELECT liste, konto, ?, hinzugefuegt FROM liste_eintrag WHERE titel = ?
            ON CONFLICT (liste, konto, titel) DO UPDATE SET hinzugefuegt = min(hinzugefuegt, excluded.hinzugefuegt)
            """)
        let ziel = g[0]
        var weg: [Int64] = []
        for x in g.dropFirst() {
            fassung.zuruecksetzen(); fassung.binde(1, ziel.id); fassung.binde(2, x.id); try fassung.fertig()
            bericht.zuruecksetzen(); bericht.binde(1, ziel.id); bericht.binde(2, x.id); try bericht.fertig()
            liste.zuruecksetzen(); liste.binde(1, ziel.id); liste.binde(2, x.id); try liste.fertig()
            fortschritt.zuruecksetzen(); fortschritt.binde(1, ziel.id); fortschritt.binde(2, x.id); try fortschritt.fertig()
            loeschen.zuruecksetzen(); loeschen.binde(1, x.id); try loeschen.fertig()
            weg.append(x.id)
        }
        logger.notice("Titel \(Self.titelKennung(ziel.id)) (\(ziel.identitaet.titel)) nimmt die Fassungen von \(weg.map { Self.titelKennung($0) }.joined(separator: ", ")) auf")
        if !weg.isEmpty {
            try db.ausfuehren("DELETE FROM fortschritt WHERE titel NOT IN (SELECT id FROM titel)")
            try db.ausfuehren("DELETE FROM liste_eintrag WHERE titel NOT IN (SELECT id FROM titel)")
            try db.ausfuehren("DELETE FROM abgleich WHERE titel NOT IN (SELECT id FROM titel)")
            try db.ausfuehren("DELETE FROM metadaten WHERE titel NOT IN (SELECT id FROM titel)")
        }
        return weg
    }

    /// Nach dem Einlesen: gleiche Filme zusammenlegen. Liefert die weggefallenen und die bleibenden Titel.
    func gleicheFilmeZusammenfuehren() throws -> (weg: [Int64], bleibt: [Int64]) {
        try db.mitSperre {
            let r = try db.transaktion { () throws -> ([Int64], [Int64]) in
                var weg: [Int64] = [], bleibt: [Int64] = []
                for g in Self.gleicheFilme(try filmzeilen(), getrennt: try getrenntePaare()) {
                    weg += try legeZusammen(g)
                    bleibt.append(g[0].id)
                }
                return (weg, bleibt)
            }
            vergessenOhneSperre(titel: r.0 + r.1)
            return r
        }
    }
}
