import FilmhortProtokoll

/// Automatische Warteschlange fuer den Begleitton (Auftrag Server 70, Vorgabe 7 und 8): mit `begleitton_automatisch`
/// (Vorgabe aus) legt der Server je betroffener Fassung genau einen `ton_umwandeln`-Auftrag mit `parameter.begleitton`
/// an, immer nur einen zur Zeit, auch fuer kuenftig eingelesene Discs.
///
/// - Betroffen: Original-Fassungen (Blu-ray-Playlist in einem Abbild oder MKV), die in einer Sprache nur DTS, DTS-HD
///   oder TrueHD tragen (`begleittonBetroffen`), ohne gueltige Tondatei.
/// - Reihenfolge: zuletzt gesehen oder angefangen zuerst (Wiedergabestand irgendeines Profils), dann Filme, dann Folgen,
///   sonst nach Anlage.
/// - Idempotent: nichts Neues, solange ein Begleitton-Auftrag wartet oder laeuft; eine Fassung mit zwei gescheiterten
///   Versuchen kommt nicht mehr von selbst (von Hand geht es weiter).
/// - Platz: vor jedem Auftrag auf der Quelle der Fassung mindestens 200 GB frei, sonst haelt die Schlange an (`platz`).
/// - Wiedergabe: laeuft gerade ein Stream, beginnt kein neuer (`wiedergabe`); ein laufender rechnet mit `nice` und
///   `ionice -c 3` weiter (der Umwandler liest nur, wenn die Platte sonst nichts zu tun hat).
extension Katalog {
    static let begleittonPlatzMindestens: Int64 = 200_000_000_000
    static let begleittonVersuche = 2

    func begleittonEinstellen(automatisch: Bool) {
        db.mitSperre { begleittonAutomatisch = automatisch }
    }

    struct BegleittonKandidat: Sendable, Equatable {
        var fassung: Int64
        var titel: Int64
        var quelle: String
        var pfad: String
    }

    /// Betroffene Fassungen in der Reihenfolge der Schlange, mit Angabe, ob sie schon eine gueltige Tondatei haben (in
    /// der Sperre).
    func begleittonBetroffeneFassungen() throws -> [(kandidat: BegleittonKandidat, gueltig: Bool, ungueltig: Bool)] {
        let s = try db.anweisung("""
            SELECT f.id, f.titel, f.technik, d.quelle, d.pfad, t.art,
                   (SELECT max(geaendert) FROM fortschritt p WHERE p.titel = f.titel), t.angelegt
            FROM fassung f JOIN datei d ON d.id = f.ort JOIN titel t ON t.id = f.titel
            WHERE f.rolle = 'original' AND d.fehlt IS NULL AND d.doppel_von IS NULL
              AND (f.technik LIKE '%"dts%' OR f.technik LIKE '%"truehd"%')
            """)
        struct Z { var k: BegleittonKandidat; var film: Bool; var gesehen: Int64?; var angelegt: Int64 }
        var z: [Z] = []
        while try s.zeile() {
            guard let t = try? Self.ausJSON(Technik.self, s.text(2)) else { continue }
            let abbild = [.iso, .img].contains(t.container) && t.playlist?.name.lowercased().hasSuffix(".mpls") == true
            guard abbild || t.container == .mkv, !Self.begleittonBetroffen(t).isEmpty, (t.dauer ?? 0) > 0 else { continue }
            z.append(Z(k: BegleittonKandidat(fassung: s.zahl(0), titel: s.zahl(1), quelle: s.text(3), pfad: s.text(4)),
                       film: s.text(5) == TitelArt.film.rawValue, gesehen: s.zahlOderNil(6), angelegt: s.zahl(7)))
        }
        z.sort { a, b in
            let ka = (a.gesehen == nil ? 1 : 0, -(a.gesehen ?? 0), a.film ? 0 : 1, a.k.fassung)
            let kb = (b.gesehen == nil ? 1 : 0, -(b.gesehen ?? 0), b.film ? 0 : 1, b.k.fassung)
            return ka < kb
        }
        let alle = try begleittonZeilenJeFassung()
        return try z.map { e in
            let gueltig = try begleittonGueltig(e.k.fassung) != nil
            return (e.k, gueltig, !gueltig && alle.contains(e.k.fassung))
        }
    }

