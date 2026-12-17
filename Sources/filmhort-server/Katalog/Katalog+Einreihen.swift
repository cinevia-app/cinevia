import FilmhortProtokoll
import Foundation

/// `POST /auftraege/einreihen` und MCP `dvds_einreihen` (Server-Sitzung 18): `video_umwandeln` fuer alle
/// DVD-Titel mit `umwandlung: moeglich` in einem Zug, damit ein Betreiber den ganzen Bestand (am Pi 199
/// Titel) einreihen kann, ohne jeden Titel oder jede Staffel einzeln zu nennen.
///
/// Reihenfolge: zuerst Filme, angefangene (Fortschritt nicht gesehen, in irgendeinem Profil, zuletzt
/// geschaut zuerst), dann nach Jahr (neuere zuerst, ohne Jahr zuletzt), dann nach Titel; danach Serien,
/// angefangene zuerst, sonst nach Jahr der fruehesten Folge und Name, je Serie Staffel fuer Staffel in Spielreihenfolge. Eine Staffel
/// wird an der Grenze nicht geteilt (ausser sie allein ist groesser als die Grenze).
extension Katalog {
    struct Einreihenplan {
        var filme: [TitelZeile]
        var staffeln: [[TitelZeile]]
        var moeglich: Int { filme.count + staffeln.reduce(0) { $0 + $1.count } }

        /// Die ersten Titel bis `grenze`, Staffeln ganz.
        func auswahl(_ grenze: Int) -> [TitelZeile] {
            var r = Array(filme.prefix(grenze))
            for block in staffeln {
                let frei = grenze - r.count
                guard frei > 0 else { break }
                if block.count <= frei { r += block } else {
                    if r.isEmpty { r += block.prefix(frei) }
                    break
                }
            }
            return r
        }
    }

    /// Kandidaten in der Reihenfolge des Einreihens. Nimmt die Sperre.
    func einreihenPlan() throws -> Einreihenplan {
        try db.mitSperre {
            let alle = try zeilen()
            let offen = try offeneVideoauftraege()
            func serie(_ z: TitelZeile) -> String? { z.identitaet.serie.map(Self.serienKennung) }
            var geschaut: [Int64: Int64] = [:], angefangen = Set<Int64>()
            let f = try db.anweisung("SELECT titel, max(geaendert), min(gesehen) FROM fortschritt GROUP BY titel", ohneVorarbeit: true)
            while try f.zeile() {
                geschaut[f.zahl(0)] = f.zahl(1)
                if f.zahl(2) == 0 { angefangen.insert(f.zahl(0)) }
            }
            // Eine Serie gilt als angefangen, wenn irgendeine Folge einen Fortschritt hat (wie die Warteschlange)
            var serieGeschaut: [String: Int64] = [:]
            for z in alle {
                if let k = serie(z), let g = geschaut[z.id] { serieGeschaut[k] = max(serieGeschaut[k] ?? 0, g) }
            }
            let moeglich = alle.filter { Self.umwandlung($0, auftrag: offen[$0.id]) == .moeglich }
            let filme = moeglich.filter { $0.identitaet.serie == nil }.sorted { a, b in
                let ga = angefangen.contains(a.id) ? geschaut[a.id] : nil, gb = angefangen.contains(b.id) ? geschaut[b.id] : nil
                if (ga != nil) != (gb != nil) { return ga != nil }
                if let ga, let gb, ga != gb { return ga > gb }
                if (a.jahr ?? Int.min) != (b.jahr ?? Int.min) { return (a.jahr ?? Int.min) > (b.jahr ?? Int.min) }
                if a.sortierung != b.sortierung { return a.sortierung < b.sortierung }
                return a.id < b.id
            }
            var jeSerie: [String: [TitelZeile]] = [:], name: [String: String] = [:], jahr: [String: Int] = [:]
            for z in moeglich {
                guard let k = serie(z), let s = z.identitaet.serie else { continue }
                jeSerie[k, default: []].append(z)
                name[k] = s.titel.lowercased()
                if let j = z.jahr { jahr[k] = min(jahr[k] ?? j, j) }
            }
            // wie die Warteschlange: angefangene, dann nach Jahr der fruehesten Folge, dann nach Name
            let serien = jeSerie.keys.sorted { a, b in
                let ga = serieGeschaut[a], gb = serieGeschaut[b]
                if (ga != nil) != (gb != nil) { return ga != nil }
                if let ga, let gb, ga != gb { return ga > gb }
                if (jahr[a] ?? Int.min) != (jahr[b] ?? Int.min) { return (jahr[a] ?? Int.min) > (jahr[b] ?? Int.min) }
                if name[a] != name[b] { return (name[a] ?? "") < (name[b] ?? "") }
                return a < b
            }
            var staffeln: [[TitelZeile]] = []
            for k in serien {
                let folgen = jeSerie[k]!.sorted {
                    let a = $0.identitaet.serie!, b = $1.identitaet.serie!
                    return (a.staffel, a.folge, $0.id) < (b.staffel, b.folge, $1.id)
                }
                var block: [TitelZeile] = []
                for z in folgen {
                    if let l = block.last, l.identitaet.serie!.staffel != z.identitaet.serie!.staffel { staffeln.append(block); block = [] }
                    block.append(z)
                }
                if !block.isEmpty { staffeln.append(block) }
            }
            return Einreihenplan(filme: filme, staffeln: staffeln)
        }
    }

