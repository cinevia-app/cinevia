import FilmhortProtokoll

// MARK: Nachzug verschwundener Kennungen (Server-Sitzung 63, Auftrag 57 Punkt 2)
//
// Die Ablage (Katalog+Ablage) haelt Kennung, Fortschritt und Merkliste erst seit dem Stand, der sie mitbringt. Was
// vorher aus dem Katalog ging, ist dort nicht: am Pi die 99 Titel der 25 Discs, die am 12.11.2026 verschwanden und am
// 14.11. unter neuen Kennungen wiederkamen. Fuer diesen Fall gibt es den einmaligen Nachzug aus einem aelteren Export
// desselben Servers (`exportieren`, oder `export.json` aus einer Sicherung von damals):
//
// - Betrachtet wird nur, was verschwunden ist: Titel des Exports, deren Kennung es hier nicht mehr gibt.
// - Wiedererkannt wird ein solcher Titel ueber seine Originalfassungen: Kopfsumme, Groesse und Playlist der Datei
//   (Katalog+Umzug); fehlt die Kopfsumme im Export oder hier, Dateiname, Groesse und Playlist. Alle Treffer muessen an genau einem
//   heutigen Titel haengen.
// - Uebertragen wird nur bei gleichem Namen, oder wenn ein Mensch den alten Titel bestaetigt oder gesperrt hatte
//   (er hat die Datei angesehen). Ein falsches Doppel von damals (Dr. House an einem Abbild von Breaking Bad) gibt
//   so nichts an den richtigen Titel von heute weiter.
// - Fortschritt nur, wo der heutige Titel fuer das Profil keinen hat (der heutige ist der neuere); Merkliste und
//   Versatz nur ergaenzend; die Identitaet nur von bestaetigten oder gesperrten Titeln und nur, wenn der heutige
//   nicht selbst bestaetigt oder gesperrt ist.
// - Die Kennungen von heute bleiben. Die alten kommen nicht zurueck: Clients kennen seit dem Wiederauftauchen die
//   neuen, ein zweiter Wechsel braechte sie noch einmal durcheinander.
//
// Ein zweiter Lauf aendert nichts mehr. `probe` rechnet alles in einer Transaktion und rollt sie zurueck.

/// Was ein Nachzug getan hat (oder mit `probe` getan haette).
struct Nachzugbericht: Sendable, Equatable {
    /// Titel des Exports, deren Kennung es hier nicht mehr gibt
    var verschwunden = 0
    /// Davon ueber ihre Dateien einem heutigen Titel zugeordnet (gleicher Name oder bestaetigt)
    var zugeordnet = 0
    /// Davon ueber Dateiname und Groesse statt Kopfsumme
    var ueberName = 0
    var fortschritte = 0
    /// Fortschritt nicht uebernommen, weil der heutige Titel fuer das Profil schon einen hat
    var behalten = 0
    var listen = 0
    var versaetze = 0
    var bestaetigungen = 0
    /// Eine Zeile je Titel, an den etwas ging: "tit-12 -> tit-40 (Alpha): Fortschritt 1, Merkliste 1"
    var uebertragen: [String] = []
    /// Nicht zugeordnete Titel, an denen etwas hing, mit Grund
    var offen: [String] = []
    /// Nicht zugeordnete Titel, an denen nichts hing (nur gezaehlt, je Grund)
    var ohneBefund: [String: Int] = [:]
    var probe = false
    /// Heutige Titel mit neuer Identitaet (Sidecars schreiben)
    var geaendert: [Int64] = []