    private func begleittonZeilenJeFassung() throws -> Set<Int64> {
        let s = try db.anweisung("SELECT DISTINCT fassung FROM begleitton")
        var r = Set<Int64>()
        while try s.zeile() { r.insert(s.zahl(0)) }
        return r
    }

    /// Begleitton-Auftraege je Status; `fehlerJe`: gescheiterte je Fassung (in der Sperre).
    func begleittonAuftraege() throws -> (wartet: Int, laeuft: Int, fehler: Int, fehlerJe: [Int64: Int], offenJe: Set<Int64>) {
        let s = try db.anweisung("SELECT fassung, status FROM auftrag WHERE art = 'ton_umwandeln' AND json_extract(anlage, '$.parameter.begleitton') = 1")
        var w = 0, l = 0, f = 0
        var fehlerJe: [Int64: Int] = [:], offen = Set<Int64>()
        while try s.zeile() {
            let fassung = s.zahlOderNil(0) ?? 0
            switch s.text(1) {
            case "wartet": w += 1; offen.insert(fassung)
            case "laeuft": l += 1; offen.insert(fassung)
            case "fehler": f += 1; fehlerJe[fassung, default: 0] += 1
            default: break
            }
        }
        return (w, l, f, fehlerJe, offen)
    }

    /// Stand fuer `GET /auftraege/uebersicht` (in der Sperre).
    func begleittonStand() throws -> Auftragsuebersicht.Begleittonstand {
        let f = try begleittonBetroffeneFassungen()
        let a = try begleittonAuftraege()
        return .init(mit: f.filter(\.gueltig).count, betroffen: f.count, ungueltig: f.filter(\.ungueltig).count,
                     wartet: a.wartet, laeuft: a.laeuft, fehler: a.fehler, automatisch: begleittonAutomatisch,
                     angehalten: begleittonAutomatisch ? begleittonAngehalten : "aus")
    }

    /// Ein Schritt der Schlange (jede Minute). `wiedergabe`: laeuft gerade ein Stream? `frei`: freier Platz je Quelle.
    /// Liefert den neuen Auftrag oder nil (und warum, fuers Log).
    func begleittonPlanen(jetzt: Int64, wiedergabe: Bool, frei: (String) -> Int64? = Posix.frei) async -> (Auftrag?, String?) {
        let (an, offen, naechste) = db.mitSperre { () -> (Bool, Bool, BegleittonKandidat?) in
            guard begleittonAutomatisch, let a = try? begleittonAuftraege(), let f = try? begleittonBetroffeneFassungen() else {
                return (begleittonAutomatisch, false, nil)
            }
            let n = f.first { e in
                !e.gueltig && !a.offenJe.contains(e.kandidat.fassung) && !begleittonUnmoeglich.contains(e.kandidat.fassung)
                    && a.fehlerJe[e.kandidat.fassung, default: 0] < Self.begleittonVersuche
            }
            return (true, a.wartet + a.laeuft > 0, n?.kandidat)
        }
        guard an else { return (nil, nil) }
        guard !offen else { setzeAngehalten(nil); return (nil, nil) }
        guard let k = naechste else { setzeAngehalten(nil); return (nil, nil) }
        if wiedergabe { setzeAngehalten("wiedergabe"); return (nil, "Wiedergabe laeuft") }
        if let f = frei(k.quelle), f < Self.begleittonPlatzMindestens {
            setzeAngehalten("platz")
            return (nil, "\(k.quelle): \(f / 1_000_000_000) GB frei, mindestens \(Self.begleittonPlatzMindestens / 1_000_000_000) GB")
        }
        setzeAngehalten(nil)
        do {
            let vorbereitet = try await begleittonVorbereiten(AuftragAnlage(art: .tonUmwandeln, dateiId: Self.dateiKennung(k.fassung)))
            let (a, neu) = try auftragAnlegen(vorbereitet, jetzt: jetzt, automatisch: true)
            return (neu ? a : nil, nil)
        } catch {
            // zaehlt als Versuch, damit die Schlange nicht an einer Fassung haengt
            db.mitSperre { begleittonUnmoeglich.insert(k.fassung) }
            return (nil, "\(Self.dateiKennung(k.fassung)) \(k.pfad): \(error)")
        }
    }

    private func setzeAngehalten(_ g: String?) { db.mitSperre { begleittonAngehalten = g } }
}
