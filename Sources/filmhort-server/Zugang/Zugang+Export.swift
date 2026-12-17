/// Geraete und Tokens fuer `Katalogexport.zugang` (nur mit `--mit-tokens` bzw. `?tokens=true`).
/// Tokens stehen nur als SHA-256 darin, die Geheimnisse bleiben bei den Clients; nach dem Umzug
/// melden sich die Clients deshalb ohne neue Kopplung an. Die Server-ID zieht mit um, damit die
/// Clients den Server wiedererkennen.
extension Zugang {
    func exportieren() throws -> Katalogexport.Zugangsdaten {
        try db.mitSperre {
            var geraete: [Katalogexport.Zugangsdaten.Geraet] = []
            let g = try db.anweisung("SELECT id, name, art, plattform, client, angelegt, faehigkeiten, zuletzt_verbunden, profil FROM geraet ORDER BY id")
            while try g.zeile() {
                geraete.append(.init(id: g.zahl(0), name: g.text(1), art: g.text(2), plattform: g.text(3), client: g.text(4), angelegt: g.zahl(5),
                                     faehigkeiten: g.textOderNil(6), zuletzt: g.zahlOderNil(7), profil: g.zahlOderNil(8)))
            }
            var tokens: [Katalogexport.Zugangsdaten.Token] = []
            let t = try db.anweisung("SELECT id, name, geraet, rechte, hash, angelegt, zuletzt_benutzt, gueltig_bis, profil FROM token ORDER BY id")
            while try t.zeile() {
                tokens.append(.init(id: t.zahl(0), name: t.text(1), geraet: t.zahlOderNil(2), rechte: t.text(3), hash: t.text(4), angelegt: t.zahl(5),
                                    zuletzt: t.zahlOderNil(6), bis: t.zahlOderNil(7), profil: t.zahlOderNil(8)))
            }
            return .init(serverId: serverId, geraete: geraete, tokens: tokens)
        }
    }

    /// Nur in einen Zugang ohne Tokens und Geraete (neuer Rechner), mit den alten Nummern, damit
    /// `geraet` in Fortschritt und Versatz weiter stimmt. Die neue Server-ID gilt nach dem Neustart.
    /// `profile`: alte Profilnummer -> neue (`Importbericht.profilNummern`); eine unbekannte Wahl
    /// faellt weg (Standardprofil).
    func importieren(_ z: Katalogexport.Zugangsdaten, probe: Bool = false, profile: [Int64: Int64] = [:]) throws -> (geraete: Int, tokens: Int) {
        try db.mitSperre {
            let c = try db.anweisung("SELECT (SELECT count(*) FROM token) + (SELECT count(*) FROM geraet)")
            let n = try c.zeile() ? Int(c.zahl(0)) : 0
            try c.fertig()
            guard n == 0 else { throw ImportFehler.zugangNichtLeer(n) }
            if probe { return (z.geraete.count, z.tokens.count) }
            try db.transaktion {
                let g = try db.anweisung("INSERT INTO geraet (id, name, art, plattform, client, angelegt, faehigkeiten, zuletzt_verbunden, profil) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
                for x in z.geraete {
                    g.zuruecksetzen()
                    g.binde(1, x.id); g.binde(2, x.name); g.binde(3, x.art); g.binde(4, x.plattform); g.binde(5, x.client); g.binde(6, x.angelegt)
                    g.binde(7, x.faehigkeiten); g.binde(8, x.zuletzt); g.binde(9, x.profil.flatMap { profile[$0] })
                    try g.fertig()
                }
                let bekannt = Set(z.geraete.map(\.id))
                let t = try db.anweisung("INSERT INTO token (id, name, geraet, rechte, hash, angelegt, zuletzt_benutzt, gueltig_bis, profil) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
                for x in z.tokens {
                    t.zuruecksetzen()
                    t.binde(1, x.id); t.binde(2, x.name); t.binde(3, x.geraet.flatMap { bekannt.contains($0) ? $0 : nil }); t.binde(4, x.rechte)
                    t.binde(5, x.hash); t.binde(6, x.angelegt); t.binde(7, x.zuletzt); t.binde(8, x.bis); t.binde(9, x.profil.flatMap { profile[$0] })
                    try t.fertig()
                }
                if let id = z.serverId {
                    let m = try db.anweisung("INSERT OR REPLACE INTO meta VALUES ('server_id', ?)")
                    m.binde(1, id)
                    try m.fertig()
                }
            }
            return (z.geraete.count, z.tokens.count)
        }
    }
}