    func einreihen(_ e: Einreihen, jetzt: Int64) async throws -> Einreihung {
        let grenze = min(max(e.grenze ?? Einreihen.grenzeStandard, 1), Einreihen.grenzeHoechstens)
        let plan = try einreihenPlan()
        let auswahl = plan.auswahl(grenze)
        let probe = e.probe == true
        var eintraege = auswahl.map { z in
            Einreihung.Eintrag(titelId: Self.titelKennung(z.id), titel: z.identitaet.titel, jahr: z.jahr,
                               serieId: z.identitaet.serie.map(Self.serienKennung), staffel: z.identitaet.serie?.staffel,
                               folge: z.identitaet.serie?.folge, dauer: z.laufzeit)
        }
        // Ohne Laufzeit aus den Metadaten (Folgen haben meist keine): die Dauer der Originalfassung. Vorher
        // zaehlten nur die Filme, die Vorschau nannte am Pi 30,6 h fuer 11 Filme und 133 Folgen (neunzehnter Lauf).
        try technikDauerNachtragen(&eintraege, titel: auswahl.map(\.id))
        var neu = auswahl.count, abgelehnt: [StapelErgebnis.Ablehnung] = []
        if !probe, !auswahl.isEmpty {
            let ids = eintraege.map(\.titelId)
            let r = try await stapelAnlegen(AuftragsStapel(art: .videoUmwandeln, titelIds: ids, parameter: e.parameter), titel: ids, jetzt: jetzt)
            let jeTitel = Dictionary(r.eintraege.compactMap { a in a.titelId.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
            for i in eintraege.indices {
                eintraege[i].auftragId = jeTitel[eintraege[i].titelId]?.id
                eintraege[i].platz = jeTitel[eintraege[i].titelId]?.platz
            }
            neu = r.neu
            abgelehnt = r.abgelehnt
            let weg = Set(abgelehnt.map(\.titelId))
            eintraege.removeAll { weg.contains($0.titelId) }
        }
        // Zusatz (Server-Sitzung 22): Vorschaubilder fuer DVD-Titel ohne Poster, unabhaengig von der Grenze
        var vorschau: Int?
        if e.vorschaubilder == true {
            let kandidaten = try vorschaubildKandidaten()
            if probe { vorschau = kandidaten.count } else {
                var n = 0
                for t in kandidaten {
                    do {
                        let a = try await auftragVorbereiten(AuftragAnlage(art: .vorschaubild, titelId: Self.titelKennung(t)))
                        if try auftragAnlegen(a, jetzt: jetzt).neu { n += 1 }
                    } catch let f as AuftragsFehler {
                        if case let .ungueltig(_, m) = f { abgelehnt.append(.init(titelId: Self.titelKennung(t), grund: m.text, grundCode: m.code, grundWerte: m.werteOderNil)) }
                    }
                }
                vorschau = n
            }
        }
        let filme = eintraege.filter { $0.serieId == nil }.count
        let dauer = eintraege.compactMap(\.dauer).reduce(0, +)
        let uebrig = plan.moeglich - neu
        var fenster: String?, offen: Bool?
        if let f = umwandlungNachtfenster {
            fenster = Self.uhrzeit(f.von) + "-" + Self.uhrzeit(f.bis)
            offen = f.enthaelt(Nachtfenster.minute(jetzt))
        }
        return Einreihung(probe: probe, moeglich: plan.moeglich, neu: neu, uebrig: uebrig, filme: filme, folgen: eintraege.count - filme,
                          dauer: dauer, titel: eintraege, abgelehnt: abgelehnt, nachtfenster: fenster, nachtfensterOffen: offen,
                          uebersprungen: try einreihenUebersprungen(), vorschaubilder: vorschau,
                          meldung: Einreihung.zusammenfassung(probe: probe, neu: neu, filme: filme, folgen: eintraege.count - filme,
                                                              uebrig: uebrig, dauer: dauer))
    }
}

// MARK: Uebersprungen (Server-Sitzung 19)

extension Katalog {
    /// DVD-Titel und DVD-Abbilder, die beim Einreihen nicht `moeglich` sind, mit Grund. Liest die
    /// Sidecars verwaister Abbilder (wenige KiB je Stueck) ausserhalb der Sperre.
    func einreihenUebersprungen() throws -> [Einreihung.Uebersprungen] {
        typealias U = Einreihung.Uebersprungen
        let (r, verwaist) = try db.mitSperre { () throws -> ([U], [(Quelle, String)]) in
            var r: [U] = []
            let alle = try zeilen()
            let jeId = Dictionary(alle.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var offen: [Int64: (Int64, String)] = [:]
            let a = try db.anweisung("SELECT id, titel, status FROM auftrag WHERE art = 'video_umwandeln' AND status IN ('wartet', 'laeuft') ORDER BY id")
            while try a.zeile() { if offen[a.zahl(1)] == nil { offen[a.zahl(1)] = (a.zahl(0), a.text(2)) } }
            for z in alle.sorted(by: { $0.id < $1.id }) where z.dvd {
                let id = Self.titelKennung(z.id)
                if z.umgewandelt {
                    r.append(U(titelId: id, grund: Meldung("schon_umgewandelt", ["titel_id": .text(id)])))
                } else if let (n, st) = offen[z.id] {
                    r.append(U(titelId: id, grund: Meldung("uebersprungen_auftrag_offen", ["auftrag_id": .text(Self.auftragKennung(n)), "status": .text(st)])))
                }
            }
            // Originale mit MPEG-2 ausserhalb eines Abbilds und Abbilder ohne gelesenes Video
            let f = try db.anweisung("""
                SELECT f.titel, f.art, json_extract(f.technik, '$.video.codec'), d.fehlt IS NOT NULL FROM fassung f JOIN datei d ON d.id = f.ort
                WHERE f.rolle = 'original' AND (f.art IN ('iso', 'img') OR json_extract(f.technik, '$.video.codec') = 'mpeg2') ORDER BY f.titel
                """)
            var gesehen = Set<Int64>()
            while try f.zeile() {
                let t = f.zahl(0)
                guard jeId[t]?.dvd != true, !gesehen.contains(t) else { continue }
                let abbild = ["iso", "img"].contains(f.text(1)), codec = f.textOderNil(2)
                if f.zahl(3) == 1, jeId[t]?.abbildFehlt == true {
                    // Datei fehlt, Sidecar noch da: Titel steht mit `verfuegbar: false` im Katalog (Server-Sitzung 20)
                    gesehen.insert(t); r.append(U(titelId: Self.titelKennung(t), grund: Meldung("uebersprungen_abbild_fehlt")))
                } else if !abbild, codec == VideoCodec.mpeg2.rawValue {
                    gesehen.insert(t); r.append(U(titelId: Self.titelKennung(t), grund: Meldung("video_umwandeln_nur_dvd")))
                } else if abbild, codec == nil {
                    gesehen.insert(t); r.append(U(titelId: Self.titelKennung(t), grund: Meldung("uebersprungen_technik_fehlt")))
                }
            }
            // Abbilder ohne eigene Fassung: gleiche Datei wie eine gezaehlte, oder nicht gelesen
            let namen = Dictionary(quellen.map { ($0.pfad, $0.id) }, uniquingKeysWith: { a, _ in a })
            let d = try db.anweisung("""
                SELECT d.quelle, d.pfad, d.doppel_von, z.pfad,
                       (SELECT f.titel FROM fassung f WHERE f.ort = d.doppel_von AND f.rolle = 'original' ORDER BY f.id LIMIT 1),
                       (SELECT json_extract(f.technik, '$.video.codec') FROM fassung f WHERE f.ort = d.doppel_von ORDER BY f.id LIMIT 1)
                FROM datei d LEFT JOIN datei z ON z.id = d.doppel_von
                WHERE (lower(d.pfad) LIKE '%.iso' OR lower(d.pfad) LIKE '%.img') AND NOT EXISTS (SELECT 1 FROM fassung f WHERE f.ort = d.id)
                ORDER BY d.quelle, d.pfad
                """)
            while try d.zeile() {
                let q = namen[d.text(0)] ?? "qu-?"
                if d.zahlOderNil(2) != nil {
                    // nur, wenn die gezaehlte Datei eine DVD ist (Blu-ray-Abbilder interessieren hier nicht)
                    guard d.textOderNil(5) == VideoCodec.mpeg2.rawValue || d.textOderNil(5) == nil, let t = d.zahlOderNil(4) else { continue }
                    r.append(U(quelleId: q, pfad: d.text(1), grund: Meldung("uebersprungen_gleiche_datei",
                                                                            ["pfad": .text(d.textOderNil(3) ?? "?"), "titel_id": .text(Self.titelKennung(t))])))
                } else {
                    r.append(U(quelleId: q, pfad: d.text(1), grund: Meldung("uebersprungen_nicht_gelesen")))
                }
            }
            var v: [(Quelle, String)] = []
            // Sidecars, deren Datei der Katalog noch festhaelt, stehen oben schon je Titel
            let fest = try db.anweisung("SELECT 1 FROM datei WHERE quelle = ? AND pfad = ? AND fehlt IS NOT NULL")
            for q in quellen {
                for p in verwaisteSidecars[q.pfad] ?? [] where [".iso", ".img"].contains(where: p.lowercased().hasSuffix) {
                    fest.zuruecksetzen(); fest.binde(1, q.pfad); fest.binde(2, p)
                    if try !fest.zeile() { v.append((q, p)) }
                }
            }
            return (r, v)
        }
        // Verwaiste Sidecars: nur DVDs (MPEG-2 oder ein Abbild mit mehreren Titeln ohne Technik)
        var fehlt: [U] = []
        for (q, p) in verwaist {
            guard let s = try? SidecarJeDatei.lesen(zu: q.pfad + "/" + p) else { continue }
            let codec = s.datei.technik?.video?.codec
            guard codec == nil || codec == .mpeg2 else { continue }
            fehlt.append(U(quelleId: q.id, pfad: p, folgen: s.titel.count > 1 ? s.titel.count : nil, grund: Meldung("uebersprungen_abbild_fehlt")))
        }
        return r + fehlt
    }

    /// Fuer Eintraege ohne `dauer`: Dauer aus der Technik der ersten Originalfassung des Titels.
    func technikDauerNachtragen(_ eintraege: inout [Einreihung.Eintrag], titel: [Int64]) throws {
        guard eintraege.contains(where: { $0.dauer == nil }) else { return }
        try db.mitSperre {
            let s = try db.anweisung("SELECT technik FROM fassung WHERE titel = ? AND rolle = 'original' ORDER BY id LIMIT 1")
            for i in eintraege.indices where eintraege[i].dauer == nil {
                s.zuruecksetzen()
                s.binde(1, titel[i])
                if try s.zeile(), let t = try? Self.ausJSON(Technik.self, s.text(0)), let d = t.dauer, d > 0 { eintraege[i].dauer = d.rounded() }
            }
        }
    }
}