    var zeilen: [String] {
        var r = ["\(verschwunden) Kennungen des Exports gibt es hier nicht mehr, \(zugeordnet) davon einem heutigen Titel zugeordnet (\(ueberName) ueber Dateiname und Groesse)",
                 "\(fortschritte) Fortschritte, \(listen) Listeneintraege, \(versaetze) Versaetze, \(bestaetigungen) Bestaetigungen uebertragen; \(behalten) Fortschritte nicht (der heutige Titel hat schon einen)"]
        r += uebertragen
        if !offen.isEmpty { r.append("nicht zugeordnet, obwohl etwas daran hing (\(offen.count)):") }
        r += offen.map { "  " + $0 }
        if !ohneBefund.isEmpty {
            r.append("nicht zugeordnet, nichts hing daran: " + ohneBefund.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "))
        }
        r.append(probe ? "Probelauf: nichts geschrieben" : "geschrieben")
        return r
    }
}

extension Katalog {
    /// Uebertraegt Fortschritt, Merkliste, Versatz und Bestaetigungen verschwundener Kennungen aus einem aelteren
    /// Export desselben Servers an die heutigen Titel derselben Dateien. Regeln oben.
    func kennungenNachziehen(_ e: Katalogexport, probe: Bool = false, jetzt: Int64 = Posix.jetzt) throws -> Nachzugbericht {
        guard e.format == Katalogexport.formatName, e.version <= Katalogexport.aktuelleVersion else {
            throw ImportFehler.format("\(e.format) \(e.version)")
        }
        var r = Nachzugbericht(probe: probe)
        func datei(_ pfad: String) -> Substring { pfad.split(separator: "/").last ?? "" }
        do {
            try db.mitSperre {
                try db.transaktion {
                    var da = Set<Int64>()
                    let t = try db.anweisung("SELECT id FROM titel")
                    while try t.zeile() { da.insert(t.zahl(0)) }
                    // Heutige Originalfassungen nach Kopfsumme und nach Dateiname, je mit Groesse und Playlist
                    var nachKopf: [String: [(fassung: Int64, titel: Int64)]] = [:]
                    var nachName: [String: [(fassung: Int64, titel: Int64)]] = [:]
                    /// Wie `nachName`, nur Dateien, deren Kopfsumme der Katalog (noch) nicht kennt
                    var nachNameOhneKopf: [String: [(fassung: Int64, titel: Int64)]] = [:]
                    let f = try db.anweisung("SELECT f.id, f.titel, f.playlist, d.pfad, d.groesse, d.kopf FROM fassung f JOIN datei d ON d.id = f.ort WHERE f.rolle = ? ORDER BY f.id")
                    f.binde(1, DateiRolle.original.rawValue)
                    while try f.zeile() {
                        let x = (fassung: f.zahl(0), titel: f.zahl(1))
                        if let k = f.textOderNil(5) { nachKopf["\(k)|\(f.zahl(4))|\(f.text(2))", default: []].append(x) }
                        let name = "\(datei(f.text(3)))|\(f.zahl(4))|\(f.text(2))"
                        nachName[name, default: []].append(x)
                        if f.textOderNil(5) == nil { nachNameOhneKopf[name, default: []].append(x) }
                    }
                    // Profile: dieselbe Nummer mit demselben Namen wie im Export, sonst ist es nicht dasselbe Profil
                    let hier = Dictionary(try profileRoh().map { ($0.nummer, $0.name) }, uniquingKeysWith: { a, _ in a })
                    let dort = Dictionary((e.profile ?? []).map { ($0.nr, $0.name) }, uniquingKeysWith: { a, _ in a })
                    func profil(_ n: Int64?) -> Int64? {
                        guard let n, let name = hier[n], dort[n] == nil || dort[n] == name else { return nil }
                        return n
                    }
                    func bestaetigt(_ i: Identitaet) -> Bool { i.status == .bestaetigt || i.gesperrt }

                    for alt in e.titel where !da.contains(alt.nr) {
                        r.verschwunden += 1
                        let fortschritte = alt.fortschritte ?? alt.fortschritt.map { [$0] } ?? []
                        let haengt = !fortschritte.isEmpty || !(alt.listen ?? []).isEmpty || !alt.versatz.isEmpty || bestaetigt(alt.identitaet)
                        let kennung = "\(Self.titelKennung(alt.nr)) (\(alt.identitaet.titel))"
                        func nicht(_ grund: String, _ zusatz: String = "") {
                            if haengt { r.offen.append("\(kennung): \(grund)\(zusatz)") } else { r.ohneBefund[grund, default: 0] += 1 }
                        }
                        // Originalfassungen des alten Titels: mit Kopfsumme (Version 4), sonst nur der Ort
                        var originale: [(ort: Katalogexport.Ort, kopf: String?)] = (alt.fassungen ?? [])
                            .filter { $0.rolle == DateiRolle.original.rawValue }.map { ($0.ort, $0.kopf) }
                        if originale.isEmpty { originale = alt.orte.map { ($0, nil) } }
                        var treffer: [Katalogexport.Ort: Int64] = [:]
                        var ziele = Set<Int64>()
                        var ueberName = false
                        for o in originale {
                            var l = o.kopf.flatMap { nachKopf["\($0)|\(o.ort.groesse)|\(o.ort.playlist)"] } ?? []
                            if l.isEmpty {
                                // Kennen beide Seiten eine Kopfsumme und sie passt nicht, ist es eine andere Datei
                                l = (o.kopf == nil ? nachName : nachNameOhneKopf)["\(datei(o.ort.pfad))|\(o.ort.groesse)|\(o.ort.playlist)"] ?? []
                                if !l.isEmpty { ueberName = true }
                            }
                            for x in l { ziele.insert(x.titel) }
                            if let x = l.first { treffer[o.ort.ohneQuelle] = x.fassung }
                        }
                        guard !ziele.isEmpty else { nicht("Datei oder Playlist nicht im Katalog"); continue }
                        guard ziele.count == 1, let neu = ziele.first, let (heute, _, _) = try titelRoh(neu) else {
                            nicht("mehrere heutige Titel", " (\(ziele.sorted().map(Self.titelKennung).joined(separator: ", ")))")
                            continue
                        }
                        guard heute.titel == alt.identitaet.titel || bestaetigt(alt.identitaet) else {
                            nicht("anderer Name", " (heute \(Self.titelKennung(neu)) \(heute.titel))")
                            continue
                        }
                        r.zugeordnet += 1
                        if ueberName { r.ueberName += 1 }
                        var teile: [String] = []

                        var n = 0, behalten = 0
                        for x in fortschritte {
                            guard let p = profil(x.profil) else { continue }
                            let s = try db.anweisung("""
                                INSERT OR IGNORE INTO fortschritt (profil, titel, fassung, position, dauer, gesehen, geaendert, geraet) VALUES (?, ?, NULL, ?, ?, ?, ?, ?)
                                """)
                            s.binde(1, p); s.binde(2, neu); s.binde(3, x.position); s.binde(4, x.dauer); s.binde(5, Int64(x.gesehen ? 1 : 0))
                            s.binde(6, x.geaendert); s.binde(7, x.geraet)
                            try s.fertig()
                            if db.geaenderteZeilen > 0 { n += 1 } else { behalten += 1 }
                        }
                        r.fortschritte += n; r.behalten += behalten
                        if n > 0 { teile.append("Fortschritt \(n)") }
                        if behalten > 0 { teile.append("Fortschritt am heutigen Titel bleibt (\(behalten))") }

                        n = 0
                        for x in alt.listen ?? [] {
                            if x.konto.hasPrefix("pro-"), profil(Zugang.nummer(x.konto, praefix: "pro-")) == nil { continue }
                            let s = try db.anweisung("INSERT OR IGNORE INTO liste_eintrag (liste, konto, titel, hinzugefuegt) VALUES (?, ?, ?, ?)")
                            s.binde(1, x.liste); s.binde(2, x.konto); s.binde(3, neu); s.binde(4, x.hinzugefuegt)
                            try s.fertig()
                            n += db.geaenderteZeilen
                        }
                        r.listen += n
                        if n > 0 { teile.append("Merkliste \(n)") }

                        n = 0
                        for x in alt.versatz {
                            guard let fassung = treffer[x.ort.ohneQuelle], let p = profil(x.profil) else { continue }
                            let s = try db.anweisung("INSERT OR IGNORE INTO versatz (profil, fassung, ton_ms, untertitel_ms, geaendert, geraet) VALUES (?, ?, ?, ?, ?, ?)")
                            s.binde(1, p); s.binde(2, fassung); s.binde(3, x.tonMs); s.binde(4, x.untertitelMs); s.binde(5, x.geaendert); s.binde(6, x.geraet)
                            try s.fertig()
                            n += db.geaenderteZeilen
                        }
                        r.versaetze += n
                        if n > 0 { teile.append("Versatz \(n)") }

                        if bestaetigt(alt.identitaet), !bestaetigt(heute), heute != alt.identitaet {
                            let s = try db.anweisung("UPDATE titel SET identitaet = ?, art = ?, version = version + 1, geaendert = ? WHERE id = ?")
                            s.binde(1, try Self.json(alt.identitaet)); s.binde(2, alt.art); s.binde(3, jetzt); s.binde(4, neu)
                            try s.fertig()
                            r.bestaetigungen += 1
                            r.geaendert.append(neu)
                            teile.append("Bestaetigung")
                        }
                        if !teile.isEmpty { r.uebertragen.append("\(kennung) -> \(Self.titelKennung(neu)): " + teile.joined(separator: ", ")) }
                    }
                    if probe { throw ImportProbe() }
                }
            }
        } catch is ImportProbe {
            return r
        }
        vergessen()
        for n in r.geaendert { sidecarsSchreiben(titel: n, jetzt: jetzt) }
        if r.fortschritte + r.listen + r.versaetze + r.bestaetigungen > 0 {
            logger.notice("Nachzug: \(r.zugeordnet) verschwundene Kennungen zugeordnet, \(r.fortschritte) Fortschritte, \(r.listen) Listeneintraege, \(r.versaetze) Versaetze, \(r.bestaetigungen) Bestaetigungen uebertragen")
        }
        return r
    }
}
