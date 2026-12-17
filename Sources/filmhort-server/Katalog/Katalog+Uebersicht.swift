#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
import FilmhortProtokoll

/// `GET /auftraege/uebersicht` (Server-Sitzung 19): Stand der Warteschlange fuer eine Anzeige in der
/// App, ohne alle Auftraege zu laden.
extension Katalog {
    /// So viele fertige `video_umwandeln` (die juengsten) gehen in die gemessene Geschwindigkeit ein.
    static let messungHoechstens = 10

    /// Filmdauer eines `video_umwandeln` in Sekunden aus seinen Parametern (`nur_sekunden` kuerzt).
    static func filmSekunden(_ anlage: AuftragAnlage) -> Double? {
        let dauer = anlage.parameter?["dauer"]?.zahl, nur = anlage.parameter?["nur_sekunden"]?.zahl
        switch (dauer, nur) {
        case let (d?, n?): return min(d, n)
        case let (d?, nil): return d
        case let (nil, n?): return n
        default: return nil
        }
    }

    /// `frei`: freier Platz zu einem Quellpfad (statvfs), austauschbar fuer Tests.
    func auftragsuebersicht(jetzt: Int64, frei: (String) -> Int64? = Posix.frei) throws -> Auftragsuebersicht {
        try db.mitSperre {
            var u = Auftragsuebersicht()
            let z = try db.anweisung("SELECT art, status, count(*) FROM auftrag WHERE art <> 'scan' GROUP BY art, status")
            var jeArt: [String: [String: Int]] = [:]
            while try z.zeile() {
                u.anzahl[z.text(1), default: 0] += Int(z.zahl(2))
                jeArt[z.text(0), default: [:]][z.text(1), default: 0] += Int(z.zahl(2))
                if z.text(0) == AuftragArt.videoUmwandeln.rawValue { u.video[z.text(1), default: 0] += Int(z.zahl(2)) }
            }
            let fenster = umwandlungNachtfenster
            if let f = fenster {
                u.nachtfenster = f.text
                u.nachtfensterOffen = f.enthaelt(Nachtfenster.minute(jetzt))
            }
            u.gleichzeitig = umwandlungGleichzeitig
            u.jeTag = umwandlungenJeTag
            let tag = Nachtfenster.tagesbeginn(jetzt, fenster)
            u.heuteBegonnen = try videoBegonnen(seit: tag)
            // Begleitton (Auftrag Server 70): "n von m Fassungen haben Begleitton", Schlange
            u.begleitton = try begleittonStand()

            // Gemessene Geschwindigkeit: Film je Rechenzeit (begonnen bis beendet, mit Selbstpruefung und
            // Pausen; der Median faengt einzelne unterbrochene Laeufe ab)
            var tempi: [Double] = []
            let m = try db.anweisung("""
                SELECT anlage, begonnen, beendet FROM auftrag WHERE art = 'video_umwandeln' AND status = 'fertig'
                AND begonnen IS NOT NULL AND beendet > begonnen ORDER BY beendet DESC LIMIT \(Self.messungHoechstens)
                """)
            while try m.zeile() {
                guard let a = try? Self.ausJSON(AuftragAnlage.self, m.text(0)), let film = Self.filmSekunden(a), film > 0 else { continue }
                tempi.append(film / Double(m.zahl(2) - m.zahl(1)))
            }
            tempi.sort()
            let tempo: Double? = tempi.isEmpty ? nil : tempi.count % 2 == 1 ? tempi[tempi.count / 2]
                : (tempi[tempi.count / 2 - 1] + tempi[tempi.count / 2]) / 2
            u.geschwindigkeit = tempo.map { ($0 * 100).rounded() / 100 }
            u.gemessen = tempi.count

            // Offene video_umwandeln: laufende mit ihrem Rest, wartende in der Reihenfolge der Vergabe
            var laufend: [(rest: Double?, film: Double, seit: Int64?)] = []
            var wartend: [Int64: (film: Double?, begonnen: Bool)] = [:]
            let o = try db.anweisung("""
                SELECT id, status, anlage, restzeit, fortschritt, begonnen FROM auftrag
                WHERE art = 'video_umwandeln' AND status IN ('wartet', 'laeuft')
                """)
            while try o.zeile() {
                let film = (try? Self.ausJSON(AuftragAnlage.self, o.text(2))).flatMap(Self.filmSekunden)
                if o.text(1) == AuftragStatus.laeuft.rawValue {
                    let anteil = 1 - min(1, max(0, o.kommazahlOderNil(4) ?? 0))
                    let rest = o.zahlOderNil(3).map(Double.init) ?? tempo.flatMap { t in film.map { $0 * anteil / t } }
                    laufend.append((rest, (film ?? 0) * anteil, o.zahlOderNil(5)))
                } else {
                    wartend[o.zahl(0)] = (film, o.zahlOderNil(5) != nil)
                }
            }
            let schlange = try warteschlange().filter { wartend[$0] != nil }
            u.laeuftSeit = laufend.compactMap(\.seit).min().map(Zeitformat.iso)
            u.naechsterFertig = laufend.compactMap(\.rest).min().map { jetzt + Int64($0.rounded()) }.map(Zeitformat.iso)
            u.filmSekunden = laufend.reduce(0) { $0 + $1.film } + wartend.values.reduce(0) { $0 + ($1.film ?? 0) }
            if let tempo {
                u.restzeit = (laufend.reduce(0) { $0 + ($1.rest ?? $1.film / tempo) } + wartend.values.reduce(0) { $0 + ($1.film ?? 0) / tempo }).rounded()
            }

            // Ablauf nachspielen: Plaetze (gleichzeitig, sonst so viele wie jetzt laufen, mindestens einer),
            // Nachtfenster und Tagesgrenze; laufende Auftraege rechnen ueber das Fenster hinaus zu Ende
            let plaetzeAnzahl = umwandlungGleichzeitig ?? max(1, laufend.count)
            var plaetze: [Int64?] = laufend.map { $0.rest.map { jetzt + Int64($0) } }.sorted { ($0 ?? .max) < ($1 ?? .max) }
            if plaetze.count < plaetzeAnzahl { plaetze += Array(repeating: jetzt, count: plaetzeAnzahl - plaetze.count) }
            var jeTagGezaehlt: [Int64: Int] = [tag: u.heuteBegonnen]
            var ende: Int64? = plaetze.compactMap { $0 }.max() ?? jetzt
            for (k, n) in schlange.enumerated() {
                plaetze.sort { ($0 ?? .max) < ($1 ?? .max) }
                // Freier Platz unbekannt (laufender ohne Restzeit und ohne Messung): ab hier keine Schaetzung
                guard let frei = plaetze[0] else { ende = nil; break }
                var t = frei, grund: String? = frei > jetzt ? "gleichzeitig" : nil
                for _ in 0..<4000 {
                    if let f = fenster {
                        let offen = f.naechsteOffen(t)
                        if offen > t { t = offen; grund = grund ?? "nachtfenster" }
                    }
                    guard let grenze = umwandlungenJeTag, wartend[n]?.begonnen != true else { break }
                    let b = Nachtfenster.tagesbeginn(t, fenster)
                    if jeTagGezaehlt[b, default: 0] < grenze { break }
                    t = b + 86_400
                    grund = grund ?? "tagesgrenze"
                }
                if k == 0 {
                    u.naechsterStart = Zeitformat.iso(t)
                    u.wartetAuf = t > jetzt ? grund : nil
                }
                if wartend[n]?.begonnen != true { jeTagGezaehlt[Nachtfenster.tagesbeginn(t, fenster), default: 0] += 1 }
                guard let tempo, let film = wartend[n]?.film else { ende = nil; plaetze[0] = nil; continue }
                plaetze[0] = t + Int64((film / tempo).rounded())
                ende = ende.map { max($0, plaetze[0]!) }
            }
            if tempo != nil, let ende, !(schlange.isEmpty && laufend.isEmpty) { u.fertigEtwa = Zeitformat.iso(ende) }

            // Platz: alle Ergebnisse, davon video_umwandeln (Bezeichnung "umgewandelt") mit Bytes je Sekunde Film
            let p = try db.anweisung("""
                SELECT f.bezeichnung, d.groesse, json_extract(f.technik, '$.dauer') FROM fassung f JOIN datei d ON d.id = f.ort
                WHERE f.rolle = 'umwandlung'
                """)
            var videoDauer = 0.0
            while try p.zeile() {
                u.belegt += p.zahl(1)
                if p.textOderNil(0) == "umgewandelt" {
                    u.belegtVideo += p.zahl(1)
                    videoDauer += p.kommazahlOderNil(2) ?? 0
                }
            }
            if videoDauer > 0, u.filmSekunden > 0 { u.platzGeschaetzt = Int64(Double(u.belegtVideo) / videoDauer * u.filmSekunden) }

            // Frei auf den Quellen der offenen Originale (dort landet das Ergebnis neben dem Abbild)
            let q = try db.anweisung("""
                SELECT DISTINCT d.quelle FROM auftrag a JOIN fassung f ON f.id = a.fassung JOIN datei d ON d.id = f.ort
                WHERE a.art = 'video_umwandeln' AND a.status IN ('wartet', 'laeuft') ORDER BY d.quelle
                """)
            let namen = Dictionary(quellen.map { ($0.pfad, $0.id) }, uniquingKeysWith: { a, _ in a })
            while try q.zeile() {
                if let f = frei(q.text(0)) { u.frei.append(.init(quelleId: namen[q.text(0)] ?? "qu-?", frei: f)) }
            }
            let m2 = Auftragsuebersicht.zusammenfassung(wartet: u.video["wartet"] ?? 0, laeuft: u.video["laeuft"] ?? 0, fertig: u.video["fertig"] ?? 0,
                                                        filmSekunden: u.filmSekunden, geschwindigkeit: u.geschwindigkeit, restzeit: u.restzeit,
                                                        andere: jeArt)
            u.meldung = m2.text; u.meldungCode = m2.code; u.meldungWerte = m2.werte
            u.umwandler = umwandlermeldungen.staende(jetzt: jetzt)
            return u
        }
    }
}
